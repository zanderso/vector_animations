// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

int _readVgpuFlags(Uint8List bytes) =>
    ByteData.sublistView(bytes, 0, 12).getUint16(6, Endian.little);

Uint8List _pseudoRandomBytes(int length, {int seed = 13}) {
  final Uint8List out = Uint8List(length);
  int x = seed;
  for (int i = 0; i < length; i++) {
    x = (x * 1103515245 + 12345) & 0x7FFFFFFF;
    out[i] = (x >> 16) & 0xFF;
  }
  return out;
}

IrDocument _buildMorphedIrDocument({int codecFlags = CodecFlags.compressed}) {
  const int vertCount = 32;
  List<double> ring(double phase) {
    final List<double> coords = <double>[];
    for (int i = 0; i < vertCount; i++) {
      final double a = (i / vertCount) * math.pi * 2.0;
      final double r = 42.0 + 14.0 * math.sin(a * 3.0 + phase);
      coords.add(64.0 + r * math.cos(a));
      coords.add(64.0 + r * math.sin(a));
    }
    return coords;
  }

  final List<int> verbs = <int>[
    PathVerb.moveTo,
    for (int i = 1; i < vertCount; i++) PathVerb.lineTo,
    PathVerb.close,
  ];
  final List<IrKeyframe> keyframes = <IrKeyframe>[];
  for (int k = 0; k < 24; k++) {
    keyframes.add(
      IrKeyframe(
        frame: k * 2.0,
        valueType: KeyframeValueType.floatList,
        interpolation: InterpolationMode.linear,
        floatListValue: ring(k * 0.27),
      ),
    );
  }
  return IrDocument(
    width: 128,
    height: 128,
    fps: 30,
    inPoint: 0,
    outPoint: 48,
    sourceFormat: 'test',
    geometries: <IrGeometry>[
      IrGeometry(
        kind: GeometryKind.morphPath,
        verbs: verbs,
        coordinates: ring(0.0),
      ),
    ],
    paints: <IrPaint>[
      IrPaint(style: CodecPaintStyle.fill, color: 0xFFE11D48),
    ],
    compositions: <IrComposition>[
      IrComposition(
        name: 'main',
        width: 128,
        height: 128,
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'morph',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
        ],
      ),
    ],
    animations: <IrAnimation>[
      IrAnimation(
        name: 'anim',
        fps: 30,
        inPoint: 0,
        outPoint: 48,
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: 0,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: keyframes,
          ),
        ],
      ),
    ],
  )..codecFlags = codecFlags;
}

IrDocument _buildImageIrDocument() {
  final Uint8List pngPayload = _pseudoRandomBytes(1024, seed: 99);
  final Uint8List rgbaPayload = Uint8List(16 * 16 * 4)
    ..fillRange(0, 16 * 16 * 4, 0x77);
  return IrDocument(
    width: 128,
    height: 128,
    fps: 30,
    inPoint: 0,
    outPoint: 30,
    sourceFormat: 'test',
    images: <IrImageAsset>[
      IrImageAsset(
        name: 'hero.png',
        format: CodecImageFormat.png,
        width: 32,
        height: 32,
        bytes: pngPayload,
      ),
      IrImageAsset(
        name: 'raw.rgba',
        format: CodecImageFormat.rgba8888,
        width: 16,
        height: 16,
        bytes: rgbaPayload,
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
            name: 'img0',
            kind: NodeKind.image,
            imageId: 0,
          ),
          IrNode(
            id: 1,
            name: 'img1',
            kind: NodeKind.image,
            imageId: 1,
          ),
        ],
      ),
    ],
  );
}

File? _findGalleryAsset(String filename) {
  for (final String dir in const <String>[
    '../vector_animations/examples/gallery/assets',
    'vector_animations/examples/gallery/assets',
  ]) {
    final File f = File('$dir/$filename');
    if (f.existsSync()) return f;
  }
  return null;
}

void main() {
  group('FlutterGpuBackend VGPU fp16 morph and trailer encoding', () {
    test(
        'auto-enables halfMorphPoses & maxCompression when doc is in size mode',
        () {
      final IrDocument balancedDoc = _buildMorphedIrDocument(
        codecFlags: CodecFlags.compressed,
      );
      final IrDocument sizeDoc = _buildMorphedIrDocument(
        codecFlags: CodecFlags.compressed | CodecFlags.fp16Paths,
      );

      final FlutterGpuOutput balancedOut =
          const FlutterGpuBackend().emit(balancedDoc);
      final FlutterGpuOutput sizeOut = const FlutterGpuBackend().emit(sizeDoc);

      expect(
        _readVgpuFlags(balancedOut.bytes) & kVgpuFlagHalfMorphPoses,
        equals(0),
      );
      expect(
        _readVgpuFlags(sizeOut.bytes) & kVgpuFlagHalfMorphPoses,
        equals(kVgpuFlagHalfMorphPoses),
      );
      expect(sizeOut.bytes.length, lessThan(balancedOut.bytes.length));

      final VgpuData decodedSize = VgpuCodec.decode(sizeOut.bytes);
      expect(decodedSize.morphPosesHalf, isNotNull);
      expect(decodedSize.morphPoses, isEmpty);

      // Explicit overrides take precedence over auto size mode.
      final FlutterGpuOutput forcedFp16 = const FlutterGpuBackend(
        options: FlutterGpuOptions(halfMorphPoses: true, maxCompression: true),
      ).emit(balancedDoc);
      expect(
        _readVgpuFlags(forcedFp16.bytes) & kVgpuFlagHalfMorphPoses,
        equals(kVgpuFlagHalfMorphPoses),
      );

      final FlutterGpuOutput forcedF32 = const FlutterGpuBackend(
        options:
            FlutterGpuOptions(halfMorphPoses: false, maxCompression: false),
      ).emit(sizeDoc);
      expect(
        _readVgpuFlags(forcedF32.bytes) & kVgpuFlagHalfMorphPoses,
        equals(0),
      );
    });

    test('emits rawImageTrailer by default for pre-compressed images >= 256 B',
        () {
      final IrDocument imgDoc = _buildImageIrDocument();
      final FlutterGpuOutput withTrailer =
          const FlutterGpuBackend().emit(imgDoc);
      final FlutterGpuOutput withoutTrailer = const FlutterGpuBackend(
        options: FlutterGpuOptions(rawImageTrailer: false),
      ).emit(imgDoc);

      expect(
        _readVgpuFlags(withTrailer.bytes) & kVgpuFlagRawImageTrailer,
        equals(kVgpuFlagRawImageTrailer),
      );
      expect(
        _readVgpuFlags(withoutTrailer.bytes) & kVgpuFlagRawImageTrailer,
        equals(0),
      );

      final VgpuData decoded = VgpuCodec.decode(withTrailer.bytes);
      expect(decoded.images, hasLength(2));
      expect(decoded.images[0].bytes, equals(imgDoc.images[0].bytes));
      expect(decoded.images[1].bytes, equals(imgDoc.images[1].bytes));
    });

    test(
        'OptimizationGoal.size reduces .vgpu size vs balanced on real Rive asset',
        () {
      final File? rivFile = _findGalleryAsset('rive_joystick_rewards.riv');
      if (rivFile == null) return;

      final Uint8List rivBytes = rivFile.readAsBytesSync();
      const VectorAnimationCompiler compiler = VectorAnimationCompiler();
      final FlutterGpuCompilationResult balanced =
          compiler.compileBytesToFlutterGpu(
        rivBytes,
        format: InputAnimationFormat.rive,
        goal: OptimizationGoal.balanced,
      );
      final FlutterGpuCompilationResult sizeOpt =
          compiler.compileBytesToFlutterGpu(
        rivBytes,
        format: InputAnimationFormat.rive,
        goal: OptimizationGoal.size,
      );

      final VgpuData balancedDecoded = VgpuCodec.decode(balanced.bytes);
      final VgpuData sizeDecoded = VgpuCodec.decode(sizeOpt.bytes);

      if (balancedDecoded.morphPoses.isNotEmpty) {
        expect(
          _readVgpuFlags(sizeOpt.bytes) & kVgpuFlagHalfMorphPoses,
          equals(kVgpuFlagHalfMorphPoses),
        );
        expect(sizeDecoded.morphPosesHalf, isNotNull);
        expect(sizeDecoded.morphPoses, isEmpty);
      }
      expect(sizeOpt.bytes.length, lessThanOrEqualTo(balanced.bytes.length));
    });
  });
}
