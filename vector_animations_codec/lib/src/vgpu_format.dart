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
import 'fp16.dart';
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

/// Flag indicating `morphPoses` are packed as IEEE 754 `fp16` `vec2` pairs
/// (`1 uint32` = `lo16(x) | (hi16(y) << 16)`, matching GLSL `unpackHalf2x16`).
const int kVgpuFlagHalfMorphPoses = 1 << 5;

/// Flag indicating pre-compressed embedded raster images (PNG/JPEG/WebP) are
/// stored verbatim in an uncompressed trailing byte section after the
/// zlib-compressed payload body.
const int kVgpuFlagRawImageTrailer = 1 << 6;

/// Flag indicating `fp16`-packed `morphPoses` (`kVgpuFlagHalfMorphPoses`) are
/// frame-to-frame temporally delta-encoded per morph pose sequence using
/// modular 16-bit lane subtraction before compression.
const int kVgpuFlagDeltaMorphPoses = 1 << 7;

/// Flag indicating trailing precomputed mipmap levels (`level 1..N-1`) for
/// embedded raster images (`L-ENG-3`).
const int kVgpuFlagHasImageMipmaps = 1 << 8;

/// Bitmask of all defined `.vgpu` header flags.
const int kVgpuKnownFlags = kVgpuFlagCompressed |
    kVgpuFlagHasStateMachine |
    kVgpuFlagHasSkins |
    kVgpuFlagHasMultiClipMorphs |
    kVgpuFlagUnclipped |
    kVgpuFlagHalfMorphPoses |
    kVgpuFlagRawImageTrailer |
    kVgpuFlagDeltaMorphPoses |
    kVgpuFlagHasImageMipmaps;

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
  /// Args: `[op, indexOffset, indexCount, instanceOffset, instanceCount, blendMode, clipMask, needsStencilGuard, coverIndexOff, coverIndexCnt, multiDashArg, 0]`
  ///
  /// When `multiDashArg == 0`, legacy 2-segment dashing (`v_trim.w`, `v_meta.z`)
  /// is used. When `multiDashArg > 0`, `keyframeFloats[multiDashArg - 1 ..]`
  /// holds a static 9-float multi-segment dash descriptor `[segCount, s0..s7]`.
  /// When `multiDashArg < 0`, `keyframeFloats[-1 - multiDashArg ..]` holds a
  /// 12-float animated multi-segment dash descriptor
  /// `[trDashArray, trTimeRemap, timeSlot, baseSegCount, baseS0..baseS7]`.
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
    this.mipLevels = const <VgpuImageAsset>[],
  });

  /// Image encoding format.
  final CodecImageFormat format;

  /// Pixel width.
  final int width;

  /// Pixel height.
  final int height;

  /// Raw or encoded image bytes.
  final Uint8List bytes;

  /// Optional precomputed mipmap levels (`level 1`, `level 2`, ...) generated
  /// at compile time when mipmap generation is explicitly enabled (`L-ENG-3`).
  final List<VgpuImageAsset> mipLevels;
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
    this.morphPosesHalf,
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

  /// Packed `vec2` morph vertex poses (`float32`).
  final Float32List morphPoses;

  /// Optional IEEE 754 `fp16`-packed `vec2` morph vertex poses (`1 uint32` per
  /// vertex: `lo16 = floatToHalf(x)`, `hi16 = floatToHalf(y)`, matching GLSL
  /// `unpackHalf2x16`).
  ///
  /// When non-null, [morphPoses] is empty and both GPU `MorphEval` and CPU
  /// fallback read directly from [morphPosesHalf].
  final Uint32List? morphPosesHalf;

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
  static Uint8List encode(
    VgpuData data, {
    bool compress = true,
    bool maxCompression = false,
    bool halfMorphPoses = false,
    bool rawImageTrailer = true,
    bool deltaMorphPoses = true,
  }) {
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

    final Uint32List? packedHalfMorph = _tryPackHalfMorphPoses(
      data,
      halfMorphPoses: halfMorphPoses,
    );
    final bool useHalfMorph = packedHalfMorph != null;
    final bool hasSm =
        data.stateMachineBytes != null && data.stateMachineBytes!.isNotEmpty;
    final Uint32List? deltaHalfMorph = _tryDeltaEncodeMorphPosesHalf(
      packedHalf: packedHalfMorph,
      enabled: deltaMorphPoses,
      morphGroups: data.morphGroups,
      trackHeaders: data.trackHeaders,
      morphClipEntries:
          data.morphClipEntries.isNotEmpty ? data.morphClipEntries : null,
      clipCount: hasSm ? data.clipCount : 1,
    );
    final bool useDeltaMorph = deltaHalfMorph != null;
    final bool useRawImageTrailer = _shouldUseRawImageTrailer(
      data,
      compress: compress,
      rawImageTrailer: rawImageTrailer,
    );
    final BytesBuilder trailerBuilder = BytesBuilder(copy: false);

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
    writeTypedBytes(deltaHalfMorph ?? packedHalfMorph ?? data.morphPoses);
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

    _writeVgpuImages(
      data.images,
      writeU32: writeU32,
      body: body,
      trailerBuilder: useRawImageTrailer ? trailerBuilder : null,
    );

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

    final bool hasImageMipmaps =
        data.images.any((VgpuImageAsset img) => img.mipLevels.isNotEmpty);
    if (hasImageMipmaps) {
      _writeVgpuImageMipmaps(
        data.images,
        writeU32: writeU32,
        body: body,
        trailerBuilder: useRawImageTrailer ? trailerBuilder : null,
      );
    }

    final Uint8List rawBody = body.takeBytes();
    final int flags = _packVgpuHeaderFlags(
      compress: compress,
      hasSm: hasSm,
      hasSkins: hasSkins,
      hasMultiClipMorphs: hasMultiClipMorphs,
      clipToBounds: data.clipToBounds,
      useHalfMorph: useHalfMorph,
      useRawImageTrailer: useRawImageTrailer,
      useDeltaMorph: useDeltaMorph,
      hasImageMipmaps: hasImageMipmaps,
    );

    return _encodeVgpuEnvelope(
      rawBody: rawBody,
      flags: flags,
      compress: compress,
      maxCompression: maxCompression,
      trailerBytes: useRawImageTrailer ? trailerBuilder.takeBytes() : null,
    );
  }

  /// Decodes a `.vgpu` binary stream into [VgpuData].
  static VgpuData decode(Uint8List bytes) {
    final (:int flags, :Uint8List bodyBytes, :Uint8List? trailerBytes) =
        _decodeVgpuHeader(bytes);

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
      final Uint8List slice;
      if (((bodyBytes.offsetInBytes + off) & 3) == 0) {
        slice = Uint8List.sublistView(bodyBytes, off, off + len);
      } else {
        slice = Uint8List(len)..setRange(0, len, bodyBytes, off);
      }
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

    final bool hasHalfMorph = (flags & kVgpuFlagHalfMorphPoses) != 0;
    final Uint32List trackHeaders = readU32List();
    final Float32List keyframeFloats = readF32List();
    final Float32List motionSamples = readF32List();
    final Float32List nodeStatics = readF32List();
    final Float32List drawDefs = readF32List();
    final Float32List repeaterDefs = readF32List();
    final Uint32List morphGroups = readU32List();
    final Uint32List morphVertMap = readU32List();
    final Float32List morphPoses =
        hasHalfMorph ? VgpuData._emptyF32 : readF32List();
    final Uint32List? morphPosesHalf = hasHalfMorph ? readU32List() : null;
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
      morphPosesHalf: morphPosesHalf,
      gradLutRgba: gradLutRgba,
      commands: commands,
    );

    final (
      :List<VgpuImageAsset> images,
      :int nextOff,
      :int nextTrailerOff,
    ) = _readVgpuImages(
      bodyBytes: bodyBytes,
      bd: bd,
      startOff: off,
      trailerBytes: trailerBytes,
    );
    off = nextOff;
    final int trailerOff = nextTrailerOff;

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

    List<VgpuImageAsset> resolvedImages = images;
    if ((flags & kVgpuFlagHasImageMipmaps) != 0) {
      final (:List<VgpuImageAsset> withMips, :int nextOff) =
          _readVgpuImageMipmaps(
        baseImages: images,
        bodyBytes: bodyBytes,
        bd: bd,
        startOff: off,
        trailerBytes: trailerBytes,
        startTrailerOff: trailerOff,
      );
      resolvedImages = withMips;
      off = nextOff;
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

    if ((flags & kVgpuFlagDeltaMorphPoses) != 0) {
      _decodeDeltaMorphPosesHalfInPlace(
        morphPosesHalf: morphPosesHalf!,
        morphGroups: morphGroups,
        trackHeaders: trackHeaders,
        morphClipEntries: morphClipEntries,
        clipCount: clipCount,
      );
    }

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
      morphPosesHalf: morphPosesHalf,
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
      images: resolvedImages,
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

bool _isPrecompressedVgpuImageFormat(CodecImageFormat format) =>
    format == CodecImageFormat.png ||
    format == CodecImageFormat.jpeg ||
    format == CodecImageFormat.webp;

bool _isLargePrecompressedImage(VgpuImageAsset img) =>
    _isPrecompressedVgpuImageFormat(img.format) && img.bytes.length >= 256;

bool _shouldUseRawImageTrailer(
  VgpuData data, {
  required bool compress,
  required bool rawImageTrailer,
}) =>
    compress &&
    rawImageTrailer &&
    data.images.any(
      (VgpuImageAsset img) =>
          _isLargePrecompressedImage(img) ||
          img.mipLevels.any(_isLargePrecompressedImage),
    );

void _writeSingleVgpuImage(
  VgpuImageAsset img, {
  required void Function(int) writeU32,
  required BytesBuilder body,
  required BytesBuilder? trailerBuilder,
}) {
  writeU32(img.format.index);
  writeU32(img.width);
  writeU32(img.height);
  writeU32(img.bytes.length);
  if (trailerBuilder != null && _isPrecompressedVgpuImageFormat(img.format)) {
    trailerBuilder.add(img.bytes);
  } else {
    body.add(img.bytes);
  }
}

void _writeVgpuImages(
  List<VgpuImageAsset> images, {
  required void Function(int) writeU32,
  required BytesBuilder body,
  required BytesBuilder? trailerBuilder,
}) {
  writeU32(images.length);
  for (final VgpuImageAsset img in images) {
    _writeSingleVgpuImage(
      img,
      writeU32: writeU32,
      body: body,
      trailerBuilder: trailerBuilder,
    );
  }
}

void _writeVgpuImageMipmaps(
  List<VgpuImageAsset> images, {
  required void Function(int) writeU32,
  required BytesBuilder body,
  required BytesBuilder? trailerBuilder,
}) {
  for (final VgpuImageAsset img in images) {
    writeU32(img.mipLevels.length);
    for (final VgpuImageAsset mip in img.mipLevels) {
      _writeSingleVgpuImage(
        mip,
        writeU32: writeU32,
        body: body,
        trailerBuilder: trailerBuilder,
      );
    }
  }
}

int _packVgpuHeaderFlags({
  required bool compress,
  required bool hasSm,
  required bool hasSkins,
  required bool hasMultiClipMorphs,
  required bool clipToBounds,
  required bool useHalfMorph,
  required bool useRawImageTrailer,
  required bool useDeltaMorph,
  required bool hasImageMipmaps,
}) {
  int flags = 0;
  if (compress) flags |= kVgpuFlagCompressed;
  if (hasSm) flags |= kVgpuFlagHasStateMachine;
  if (hasSkins) flags |= kVgpuFlagHasSkins;
  if (hasMultiClipMorphs) flags |= kVgpuFlagHasMultiClipMorphs;
  if (!clipToBounds) flags |= kVgpuFlagUnclipped;
  if (useHalfMorph) flags |= kVgpuFlagHalfMorphPoses;
  if (useRawImageTrailer) flags |= kVgpuFlagRawImageTrailer;
  if (useDeltaMorph) flags |= kVgpuFlagDeltaMorphPoses;
  if (hasImageMipmaps) flags |= kVgpuFlagHasImageMipmaps;
  return flags;
}

Uint32List? _tryPackHalfMorphPoses(
  VgpuData data, {
  required bool halfMorphPoses,
}) {
  final Uint32List? existing = data.morphPosesHalf;
  if (existing != null && existing.isNotEmpty) {
    return existing;
  }
  if (!halfMorphPoses ||
      data.morphPoses.isEmpty ||
      data.morphPoses.length.isOdd) {
    return null;
  }
  final Float32List src = data.morphPoses;
  for (int i = 0; i < src.length; i++) {
    if (!fitsInFp16Range(src[i])) {
      return null;
    }
  }
  final int pairCount = src.length ~/ 2;
  final Uint32List packed = Uint32List(pairCount);
  for (int i = 0; i < pairCount; i++) {
    final int lo = floatToHalf(src[i * 2]);
    final int hi = floatToHalf(src[i * 2 + 1]);
    packed[i] = lo | (hi << 16);
  }
  return packed;
}

typedef _MorphPoseSequence = ({int base, int vertCount, int poseCount});

int _subHalf2x16(int cur, int prev) {
  final int lo = ((cur & 0xFFFF) - (prev & 0xFFFF)) & 0xFFFF;
  final int hi = (((cur >>> 16) - (prev >>> 16)) & 0xFFFF) << 16;
  return lo | hi;
}

int _addHalf2x16(int prev, int delta) {
  final int lo = ((prev & 0xFFFF) + (delta & 0xFFFF)) & 0xFFFF;
  final int hi = (((prev >>> 16) + (delta >>> 16)) & 0xFFFF) << 16;
  return lo | hi;
}

String? _validateMorphPoseRange({
  required int base,
  required int vertCount,
  required int poseCount,
  required int posesLen,
}) {
  if (base < 0 || base > posesLen) {
    return 'VGPU morph pose base $base exceeds morphPosesHalf length '
        '$posesLen.';
  }
  if (vertCount > 0 && poseCount > (posesLen - base) ~/ vertCount) {
    return 'VGPU morph pose sequence ($poseCount poses x $vertCount verts at '
        '$base) exceeds morphPosesHalf length $posesLen.';
  }
  return null;
}

String? _appendValidatedMorphSequence({
  required int trackIdx,
  required int poseBase,
  required int poseVertCount,
  required int trackCount,
  required int posesLen,
  required Uint32List trackHeaders,
  required List<_MorphPoseSequence> out,
}) {
  if (trackIdx >= trackCount) {
    return 'VGPU morph track index $trackIdx exceeds trackCount $trackCount.';
  }
  final int poseCount = trackHeaders[trackIdx * 4 + 1];
  final String? err = _validateMorphPoseRange(
    base: poseBase,
    vertCount: poseVertCount,
    poseCount: poseCount,
    posesLen: posesLen,
  );
  if (err != null) return err;
  if (poseCount > 1 && poseVertCount > 0) {
    out.add((base: poseBase, vertCount: poseVertCount, poseCount: poseCount));
  }
  return null;
}

String? _collectMultiClipGroupSequences({
  required int poseVertCount,
  required int restPoseBase,
  required int clipEntryBase,
  required int clipCount,
  required int trackCount,
  required int posesLen,
  required Uint32List trackHeaders,
  required Uint32List? morphClipEntries,
  required List<_MorphPoseSequence> out,
}) {
  final String? restErr = _validateMorphPoseRange(
    base: restPoseBase,
    vertCount: poseVertCount,
    poseCount: 1,
    posesLen: posesLen,
  );
  if (restErr != null) return restErr;
  if (morphClipEntries == null) {
    return 'VGPU multi-clip morph group requires morphClipEntries.';
  }
  final int entryCount = morphClipEntries.length ~/ 2;
  if (clipCount < 0 ||
      clipEntryBase > entryCount ||
      clipCount > entryCount - clipEntryBase) {
    return 'VGPU morphClipEntries range [$clipEntryBase, +$clipCount) exceeds '
        'entry count $entryCount.';
  }
  for (int ci = 0; ci < clipCount; ci++) {
    final int ceIdx = (clipEntryBase + ci) * 2;
    final int ceTrack = morphClipEntries[ceIdx];
    if (ceTrack == 0xFFFFFFFF) continue;
    final String? err = _appendValidatedMorphSequence(
      trackIdx: ceTrack,
      poseBase: morphClipEntries[ceIdx + 1],
      poseVertCount: poseVertCount,
      trackCount: trackCount,
      posesLen: posesLen,
      trackHeaders: trackHeaders,
      out: out,
    );
    if (err != null) return err;
  }
  return null;
}

bool _hasOverlappingMorphSequences(List<_MorphPoseSequence> sequences) {
  if (sequences.length < 2) return false;
  final List<_MorphPoseSequence> sorted = List<_MorphPoseSequence>.of(sequences)
    ..sort(
      (_MorphPoseSequence a, _MorphPoseSequence b) => a.base.compareTo(b.base),
    );
  int prevEnd = 0;
  for (final _MorphPoseSequence seq in sorted) {
    if (seq.base < prevEnd) return true;
    prevEnd = seq.base + seq.poseCount * seq.vertCount;
  }
  return false;
}

({List<_MorphPoseSequence>? sequences, String? error})
    _collectMorphPoseSequences({
  required Uint32List morphGroups,
  required Uint32List trackHeaders,
  required Uint32List? morphClipEntries,
  required int clipCount,
  required int posesLen,
}) {
  if (morphGroups.length % 8 != 0 ||
      trackHeaders.length % 4 != 0 ||
      (morphClipEntries != null && morphClipEntries.length.isOdd)) {
    return (
      sequences: null,
      error: 'VGPU morph metadata tables have invalid stride.',
    );
  }
  final int groupCount = morphGroups.length ~/ 8;
  final int trackCount = trackHeaders.length ~/ 4;
  final List<_MorphPoseSequence> out = <_MorphPoseSequence>[];
  for (int g = 0; g < groupCount; g++) {
    final int gb = g * 8;
    final int poseVertCount = morphGroups[gb + 1];
    final int poseBase = morphGroups[gb + 2];
    final int ownerClip = morphGroups[gb + 7];
    final String? err = ownerClip == 0xFFFFFFFE
        ? _collectMultiClipGroupSequences(
            poseVertCount: poseVertCount,
            restPoseBase: poseBase,
            clipEntryBase: morphGroups[gb + 6],
            clipCount: clipCount,
            trackCount: trackCount,
            posesLen: posesLen,
            trackHeaders: trackHeaders,
            morphClipEntries: morphClipEntries,
            out: out,
          )
        : _appendValidatedMorphSequence(
            trackIdx: morphGroups[gb + 0],
            poseBase: poseBase,
            poseVertCount: poseVertCount,
            trackCount: trackCount,
            posesLen: posesLen,
            trackHeaders: trackHeaders,
            out: out,
          );
    if (err != null) return (sequences: null, error: err);
  }
  if (_hasOverlappingMorphSequences(out)) {
    return (
      sequences: null,
      error: 'VGPU morph pose sequences overlap.',
    );
  }
  return (sequences: out, error: null);
}

void _applyMorphPoseDeltas({
  required Uint32List src,
  required Uint32List dst,
  required List<_MorphPoseSequence> sequences,
  required bool inverse,
}) {
  for (final _MorphPoseSequence seq in sequences) {
    final int vc = seq.vertCount;
    for (int p = 1; p < seq.poseCount; p++) {
      final int prevOff = seq.base + (p - 1) * vc;
      final int curOff = prevOff + vc;
      for (int v = 0; v < vc; v++) {
        final int prev = src[prevOff + v];
        final int cur = src[curOff + v];
        dst[curOff + v] =
            inverse ? _addHalf2x16(prev, cur) : _subHalf2x16(cur, prev);
      }
    }
  }
}

Uint32List? _tryDeltaEncodeMorphPosesHalf({
  required Uint32List? packedHalf,
  required bool enabled,
  required Uint32List morphGroups,
  required Uint32List trackHeaders,
  required Uint32List? morphClipEntries,
  required int clipCount,
}) {
  if (packedHalf == null || !enabled || morphGroups.isEmpty) {
    return null;
  }
  final (:List<_MorphPoseSequence>? sequences, :String? error) =
      _collectMorphPoseSequences(
    morphGroups: morphGroups,
    trackHeaders: trackHeaders,
    morphClipEntries: morphClipEntries,
    clipCount: clipCount,
    posesLen: packedHalf.length,
  );
  if (error != null || sequences == null || sequences.isEmpty) {
    return null;
  }
  final Uint32List encoded = Uint32List.fromList(packedHalf);
  _applyMorphPoseDeltas(
    src: packedHalf,
    dst: encoded,
    sequences: sequences,
    inverse: false,
  );
  return encoded;
}

void _decodeDeltaMorphPosesHalfInPlace({
  required Uint32List morphPosesHalf,
  required Uint32List morphGroups,
  required Uint32List trackHeaders,
  required Uint32List? morphClipEntries,
  required int clipCount,
}) {
  final (:List<_MorphPoseSequence>? sequences, :String? error) =
      _collectMorphPoseSequences(
    morphGroups: morphGroups,
    trackHeaders: trackHeaders,
    morphClipEntries: morphClipEntries,
    clipCount: clipCount,
    posesLen: morphPosesHalf.length,
  );
  if (error != null || sequences == null) {
    throw FormatException(error ?? 'Invalid VGPU delta morph metadata.');
  }
  _applyMorphPoseDeltas(
    src: morphPosesHalf,
    dst: morphPosesHalf,
    sequences: sequences,
    inverse: true,
  );
}

Uint8List _encodeVgpuEnvelope({
  required Uint8List rawBody,
  required int flags,
  required bool compress,
  required bool maxCompression,
  required Uint8List? trailerBytes,
}) {
  final Uint8List payload = compress
      ? zlibCompress(rawBody, maxCompression: maxCompression)
      : rawBody;
  final bool hasTrailer = trailerBytes != null;
  final int headerLen = hasTrailer ? 16 : 12;
  final int trailerLen = hasTrailer ? trailerBytes.length : 0;
  final Uint8List out = Uint8List(headerLen + payload.length + trailerLen);
  final ByteData hdr = ByteData.sublistView(out, 0, headerLen);
  hdr.setUint32(0, kVgpuMagicNumber, Endian.big);
  hdr.setUint16(4, kVgpuVersion, Endian.little);
  hdr.setUint16(6, flags, Endian.little);
  hdr.setUint32(8, rawBody.length, Endian.little);
  if (hasTrailer) {
    hdr.setUint32(12, payload.length, Endian.little);
  }
  out.setRange(headerLen, headerLen + payload.length, payload);
  if (hasTrailer) {
    out.setRange(
      headerLen + payload.length,
      headerLen + payload.length + trailerLen,
      trailerBytes,
    );
  }
  return out;
}

({Uint8List payloadSlice, Uint8List? trailerBytes}) _sliceVgpuPayload(
  Uint8List bytes,
  int flags,
) {
  if ((flags & kVgpuFlagRawImageTrailer) == 0) {
    return (payloadSlice: Uint8List.sublistView(bytes, 12), trailerBytes: null);
  }
  if (bytes.length < 16) {
    throw const FormatException('Truncated VGPU trailer header.');
  }
  final int compressedLen =
      ByteData.sublistView(bytes, 12, 16).getUint32(0, Endian.little);
  if (compressedLen > bytes.length - 16) {
    throw const FormatException(
      'VGPU trailer payload length exceeds stream bounds.',
    );
  }
  return (
    payloadSlice: Uint8List.sublistView(bytes, 16, 16 + compressedLen),
    trailerBytes: Uint8List.sublistView(bytes, 16 + compressedLen),
  );
}

({int flags, Uint8List bodyBytes, Uint8List? trailerBytes}) _decodeVgpuHeader(
  Uint8List bytes,
) {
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
  if ((flags & kVgpuFlagDeltaMorphPoses) != 0 &&
      (flags & kVgpuFlagHalfMorphPoses) == 0) {
    throw const FormatException(
      'VGPU kVgpuFlagDeltaMorphPoses requires kVgpuFlagHalfMorphPoses.',
    );
  }
  final int expectedRawBodyLen = hdr.getUint32(8, Endian.little);
  if (expectedRawBodyLen > kVgpuMaxBodyBytes) {
    throw FormatException(
      'VGPU declared body size $expectedRawBodyLen exceeds maximum allowed '
      '$kVgpuMaxBodyBytes bytes.',
    );
  }
  final (:Uint8List payloadSlice, :Uint8List? trailerBytes) =
      _sliceVgpuPayload(bytes, flags);

  final Uint8List bodyBytes;
  if ((flags & kVgpuFlagCompressed) != 0) {
    try {
      bodyBytes = zlibDecompress(payloadSlice);
    } on Object catch (e) {
      throw FormatException('Invalid compressed VGPU payload: $e');
    }
  } else {
    // Copy uncompressed body once so zero-copy typed views inside decode()
    // stay 4-byte aligned and isolated from subsequent caller buffer mutations.
    bodyBytes = payloadSlice.sublist(0);
  }
  if (bodyBytes.length != expectedRawBodyLen) {
    throw FormatException(
      'VGPU body size mismatch: header declared $expectedRawBodyLen bytes, '
      'got ${bodyBytes.length}.',
    );
  }
  return (flags: flags, bodyBytes: bodyBytes, trailerBytes: trailerBytes);
}

int _readVgpuU32(ByteData bd, int off, int totalLen) {
  if (4 > totalLen - off) {
    throw const FormatException('Truncated VGPU stream.');
  }
  return bd.getUint32(off, Endian.little);
}

({VgpuImageAsset asset, int nextOff, int nextTrailerOff}) _readSingleVgpuImage({
  required Uint8List bodyBytes,
  required ByteData bd,
  required int startOff,
  required Uint8List? trailerBytes,
  required int trailerOff,
}) {
  final int totalLen = bodyBytes.length;
  final int fmtIdx = _readVgpuU32(bd, startOff, totalLen);
  if (fmtIdx >= CodecImageFormat.values.length) {
    throw FormatException('Invalid VGPU image format index: $fmtIdx');
  }
  final CodecImageFormat fmt = CodecImageFormat.values[fmtIdx];
  final int w = _readVgpuU32(bd, startOff + 4, totalLen);
  final int h = _readVgpuU32(bd, startOff + 8, totalLen);
  final int len = _readVgpuU32(bd, startOff + 12, totalLen);
  int off = startOff + 16;
  int nextTrailerOff = trailerOff;
  final Uint8List imgBytes;
  if (trailerBytes != null && _isPrecompressedVgpuImageFormat(fmt)) {
    if (len < 0 || len > trailerBytes.length - trailerOff) {
      throw const FormatException('Truncated VGPU image trailer.');
    }
    imgBytes = trailerBytes.sublist(trailerOff, trailerOff + len);
    nextTrailerOff += len;
  } else {
    if (len < 0 || len > totalLen - off) {
      throw const FormatException('Truncated VGPU stream.');
    }
    imgBytes = bodyBytes.sublist(off, off + len);
    off += len;
  }
  return (
    asset: VgpuImageAsset(format: fmt, width: w, height: h, bytes: imgBytes),
    nextOff: off,
    nextTrailerOff: nextTrailerOff,
  );
}

({List<VgpuImageAsset> images, int nextOff, int nextTrailerOff})
    _readVgpuImages({
  required Uint8List bodyBytes,
  required ByteData bd,
  required int startOff,
  required Uint8List? trailerBytes,
}) {
  final int totalLen = bodyBytes.length;
  final int imageCount = _readVgpuU32(bd, startOff, totalLen);
  int off = startOff + 4;
  if (imageCount > (totalLen - off) ~/ 16) {
    throw FormatException(
      'VGPU imageCount $imageCount exceeds remaining ${totalLen - off} bytes.',
    );
  }
  int trailerOff = 0;
  final List<VgpuImageAsset> images = List<VgpuImageAsset>.generate(
    imageCount,
    (_) {
      final (:VgpuImageAsset asset, :int nextOff, :int nextTrailerOff) =
          _readSingleVgpuImage(
        bodyBytes: bodyBytes,
        bd: bd,
        startOff: off,
        trailerBytes: trailerBytes,
        trailerOff: trailerOff,
      );
      off = nextOff;
      trailerOff = nextTrailerOff;
      return asset;
    },
    growable: false,
  );
  return (images: images, nextOff: off, nextTrailerOff: trailerOff);
}

const int _kMaxVgpuMipLevelsPerImage = 16;

({List<VgpuImageAsset> withMips, int nextOff}) _readVgpuImageMipmaps({
  required List<VgpuImageAsset> baseImages,
  required Uint8List bodyBytes,
  required ByteData bd,
  required int startOff,
  required Uint8List? trailerBytes,
  required int startTrailerOff,
}) {
  final int totalLen = bodyBytes.length;
  int off = startOff;
  int trailerOff = startTrailerOff;
  final List<VgpuImageAsset> out = List<VgpuImageAsset>.generate(
    baseImages.length,
    (int i) {
      final VgpuImageAsset base = baseImages[i];
      final int mipCount = _readVgpuU32(bd, off, totalLen);
      off += 4;
      if (mipCount > _kMaxVgpuMipLevelsPerImage ||
          mipCount > (totalLen - off) ~/ 16) {
        throw FormatException(
          'VGPU mipCount $mipCount for image #$i exceeds bounds.',
        );
      }
      if (mipCount == 0) return base;
      final List<VgpuImageAsset> mips = List<VgpuImageAsset>.generate(
        mipCount,
        (_) {
          final (:VgpuImageAsset asset, :int nextOff, :int nextTrailerOff) =
              _readSingleVgpuImage(
            bodyBytes: bodyBytes,
            bd: bd,
            startOff: off,
            trailerBytes: trailerBytes,
            trailerOff: trailerOff,
          );
          off = nextOff;
          trailerOff = nextTrailerOff;
          return asset;
        },
        growable: false,
      );
      return VgpuImageAsset(
        format: base.format,
        width: base.width,
        height: base.height,
        bytes: base.bytes,
        mipLevels: mips,
      );
    },
    growable: false,
  );
  return (withMips: out, nextOff: off);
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
  required Uint32List? morphPosesHalf,
  required Uint8List gradLutRgba,
  required Int32List commands,
}) {
  _requireStrideMultiple(trackHeaders.length, 4, 'trackHeaders');
  _requireStrideMultiple(motionSamples.length, 4, 'motionSamples');
  _requireExactLength(nodeStatics.length, nodeCount * 40, 'nodeStatics');
  _requireExactLength(drawDefs.length, instanceCount * 36, 'drawDefs');
  _requireExactLength(repeaterDefs.length, repeaterCount * 16, 'repeaterDefs');
  _requireStrideMultiple(morphGroups.length, 8, 'morphGroups');
  if (morphPosesHalf == null) {
    _requireStrideMultiple(morphPoses.length, 2, 'morphPoses');
  }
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
