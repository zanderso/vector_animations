// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

VgpuData _buildMorphAndImageVgpu({
  Uint32List? trackHeaders,
  Uint32List? morphGroups,
  Uint32List? morphVertMap,
  Float32List? morphPoses,
  Uint32List? morphPosesHalf,
  Uint32List? morphClipEntries,
  int clipCount = 1,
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
    trackHeaders: trackHeaders ?? Uint32List.fromList(<int>[0, 2, 0, 7]),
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
    morphGroups: morphGroups ??
        Uint32List.fromList(<int>[0, 4, 0, 0, 0xFFFFFFFF, 0, 0, 0]),
    morphVertMap:
        morphVertMap ?? Uint32List.fromList(<int>[0, 0, 0, 1, 0, 2, 0, 3]),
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
    morphClipEntries: morphClipEntries,
    clipCount: clipCount,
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

  group('VGPU fp16 temporal delta morphPoses', () {
    int packPair(double x, double y) => floatToHalf(x) | (floatToHalf(y) << 16);

    test(
        'bit-exact round-trip across multi-group, owned-rest, and multi-clip morphs with edge-case fp16 bit patterns',
        () {
      // Tracks:
      // 0: 3 poses, 1: 2 poses, 2: 1 pose, 3: 4 poses
      final Uint32List trackHeaders = Uint32List.fromList(<int>[
        0, 3, 0, 7, // track 0
        0, 2, 0, 7, // track 1
        0, 1, 0, 7, // track 2
        0, 4, 0, 7, // track 3
      ]);

      // Group 0: single-clip (track 0 -> 3 poses x 3 verts = 9 words at [0, 9))
      // Group 1: owned-rest (track 1 -> 2 poses x 2 verts at [9, 13), trailing rest pose at [13, 15))
      // Group 2: multi-clip 0xFFFFFFFE (rest pose at [15, 17), clipCount=3:
      //   clip 0 -> unkeyed 0xFFFFFFFF
      //   clip 1 -> track 2 (1 pose x 2 verts at [17, 19))
      //   clip 2 -> track 3 (4 poses x 2 verts at [19, 27)))
      final Uint32List morphGroups = Uint32List.fromList(<int>[
        0,
        3,
        0,
        0,
        0xFFFFFFFF,
        0,
        0,
        0,
        1,
        2,
        9,
        3,
        0xFFFFFFFF,
        0,
        2,
        1,
        0xFFFFFFFF,
        2,
        15,
        5,
        0xFFFFFFFF,
        0,
        0,
        0xFFFFFFFE,
      ]);
      final Uint32List morphClipEntries = Uint32List.fromList(<int>[
        0xFFFFFFFF, 0, // clip 0: unkeyed
        2, 17, // clip 1: 1 pose
        3, 19, // clip 2: 4 poses
      ]);
      final Uint32List morphVertMap = Uint32List.fromList(<int>[
        0, 0, 0, 1, 0, 2, // group 0
        1, 0, 1, 1, // group 1
        2, 0, 2, 1, // group 2
      ]);

      final Uint32List expectedHalf = Uint32List.fromList(<int>[
        // Group 0 pose 0: static vertex, small value, sign-flip start
        packPair(100.0, -50.0),
        packPair(0.0, -0.0),
        0xFFFF8000, // edge-case bit pattern
        // Group 0 pose 1: static vertex unchanged, small delta, wrap-around
        packPair(100.0, -50.0),
        packPair(-0.0, 0.0),
        0x00007FFF,
        // Group 0 pose 2: sign flip + extreme bit pattern
        packPair(-100.0, 50.0),
        packPair(0.125, -0.125),
        0xFC007C00,
        // Group 1 pose 0..1 (owned-rest)
        packPair(10.5, 20.25),
        0x00000000,
        packPair(11.0, 20.5),
        0xFFFFFFFF,
        // Group 1 trailing rest pose (outside animated sequence -> untouched)
        0x12345678,
        0x9ABCDEF0,
        // Group 2 multi-clip rest pose (untouched)
        packPair(5.0, 5.0),
        packPair(-5.0, -5.0),
        // Group 2 clip 1 (1 pose -> untouched)
        packPair(8.0, 9.0),
        packPair(10.0, 11.0),
        // Group 2 clip 2 (4 poses x 2 verts)
        packPair(1.0, -1.0),
        packPair(200.0, 300.0),
        packPair(1.5, -0.5),
        packPair(200.0, 300.0),
        packPair(-1.5, 0.5),
        packPair(201.0, 299.0),
        packPair(0.0, 0.0),
        0x80017FFE,
      ]);
      final Uint32List originalSnapshot = Uint32List.fromList(expectedHalf);

      final VgpuData src = _buildMorphAndImageVgpu(
        morphVertCount: 7,
        trackHeaders: trackHeaders,
        morphGroups: morphGroups,
        morphVertMap: morphVertMap,
        morphPoses: Float32List(0),
        morphPosesHalf: expectedHalf,
        morphClipEntries: morphClipEntries,
        clipCount: 3,
        stateMachineBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
      );

      for (final bool compress in <bool>[false, true]) {
        final Uint8List encodedDelta = VgpuCodec.encode(
          src,
          compress: compress,
          halfMorphPoses: true,
          deltaMorphPoses: true,
        );
        // Encoding must not mutate caller's morphPosesHalf buffer.
        expect(src.morphPosesHalf, equals(originalSnapshot));

        final int flags = _readHeaderFlags(encodedDelta);
        expect(
            flags & kVgpuFlagHalfMorphPoses, equals(kVgpuFlagHalfMorphPoses));
        expect(
          flags & kVgpuFlagDeltaMorphPoses,
          equals(kVgpuFlagDeltaMorphPoses),
        );

        final VgpuData decoded = VgpuCodec.decode(encodedDelta);
        expect(decoded.morphPoses, isEmpty);
        expect(decoded.morphPosesHalf, equals(originalSnapshot));

        // Backwards compatibility: encoding without deltaMorphPoses clears
        // kVgpuFlagDeltaMorphPoses and still decodes bit-exact identically.
        final Uint8List encodedRawHalf = VgpuCodec.encode(
          src,
          compress: compress,
          halfMorphPoses: true,
          deltaMorphPoses: false,
        );
        final int rawFlags = _readHeaderFlags(encodedRawHalf);
        expect(
          rawFlags & kVgpuFlagHalfMorphPoses,
          equals(kVgpuFlagHalfMorphPoses),
        );
        expect(rawFlags & kVgpuFlagDeltaMorphPoses, equals(0));
        final VgpuData decodedRawHalf = VgpuCodec.decode(encodedRawHalf);
        expect(decodedRawHalf.morphPosesHalf, equals(originalSnapshot));
      }
    });

    test('omits kVgpuFlagDeltaMorphPoses when all morph groups are single-pose',
        () {
      final VgpuData singlePose = _buildMorphAndImageVgpu(
        morphVertCount: 2,
        trackHeaders: Uint32List.fromList(<int>[0, 1, 0, 7]),
        morphGroups:
            Uint32List.fromList(<int>[0, 2, 0, 0, 0xFFFFFFFF, 0, 0, 0]),
        morphVertMap: Uint32List.fromList(<int>[0, 0, 0, 1]),
        morphPoses: Float32List.fromList(<double>[1.0, 2.0, 3.0, 4.0]),
      );
      final Uint8List encoded = VgpuCodec.encode(
        singlePose,
        compress: true,
        halfMorphPoses: true,
      );
      final int flags = _readHeaderFlags(encoded);
      expect(flags & kVgpuFlagHalfMorphPoses, equals(kVgpuFlagHalfMorphPoses));
      expect(flags & kVgpuFlagDeltaMorphPoses, equals(0));
      final VgpuData decoded = VgpuCodec.decode(encoded);
      expect(decoded.morphPosesHalf, hasLength(2));
    });

    test(
        'achieves measurable zlib size reduction on realistic multi-pose morph dataset',
        () {
      const int poseCount = 24;
      const int vertCount = 64;
      final Float32List poses = Float32List(poseCount * vertCount * 2);
      for (int p = 0; p < poseCount; p++) {
        for (int v = 0; v < vertCount; v++) {
          final double angle = (v / vertCount) * math.pi * 2.0;
          // Half the vertices stay static; the rest deform smoothly frame-to-frame.
          final double drift = v.isEven ? 0.0 : (p * 0.25);
          final double x = 128.0 + math.cos(angle) * (60.0 + drift);
          final double y = 128.0 + math.sin(angle) * (40.0 + drift * 0.5);
          final int off = (p * vertCount + v) * 2;
          poses[off] = x;
          poses[off + 1] = y;
        }
      }
      final Uint32List vmap = Uint32List(vertCount * 2);
      for (int v = 0; v < vertCount; v++) {
        vmap[v * 2] = 0;
        vmap[v * 2 + 1] = v;
      }
      final VgpuData src = _buildMorphAndImageVgpu(
        morphVertCount: vertCount,
        trackHeaders: Uint32List.fromList(<int>[0, poseCount, 0, 7]),
        morphGroups: Uint32List.fromList(
          <int>[0, vertCount, 0, 0, 0xFFFFFFFF, 0, 0, 0],
        ),
        morphVertMap: vmap,
        morphPoses: poses,
      );

      final Uint8List fp16NoDelta = VgpuCodec.encode(
        src,
        compress: true,
        halfMorphPoses: true,
        deltaMorphPoses: false,
      );
      final Uint8List fp16WithDelta = VgpuCodec.encode(
        src,
        compress: true,
        halfMorphPoses: true,
        deltaMorphPoses: true,
      );

      expect(
        _readHeaderFlags(fp16NoDelta) & kVgpuFlagDeltaMorphPoses,
        equals(0),
      );
      expect(
        _readHeaderFlags(fp16WithDelta) & kVgpuFlagDeltaMorphPoses,
        equals(kVgpuFlagDeltaMorphPoses),
      );
      // Smooth temporal morphs with static vertices should shrink significantly.
      expect(
          fp16WithDelta.length, lessThan((fp16NoDelta.length * 0.75).floor()));

      final VgpuData decNoDelta = VgpuCodec.decode(fp16NoDelta);
      final VgpuData decWithDelta = VgpuCodec.decode(fp16WithDelta);
      expect(decWithDelta.morphPosesHalf, equals(decNoDelta.morphPosesHalf));
    });
  });

  group('VGPU delta morphPoses malformed bounds validation', () {
    Uint8List encodeWithForcedDeltaFlag(VgpuData data) {
      final Uint8List raw = VgpuCodec.encode(
        data,
        compress: false,
        halfMorphPoses: true,
        deltaMorphPoses: false,
      );
      final Uint8List patched = Uint8List.fromList(raw);
      final ByteData hdr = ByteData.sublistView(patched, 0, 12);
      final int flags = hdr.getUint16(6, Endian.little);
      hdr.setUint16(6, flags | kVgpuFlagDeltaMorphPoses, Endian.little);
      return patched;
    }

    test('rejects kVgpuFlagDeltaMorphPoses without kVgpuFlagHalfMorphPoses',
        () {
      final Uint8List f32Bytes = VgpuCodec.encode(
        _buildMorphAndImageVgpu(),
        compress: false,
        halfMorphPoses: false,
      );
      final Uint8List patched = Uint8List.fromList(f32Bytes);
      final ByteData hdr = ByteData.sublistView(patched, 0, 12);
      hdr.setUint16(
        6,
        hdr.getUint16(6, Endian.little) | kVgpuFlagDeltaMorphPoses,
        Endian.little,
      );
      expect(
        () => VgpuCodec.decode(patched),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('requires kVgpuFlagHalfMorphPoses'),
          ),
        ),
      );
    });

    test('rejects out-of-range trackIdx, poseBase, and poseCount * vertCount',
        () {
      // 1. trackIdx >= trackCount
      final Uint8List badTrack = encodeWithForcedDeltaFlag(
        _buildMorphAndImageVgpu(
          morphGroups:
              Uint32List.fromList(<int>[99, 4, 0, 0, 0xFFFFFFFF, 0, 0, 0]),
        ),
      );
      expect(() => VgpuCodec.decode(badTrack), throwsFormatException);

      // 2. poseBase > morphPosesHalf.length
      final Uint8List badBase = encodeWithForcedDeltaFlag(
        _buildMorphAndImageVgpu(
          morphGroups:
              Uint32List.fromList(<int>[0, 4, 100, 0, 0xFFFFFFFF, 0, 0, 0]),
        ),
      );
      expect(() => VgpuCodec.decode(badBase), throwsFormatException);

      // 3. poseCount * poseVertCount exceeds morphPosesHalf.length
      final Uint8List badSpan = encodeWithForcedDeltaFlag(
        _buildMorphAndImageVgpu(
          trackHeaders: Uint32List.fromList(<int>[0, 10, 0, 7]),
        ),
      );
      expect(() => VgpuCodec.decode(badSpan), throwsFormatException);

      // 4. 64-bit multiplication overflow guard (0x7FFFFFFF * 0x7FFFFFFF)
      final Uint8List overflowMul = encodeWithForcedDeltaFlag(
        _buildMorphAndImageVgpu(
          trackHeaders: Uint32List.fromList(<int>[0, 0x7FFFFFFF, 0, 7]),
          morphGroups: Uint32List.fromList(
            <int>[0, 0x7FFFFFFF, 0, 0, 0xFFFFFFFF, 0, 0, 0],
          ),
        ),
      );
      expect(() => VgpuCodec.decode(overflowMul), throwsFormatException);
    });

    test('rejects malformed multi-clip 0xFFFFFFFE morph group bounds', () {
      // 1. Missing morphClipEntries (kVgpuFlagHasMultiClipMorphs not set)
      final Uint8List missingClips = encodeWithForcedDeltaFlag(
        _buildMorphAndImageVgpu(
          morphGroups: Uint32List.fromList(
            <int>[0xFFFFFFFF, 2, 0, 0, 0xFFFFFFFF, 0, 0, 0xFFFFFFFE],
          ),
        ),
      );
      expect(() => VgpuCodec.decode(missingClips), throwsFormatException);

      // 2. clipEntryBase + clipCount exceeds morphClipEntries (and uint32 overflow)
      final Uint8List oobClipBase = encodeWithForcedDeltaFlag(
        _buildMorphAndImageVgpu(
          morphGroups: Uint32List.fromList(
            <int>[0xFFFFFFFF, 2, 0, 0, 0xFFFFFFFF, 0, 0xFFFFFFFF, 0xFFFFFFFE],
          ),
          morphClipEntries: Uint32List.fromList(<int>[0, 2]),
          clipCount: 2,
          stateMachineBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
        ),
      );
      expect(() => VgpuCodec.decode(oobClipBase), throwsFormatException);

      // 3. Invalid ceTrack in morphClipEntries
      final Uint8List badClipTrack = encodeWithForcedDeltaFlag(
        _buildMorphAndImageVgpu(
          morphGroups: Uint32List.fromList(
            <int>[0xFFFFFFFF, 2, 0, 0, 0xFFFFFFFF, 0, 0, 0xFFFFFFFE],
          ),
          morphClipEntries: Uint32List.fromList(<int>[42, 2]),
        ),
      );
      expect(() => VgpuCodec.decode(badClipTrack), throwsFormatException);

      // 4. Out-of-bounds restPoseBase on multi-clip group
      final Uint8List badRestPose = encodeWithForcedDeltaFlag(
        _buildMorphAndImageVgpu(
          morphGroups: Uint32List.fromList(
            <int>[0xFFFFFFFF, 4, 7, 0, 0xFFFFFFFF, 0, 0, 0xFFFFFFFE],
          ),
          morphClipEntries: Uint32List.fromList(<int>[0xFFFFFFFF, 0]),
        ),
      );
      expect(() => VgpuCodec.decode(badRestPose), throwsFormatException);
    });

    test('skips overlapping sequences on encode and rejects them on decode',
        () {
      final VgpuData overlapping = _buildMorphAndImageVgpu(
        morphGroups: Uint32List.fromList(<int>[
          0, 4, 0, 0, 0xFFFFFFFF, 0, 0, 0, // [0, 8)
          0, 4, 0, 0, 0xFFFFFFFF, 0, 0, 0, // [0, 8) overlaps!
        ]),
      );

      // Encode detects overlap and falls back cleanly without setting delta flag.
      final Uint8List safeEncoded = VgpuCodec.encode(
        overlapping,
        compress: false,
        halfMorphPoses: true,
        deltaMorphPoses: true,
      );
      expect(
        _readHeaderFlags(safeEncoded) & kVgpuFlagDeltaMorphPoses,
        equals(0),
      );
      expect(VgpuCodec.decode(safeEncoded).morphPosesHalf, hasLength(8));

      // Forcing the delta flag on overlapping sequences throws FormatException.
      final Uint8List forcedOverlap = encodeWithForcedDeltaFlag(overlapping);
      expect(
        () => VgpuCodec.decode(forcedOverlap),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('overlap'),
          ),
        ),
      );
    });
  });
}
