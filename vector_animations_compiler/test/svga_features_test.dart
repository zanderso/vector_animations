// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Minimal raw protobuf writer for crafting edge-case SVGA 2.0 wire payloads.
final class _RawPb {
  final BytesBuilder _buf = BytesBuilder();
  final ByteData _f32 = ByteData(4);

  void writeVarIntRaw(int v) {
    int val = v;
    while (val >= 0x80 || val < 0) {
      _buf.addByte((val & 0x7F) | 0x80);
      val >>>= 7;
    }
    _buf.addByte(val & 0x7F);
  }

  void writeVarInt(int field, int v) {
    writeVarIntRaw((field << 3) | 0);
    writeVarIntRaw(v);
  }

  void writeFloat(int field, double v) {
    writeVarIntRaw((field << 3) | 5);
    _f32.setFloat32(0, v, Endian.little);
    _buf.add(_f32.buffer.asUint8List());
  }

  void writeBytes(int field, Uint8List data) {
    writeVarIntRaw((field << 3) | 2);
    writeVarIntRaw(data.length);
    _buf.add(data);
  }

  void writeString(int field, String s) =>
      writeBytes(field, Uint8List.fromList(utf8.encode(s)));

  Uint8List takeBytes() => _buf.takeBytes();
}

/// Minimal valid PNG header with full IHDR + IEND chunks (45 bytes).
Uint8List _fakePng(int width, int height) {
  final ByteData bd = ByteData(45);
  const List<int> sig = <int>[137, 80, 78, 71, 13, 10, 26, 10];
  for (int i = 0; i < 8; i++) {
    bd.setUint8(i, sig[i]);
  }
  bd.setUint32(8, 13, Endian.big); // IHDR length
  bd.setUint8(12, 0x49); // 'I'
  bd.setUint8(13, 0x48); // 'H'
  bd.setUint8(14, 0x44); // 'D'
  bd.setUint8(15, 0x52); // 'R'
  bd.setUint32(16, width, Endian.big);
  bd.setUint32(20, height, Endian.big);
  bd.setUint8(24, 8); // bit depth
  bd.setUint8(25, 6); // RGBA
  // bytes 26..32 = 0 (filter/interlace/crc placeholder)
  // IEND chunk at offset 33 (length 0 + 'IEND' + 4-byte CRC)
  bd.setUint32(33, 0, Endian.big);
  bd.setUint8(37, 0x49);
  bd.setUint8(38, 0x45);
  bd.setUint8(39, 0x4E);
  bd.setUint8(40, 0x44);
  bd.setUint8(41, 0xAE);
  bd.setUint8(42, 0x42);
  bd.setUint8(43, 0x60);
  bd.setUint8(44, 0x82);
  return bd.buffer.asUint8List();
}

void main() {
  const SvgaFrontend frontend = SvgaFrontend();

  group('T5.4 — SVGA proto3 fixes, _ProtoReader safety, layout & audio/image',
      () {
    test(
        '_ProtoReader rejects negative skip(2), truncated float, unknown wire & corrupt zlib',
        () {
      // 1. Negative varint length on unknown length-delimited field 99 (wire=2)
      final _RawPb negSkip = _RawPb()
        ..writeVarIntRaw((99 << 3) | 2)
        ..writeVarIntRaw(-1);
      expect(
        () => frontend.compile(negSkip.takeBytes()),
        throwsFormatException,
      );

      // 2. Unknown wire type (wire=3, field=9)
      final _RawPb badWire = _RawPb()..writeVarIntRaw((9 << 3) | 3);
      expect(
        () => frontend.compile(badWire.takeBytes()),
        throwsFormatException,
      );

      // 3. Truncated float32 in MovieParams
      final _RawPb truncParams = _RawPb()
        ..writeVarIntRaw((1 << 3) | 5)
        ..writeVarIntRaw(0); // only 1 byte instead of 4
      final _RawPb truncMovie = _RawPb()
        ..writeBytes(2, truncParams.takeBytes());
      expect(
        () => frontend.compile(truncMovie.takeBytes()),
        throwsFormatException,
      );

      // 4. Corrupt zlib stream (valid RFC 1950 header 0x78 0x9C, corrupt payload)
      final Uint8List badZlib =
          Uint8List.fromList(<int>[0x78, 0x9C, 0xFF, 0xFF, 0x00, 0x01]);
      expect(() => frontend.compile(badZlib), throwsFormatException);

      // 5. Malformed SVGA 1.x ZIP & non-object movie.spec JSON
      final Uint8List badZip =
          Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04, 0xFF, 0xFF]);
      expect(() => frontend.compile(badZip), throwsFormatException);

      final Archive badJsonArch = Archive()
        ..addFile(ArchiveFile('movie.spec', 2, utf8.encode('[]')));
      final Uint8List badJsonZip =
          Uint8List.fromList(ZipEncoder().encode(badJsonArch));
      expect(() => frontend.compile(badJsonZip), throwsFormatException);
    });

    test(
        'proto3 zero-omission Transform (90-deg rot a=0,d=0) and RGBAColor (a=0)',
        () {
      // Encode a 90-deg rotation Transform where proto3 omits a=0 and d=0,
      // and a fill RGBAColor where proto3 omits a=0 (transparent red).
      final _RawPb root = _RawPb()..writeString(1, '2.0');
      final _RawPb params = _RawPb()
        ..writeFloat(1, 200)
        ..writeFloat(2, 200)
        ..writeVarInt(3, 20)
        ..writeVarInt(4, 1);
      root.writeBytes(2, params.takeBytes());

      final _RawPb tr90 = _RawPb()
        // omit field 1 (a=0) and field 4 (d=0)!
        ..writeFloat(2, 1.0) // b = 1
        ..writeFloat(3, -1.0) // c = -1
        ..writeFloat(5, 50.0) // tx = 50
        ..writeFloat(6, 20.0); // ty = 20

      final _RawPb transparentRed = _RawPb()
        ..writeFloat(1, 1.0); // r=1, g/b/a omitted (proto3 -> 0.0!)

      final _RawPb rectArgs = _RawPb()
        ..writeFloat(3, 40)
        ..writeFloat(4, 40);
      final _RawPb style = _RawPb()..writeBytes(1, transparentRed.takeBytes());
      final _RawPb shape = _RawPb()
        ..writeVarInt(1, 1) // RECT
        ..writeBytes(3, rectArgs.takeBytes())
        ..writeBytes(10, style.takeBytes());

      final _RawPb fr = _RawPb()
        ..writeFloat(1, 1.0)
        ..writeBytes(3, tr90.takeBytes())
        ..writeBytes(5, shape.takeBytes());
      final _RawPb sp = _RawPb()
        ..writeString(1, 'rot90')
        ..writeBytes(2, fr.takeBytes());
      root.writeBytes(4, sp.takeBytes());

      final Uint8List zipped =
          Uint8List.fromList(ZLibCodec().encode(root.takeBytes()));
      final IrDocument doc = frontend.compile(zipped);

      final List<double> mat =
          doc.compositions.first.nodes.first.transform.affineMatrix!;
      expect(mat[0], closeTo(0.0, 1e-5)); // a == 0, NOT 1!
      expect(mat[1], closeTo(1.0, 1e-5));
      expect(mat[2], closeTo(-1.0, 1e-5));
      expect(mat[3], closeTo(0.0, 1e-5)); // d == 0, NOT 1!
      expect(mat[4], closeTo(50.0, 1e-5));
      expect(mat[5], closeTo(20.0, 1e-5));

      // Fill alpha must be 0x00 (transparent), NOT 0xFF!
      expect((doc.paints.first.color >>> 24) & 0xFF, equals(0));
      expect((doc.paints.first.color >>> 16) & 0xFF, equals(255));
    });

    test(
        'filters MovieEntity.audios keys, probes true PNG dimensions & applies layout.x/y and animated layout.w/h',
        () {
      final _RawPb root = _RawPb()..writeString(1, '2.0');
      final _RawPb params = _RawPb()
        ..writeFloat(1, 500)
        ..writeFloat(2, 500)
        ..writeVarInt(3, 20)
        ..writeVarInt(4, 2);
      root.writeBytes(2, params.takeBytes());

      // Image entry 1: real PNG 16x8
      final _RawPb imgEntry = _RawPb()
        ..writeString(1, 'logo')
        ..writeBytes(2, _fakePng(16, 8));
      root.writeBytes(3, imgEntry.takeBytes());
      // Image entry 2: MP3 audio stored in images map, listed in field 5 audios
      final _RawPb mp3Entry = _RawPb()
        ..writeString(1, 'sfx_boom')
        ..writeBytes(2, Uint8List.fromList(<int>[0x49, 0x44, 0x33, 0x03]));
      root.writeBytes(3, mp3Entry.takeBytes());
      final _RawPb audioEnt = _RawPb()..writeString(1, 'sfx_boom');
      root.writeBytes(5, audioEnt.takeBytes());

      // Sprite with non-zero layout.x=10, layout.y=20 and layout width 40 -> 80
      final _RawPb lay0 = _RawPb()
        ..writeFloat(1, 10)
        ..writeFloat(2, 20)
        ..writeFloat(3, 40)
        ..writeFloat(4, 20);
      final _RawPb fr0 = _RawPb()
        ..writeFloat(1, 1.0)
        ..writeBytes(2, lay0.takeBytes());
      final _RawPb lay1 = _RawPb()
        ..writeFloat(1, 15)
        ..writeFloat(2, 25)
        ..writeFloat(3, 80)
        ..writeFloat(4, 40);
      final _RawPb fr1 = _RawPb()
        ..writeFloat(1, 1.0)
        ..writeBytes(2, lay1.takeBytes());
      final _RawPb sp = _RawPb()
        ..writeString(1, 'logo')
        ..writeBytes(2, fr0.takeBytes())
        ..writeBytes(2, fr1.takeBytes());
      root.writeBytes(4, sp.takeBytes());

      final IrDocument doc = frontend.compile(root.takeBytes());
      // Audio key excluded from doc.images; PNG probed as 16x8 (not 500x500!)
      expect(doc.images.length, equals(1));
      expect(doc.images.first.name, equals('logo'));
      expect(doc.images.first.width, equals(16));
      expect(doc.images.first.height, equals(8));

      // Frame 0 transform has tx=10, ty=20; Frame 1 has sx=2, sy=2, tx=15, ty=25!
      final IrTrack matTrack = doc.animations.first.tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.affineMatrix,
      );
      expect(matTrack.keyframes[0].floatListValue![4], closeTo(10.0, 1e-4));
      expect(matTrack.keyframes[0].floatListValue![5], closeTo(20.0, 1e-4));
      expect(matTrack.keyframes[1].floatListValue![0], closeTo(2.0, 1e-4));
      expect(matTrack.keyframes[1].floatListValue![3], closeTo(2.0, 1e-4));
      expect(matTrack.keyframes[1].floatListValue![4], closeTo(15.0, 1e-4));
      expect(matTrack.keyframes[1].floatListValue![5], closeTo(25.0, 1e-4));
    });
  });

  group(
      'T5.5 — SVGA placeholders, hybrid, varying clipPath, shape tracks & cuts',
      () {
    test(
        'emits dynamic imageKey placeholder, hybrid bitmap+shape sprite, and varying clipPath on vector shapes',
        () {
      final Uint8List bin = SvgaBinaryWriter.encodeMovie(
        width: 200,
        height: 200,
        fps: 20,
        frames: 2,
        images: <String, Uint8List>{'badge': _fakePng(32, 32)},
        sprites: <SvgaSpriteSpec>[
          // 0: Dynamic-only placeholder (key not in images, no shapes)
          const SvgaSpriteSpec(
            imageKey: 'user_avatar',
            frames: <SvgaFrameSpec>[
              SvgaFrameSpec(width: 64, height: 64),
              SvgaFrameSpec(width: 64, height: 64),
            ],
          ),
          // 1: Hybrid bitmap + vector shape
          const SvgaSpriteSpec(
            imageKey: 'badge',
            frames: <SvgaFrameSpec>[
              SvgaFrameSpec(
                width: 32,
                height: 32,
                shapes: <SvgaShapeSpec>[
                  SvgaShapeSpec(
                    type: 1,
                    x: 0,
                    y: 0,
                    w: 32,
                    h: 32,
                    strokeArgb: 0xFFFFFFFF,
                    strokeWidth: 2,
                  ),
                ],
              ),
              SvgaFrameSpec(
                width: 32,
                height: 32,
                shapes: <SvgaShapeSpec>[SvgaShapeSpec(type: 3)],
              ),
            ],
          ),
          // 2: Vector shape with varying clipPath across frames
          const SvgaSpriteSpec(
            imageKey: 'clipped_vec',
            frames: <SvgaFrameSpec>[
              SvgaFrameSpec(
                clipPath: 'M 0 0 L 50 0 L 50 50 L 0 50 Z',
                shapes: <SvgaShapeSpec>[
                  SvgaShapeSpec(
                    type: 1,
                    w: 100,
                    h: 100,
                    fillArgb: 0xFFFF0000,
                  ),
                ],
              ),
              SvgaFrameSpec(
                clipPath: 'M 20 20 L 80 20 L 80 80 L 20 80 Z',
                shapes: <SvgaShapeSpec>[SvgaShapeSpec(type: 3)],
              ),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compile(bin);
      final List<IrNode> nodes = doc.compositions.first.nodes;

      // Placeholder image node present with name 'user_avatar' and imageId == null
      final IrNode avatar =
          nodes.firstWhere((IrNode n) => n.name == 'user_avatar');
      expect(avatar.kind, equals(NodeKind.image));
      expect(avatar.imageId, isNull);
      expect(avatar.imageWidth, equals(64.0));

      // Hybrid sprite has group 'badge' with both an image child and a shape child
      final IrNode badgeGrp = nodes.firstWhere((IrNode n) => n.name == 'badge');
      expect(badgeGrp.kind, equals(NodeKind.group));
      final List<IrNode> badgeKids =
          nodes.where((IrNode n) => n.parentId == badgeGrp.id).toList();
      expect(badgeKids.any((IrNode n) => n.kind == NodeKind.image), isTrue);
      expect(badgeKids.any((IrNode n) => n.kind == NodeKind.shape), isTrue);

      // Varying clipPath vector sprite has 2 masked child groups with visible tracks
      final IrNode clipGrp =
          nodes.firstWhere((IrNode n) => n.name == 'clipped_vec');
      final List<IrNode> clipVariants = nodes
          .where((IrNode n) => n.parentId == clipGrp.id && n.masks.isNotEmpty)
          .toList();
      expect(clipVariants.length, equals(2));
    });

    test(
        'animates rectW/H/cornerRadius/X/Y, ellipseRx/Ry, dashArray, late fills, mixed KEEP & per-sprite cuts',
        () {
      final Uint8List bin = SvgaBinaryWriter.encodeMovie(
        width: 200,
        height: 200,
        fps: 20,
        frames: 3,
        sprites: <SvgaSpriteSpec>[
          // 0: Animated single rect with changing x, y, w, h, cornerRadius, dashArray & late fill
          const SvgaSpriteSpec(
            imageKey: 'anim_rect',
            frames: <SvgaFrameSpec>[
              SvgaFrameSpec(
                shapes: <SvgaShapeSpec>[
                  SvgaShapeSpec(
                    type: 1,
                    x: 10,
                    y: 10,
                    w: 20,
                    h: 30,
                    cornerRadius: 2,
                    // fillArgb omitted on frame 0 -> late fill on frame 1!
                    strokeArgb: 0xFF0000FF,
                    strokeWidth: 2,
                    lineDashI: 4,
                    lineDashII: 2,
                  ),
                ],
              ),
              SvgaFrameSpec(
                shapes: <SvgaShapeSpec>[
                  SvgaShapeSpec(
                    type: 1,
                    x: 20,
                    y: 25,
                    w: 60,
                    h: 50,
                    cornerRadius: 10,
                    fillArgb: 0xFF00FF00,
                    strokeArgb: 0xFF0000FF,
                    strokeWidth: 4,
                    lineDashI: 10,
                    lineDashII: 5,
                  ),
                ],
              ),
              SvgaFrameSpec(
                shapes: <SvgaShapeSpec>[SvgaShapeSpec(type: 3)],
              ),
            ],
          ),
          // 1: Sprite that teleports >20% on frame 0->1 (per-sprite cut ONLY!)
          const SvgaSpriteSpec(
            imageKey: 'teleporter',
            frames: <SvgaFrameSpec>[
              SvgaFrameSpec(tx: 0),
              SvgaFrameSpec(tx: 150),
              SvgaFrameSpec(tx: 155),
            ],
          ),
          // 2: Unrelated smoothly moving sprite (must stay LINEAR on frame 0->1!)
          const SvgaSpriteSpec(
            imageKey: 'smooth_mover',
            frames: <SvgaFrameSpec>[
              SvgaFrameSpec(tx: 10),
              SvgaFrameSpec(tx: 15),
              SvgaFrameSpec(tx: 20),
            ],
          ),
          // 3: Mixed KEEP + extraShape frame
          const SvgaSpriteSpec(
            imageKey: 'mixed_keep',
            frames: <SvgaFrameSpec>[
              SvgaFrameSpec(
                shapes: <SvgaShapeSpec>[
                  SvgaShapeSpec(type: 2, rx: 10, ry: 10, fillArgb: 0xFFFF0000),
                ],
              ),
              SvgaFrameSpec(
                shapes: <SvgaShapeSpec>[
                  SvgaShapeSpec(type: 3), // KEEP previous ellipse
                  SvgaShapeSpec(type: 1, w: 20, h: 20, fillArgb: 0xFF00FF00),
                ],
              ),
              SvgaFrameSpec(
                shapes: <SvgaShapeSpec>[SvgaShapeSpec(type: 3)],
              ),
            ],
          ),
        ],
      );

      final IrDocument doc = frontend.compile(bin);
      final List<IrTrack> tracks = doc.animations.first.tracks;
      final Set<AnimatedProperty> props =
          tracks.map((IrTrack t) => t.property).toSet();

      expect(props, contains(AnimatedProperty.position));
      expect(props, contains(AnimatedProperty.sizeX));
      expect(props, contains(AnimatedProperty.sizeY));
      expect(props, contains(AnimatedProperty.cornerRadius));
      expect(props, contains(AnimatedProperty.dashArray));
      expect(props, contains(AnimatedProperty.color));
      expect(props, contains(AnimatedProperty.strokeWidth));

      // Per-sprite cut isolation: teleporter has HOLD on frame 0, smooth_mover stays LINEAR!
      final IrNode teleNode = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'teleporter');
      final IrNode smoothNode = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'smooth_mover');
      final IrTrack teleMat = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.node &&
            t.targetId == teleNode.id &&
            t.property == AnimatedProperty.affineMatrix,
      );
      final IrTrack smoothMat = tracks.firstWhere(
        (IrTrack t) =>
            t.targetKind == TrackTargetKind.node &&
            t.targetId == smoothNode.id &&
            t.property == AnimatedProperty.affineMatrix,
      );
      expect(
          teleMat.keyframes[0].interpolation, equals(InterpolationMode.hold));
      expect(
        smoothMat.keyframes[0].interpolation,
        equals(InterpolationMode.linear),
      );

      // Mixed KEEP + extraShape produces a 2-shape bucket for frames 1..2!
      final IrNode keepNode = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'mixed_keep');
      final List<IrNode> keepBuckets = doc.compositions.first.nodes
          .where((IrNode n) => n.parentId == keepNode.id)
          .toList();
      expect(keepBuckets.length, equals(2));
      final int maxBucketShapes = keepBuckets
          .map(
            (IrNode b) => doc.compositions.first.nodes
                .where((IrNode c) => c.parentId == b.id)
                .length,
          )
          .reduce((int a, int b) => a > b ? a : b);
      expect(maxBucketShapes, equals(2));
    });
  });
}
