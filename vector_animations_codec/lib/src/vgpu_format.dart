// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Compact GPU-ready binary format (`.vgpu`) for the Flutter GPU target.
///
/// Stores AOT pre-tessellated vertex/index buffers, GPU-compute-ready
/// keyframe/node/draw/repeater/morph SSBO payloads, a 256×N gradient LUT
/// texture, embedded raster images, and a flat `Int32List` command tape.
library;

import 'dart:typed_data';

import 'constants.dart';
import 'zlib_platform.dart';

/// Magic bytes `"VGPU"` (`0x56475055`).
const int kVgpuMagicNumber = 0x56475055;

/// Current `.vgpu` binary format version.
const int kVgpuVersion = 1;

/// Flag indicating zlib-compressed payload body.
const int kVgpuFlagCompressed = 1 << 0;

/// Flag indicating trailing multi-clip StateMachine metadata (`H-GPU-6`).
const int kVgpuFlagHasStateMachine = 1 << 1;

/// Flag indicating trailing GPU 2D skeletal skinning buffers (`SkinEval`).
const int kVgpuFlagHasSkins = 1 << 2;

/// Flag indicating trailing multi-clip morph descriptor table (`MorphClips`).
const int kVgpuFlagHasMultiClipMorphs = 1 << 3;

/// Flag indicating the root artboard does NOT clip drawables to its bounds
/// (e.g., Rive `Artboard.clip == false`).
const int kVgpuFlagUnclipped = 1 << 4;

/// Bitmask of all defined `.vgpu` header flags.
const int kVgpuKnownFlags = kVgpuFlagCompressed |
    kVgpuFlagHasStateMachine |
    kVgpuFlagHasSkins |
    kVgpuFlagHasMultiClipMorphs |
    kVgpuFlagUnclipped;

/// Upper bound on uncompressed `.vgpu` body size accepted by [VgpuCodec.decode]
/// (256 MiB) to defend against malformed decompression bombs.
const int kVgpuMaxBodyBytes = 256 * 1024 * 1024;

/// Fixed-width (`12` ints = 48 bytes) command record stride in [VgpuData.commands].
const int kVgpuCommandStride = 12;

/// Opcodes stored in `commands[i * kVgpuCommandStride + 0]`.
abstract final class VgpuCmdOp {
  /// Draw a merged batch of static solid triangles using `StaticFillPipeline`.
  /// Args: `[op, indexOffset, indexCount, blendMode, clipMask, 0, ...]`
  static const int drawStaticBatch = 1;

  /// Draw a direct convex/triangulated fill using `FillPipeline`.
  /// Args: `[op, indexOffset, indexCount, instanceOffset, instanceCount, blendMode, clipMask, isMorph, ...]`
  static const int drawFillDirect = 2;

  /// Draw an exact hardware stencil-then-cover fill using `StencilPipeline` + `FillPipeline`.
  /// Args: `[op, fanIndexOff, fanIndexCnt, coverIndexOff, coverIndexCnt, instanceOff, instanceCnt, fillRule, blendMode, clipMask, isMorph, 0]`
  static const int drawFillStencilCover = 3;

  /// Draw a pre-tessellated stroke ribbon using `StrokePipeline`.
  /// Args: `[op, indexOffset, indexCount, instanceOffset, instanceCount, blendMode, clipMask, needsStencilGuard, coverIndexOff, coverIndexCnt, 0, 0]`
  static const int drawStroke = 4;

  /// Draw an embedded raster bitmap quad or deformable UV mesh using
  /// `ImagePipeline` (static) or `ImageMorphPipeline` (morphed).
  /// Args: `[op, indexOffset, indexCount, instanceOffset, instanceCount, imageIndex, blendMode, clipMask, isMorph, morphOutBase, uvVertBase, 0]`
  static const int drawImage = 5;

  /// Push a vector clip mask into stencil bit `clipBit` (`0x80` or `0x40`).
  /// Args: `[op, fanIndexOff, fanIndexCnt, coverIndexOff, coverIndexCnt, instanceOff, fillRule, maskMode, inverted, clipBit, parentClipMask, isMorph]`
  static const int pushClip = 6;

  /// Pop (clear) a vector clip mask stencil bit.
  /// Args: `[op, clipBit, ...]`
  static const int popClip = 7;

  /// Begin rendering a subtree into offscreen texture slot `targetSlot` (`0` or `1`).
  /// Args: `[op, targetSlot, ...]`
  static const int beginOffscreen = 8;

  /// Composite an offscreen texture back into the active render target via `BlitPipeline`.
  /// Args: `[op, srcSlot, matteSlot, blitMode, blendMode, clipMask, param0Bits, param1Bits, color0Argb, color1Argb, instanceOff, 0]`
  static const int compositeOffscreen = 9;
}

/// Embedded raster image inside a `.vgpu` asset.
final class VgpuImageAsset {
  /// Creates a [VgpuImageAsset].
  const VgpuImageAsset({
    required this.format,
    required this.width,
    required this.height,
    required this.bytes,
  });

  /// Image encoding format.
  final CodecImageFormat format;

  /// Pixel width.
  final int width;

  /// Pixel height.
  final int height;

  /// Raw or encoded image bytes.
  final Uint8List bytes;
}

/// Immutable decoded `.vgpu` animation ready for direct GPU upload.
final class VgpuData {
  /// Creates a [VgpuData] container.
  VgpuData({
    required this.width,
    required this.height,
    required this.fps,
    required this.inPoint,
    required this.outPoint,
    required this.nodeCount,
    required this.instanceCount,
    required this.repeaterCount,
    required this.morphVertCount,
    required this.gradLutRows,
    required this.trackHeaders,
    required this.keyframeFloats,
    required this.motionSamples,
    required this.nodeStatics,
    required this.drawDefs,
    required this.repeaterDefs,
    required this.morphGroups,
    required this.morphVertMap,
    required this.morphPoses,
    required this.fillVertices,
    required this.fillIndices,
    required this.staticFillVertices,
    required this.staticFillIndices,
    required this.strokeVertices,
    required this.strokeIndices,
    required this.imageVertices,
    required this.imageIndices,
    required this.gradLutRgba,
    required this.commands,
    required this.images,
    this.clipCount = 1,
    this.clipTrackStride = 0,
    this.stateMachineBytes,
    this.skinVertCount = 0,
    Uint32List? skinGroups,
    Float32List? skinTendons,
    Float32List? skinVertices,
    Uint32List? skinVertMap,
    Uint32List? morphClipEntries,
    this.clipToBounds = true,
  })  : skinGroups = skinGroups ?? _emptyU32,
        skinTendons = skinTendons ?? _emptyF32,
        skinVertices = skinVertices ?? _emptyF32,
        skinVertMap = skinVertMap ?? _emptyU32,
        morphClipEntries = morphClipEntries ?? _emptyU32;

  static final Uint32List _emptyU32 = Uint32List(0);
  static final Float32List _emptyF32 = Float32List(0);

  /// Design artboard width.
  final double width;

  /// Design artboard height.
  final double height;

  /// Frame rate in FPS.
  final double fps;

  /// Start frame.
  final double inPoint;

  /// End frame.
  final double outPoint;

  /// Number of scene nodes in [nodeStatics].
  final int nodeCount;

  /// Number of draw instances in [drawDefs] (index 0 is always root viewport).
  final int instanceCount;

  /// Number of repeaters in [repeaterDefs].
  final int repeaterCount;

  /// Number of GPU-morphed vertices dispatched by `MorphEval`.
  final int morphVertCount;

  /// Number of 256-texel rows in [gradLutRgba].
  final int gradLutRows;

  /// `uvec4` per track: `(kfOffset, kfCount, valueType, strideFloats)`.
  final Uint32List trackHeaders;

  /// Flat packed keyframe float stream.
  final Float32List keyframeFloats;

  /// Pre-sampled motion path `vec4(x, y, angle, 0)` table.
  final Float32List motionSamples;

  /// `10 * vec4` (`40` floats) per node.
  final Float32List nodeStatics;

  /// `9 * vec4` (`36` floats) per draw instance.
  final Float32List drawDefs;

  /// `4 * vec4` (`16` floats) per repeater.
  final Float32List repeaterDefs;

  /// `2 * uvec4` (`8` uint32s) per morph group:
  /// `(trackIdx, poseVertCount, poseBase, outVertOff, timeRemapTrack, timeSlotBits, restPoseOrClipBase, ownerClip)`.
  final Uint32List morphGroups;

  /// `uvec2` per morphed vertex: `(groupIdx, localVertIdx)`.
  final Uint32List morphVertMap;

  /// Packed `vec2` morph vertex poses.
  final Float32List morphPoses;

  /// Static `vec2 position` vertices for `FillPipeline` / `StencilPipeline`.
  final Float32List fillVertices;

  /// 32-bit triangle indices into [fillVertices] (or dynamic morph buffer).
  final Uint32List fillIndices;

  /// Merged static batch vertices: `vec2 position, vec4 color` (6 floats/vert).
  final Float32List staticFillVertices;

  /// 32-bit triangle indices into [staticFillVertices].
  final Uint32List staticFillIndices;

  /// Pre-tessellated stroke vertices: `vec2 pos, vec2 offsetDir, vec2 arcInfo` (6 floats/vert).
  final Float32List strokeVertices;

  /// 32-bit triangle indices into [strokeVertices].
  final Uint32List strokeIndices;

  /// Image quad vertices: `vec2 pos, vec2 uv` (4 floats/vert).
  final Float32List imageVertices;

  /// 32-bit triangle indices into [imageVertices].
  final Uint32List imageIndices;

  /// `256 × gradLutRows` RGBA8 gradient LUT texture bytes.
  final Uint8List gradLutRgba;

  /// Flat command stream (`commandCount * kVgpuCommandStride` int32s).
  final Int32List commands;

  /// Embedded raster image assets.
  final List<VgpuImageAsset> images;

  /// Number of animation clips packed in [trackHeaders] (`> 1` for State Machines).
  final int clipCount;

  /// Stride (in track-header entries) between consecutive clips when [clipCount] > 1.
  final int clipTrackStride;

  /// Optional metadata-only VANIM bytes encoding animation clip ranges &
  /// `StateMachineData` for interactive GPU playback (`H-GPU-6`).
  final Uint8List? stateMachineBytes;

  /// Total skinned dynamic vertices evaluated by `SkinEval` into the shared
  /// dynamic vertex buffer (allocated alongside morph vertices in [morphVertCount]).
  final int skinVertCount;

  /// Flat `SkinGroups` SSBO (`4 u32` per group:
  /// `[shapeNodeIdx, tendonOffset, tendonCount, outBase]`).
  final Uint32List skinGroups;

  /// Flat `SkinTendons` SSBO (`8 f32` = `2 vec4` per tendon:
  /// `[ib00, ib01, ibTx, i2f(boneNodeIdx), ib10, ib11, ibTy, 0.0]`).
  final Float32List skinTendons;

  /// Flat `SkinVertices` SSBO (`4 f32` = `1 vec4` per skinned vertex:
  /// `[baseX, baseY, u2f(packedBoneIdxs), u2f(packedWeights)]`).
  final Float32List skinVertices;

  /// Flat `SkinVertMap` SSBO (`2 u32` per skinned vertex:
  /// `[skinGroupIdx, localVertIdx]`).
  final Uint32List skinVertMap;

  /// Flat `MorphClips` SSBO (`2 u32` per `(morphGroup, clipIdx)` pair:
  /// `[trackIdx, poseBaseVec2Offset]`, `trackIdx == 0xFFFFFFFF` if unkeyed).
  final Uint32List morphClipEntries;

  /// Whether rendering should scissor-clip drawables to the design artboard bounds.
  final bool clipToBounds;

  /// Number of commands in [commands].
  int get commandCount => commands.length ~/ kVgpuCommandStride;
}

/// Binary encoder and decoder for `.vgpu` streams.
abstract final class VgpuCodec {
  /// Encodes [data] into a compact (optionally zlib-compressed) `.vgpu` stream.
  static Uint8List encode(VgpuData data, {bool compress = true}) {
    final BytesBuilder body = BytesBuilder();
    final ByteData scratch = ByteData(4);
    final Uint8List scratchBytes = scratch.buffer.asUint8List();

    void writeF32(double v) {
      scratch.setFloat32(0, v, Endian.little);
      body.add(scratchBytes);
    }

    void writeU32(int v) {
      scratch.setUint32(0, v, Endian.little);
      body.add(scratchBytes);
    }

    void writeTypedBytes(TypedData list) {
      final Uint8List raw = list.buffer.asUint8List(
        list.offsetInBytes,
        list.lengthInBytes,
      );
      writeU32(raw.length);
      body.add(raw);
    }

    writeF32(data.width);
    writeF32(data.height);
    writeF32(data.fps);
    writeF32(data.inPoint);
    writeF32(data.outPoint);

    writeU32(data.nodeCount);
    writeU32(data.instanceCount);
    writeU32(data.repeaterCount);
    writeU32(data.morphVertCount);
    writeU32(data.gradLutRows);

    writeTypedBytes(data.trackHeaders);
    writeTypedBytes(data.keyframeFloats);
    writeTypedBytes(data.motionSamples);
    writeTypedBytes(data.nodeStatics);
    writeTypedBytes(data.drawDefs);
    writeTypedBytes(data.repeaterDefs);
    writeTypedBytes(data.morphGroups);
    writeTypedBytes(data.morphVertMap);
    writeTypedBytes(data.morphPoses);
    writeTypedBytes(data.fillVertices);
    writeTypedBytes(data.fillIndices);
    writeTypedBytes(data.staticFillVertices);
    writeTypedBytes(data.staticFillIndices);
    writeTypedBytes(data.strokeVertices);
    writeTypedBytes(data.strokeIndices);
    writeTypedBytes(data.imageVertices);
    writeTypedBytes(data.imageIndices);
    writeTypedBytes(data.gradLutRgba);
    writeTypedBytes(data.commands);

    writeU32(data.images.length);
    for (final VgpuImageAsset img in data.images) {
      writeU32(img.format.index);
      writeU32(img.width);
      writeU32(img.height);
      writeU32(img.bytes.length);
      body.add(img.bytes);
    }

    final bool hasSm =
        data.stateMachineBytes != null && data.stateMachineBytes!.isNotEmpty;
    if (hasSm) {
      writeU32(data.clipCount);
      writeU32(data.clipTrackStride);
      writeU32(data.stateMachineBytes!.length);
      body.add(data.stateMachineBytes!);
    }

    final bool hasSkins = data.skinVertCount > 0;
    if (hasSkins) {
      writeU32(data.skinVertCount);
      writeTypedBytes(data.skinGroups);
      writeTypedBytes(data.skinTendons);
      writeTypedBytes(data.skinVertices);
      writeTypedBytes(data.skinVertMap);
    }

    final bool hasMultiClipMorphs = data.morphClipEntries.isNotEmpty;
    if (hasMultiClipMorphs) {
      writeTypedBytes(data.morphClipEntries);
    }

    final Uint8List rawBody = body.takeBytes();
    final Uint8List payload =
        compress ? zlibCompress(rawBody, maxCompression: false) : rawBody;
    final int flags = (compress ? kVgpuFlagCompressed : 0) |
        (hasSm ? kVgpuFlagHasStateMachine : 0) |
        (hasSkins ? kVgpuFlagHasSkins : 0) |
        (hasMultiClipMorphs ? kVgpuFlagHasMultiClipMorphs : 0) |
        (data.clipToBounds ? 0 : kVgpuFlagUnclipped);

    final Uint8List out = Uint8List(12 + payload.length);
    final ByteData hdr = ByteData.sublistView(out, 0, 12);
    hdr.setUint32(0, kVgpuMagicNumber, Endian.big);
    hdr.setUint16(4, kVgpuVersion, Endian.little);
    hdr.setUint16(6, flags, Endian.little);
    hdr.setUint32(8, rawBody.length, Endian.little);
    out.setRange(12, 12 + payload.length, payload);
    return out;
  }

  /// Decodes a `.vgpu` binary stream into [VgpuData].
  static VgpuData decode(Uint8List bytes) {
    final (:int flags, :Uint8List bodyBytes) = _decodeVgpuHeader(bytes);

    final ByteData bd = ByteData.sublistView(bodyBytes);
    final int totalLen = bodyBytes.length;
    int off = 0;

    void requireBytes(int n) {
      if (n < 0 || n > totalLen - off) {
        throw const FormatException('Truncated VGPU stream.');
      }
    }

    double readF32() {
      requireBytes(4);
      final double v = bd.getFloat32(off, Endian.little);
      off += 4;
      return v;
    }

    int readU32() {
      requireBytes(4);
      final int v = bd.getUint32(off, Endian.little);
      off += 4;
      return v;
    }

    Uint8List readBytesAligned() {
      final int len = readU32();
      requireBytes(len);
      final Uint8List slice = Uint8List(len);
      slice.setRange(0, len, bodyBytes, off);
      off += len;
      return slice;
    }

    Uint8List readWordAlignedBytes(String typeName) {
      final Uint8List b = readBytesAligned();
      if ((b.lengthInBytes & 3) != 0) {
        throw FormatException(
          'Unaligned VGPU $typeName byte length: ${b.lengthInBytes}.',
        );
      }
      return b;
    }

    Float32List readF32List() {
      final Uint8List b = readWordAlignedBytes('Float32List');
      return b.buffer.asFloat32List(b.offsetInBytes, b.lengthInBytes ~/ 4);
    }

    Uint32List readU32List() {
      final Uint8List b = readWordAlignedBytes('Uint32List');
      return b.buffer.asUint32List(b.offsetInBytes, b.lengthInBytes ~/ 4);
    }

    Int32List readI32List() {
      final Uint8List b = readWordAlignedBytes('Int32List');
      return b.buffer.asInt32List(b.offsetInBytes, b.lengthInBytes ~/ 4);
    }

    final double width = readF32();
    final double height = readF32();
    final double fps = readF32();
    final double inPoint = readF32();
    final double outPoint = readF32();

    final int nodeCount = readU32();
    final int instanceCount = readU32();
    final int repeaterCount = readU32();
    final int morphVertCount = readU32();
    final int gradLutRows = readU32();

    final Uint32List trackHeaders = readU32List();
    final Float32List keyframeFloats = readF32List();
    final Float32List motionSamples = readF32List();
    final Float32List nodeStatics = readF32List();
    final Float32List drawDefs = readF32List();
    final Float32List repeaterDefs = readF32List();
    final Uint32List morphGroups = readU32List();
    final Uint32List morphVertMap = readU32List();
    final Float32List morphPoses = readF32List();
    final Float32List fillVertices = readF32List();
    final Uint32List fillIndices = readU32List();
    final Float32List staticFillVertices = readF32List();
    final Uint32List staticFillIndices = readU32List();
    final Float32List strokeVertices = readF32List();
    final Uint32List strokeIndices = readU32List();
    final Float32List imageVertices = readF32List();
    final Uint32List imageIndices = readU32List();
    final Uint8List gradLutRgba = readBytesAligned();
    final Int32List commands = readI32List();

    _validateVgpuCoreSections(
      nodeCount: nodeCount,
      instanceCount: instanceCount,
      repeaterCount: repeaterCount,
      gradLutRows: gradLutRows,
      trackHeaders: trackHeaders,
      motionSamples: motionSamples,
      nodeStatics: nodeStatics,
      drawDefs: drawDefs,
      repeaterDefs: repeaterDefs,
      morphGroups: morphGroups,
      morphPoses: morphPoses,
      gradLutRgba: gradLutRgba,
      commands: commands,
    );

    final int imageCount = readU32();
    if (imageCount > (totalLen - off) ~/ 16) {
      throw FormatException(
        'VGPU imageCount $imageCount exceeds remaining ${totalLen - off} bytes.',
      );
    }
    final List<VgpuImageAsset> images = List<VgpuImageAsset>.generate(
      imageCount,
      (_) {
        final int fmtIdx = readU32();
        if (fmtIdx >= CodecImageFormat.values.length) {
          throw FormatException('Invalid VGPU image format index: $fmtIdx');
        }
        final CodecImageFormat fmt = CodecImageFormat.values[fmtIdx];
        final int w = readU32();
        final int h = readU32();
        final int len = readU32();
        requireBytes(len);
        final Uint8List imgBytes = bodyBytes.sublist(off, off + len);
        off += len;
        return VgpuImageAsset(
            format: fmt, width: w, height: h, bytes: imgBytes);
      },
      growable: false,
    );

    int clipCount = 1;
    int clipTrackStride = 0;
    Uint8List? stateMachineBytes;
    if ((flags & kVgpuFlagHasStateMachine) != 0) {
      clipCount = readU32();
      clipTrackStride = readU32();
      final int smLen = readU32();
      requireBytes(smLen);
      stateMachineBytes = bodyBytes.sublist(off, off + smLen);
      off += smLen;
    }

    int skinVertCount = 0;
    Uint32List? skinGroups;
    Float32List? skinTendons;
    Float32List? skinVertices;
    Uint32List? skinVertMap;
    final bool hasSkins = (flags & kVgpuFlagHasSkins) != 0;
    if (hasSkins) {
      skinVertCount = readU32();
      skinGroups = readU32List();
      skinTendons = readF32List();
      skinVertices = readF32List();
      skinVertMap = readU32List();
    }

    Uint32List? morphClipEntries;
    if ((flags & kVgpuFlagHasMultiClipMorphs) != 0) {
      morphClipEntries = readU32List();
    }

    _validateVgpuDynamicSections(
      morphVertCount: morphVertCount,
      morphGroups: morphGroups,
      morphVertMap: morphVertMap,
      morphClipEntries: morphClipEntries,
      hasSkins: hasSkins,
      skinVertCount: skinVertCount,
      skinGroups: skinGroups,
      skinTendons: skinTendons,
      skinVertices: skinVertices,
      skinVertMap: skinVertMap,
    );

    return VgpuData(
      width: width,
      height: height,
      fps: fps,
      inPoint: inPoint,
      outPoint: outPoint,
      nodeCount: nodeCount,
      instanceCount: instanceCount,
      repeaterCount: repeaterCount,
      morphVertCount: morphVertCount,
      gradLutRows: gradLutRows,
      trackHeaders: trackHeaders,
      keyframeFloats: keyframeFloats,
      motionSamples: motionSamples,
      nodeStatics: nodeStatics,
      drawDefs: drawDefs,
      repeaterDefs: repeaterDefs,
      morphGroups: morphGroups,
      morphVertMap: morphVertMap,
      morphPoses: morphPoses,
      fillVertices: fillVertices,
      fillIndices: fillIndices,
      staticFillVertices: staticFillVertices,
      staticFillIndices: staticFillIndices,
      strokeVertices: strokeVertices,
      strokeIndices: strokeIndices,
      imageVertices: imageVertices,
      imageIndices: imageIndices,
      gradLutRgba: gradLutRgba,
      commands: commands,
      images: images,
      clipCount: clipCount,
      clipTrackStride: clipTrackStride,
      stateMachineBytes: stateMachineBytes,
      skinVertCount: skinVertCount,
      skinGroups: skinGroups,
      skinTendons: skinTendons,
      skinVertices: skinVertices,
      skinVertMap: skinVertMap,
      morphClipEntries: morphClipEntries,
      clipToBounds: (flags & kVgpuFlagUnclipped) == 0,
    );
  }
}

({int flags, Uint8List bodyBytes}) _decodeVgpuHeader(Uint8List bytes) {
  if (bytes.length < 12) {
    throw const FormatException('VGPU stream too short.');
  }
  final ByteData hdr = ByteData.sublistView(bytes, 0, 12);
  final int magic = hdr.getUint32(0, Endian.big);
  if (magic != kVgpuMagicNumber) {
    throw FormatException(
      'Invalid VGPU magic: 0x${magic.toRadixString(16)}',
    );
  }
  final int version = hdr.getUint16(4, Endian.little);
  if (version != kVgpuVersion) {
    throw FormatException('Unsupported VGPU version: $version');
  }
  final int flags = hdr.getUint16(6, Endian.little);
  if ((flags & ~kVgpuKnownFlags) != 0) {
    throw FormatException(
      'Unknown VGPU header flags: 0x${flags.toRadixString(16)}',
    );
  }
  final int expectedRawBodyLen = hdr.getUint32(8, Endian.little);
  if (expectedRawBodyLen > kVgpuMaxBodyBytes) {
    throw FormatException(
      'VGPU declared body size $expectedRawBodyLen exceeds maximum allowed '
      '$kVgpuMaxBodyBytes bytes.',
    );
  }
  final Uint8List bodyBytes;
  if ((flags & kVgpuFlagCompressed) != 0) {
    try {
      bodyBytes = zlibDecompress(Uint8List.sublistView(bytes, 12));
    } on Object catch (e) {
      throw FormatException('Invalid compressed VGPU payload: $e');
    }
  } else {
    bodyBytes = Uint8List.sublistView(bytes, 12);
  }
  if (bodyBytes.length != expectedRawBodyLen) {
    throw FormatException(
      'VGPU body size mismatch: header declared $expectedRawBodyLen bytes, '
      'got ${bodyBytes.length}.',
    );
  }
  return (flags: flags, bodyBytes: bodyBytes);
}

void _requireExactLength(int actual, int expected, String name) {
  if (actual != expected) {
    throw FormatException(
      'VGPU $name length $actual does not match expected $expected.',
    );
  }
}

void _requireStrideMultiple(int length, int stride, String name) {
  if (length % stride != 0) {
    throw FormatException(
      'VGPU $name length $length is not a multiple of stride $stride.',
    );
  }
}

void _validateVgpuCoreSections({
  required int nodeCount,
  required int instanceCount,
  required int repeaterCount,
  required int gradLutRows,
  required Uint32List trackHeaders,
  required Float32List motionSamples,
  required Float32List nodeStatics,
  required Float32List drawDefs,
  required Float32List repeaterDefs,
  required Uint32List morphGroups,
  required Float32List morphPoses,
  required Uint8List gradLutRgba,
  required Int32List commands,
}) {
  _requireStrideMultiple(trackHeaders.length, 4, 'trackHeaders');
  _requireStrideMultiple(motionSamples.length, 4, 'motionSamples');
  _requireExactLength(nodeStatics.length, nodeCount * 40, 'nodeStatics');
  _requireExactLength(drawDefs.length, instanceCount * 36, 'drawDefs');
  _requireExactLength(repeaterDefs.length, repeaterCount * 16, 'repeaterDefs');
  _requireStrideMultiple(morphGroups.length, 8, 'morphGroups');
  _requireStrideMultiple(morphPoses.length, 2, 'morphPoses');
  _requireExactLength(gradLutRgba.length, gradLutRows * 256 * 4, 'gradLutRgba');
  _requireStrideMultiple(commands.length, kVgpuCommandStride, 'commands');
}

void _validateVgpuDynamicSections({
  required int morphVertCount,
  required Uint32List morphGroups,
  required Uint32List morphVertMap,
  required Uint32List? morphClipEntries,
  required bool hasSkins,
  required int skinVertCount,
  required Uint32List? skinGroups,
  required Float32List? skinTendons,
  required Float32List? skinVertices,
  required Uint32List? skinVertMap,
}) {
  if (hasSkins) {
    if (skinVertCount > morphVertCount) {
      throw FormatException(
        'VGPU skinVertCount $skinVertCount exceeds morphVertCount '
        '$morphVertCount.',
      );
    }
    _requireStrideMultiple(skinGroups!.length, 4, 'skinGroups');
    _requireStrideMultiple(skinTendons!.length, 8, 'skinTendons');
    _requireExactLength(
        skinVertices!.length, skinVertCount * 4, 'skinVertices');
    _requireExactLength(skinVertMap!.length, skinVertCount * 2, 'skinVertMap');
    if (skinVertCount > 0 && skinGroups.isEmpty) {
      throw const FormatException(
        'VGPU skinVertCount is non-zero but skinGroups is empty.',
      );
    }
  }
  final int expectedMorphMapLen = (morphVertCount - skinVertCount) * 2;
  _requireExactLength(morphVertMap.length, expectedMorphMapLen, 'morphVertMap');
  if (morphVertMap.isNotEmpty && morphGroups.isEmpty) {
    throw const FormatException(
      'VGPU morphVertMap is non-empty but morphGroups is empty.',
    );
  }
  if (morphClipEntries != null) {
    _requireStrideMultiple(morphClipEntries.length, 2, 'morphClipEntries');
  }
}
