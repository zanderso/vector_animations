// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

VgpuData _buildMorphAndImageVgpu({
  Float32List? morphPoses,
  Uint32List? morphPosesHalf,
  List<VgpuImageAsset>? images,
  Uint8List? stateMachineBytes,
  int skinVertCount = 0,
  Uint32List? skinGroups,
  Float32List? skinTendons,
  Float32List? skinVertices,
  Uint32List? skinVertMap,
  int morphVertCount = 4,
}) {
  return VgpuData(
    width: 256.0,
    height: 256.0,
    fps: 60.0,
    inPoint: 0.0,
    outPoint: 60.0,
    nodeCount: 1,
    instanceCount: 2,
    repeaterCount: 0,
    morphVertCount: morphVertCount,
    gradLutRows: 1,
    trackHeaders: Uint32List.fromList(<int>[0, 2, 0, 7]),
    keyframeFloats: Float32List.fromList(<double>[
      0,
      1,
      0,
      0,
      1,
      1,
      0,
      60,
      1,
      0,
      0,
      1,
      1,
      1,
    ]),
    motionSamples: Float32List(0),
    nodeStatics: Float32List(40),
    drawDefs: Float32List(72),
    repeaterDefs: Float32List(0),
    morphGroups: Uint32List.fromList(<int>[0, 4, 0, 0, 0xFFFFFFFF, 0, 0, 0]),
    morphVertMap: Uint32List.fromList(<int>[0, 0, 0, 1, 0, 2, 0, 3]),
    morphPoses: morphPoses ??
        Float32List.fromList(<double>[
          -12.5,
          0.0,
          128.25,
          -64.75,
          255.5,
          199.125,
          0.5,
          256.0,
          10.0,
          20.0,
          140.5,
          30.25,
          220.0,
          180.5,
          15.75,
          210.0,
        ]),
    morphPosesHalf: morphPosesHalf,
    fillVertices: Float32List.fromList(<double>[0, 0, 10, 0, 0, 10]),
    fillIndices: Uint32List.fromList(<int>[0, 1, 2]),
    staticFillVertices: Float32List(0),
    staticFillIndices: Uint32List(0),
    strokeVertices: Float32List(0),
    strokeIndices: Uint32List(0),
    imageVertices: Float32List.fromList(<double>[0, 0, 0, 0, 10, 10, 1, 1]),
    imageIndices: Uint32List.fromList(<int>[0, 1, 0]),
    gradLutRgba: Uint8List(256 * 4)..fillRange(0, 256 * 4, 200),
    commands: Int32List.fromList(<int>[
      VgpuCmdOp.drawFillDirect,
      0,
      3,
      1,
      1,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
    ]),
    images: images ?? const <VgpuImageAsset>[],
    stateMachineBytes: stateMachineBytes,
    skinVertCount: skinVertCount,
    skinGroups: skinGroups,
    skinTendons: skinTendons,
    skinVertices: skinVertices,
    skinVertMap: skinVertMap,
  );
}

Uint8List _pseudoRandomBytes(int length, {int seed = 17}) {
  final Uint8List out = Uint8List(length);
  int x = seed;
  for (int i = 0; i < length; i++) {
    x = (x * 1103515245 + 12345) & 0x7FFFFFFF;
    out[i] = (x >> 16) & 0xFF;
  }
  return out;
}

int _readHeaderFlags(Uint8List encoded) =>
    ByteData.sublistView(encoded, 0, 12).getUint16(6, Endian.little);

void main() {
  group('VGPU fp16 morphPoses', () {
    test(
        'round-trips halfMorphPoses (compressed & uncompressed) and re-encodes identically',
        () {
      final VgpuData src = _buildMorphAndImageVgpu();
      for (final bool compress in <bool>[false, true]) {
        final Uint8List f32Bytes = VgpuCodec.encode(
          src,
          compress: compress,
          halfMorphPoses: false,
        );
        final Uint8List fp16Bytes = VgpuCodec.encode(
          src,
          compress: compress,
          halfMorphPoses: true,
        );

        expect(_readHeaderFlags(f32Bytes) & kVgpuFlagHalfMorphPoses, equals(0));
        expect(
          _readHeaderFlags(fp16Bytes) & kVgpuFlagHalfMorphPoses,
          equals(kVgpuFlagHalfMorphPoses),
        );
        if (!compress) {
          // Each vec2 shrinks from 8 bytes (2*f32) to 4 bytes (1*u32).
          expect(
            f32Bytes.length - fp16Bytes.length,
            equals(src.morphPoses.length * 2),
          );
        }

        final VgpuData decoded = VgpuCodec.decode(fp16Bytes);
        expect(decoded.morphPoses, isEmpty);
        expect(decoded.morphPosesHalf, isNotNull);
        expect(
          decoded.morphPosesHalf!.length,
          equals(src.morphPoses.length ~/ 2),
        );

        for (int i = 0; i < decoded.morphPosesHalf!.length; i++) {
          final int w = decoded.morphPosesHalf![i];
          final double ux = halfToFloat(w & 0xFFFF);
          final double uy = halfToFloat(w >>> 16);
          final double ex = src.morphPoses[i * 2];
          final double ey = src.morphPoses[i * 2 + 1];
          expect(ux, closeTo(ex, ex.abs() * 1e-3 + 1e-3));
          expect(uy, closeTo(ey, ey.abs() * 1e-3 + 1e-3));
        }

        // Re-encoding a decoded fp16 VgpuData preserves exact bytes even when
        // halfMorphPoses flag is false (because morphPosesHalf is already set).
        final Uint8List reEncoded = VgpuCodec.encode(
          decoded,
          compress: compress,
          halfMorphPoses: false,
        );
        expect(reEncoded, equals(fp16Bytes));
      }
    });

    test(
        'falls back safely to float32 when any morph coordinate overflows fp16',
        () {
      final VgpuData overflow = _buildMorphAndImageVgpu(
        morphPoses: Float32List.fromList(<double>[
          0.0,
          10.0,
          70000.0,
          -5.0,
          12.0,
          34.0,
          56.0,
          78.0,
        ]),
      );

      final Uint8List encoded = VgpuCodec.encode(
        overflow,
        compress: true,
        halfMorphPoses: true,
      );
      expect(_readHeaderFlags(encoded) & kVgpuFlagHalfMorphPoses, equals(0));

      final VgpuData decoded = VgpuCodec.decode(encoded);
      expect(decoded.morphPosesHalf, isNull);
      expect(decoded.morphPoses, equals(overflow.morphPoses));
      expect(decoded.morphPoses[2], equals(70000.0));
    });

    test('falls back to float32 on odd-length morphPoses and validates stride',
        () {
      final VgpuData odd = _buildMorphAndImageVgpu(
        morphPoses: Float32List.fromList(<double>[1.0, 2.0, 3.0]),
      );
      final Uint8List encoded = VgpuCodec.encode(
        odd,
        compress: false,
        halfMorphPoses: true,
      );
      expect(_readHeaderFlags(encoded) & kVgpuFlagHalfMorphPoses, equals(0));
      expect(() => VgpuCodec.decode(encoded), throwsFormatException);
    });
  });

  group('VGPU rawImageTrailer & maxCompression', () {
    test(
        'stores PNG/JPEG/WebP verbatim in trailer and compresses rgba8888 inline',
        () {
      final Uint8List pngBytes = _pseudoRandomBytes(512, seed: 101);
      final Uint8List jpegBytes = _pseudoRandomBytes(320, seed: 202);
      final Uint8List webpBytes = _pseudoRandomBytes(300, seed: 303);
      final Uint8List smallPngBytes =
          Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10, 26, 10]);
      final Uint8List rgbaBytes = Uint8List(64 * 64 * 4)
        ..fillRange(0, 64 * 64 * 4, 0x55);

      final VgpuData src = _buildMorphAndImageVgpu(
        images: <VgpuImageAsset>[
          VgpuImageAsset(
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: pngBytes,
          ),
          VgpuImageAsset(
            format: CodecImageFormat.rgba8888,
            width: 64,
            height: 64,
            bytes: rgbaBytes,
          ),
          VgpuImageAsset(
            format: CodecImageFormat.jpeg,
            width: 16,
            height: 16,
            bytes: jpegBytes,
          ),
          VgpuImageAsset(
            format: CodecImageFormat.webp,
            width: 8,
            height: 8,
            bytes: webpBytes,
          ),
          VgpuImageAsset(
            format: CodecImageFormat.png,
            width: 2,
            height: 2,
            bytes: smallPngBytes,
          ),
        ],
      );

      final Uint8List encoded = VgpuCodec.encode(src, compress: true);
      expect(
        _readHeaderFlags(encoded) & kVgpuFlagRawImageTrailer,
        equals(kVgpuFlagRawImageTrailer),
      );

      // Verify raw trailer bytes match exact concatenation of pre-compressed images.
      final int compressedLen =
          ByteData.sublistView(encoded, 12, 16).getUint32(0, Endian.little);
      final Uint8List trailer =
          Uint8List.sublistView(encoded, 16 + compressedLen);
      final BytesBuilder expectedTrailer = BytesBuilder()
        ..add(pngBytes)
        ..add(jpegBytes)
        ..add(webpBytes)
        ..add(smallPngBytes);
      expect(trailer, equals(expectedTrailer.takeBytes()));

      // Verify decoding + isolation from caller buffer mutation.
      final Uint8List mutable = Uint8List.fromList(encoded);
      final VgpuData decoded = VgpuCodec.decode(mutable);
      mutable.fillRange(0, mutable.length, 0xFF);

      expect(decoded.images, hasLength(5));
      expect(decoded.images[0].format, equals(CodecImageFormat.png));
      expect(decoded.images[0].bytes, equals(pngBytes));
      expect(decoded.images[1].format, equals(CodecImageFormat.rgba8888));
      expect(decoded.images[1].bytes, equals(rgbaBytes));
      expect(decoded.images[2].format, equals(CodecImageFormat.jpeg));
      expect(decoded.images[2].bytes, equals(jpegBytes));
      expect(decoded.images[3].format, equals(CodecImageFormat.webp));
      expect(decoded.images[3].bytes, equals(webpBytes));
      expect(decoded.images[4].format, equals(CodecImageFormat.png));
      expect(decoded.images[4].bytes, equals(smallPngBytes));

      // Disabling rawImageTrailer omits the flag and still round-trips.
      final Uint8List noTrailer = VgpuCodec.encode(
        src,
        compress: true,
        rawImageTrailer: false,
      );
      expect(
        _readHeaderFlags(noTrailer) & kVgpuFlagRawImageTrailer,
        equals(0),
      );
      final VgpuData decodedNoTrailer = VgpuCodec.decode(noTrailer);
      expect(decodedNoTrailer.images[0].bytes, equals(pngBytes));
      expect(decodedNoTrailer.images[1].bytes, equals(rgbaBytes));

      // Uncompressed streams do not set rawImageTrailer.
      final Uint8List raw = VgpuCodec.encode(src, compress: false);
      expect(_readHeaderFlags(raw) & kVgpuFlagRawImageTrailer, equals(0));
    });

    test(
        'does not set rawImageTrailer when all pre-compressed images are < 256 B',
        () {
      final VgpuData src = _buildMorphAndImageVgpu(
        images: <VgpuImageAsset>[
          VgpuImageAsset(
            format: CodecImageFormat.png,
            width: 4,
            height: 4,
            bytes: _pseudoRandomBytes(128, seed: 7),
          ),
        ],
      );
      final Uint8List encoded = VgpuCodec.encode(src, compress: true);
      expect(_readHeaderFlags(encoded) & kVgpuFlagRawImageTrailer, equals(0));
    });

    test(
        'rejects malformed/truncated trailer header, compressedLen, and trailer',
        () {
      final VgpuData src = _buildMorphAndImageVgpu(
        images: <VgpuImageAsset>[
          VgpuImageAsset(
            format: CodecImageFormat.png,
            width: 16,
            height: 16,
            bytes: _pseudoRandomBytes(300, seed: 42),
          ),
        ],
      );
      final Uint8List valid = VgpuCodec.encode(src, compress: true);
      expect(
        _readHeaderFlags(valid) & kVgpuFlagRawImageTrailer,
        equals(kVgpuFlagRawImageTrailer),
      );

      // 1. Header with rawImageTrailer flag but length < 16 bytes.
      final Uint8List shortHdr = Uint8List.fromList(valid.sublist(0, 14));
      expect(
        () => VgpuCodec.decode(shortHdr),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('Truncated VGPU trailer header'),
          ),
        ),
      );

      // 2. compressedLen exceeds remaining bytes after 16-byte header.
      final Uint8List badCompLen = Uint8List.fromList(valid);
      ByteData.sublistView(badCompLen, 12, 16)
          .setUint32(0, badCompLen.length, Endian.little);
      expect(
        () => VgpuCodec.decode(badCompLen),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('exceeds stream bounds'),
          ),
        ),
      );

      // 3. Truncated trailer bytes after valid compressed payload.
      final Uint8List truncatedTrailer =
          Uint8List.fromList(valid.sublist(0, valid.length - 10));
      expect(
        () => VgpuCodec.decode(truncatedTrailer),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('Truncated VGPU image trailer'),
          ),
        ),
      );
    });

    test('maxCompression produces valid stream <= default compression size',
        () {
      // Build a large repetitive compressible payload.
      final Float32List bigPoses = Float32List(2048);
      for (int i = 0; i < bigPoses.length; i++) {
        bigPoses[i] = ((i % 32) * 3.25) - 40.0;
      }
      final VgpuData src = _buildMorphAndImageVgpu(morphPoses: bigPoses);

      final Uint8List fastBytes = VgpuCodec.encode(
        src,
        compress: true,
        maxCompression: false,
      );
      final Uint8List maxBytes = VgpuCodec.encode(
        src,
        compress: true,
        maxCompression: true,
      );

      expect(maxBytes.length, lessThanOrEqualTo(fastBytes.length));
      final VgpuData decoded = VgpuCodec.decode(maxBytes);
      expect(decoded.morphPoses, equals(bigPoses));
    });
  });

  group('VGPU zero-copy aligned decode', () {
    test(
        'returns zero-copy typed views for aligned sections and handles unaligned trailing sections',
        () {
      // stateMachineBytes has length 5 (unaligned) followed by skin sections,
      // exercising both aligned zero-copy views and the unaligned fallback copy.
      final VgpuData src = _buildMorphAndImageVgpu(
        morphVertCount: 6,
        stateMachineBytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
        skinVertCount: 2,
        skinGroups: Uint32List.fromList(<int>[0, 0, 1, 4]),
        skinTendons: Float32List.fromList(<double>[1, 0, 0, 0, 0, 1, 0, 0]),
        skinVertices: Float32List.fromList(<double>[1, 2, 0, 0, 3, 4, 0, 0]),
        skinVertMap: Uint32List.fromList(<int>[0, 0, 0, 1]),
      );

      for (final bool compress in <bool>[false, true]) {
        final Uint8List encoded = VgpuCodec.encode(
          src,
          compress: compress,
          halfMorphPoses: true,
        );
        final VgpuData decoded = VgpuCodec.decode(encoded);

        // Aligned core typed lists are zero-copy views into the single decoded
        // body buffer (non-zero byte offsets rather than fresh 0-offset copies).
        expect(decoded.trackHeaders.offsetInBytes, greaterThan(0));
        expect(
          decoded.keyframeFloats.offsetInBytes,
          greaterThan(decoded.trackHeaders.offsetInBytes),
        );
        expect(
          decoded.morphPosesHalf!.offsetInBytes,
          greaterThan(decoded.keyframeFloats.offsetInBytes),
        );
        expect(
          decoded.commands.offsetInBytes,
          greaterThan(decoded.morphPosesHalf!.offsetInBytes),
        );
        expect(
          decoded.trackHeaders.buffer.lengthInBytes,
          equals(decoded.commands.buffer.lengthInBytes),
        );
        // Trailing unaligned skin sections fall back to fresh 0-offset copies.
        expect(decoded.skinGroups.offsetInBytes, equals(0));

        // Trailing sections after unaligned 5-byte stateMachineBytes still
        // decode cleanly with exact values.
        expect(decoded.stateMachineBytes, equals(src.stateMachineBytes));
        expect(decoded.skinVertCount, equals(2));
        expect(decoded.skinGroups, equals(src.skinGroups));
        expect(decoded.skinTendons, equals(src.skinTendons));
        expect(decoded.skinVertices, equals(src.skinVertices));
        expect(decoded.skinVertMap, equals(src.skinVertMap));
      }
    });
  });
}
