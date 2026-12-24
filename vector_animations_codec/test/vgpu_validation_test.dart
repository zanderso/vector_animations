// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_codec/src/zlib_io.dart' as zlib_io;
import 'package:vector_animations_codec/src/zlib_web.dart' as zlib_web;
import 'package:vector_animations_codec/vector_animations_codec.dart';

VgpuData _buildFullVgpuData({
  int nodeCount = 2,
  int instanceCount = 2,
  int repeaterCount = 1,
  int morphVertCount = 6,
  int gradLutRows = 1,
  Uint32List? trackHeaders,
  Float32List? motionSamples,
  Float32List? nodeStatics,
  Float32List? drawDefs,
  Float32List? repeaterDefs,
  Uint32List? morphGroups,
  Uint32List? morphVertMap,
  Float32List? morphPoses,
  Uint8List? gradLutRgba,
  Int32List? commands,
  List<VgpuImageAsset>? images,
  int clipCount = 2,
  int clipTrackStride = 1,
  Uint8List? stateMachineBytes,
  int skinVertCount = 2,
  Uint32List? skinGroups,
  Float32List? skinTendons,
  Float32List? skinVertices,
  Uint32List? skinVertMap,
  Uint32List? morphClipEntries,
  bool clipToBounds = true,
}) {
  return VgpuData(
    width: 320.5,
    height: 240.25,
    fps: 60.0,
    inPoint: 1.5,
    outPoint: 90.0,
    nodeCount: nodeCount,
    instanceCount: instanceCount,
    repeaterCount: repeaterCount,
    morphVertCount: morphVertCount,
    gradLutRows: gradLutRows,
    trackHeaders:
        trackHeaders ?? Uint32List.fromList(<int>[0, 2, 0, 7, 14, 1, 0, 7]),
    keyframeFloats: Float32List.fromList(<double>[
      0,
      1,
      0,
      0,
      1,
      1,
      10,
      60,
      1,
      0,
      0,
      1,
      1,
      20,
      0,
      0,
      0,
      0,
      1,
      1,
      5,
    ]),
    motionSamples:
        motionSamples ?? Float32List.fromList(<double>[1, 2, 0.25, 0]),
    nodeStatics: nodeStatics ?? Float32List(nodeCount * 40),
    drawDefs: drawDefs ?? Float32List(instanceCount * 36),
    repeaterDefs: repeaterDefs ?? Float32List(repeaterCount * 16),
    morphGroups: morphGroups ??
        Uint32List.fromList(<int>[0, 4, 0, 0, 0xFFFFFFFF, 0, 0, 0xFFFFFFFE]),
    morphVertMap:
        morphVertMap ?? Uint32List.fromList(<int>[0, 0, 0, 1, 0, 2, 0, 3]),
    morphPoses: morphPoses ??
        Float32List.fromList(<double>[0, 0, 10, 0, 10, 10, 0, 10]),
    fillVertices: Float32List.fromList(<double>[0, 0, 10, 0, 0, 10]),
    fillIndices: Uint32List.fromList(<int>[0, 1, 2]),
    staticFillVertices: Float32List(0),
    staticFillIndices: Uint32List(0),
    strokeVertices: Float32List(0),
    strokeIndices: Uint32List(0),
    imageVertices: Float32List.fromList(<double>[0, 0, 0, 0, 10, 10, 1, 1]),
    imageIndices: Uint32List.fromList(<int>[0, 1, 0]),
    gradLutRgba: gradLutRgba ??
        (Uint8List(gradLutRows * 256 * 4)
          ..fillRange(0, gradLutRows * 256 * 4, 128)),
    commands: commands ??
        Int32List.fromList(<int>[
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
    images: images ??
        <VgpuImageAsset>[
          VgpuImageAsset(
            format: CodecImageFormat.png,
            width: 4,
            height: 4,
            bytes: Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10, 26, 10]),
          ),
          VgpuImageAsset(
            format: CodecImageFormat.webp,
            width: 2,
            height: 2,
            bytes: Uint8List.fromList(<int>[82, 73, 70, 70, 1, 2, 3, 4]),
          ),
        ],
    clipCount: clipCount,
    clipTrackStride: clipTrackStride,
    stateMachineBytes:
        stateMachineBytes ?? Uint8List.fromList(<int>[10, 20, 30, 40, 50]),
    skinVertCount: skinVertCount,
    skinGroups: skinGroups ?? Uint32List.fromList(<int>[0, 0, 1, 4]),
    skinTendons:
        skinTendons ?? Float32List.fromList(<double>[1, 0, 0, 0, 0, 1, 0, 0]),
    skinVertices:
        skinVertices ?? Float32List.fromList(<double>[1, 2, 0, 0, 3, 4, 0, 0]),
    skinVertMap: skinVertMap ?? Uint32List.fromList(<int>[0, 0, 0, 1]),
    morphClipEntries:
        morphClipEntries ?? Uint32List.fromList(<int>[0, 0, 1, 4]),
    clipToBounds: clipToBounds,
  );
}

void main() {
  group('VgpuCodec round-trip with all sections', () {
    test(
        'round-trips tracks, repeaters, morphs, skins, images, and stateMachineBytes',
        () {
      final VgpuData source = _buildFullVgpuData(clipToBounds: false);

      for (final bool compress in <bool>[false, true]) {
        final Uint8List encoded = VgpuCodec.encode(source, compress: compress);
        final Uint8List mutableCopy = Uint8List.fromList(encoded);
        final VgpuData decoded = VgpuCodec.decode(mutableCopy);

        // Mutating caller input must not corrupt decoded embedded blobs.
        mutableCopy.fillRange(0, mutableCopy.length, 0xAA);

        expect(decoded.width, equals(320.5));
        expect(decoded.height, equals(240.25));
        expect(decoded.fps, equals(60.0));
        expect(decoded.inPoint, equals(1.5));
        expect(decoded.outPoint, equals(90.0));
        expect(decoded.nodeCount, equals(2));
        expect(decoded.instanceCount, equals(2));
        expect(decoded.repeaterCount, equals(1));
        expect(decoded.morphVertCount, equals(6));
        expect(decoded.gradLutRows, equals(1));
        expect(decoded.trackHeaders, equals(source.trackHeaders));
        expect(decoded.motionSamples, equals(source.motionSamples));
        expect(decoded.repeaterDefs, equals(source.repeaterDefs));
        expect(decoded.morphGroups, equals(source.morphGroups));
        expect(decoded.morphVertMap, equals(source.morphVertMap));
        expect(decoded.morphPoses, equals(source.morphPoses));
        expect(decoded.commands, equals(source.commands));
        expect(decoded.images, hasLength(2));
        expect(decoded.images[0].format, equals(CodecImageFormat.png));
        expect(decoded.images[0].width, equals(4));
        expect(decoded.images[0].height, equals(4));
        expect(decoded.images[0].bytes, equals(source.images[0].bytes));
        expect(decoded.images[1].format, equals(CodecImageFormat.webp));
        expect(decoded.images[1].bytes, equals(source.images[1].bytes));
        expect(decoded.clipCount, equals(2));
        expect(decoded.clipTrackStride, equals(1));
        expect(decoded.stateMachineBytes, equals(source.stateMachineBytes));
        expect(decoded.skinVertCount, equals(2));
        expect(decoded.skinGroups, equals(source.skinGroups));
        expect(decoded.skinTendons, equals(source.skinTendons));
        expect(decoded.skinVertices, equals(source.skinVertices));
        expect(decoded.skinVertMap, equals(source.skinVertMap));
        expect(decoded.morphClipEntries, equals(source.morphClipEntries));
        expect(decoded.clipToBounds, isFalse);
      }
    });

    test('round-trips skin-only stream where morphVertCount == skinVertCount',
        () {
      final VgpuData skinOnly = _buildFullVgpuData(
        morphVertCount: 2,
        morphGroups: Uint32List(0),
        morphVertMap: Uint32List(0),
        morphPoses: Float32List(0),
        morphClipEntries: Uint32List(0),
        skinVertCount: 2,
      );
      final VgpuData decoded =
          VgpuCodec.decode(VgpuCodec.encode(skinOnly, compress: false));
      expect(decoded.morphVertCount, equals(2));
      expect(decoded.skinVertCount, equals(2));
      expect(decoded.morphVertMap, isEmpty);
      expect(decoded.skinVertMap, hasLength(4));
    });
  });

  group('VgpuCodec.decode stride and bounds validation', () {
    void expectMalformed(VgpuData data, String expectedSubstring) {
      final Uint8List raw = VgpuCodec.encode(data, compress: false);
      expect(
        () => VgpuCodec.decode(raw),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains(expectedSubstring),
          ),
        ),
      );
    }

    test('rejects trackHeaders length not a multiple of 4', () {
      expectMalformed(
        _buildFullVgpuData(trackHeaders: Uint32List(5)),
        'trackHeaders',
      );
    });

    test('rejects motionSamples length not a multiple of 4', () {
      expectMalformed(
        _buildFullVgpuData(motionSamples: Float32List(3)),
        'motionSamples',
      );
    });

    test('rejects nodeStatics length mismatch', () {
      expectMalformed(
        _buildFullVgpuData(nodeCount: 2, nodeStatics: Float32List(40)),
        'nodeStatics',
      );
    });

    test('rejects drawDefs length mismatch', () {
      expectMalformed(
        _buildFullVgpuData(instanceCount: 2, drawDefs: Float32List(36)),
        'drawDefs',
      );
    });

    test('rejects repeaterDefs length not matching repeaterCount * 16', () {
      expectMalformed(
        _buildFullVgpuData(repeaterCount: 2, repeaterDefs: Float32List(16)),
        'repeaterDefs',
      );
    });

    test('rejects morphGroups length not a multiple of 8', () {
      expectMalformed(
        _buildFullVgpuData(morphGroups: Uint32List(3)),
        'morphGroups',
      );
      expectMalformed(
        _buildFullVgpuData(morphGroups: Uint32List(4)),
        'morphGroups',
      );
    });

    test('rejects morphPoses length not a multiple of 2', () {
      expectMalformed(
        _buildFullVgpuData(morphPoses: Float32List(5)),
        'morphPoses',
      );
    });

    test('rejects gradLutRgba length mismatch', () {
      expectMalformed(
        _buildFullVgpuData(gradLutRows: 1, gradLutRgba: Uint8List(128)),
        'gradLutRgba',
      );
    });

    test('rejects commands length not a multiple of kVgpuCommandStride', () {
      expectMalformed(
        _buildFullVgpuData(commands: Int32List(5)),
        'commands',
      );
    });

    test('rejects morphVertMap length mismatch without skins', () {
      expectMalformed(
        _buildFullVgpuData(
          morphVertCount: 4,
          skinVertCount: 0,
          morphVertMap: Uint32List(6),
        ),
        'morphVertMap',
      );
    });

    test('rejects morphVertMap length mismatch with skins', () {
      expectMalformed(
        _buildFullVgpuData(
          morphVertCount: 6,
          skinVertCount: 2,
          morphVertMap: Uint32List(12),
        ),
        'morphVertMap',
      );
    });

    test('rejects non-empty morphVertMap when morphGroups is empty', () {
      expectMalformed(
        _buildFullVgpuData(
          morphVertCount: 4,
          skinVertCount: 0,
          morphGroups: Uint32List(0),
          morphVertMap: Uint32List(8),
        ),
        'morphGroups is empty',
      );
    });

    test('rejects skinVertCount exceeding morphVertCount', () {
      expectMalformed(
        _buildFullVgpuData(
          morphVertCount: 1,
          morphGroups: Uint32List(0),
          morphVertMap: Uint32List(0),
          skinVertCount: 2,
        ),
        'skinVertCount',
      );
    });

    test('rejects skinGroups length not a multiple of 4', () {
      expectMalformed(
        _buildFullVgpuData(skinGroups: Uint32List(3)),
        'skinGroups',
      );
    });

    test('rejects skinTendons length not a multiple of 8', () {
      expectMalformed(
        _buildFullVgpuData(skinTendons: Float32List(6)),
        'skinTendons',
      );
    });

    test('rejects skinVertices length not matching skinVertCount * 4', () {
      expectMalformed(
        _buildFullVgpuData(skinVertCount: 2, skinVertices: Float32List(4)),
        'skinVertices',
      );
    });

    test('rejects skinVertMap length not matching skinVertCount * 2', () {
      expectMalformed(
        _buildFullVgpuData(skinVertCount: 2, skinVertMap: Uint32List(2)),
        'skinVertMap',
      );
    });

    test('rejects non-zero skinVertCount when skinGroups is empty', () {
      expectMalformed(
        _buildFullVgpuData(
          skinVertCount: 2,
          skinGroups: Uint32List(0),
        ),
        'skinGroups is empty',
      );
    });

    test('rejects morphClipEntries length not a multiple of 2', () {
      expectMalformed(
        _buildFullVgpuData(morphClipEntries: Uint32List(3)),
        'morphClipEntries',
      );
    });
  });

  group('zlib_io and zlib_web wrappers', () {
    final List<Uint8List> payloads = <Uint8List>[
      Uint8List(0),
      Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
      Uint8List.fromList(
        List<int>.generate(4096, (int i) => (i * 29 + 7) & 0xFF),
      ),
    ];

    test('zlib_io round-trips across compression levels', () {
      for (final Uint8List payload in payloads) {
        for (final bool maxCompression in <bool>[false, true]) {
          final Uint8List compressed = zlib_io.zlibCompress(
            payload,
            maxCompression: maxCompression,
          );
          final Uint8List restored = zlib_io.zlibDecompress(compressed);
          expect(restored, equals(payload));
        }
      }
    });

    test('zlib_web round-trips across compression levels and validates header',
        () {
      for (final Uint8List payload in payloads) {
        for (final bool maxCompression in <bool>[false, true]) {
          final Uint8List compressed = zlib_web.zlibCompress(
            payload,
            maxCompression: maxCompression,
          );
          final Uint8List restored = zlib_web.zlibDecompress(compressed);
          expect(restored, equals(payload));
        }
      }

      expect(
        () => zlib_web.zlibDecompress(Uint8List.fromList(<int>[0, 1, 2])),
        throwsFormatException,
      );
      expect(
        () => zlib_web.zlibDecompress(
          Uint8List.fromList(<int>[0x78, 0x00, 0x00, 0x00, 0x00, 0x00]),
        ),
        throwsFormatException,
      );
    });

    test('zlib_io and zlib_web interoperate bidirectionally', () {
      for (final Uint8List payload in payloads) {
        final Uint8List ioBytes = zlib_io.zlibCompress(payload);
        final Uint8List webBytes = zlib_web.zlibCompress(payload);
        expect(zlib_web.zlibDecompress(ioBytes), equals(payload));
        expect(zlib_io.zlibDecompress(webBytes), equals(payload));
      }
    });
  });
}
