// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

VgpuData _buildImageVgpu(
  List<VgpuImageAsset> images, {
  Uint8List? stateMachineBytes,
  Uint32List? morphClipEntries,
}) =>
    VgpuData(
      width: 128.0,
      height: 128.0,
      fps: 30.0,
      inPoint: 0.0,
      outPoint: 30.0,
      nodeCount: 1,
      instanceCount: 2,
      repeaterCount: 0,
      morphVertCount: 0,
      gradLutRows: 0,
      trackHeaders: Uint32List(0),
      keyframeFloats: Float32List(0),
      motionSamples: Float32List(0),
      nodeStatics: Float32List(40),
      drawDefs: Float32List(72),
      repeaterDefs: Float32List(0),
      morphGroups: Uint32List(0),
      morphVertMap: Uint32List(0),
      morphPoses: Float32List(0),
      fillVertices: Float32List(0),
      fillIndices: Uint32List(0),
      staticFillVertices: Float32List(0),
      staticFillIndices: Uint32List(0),
      strokeVertices: Float32List(0),
      strokeIndices: Uint32List(0),
      imageVertices: Float32List.fromList(<double>[
        0, 0, 0, 0, //
        16, 0, 1, 0, //
        16, 16, 1, 1, //
        0, 16, 0, 1, //
      ]),
      imageIndices: Uint32List.fromList(<int>[0, 1, 2, 0, 2, 3]),
      gradLutRgba: Uint8List(0),
      commands: Int32List.fromList(<int>[
        VgpuCmdOp.drawImage,
        0,
        6,
        1,
        1,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
      ]),
      images: images,
      stateMachineBytes: stateMachineBytes,
      morphClipEntries: morphClipEntries,
    );

Uint8List _seededBytes(int len, int seed) {
  final Uint8List out = Uint8List(len);
  int x = seed;
  for (int i = 0; i < len; i++) {
    x = (x * 1103515245 + 12345) & 0x7FFFFFFF;
    out[i] = (x >> 16) & 0xFF;
  }
  return out;
}

int _headerFlags(Uint8List encoded) =>
    ByteData.sublistView(encoded, 0, 12).getUint16(6, Endian.little);

void main() {
  group('VGPU kVgpuFlagHasImageMipmaps codec round-trip', () {
    test('omits kVgpuFlagHasImageMipmaps when all mipLevels are empty', () {
      final VgpuData data = _buildImageVgpu(<VgpuImageAsset>[
        VgpuImageAsset(
          format: CodecImageFormat.png,
          width: 32,
          height: 32,
          bytes: _seededBytes(300, 1),
        ),
      ]);
      final Uint8List encoded = VgpuCodec.encode(data);
      expect(_headerFlags(encoded) & kVgpuFlagHasImageMipmaps, equals(0));
      final VgpuData decoded = VgpuCodec.decode(encoded);
      expect(decoded.images.single.mipLevels, isEmpty);
    });

    test(
        'round-trips mixed PNG/RGBA8888 mip levels across compress & trailer modes',
        () {
      final Uint8List basePng = _seededBytes(512, 10);
      final Uint8List mip1Png = _seededBytes(320, 20);
      final Uint8List mip2Rgba = Uint8List(8 * 8 * 4)..fillRange(0, 256, 0xAB);
      final Uint8List img1Rgba = Uint8List(16 * 16 * 4)..fillRange(0, 1024, 99);
      final Uint8List img2Rgba = Uint8List(8 * 8 * 4)..fillRange(0, 256, 42);
      final Uint8List img2Mip1 = Uint8List(4 * 4 * 4)..fillRange(0, 64, 42);

      final VgpuData src = _buildImageVgpu(
        <VgpuImageAsset>[
          VgpuImageAsset(
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: basePng,
            mipLevels: <VgpuImageAsset>[
              VgpuImageAsset(
                format: CodecImageFormat.png,
                width: 16,
                height: 16,
                bytes: mip1Png,
              ),
              VgpuImageAsset(
                format: CodecImageFormat.rgba8888,
                width: 8,
                height: 8,
                bytes: mip2Rgba,
              ),
            ],
          ),
          // Image with 0 mip levels interleaved with mipped images
          VgpuImageAsset(
            format: CodecImageFormat.rgba8888,
            width: 16,
            height: 16,
            bytes: img1Rgba,
          ),
          VgpuImageAsset(
            format: CodecImageFormat.rgba8888,
            width: 8,
            height: 8,
            bytes: img2Rgba,
            mipLevels: <VgpuImageAsset>[
              VgpuImageAsset(
                format: CodecImageFormat.rgba8888,
                width: 4,
                height: 4,
                bytes: img2Mip1,
              ),
            ],
          ),
        ],
        stateMachineBytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
        morphClipEntries: Uint32List.fromList(<int>[0, 10, 0xFFFFFFFF, 0]),
      );

      for (final bool compress in <bool>[false, true]) {
        for (final bool rawTrailer in <bool>[false, true]) {
          final Uint8List encoded = VgpuCodec.encode(
            src,
            compress: compress,
            rawImageTrailer: rawTrailer,
          );
          final int flags = _headerFlags(encoded);
          expect(
            flags & kVgpuFlagHasImageMipmaps,
            equals(kVgpuFlagHasImageMipmaps),
          );
          if (compress && rawTrailer) {
            expect(
              flags & kVgpuFlagRawImageTrailer,
              equals(kVgpuFlagRawImageTrailer),
            );
            final int compLen = ByteData.sublistView(encoded, 12, 16)
                .getUint32(0, Endian.little);
            final Uint8List trailer =
                Uint8List.sublistView(encoded, 16 + compLen);
            // Trailer stores base PNG followed by precompressed PNG mip level.
            expect(trailer, equals(<int>[...basePng, ...mip1Png]));
          }

          final Uint8List mutable = Uint8List.fromList(encoded);
          final VgpuData decoded = VgpuCodec.decode(mutable);
          mutable.fillRange(0, mutable.length, 0xFF);

          expect(decoded.images, hasLength(3));
          expect(decoded.images[0].bytes, equals(basePng));
          expect(decoded.images[0].mipLevels, hasLength(2));
          expect(decoded.images[0].mipLevels[0].format, CodecImageFormat.png);
          expect(decoded.images[0].mipLevels[0].width, 16);
          expect(decoded.images[0].mipLevels[0].height, 16);
          expect(decoded.images[0].mipLevels[0].bytes, equals(mip1Png));
          expect(
            decoded.images[0].mipLevels[1].format,
            CodecImageFormat.rgba8888,
          );
          expect(decoded.images[0].mipLevels[1].bytes, equals(mip2Rgba));
          expect(decoded.images[1].mipLevels, isEmpty);
          expect(decoded.images[2].mipLevels, hasLength(1));
          expect(decoded.images[2].mipLevels[0].bytes, equals(img2Mip1));
          expect(decoded.stateMachineBytes, equals(src.stateMachineBytes));
          expect(decoded.morphClipEntries, equals(src.morphClipEntries));
        }
      }
    });

    test('rejects invalid mipCount and truncated mip payloads cleanly', () {
      final VgpuData src = _buildImageVgpu(<VgpuImageAsset>[
        VgpuImageAsset(
          format: CodecImageFormat.png,
          width: 16,
          height: 16,
          bytes: _seededBytes(300, 3),
          mipLevels: <VgpuImageAsset>[
            VgpuImageAsset(
              format: CodecImageFormat.png,
              width: 8,
              height: 8,
              bytes: _seededBytes(260, 4),
            ),
          ],
        ),
      ]);

      // 1. Truncated raw trailer containing mip PNG.
      final Uint8List compressed = VgpuCodec.encode(src, compress: true);
      final Uint8List truncatedTrailer =
          Uint8List.fromList(compressed.sublist(0, compressed.length - 20));
      expect(
        () => VgpuCodec.decode(truncatedTrailer),
        throwsFormatException,
      );

      // 2. Corrupt mipCount (> 16) in uncompressed body.
      final Uint8List raw = VgpuCodec.encode(src, compress: false);
      // Uncompressed mip section starts right before the last
      // (4 + 16 + 260) = 280 bytes of the raw payload.
      final int mipCountOff = raw.length - (4 + 16 + 260);
      final Uint8List badMipCount = Uint8List.fromList(raw);
      ByteData.sublistView(badMipCount, mipCountOff, mipCountOff + 4)
          .setUint32(0, 99, Endian.little);
      expect(
        () => VgpuCodec.decode(badMipCount),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('mipCount 99'),
          ),
        ),
      );
    });
  });
}
