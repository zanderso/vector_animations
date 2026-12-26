// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

IrDocument _strokeDashDoc({
  required List<double>? dashArray,
  double dashOffset = 0.0,
  CodecStrokeCap cap = CodecStrokeCap.butt,
  List<IrTrack>? tracks,
  List<IrAnimation>? animations,
  List<IrStateMachine>? stateMachines,
}) =>
    IrDocument(
      width: 128,
      height: 128,
      fps: 30,
      inPoint: 0,
      outPoint: 30,
      sourceFormat: 'test',
      geometries: <IrGeometry>[
        IrGeometry(
          kind: GeometryKind.staticPath,
          verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
          coordinates: <double>[8.0, 64.0, 120.0, 64.0],
        ),
      ],
      paints: <IrPaint>[
        IrPaint(
          style: CodecPaintStyle.stroke,
          color: 0xFFFFFFFF,
          strokeWidth: 6.0,
          strokeCap: cap,
          dashArray: dashArray,
          dashOffset: dashOffset,
        ),
      ],
      compositions: <IrComposition>[
        IrComposition(
          name: 'main',
          width: 128,
          height: 128,
          nodes: <IrNode>[
            IrNode(
              id: 0,
              name: 'line',
              kind: NodeKind.shape,
              geometryIds: <int>[0],
              paintIds: <int>[0],
            ),
          ],
        ),
      ],
      animations: animations ??
          <IrAnimation>[
            IrAnimation(
              name: 'default',
              fps: 30,
              inPoint: 0,
              outPoint: 30,
              tracks: tracks,
            ),
          ],
      stateMachines: stateMachines,
    );

List<int> _findDrawStrokeCmd(VgpuData data) {
  for (int i = 0; i < data.commandCount; i++) {
    final int off = i * kVgpuCommandStride;
    if (data.commands[off] == VgpuCmdOp.drawStroke) {
      return data.commands.sublist(off, off + kVgpuCommandStride);
    }
  }
  return const <int>[];
}

Uint8List _encodeCheckerboardPng(int size) {
  final img.Image image = img.Image(width: size, height: size, numChannels: 4);
  for (int y = 0; y < size; y++) {
    for (int x = 0; x < size; x++) {
      final int v = ((x + y) & 1) == 0 ? 255 : 0;
      image.setPixelRgba(x, y, v, v, v, 255);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _encodeSymmetricOddStripePng(int size) {
  final img.Image image = img.Image(width: size, height: size, numChannels: 4);
  final int mid = size ~/ 2;
  for (int y = 0; y < size; y++) {
    for (int x = 0; x < size; x++) {
      final int v = (x - mid).abs() <= 2 ? 255 : 0;
      image.setPixelRgba(x, y, v, v, v, 255);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _encodeAlphaEdgePng(int size) {
  final img.Image image = img.Image(width: size, height: size, numChannels: 4);
  for (int y = 0; y < size; y++) {
    for (int x = 0; x < size; x++) {
      if (x < size ~/ 2) {
        // Pure red opaque on left half.
        image.setPixelRgba(x, y, 255, 0, 0, 255);
      } else {
        // Fully transparent black on right half.
        image.setPixelRgba(x, y, 0, 0, 0, 0);
      }
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

IrDocument _singleImageDoc(IrImageAsset asset, {double drawSize = 16.0}) =>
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
              imageWidth: drawSize,
              imageHeight: drawSize,
            ),
          ],
        ),
      ],
      animations: <IrAnimation>[
        IrAnimation(name: 'default', fps: 30, inPoint: 0, outPoint: 30),
      ],
    );

void main() {
  group('FlutterGpuBackend multi-segment dashArray encoding', () {
    test('keeps 2-segment dash on legacy path (arg10 == 0)', () {
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(
        _strokeDashDoc(dashArray: <double>[12.0, 6.0]),
      );
      expect(out.warnings, isEmpty);
      final List<int> cmd = _findDrawStrokeCmd(out.data);
      expect(cmd, isNotEmpty);
      expect(cmd[10], equals(0));
    });

    test('encodes static 4-, 6-, odd-3-, and 8-segment dashes in arg10 > 0',
        () {
      final Map<List<double>, List<double>> cases =
          <List<double>, List<double>>{
        <double>[14, 6, 4, 6]: <double>[14, 6, 4, 6],
        <double>[12, 4, 2, 4, 2, 4]: <double>[12, 4, 2, 4, 2, 4],
        <double>[10, 4, 2]: <double>[10, 4, 2, 10, 4, 2],
        <double>[10, 4, 4, 4, 2, 4, 1, 4]: <double>[10, 4, 4, 4, 2, 4, 1, 4],
      };

      for (final MapEntry<List<double>, List<double>> e in cases.entries) {
        final FlutterGpuOutput out = const FlutterGpuBackend().emit(
          _strokeDashDoc(dashArray: e.key, dashOffset: 3.0),
        );
        expect(out.warnings, isEmpty, reason: '${e.key}');
        final VgpuData decoded = VgpuCodec.decode(out.bytes);
        final List<int> cmd = _findDrawStrokeCmd(decoded);
        expect(cmd, isNotEmpty);
        expect(cmd[10], greaterThan(0));
        final int descOff = cmd[10] - 1;
        expect(decoded.keyframeFloats[descOff], equals(e.value.length));
        for (int i = 0; i < e.value.length; i++) {
          expect(
            decoded.keyframeFloats[descOff + 1 + i],
            closeTo(e.value[i], 1e-5),
          );
        }
        // dashOffset must be preserved on drawDef[10].
        final int inst = cmd[3];
        expect(decoded.drawDefs[inst * 36 + 10], closeTo(3.0, 1e-5));
      }
    });

    test('statically expands > 8-segment non-animated dash without warning',
        () {
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(
        _strokeDashDoc(dashArray: <double>[8, 4, 2, 4, 2, 4, 2, 4, 2, 4]),
      );
      expect(out.warnings, isEmpty);
      final List<int> cmd = _findDrawStrokeCmd(out.data);
      expect(cmd, isNotEmpty);
      expect(cmd[10], equals(0));
    });

    test('encodes animated multi-segment dashArray track (vtype 7, arg10 < 0)',
        () {
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(
        _strokeDashDoc(
          dashArray: <double>[14, 6, 4, 6],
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
                  floatListValue: <double>[14, 6, 4, 6],
                ),
                IrKeyframe(
                  frame: 30,
                  valueType: KeyframeValueType.floatList,
                  floatListValue: <double>[8, 4, 10, 4],
                ),
              ],
            ),
          ],
        ),
      );
      expect(out.warnings, isEmpty);
      final VgpuData decoded = VgpuCodec.decode(out.bytes);
      final List<int> cmd = _findDrawStrokeCmd(decoded);
      expect(cmd, isNotEmpty);
      expect(cmd[10], lessThan(0));
      final int metaOff = -1 - cmd[10];
      final int trDash = decoded.keyframeFloats[metaOff].round();
      expect(trDash, greaterThanOrEqualTo(0));
      expect(decoded.trackHeaders[trDash * 4 + 2], equals(7)); // vtype 7
      expect(decoded.trackHeaders[trDash * 4 + 3], equals(15)); // stride 15
      expect(decoded.trackHeaders[trDash * 4 + 1], equals(2)); // 2 keyframes
      // drawDef trDashArray is cleared (-1) so InstanceEval skips vtype 7.
      final int inst = cmd[3];
      final ByteData bd = ByteData(4)
        ..setFloat32(0, decoded.drawDefs[inst * 36 + 32], Endian.little);
      expect(bd.getInt32(0, Endian.little), equals(-1));
    });
  });

  group('FlutterGpuBackend compile-time Lanczos-3 image mipmaps (L-ENG-3)', () {
    test(
        'default generateImageMipmaps=false emits 0 mip levels & bit-exact output',
        () {
      final Uint8List png = _encodeCheckerboardPng(64);
      final IrDocument doc = _singleImageDoc(
        IrImageAsset(
          name: 'checker',
          width: 64,
          height: 64,
          format: CodecImageFormat.png,
          bytes: png,
        ),
      );
      final FlutterGpuOutput defOut = const FlutterGpuBackend().emit(doc);
      final FlutterGpuOutput expFalse = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: false),
      ).emit(doc);
      expect(defOut.bytes, equals(expFalse.bytes));
      expect(defOut.data.images.single.mipLevels, isEmpty);
      final int flags =
          ByteData.sublistView(defOut.bytes, 0, 12).getUint16(6, Endian.little);
      expect(flags & kVgpuFlagHasImageMipmaps, equals(0));
    });

    test(
        'opt-in generateImageMipmaps=true builds accurate Lanczos-3 mip pyramid for checkerboard PNG',
        () {
      final Uint8List png = _encodeCheckerboardPng(128);
      final IrDocument doc = _singleImageDoc(
        IrImageAsset(
          name: 'checker',
          width: 128,
          height: 128,
          format: CodecImageFormat.png,
          bytes: png,
        ),
      );
      final FlutterGpuOutput out = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: true),
      ).emit(doc);
      expect(out.warnings, isEmpty);

      final int flags =
          ByteData.sublistView(out.bytes, 0, 12).getUint16(6, Endian.little);
      expect(
        flags & kVgpuFlagHasImageMipmaps,
        equals(kVgpuFlagHasImageMipmaps),
      );

      final VgpuData decoded = VgpuCodec.decode(out.bytes);
      final List<VgpuImageAsset> mips = decoded.images.single.mipLevels;
      // 128 -> 64, 32, 16, 8, 4, 2 (6 extra levels; fullMipCount(128,128) = 7)
      expect(mips, hasLength(6));
      expect(
        mips.map((VgpuImageAsset m) => (m.width, m.height)).toList(),
        equals(<(int, int)>[
          (64, 64),
          (32, 32),
          (16, 16),
          (8, 8),
          (4, 4),
          (2, 2),
        ]),
      );
      // Larger mips use PNG; tiny <= 8x8 mips use inline rgba8888.
      expect(mips[0].format, CodecImageFormat.png);
      expect(mips[2].format, CodecImageFormat.png);
      expect(mips[3].format, CodecImageFormat.rgba8888);

      // Mip level 3 (16x16) of a 1px checkerboard should filter to ~128 gray!
      final img.Image? mip16 = img.decodePng(mips[2].bytes);
      expect(mip16, isNotNull);
      for (int y = 2; y < 14; y++) {
        for (int x = 2; x < 14; x++) {
          final img.Pixel px = mip16!.getPixel(x, y);
          expect(px.r.toInt(), inInclusiveRange(120, 136));
          expect(px.g.toInt(), inInclusiveRange(120, 136));
          expect(px.b.toInt(), inInclusiveRange(120, 136));
          expect(px.a.toInt(), equals(255));
        }
      }
    });

    test('odd-dimension Lanczos-3 mips stay centered with zero 0.5px drift',
        () {
      final Uint8List png = _encodeSymmetricOddStripePng(65);
      final IrDocument doc = _singleImageDoc(
        IrImageAsset(
          name: 'odd_stripe',
          width: 65,
          height: 65,
          format: CodecImageFormat.png,
          bytes: png,
        ),
      );
      final FlutterGpuOutput out = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: true),
      ).emit(doc);
      final List<VgpuImageAsset> mips = out.data.images.single.mipLevels;
      // 65 -> 32, 16, 8, 4, 2 (5 extra levels)
      expect(mips, hasLength(5));
      final img.Image? mip32 = img.decodePng(mips[0].bytes);
      expect(mip32, isNotNull);
      // Verify horizontal symmetry across the center of the 32px mip:
      // column x must match column (31 - x) within 1 LSB!
      for (int x = 0; x < 16; x++) {
        final int leftVal = mip32!.getPixel(x, 16).r.toInt();
        final int rightVal = mip32.getPixel(31 - x, 16).r.toInt();
        expect((leftVal - rightVal).abs(), lessThanOrEqualTo(1));
      }
    });

    test('premultiplied Lanczos-3 filtering avoids dark fringes on alpha edges',
        () {
      final Uint8List png = _encodeAlphaEdgePng(32);
      final IrDocument doc = _singleImageDoc(
        IrImageAsset(
          name: 'alpha_edge',
          width: 32,
          height: 32,
          format: CodecImageFormat.png,
          bytes: png,
        ),
      );
      final FlutterGpuOutput out = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: true),
      ).emit(doc);
      final img.Image? mip16 =
          img.decodePng(out.data.images.single.mipLevels[0].bytes);
      expect(mip16, isNotNull);
      // Every non-transparent pixel must stay pure red (r >= 245, g == 0, b == 0)
      // with zero black fringe bleeding from transparent black neighbors!
      for (int x = 0; x < 16; x++) {
        final img.Pixel px = mip16!.getPixel(x, 8);
        if (px.a > 10) {
          expect(px.r.toInt(), greaterThanOrEqualTo(245));
          expect(px.g.toInt(), lessThanOrEqualTo(2));
          expect(px.b.toInt(), lessThanOrEqualTo(2));
        }
      }
    });

    test('handles rgba8888 base images and tiny 1x1 images cleanly', () {
      final Uint8List rgba = Uint8List(16 * 16 * 4);
      for (int i = 0; i < 16 * 16; i++) {
        rgba[i * 4 + 0] = 200;
        rgba[i * 4 + 1] = 100;
        rgba[i * 4 + 2] = 50;
        rgba[i * 4 + 3] = 255;
      }
      final IrDocument doc = _singleImageDoc(
        IrImageAsset(
          name: 'solid_rgba',
          width: 16,
          height: 16,
          format: CodecImageFormat.rgba8888,
          bytes: rgba,
        ),
      );
      final FlutterGpuOutput out = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: true),
      ).emit(doc);
      final List<VgpuImageAsset> mips = out.data.images.single.mipLevels;
      expect(mips, hasLength(3)); // 8x8, 4x4, 2x2
      expect(
          mips.every(
              (VgpuImageAsset m) => m.format == CodecImageFormat.rgba8888),
          isTrue);
      expect(mips[0].bytes[0], inInclusiveRange(199, 201));
      expect(mips[0].bytes[1], inInclusiveRange(99, 101));
      expect(mips[0].bytes[2], inInclusiveRange(49, 51));
      expect(mips[0].bytes[3], equals(255));

      // Tiny 1x1 image produces no mip levels and does not set the header flag.
      final IrDocument tiny = _singleImageDoc(
        IrImageAsset(
          name: 'tiny',
          width: 1,
          height: 1,
          format: CodecImageFormat.rgba8888,
          bytes: Uint8List.fromList(<int>[255, 0, 0, 255]),
        ),
      );
      final FlutterGpuOutput tinyOut = const FlutterGpuBackend(
        options: FlutterGpuOptions(generateImageMipmaps: true),
      ).emit(tiny);
      expect(tinyOut.data.images.single.mipLevels, isEmpty);
      final int flags = ByteData.sublistView(tinyOut.bytes, 0, 12)
          .getUint16(6, Endian.little);
      expect(flags & kVgpuFlagHasImageMipmaps, equals(0));
    });

    test('CLI --gpu-image-mipmaps opts in to mipmap generation on .vgpu output',
        () {
      final Directory tmp = Directory.systemTemp.createTempSync('va_mip_cli_');
      try {
        final String pngB64 = UriData.fromBytes(
          _encodeCheckerboardPng(32),
          mimeType: 'image/png',
        ).toString();
        final File svgFile = File('${tmp.path}/checker.svg')
          ..writeAsStringSync(
            '<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64">'
            '<image href="$pngB64" width="16" height="16"/>'
            '</svg>',
          );
        final File defaultOut = File('${tmp.path}/default.vgpu');
        final File mipOut = File('${tmp.path}/mip.vgpu');

        final ProcessResult r1 = Process.runSync(
          Platform.resolvedExecutable,
          <String>[
            'run',
            'bin/vector_animations_compiler.dart',
            '-i',
            svgFile.path,
            '-o',
            defaultOut.path,
            '-f',
            'vgpu',
          ],
        );
        expect(r1.exitCode, equals(0), reason: '${r1.stderr}');

        final ProcessResult r2 = Process.runSync(
          Platform.resolvedExecutable,
          <String>[
            'run',
            'bin/vector_animations_compiler.dart',
            '-i',
            svgFile.path,
            '-o',
            mipOut.path,
            '-f',
            'vgpu',
            '--gpu-image-mipmaps',
          ],
        );
        expect(r2.exitCode, equals(0), reason: '${r2.stderr}');

        final VgpuData d1 = VgpuCodec.decode(defaultOut.readAsBytesSync());
        final VgpuData d2 = VgpuCodec.decode(mipOut.readAsBytesSync());
        expect(d1.images.single.mipLevels, isEmpty);
        expect(d2.images.single.mipLevels, hasLength(4)); // 16, 8, 4, 2
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });
  });
}
