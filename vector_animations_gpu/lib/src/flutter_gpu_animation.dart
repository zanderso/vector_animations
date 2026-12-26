// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// GPU-resident `.vgpu` animation asset and Flutter GPU compute + render
/// execution engine.
library;

import 'dart:async';
import 'dart:developer' as dev;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:vector_animations/vector_animations.dart';
import 'gpu_shader_cache.dart';

part 'flutter_gpu_cpu_eval.dart';
part 'flutter_gpu_render_pass.dart';

/// Callback invoked when decoding an embedded raster image in a `.vgpu` asset fails.
typedef VgpuImageDecodeErrorCallback = void Function(
  int imageIndex,
  Object error,
  StackTrace stackTrace,
);

/// Callback invoked when decoding `stateMachineBytes` in a `.vgpu` asset fails.
typedef VgpuStateMachineDecodeErrorCallback = void Function(
  Object error,
  StackTrace stackTrace,
);

/// A GPU-resident decoded `.vgpu` animation with static `DeviceBuffer`s,
/// gradient LUT texture, embedded raster textures, and pre-built `BindingSet`s.
final class FlutterGpuAnimation {
  FlutterGpuAnimation._({
    required this.data,
    required this.pipelines,
    required gpu.DeviceBuffer trackHeadersBuf,
    required gpu.DeviceBuffer keyframeFloatsBuf,
    required gpu.DeviceBuffer motionSamplesBuf,
    required gpu.DeviceBuffer nodeStaticsBuf,
    required gpu.DeviceBuffer drawDefsBuf,
    required gpu.DeviceBuffer repeaterDefsBuf,
    required gpu.DeviceBuffer morphGroupsBuf,
    required gpu.DeviceBuffer morphVertMapBuf,
    required gpu.DeviceBuffer morphPosesBuf,
    required gpu.DeviceBuffer morphClipEntriesBuf,
    required gpu.DeviceBuffer skinGroupsBuf,
    required gpu.DeviceBuffer skinTendonsBuf,
    required gpu.DeviceBuffer skinVerticesBuf,
    required gpu.DeviceBuffer skinVertMapBuf,
    required gpu.DeviceBuffer fillVertsBuf,
    required gpu.DeviceBuffer fillIndicesBuf,
    required gpu.DeviceBuffer staticVertsBuf,
    required gpu.DeviceBuffer staticIndicesBuf,
    required gpu.DeviceBuffer strokeVertsBuf,
    required gpu.DeviceBuffer strokeIndicesBuf,
    required gpu.DeviceBuffer imageVertsBuf,
    required gpu.DeviceBuffer imageIndicesBuf,
    required gpu.Texture gradLutTexture,
    required gpu.BindingSet fillLutBindingSet,
    required gpu.BindingSet strokeLutBindingSet,
    required List<gpu.Texture> imageTextures,
    required List<gpu.BindingSet> imageBindingSets,
    required this.hasOffscreenCommands,
    required this.topLevelOffscreenCount,
    required this.hasTopLevelProgBlend,
    required gpu.DeviceBuffer fullscreenCoverVertsBuf,
    required List<String> loadWarnings,
  })  : _trackHeadersBuf = trackHeadersBuf,
        _keyframeFloatsBuf = keyframeFloatsBuf,
        _motionSamplesBuf = motionSamplesBuf,
        _nodeStaticsBuf = nodeStaticsBuf,
        _drawDefsBuf = drawDefsBuf,
        _repeaterDefsBuf = repeaterDefsBuf,
        _morphGroupsBuf = morphGroupsBuf,
        _morphVertMapBuf = morphVertMapBuf,
        _morphPosesBuf = morphPosesBuf,
        _morphClipEntriesBuf = morphClipEntriesBuf,
        _skinGroupsBuf = skinGroupsBuf,
        _skinTendonsBuf = skinTendonsBuf,
        _skinVerticesBuf = skinVerticesBuf,
        _skinVertMapBuf = skinVertMapBuf,
        _fillVertsBuf = fillVertsBuf,
        _fillIndicesBuf = fillIndicesBuf,
        _staticVertsBuf = staticVertsBuf,
        _staticIndicesBuf = staticIndicesBuf,
        _strokeVertsBuf = strokeVertsBuf,
        _strokeIndicesBuf = strokeIndicesBuf,
        _imageVertsBuf = imageVertsBuf,
        _imageIndicesBuf = imageIndicesBuf,
        _gradLutTexture = gradLutTexture,
        _fillLutBindingSet = fillLutBindingSet,
        _strokeLutBindingSet = strokeLutBindingSet,
        _imageTextures = imageTextures,
        _imageBindingSets = imageBindingSets,
        _fullscreenCoverVertsBuf = fullscreenCoverVertsBuf,
        loadWarnings = List<String>.unmodifiable(loadWarnings) {
    if (kFlutterMemoryAllocationsEnabled) {
      FlutterMemoryAllocations.instance.dispatchObjectCreated(
        library: 'package:vector_animations_gpu/vector_animations_gpu.dart',
        className: '$FlutterGpuAnimation',
        object: this,
      );
    }
  }

  /// Decoded `.vgpu` CPU metadata & flat command tape.
  final VgpuData data;

  /// Shared compiled compute & render pipelines.
  final FlutterGpuPipelineCache pipelines;

  /// Non-fatal warnings encountered while decoding assets (e.g. corrupt
  /// embedded raster image payloads).
  final List<String> loadWarnings;

  bool _isDisposed = false;

  /// Whether [dispose] has been called on this animation asset.
  bool get isDisposed => _isDisposed;

  T _require<T>(T? value) {
    if (_isDisposed || value == null) {
      throw StateError('FlutterGpuAnimation has been disposed.');
    }
    return value;
  }

  // Static GPU buffers uploaded once at load time (nullable to allow deterministic release in dispose())
  gpu.DeviceBuffer? _trackHeadersBuf;
  gpu.DeviceBuffer? _keyframeFloatsBuf;
  gpu.DeviceBuffer? _motionSamplesBuf;
  gpu.DeviceBuffer? _nodeStaticsBuf;
  gpu.DeviceBuffer? _drawDefsBuf;
  gpu.DeviceBuffer? _repeaterDefsBuf;
  gpu.DeviceBuffer? _morphGroupsBuf;
  gpu.DeviceBuffer? _morphVertMapBuf;
  gpu.DeviceBuffer? _morphPosesBuf;
  gpu.DeviceBuffer? _morphClipEntriesBuf;
  gpu.DeviceBuffer? _skinGroupsBuf;
  gpu.DeviceBuffer? _skinTendonsBuf;
  gpu.DeviceBuffer? _skinVerticesBuf;
  gpu.DeviceBuffer? _skinVertMapBuf;

  gpu.DeviceBuffer? _fillVertsBuf;
  gpu.DeviceBuffer? _fillIndicesBuf;
  gpu.DeviceBuffer? _staticVertsBuf;
  gpu.DeviceBuffer? _staticIndicesBuf;
  gpu.DeviceBuffer? _strokeVertsBuf;
  gpu.DeviceBuffer? _strokeIndicesBuf;
  gpu.DeviceBuffer? _imageVertsBuf;
  gpu.DeviceBuffer? _imageIndicesBuf;
  gpu.DeviceBuffer? _fullscreenCoverVertsBuf;

  gpu.Texture? _gradLutTexture;
  gpu.BindingSet? _fillLutBindingSet;
  gpu.BindingSet? _strokeLutBindingSet;
  final List<gpu.Texture> _imageTextures;
  final List<gpu.BindingSet> _imageBindingSets;

  /// 256×N gradient LUT texture (or 1×1 dummy when unused).
  gpu.Texture get gradLutTexture => _require(_gradLutTexture);

  /// Reusable `BindingSet` binding `grad_lut` for `FillFrag`.
  gpu.BindingSet get fillLutBindingSet => _require(_fillLutBindingSet);

  /// Reusable `BindingSet` binding `grad_lut` for `StrokeFrag`.
  gpu.BindingSet get strokeLutBindingSet => _require(_strokeLutBindingSet);

  /// Embedded raster textures decoded from [VgpuData.images].
  List<gpu.Texture> get imageTextures => _imageTextures;

  /// Reusable `BindingSet`s for each embedded image texture.
  List<gpu.BindingSet> get imageBindingSets => _imageBindingSets;

  /// Whether the command tape contains `beginOffscreen` / `compositeOffscreen`.
  final bool hasOffscreenCommands;

  /// Number of top-level `beginOffscreen(slot=0)` blocks in the command tape.
  final int topLevelOffscreenCount;

  /// Whether any top-level `compositeOffscreen` requires programmable W3C
  /// blend-mode compositing (precomputed once at load time).
  final bool hasTopLevelProgBlend;

  /// Design canvas size.
  ui.Size get size => ui.Size(data.width, data.height);

  /// Animation frame rate.
  double get fps => data.fps;

  /// Start frame.
  double get inPoint => data.inPoint;

  /// End frame.
  double get outPoint => data.outPoint;

  /// Duration in seconds.
  double get durationSeconds => data.fps > 0
      ? math.max(0.0, data.outPoint - data.inPoint) / data.fps
      : 0.0;

  /// Releases all references to GPU buffers, textures, and binding sets owned
  /// by this animation asset. Safe to call multiple times.
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    if (kFlutterMemoryAllocationsEnabled) {
      FlutterMemoryAllocations.instance.dispatchObjectDisposed(object: this);
    }
    _trackHeadersBuf = null;
    _keyframeFloatsBuf = null;
    _motionSamplesBuf = null;
    _nodeStaticsBuf = null;
    _drawDefsBuf = null;
    _repeaterDefsBuf = null;
    _morphGroupsBuf = null;
    _morphVertMapBuf = null;
    _morphPosesBuf = null;
    _morphClipEntriesBuf = null;
    _skinGroupsBuf = null;
    _skinTendonsBuf = null;
    _skinVerticesBuf = null;
    _skinVertMapBuf = null;
    _fillVertsBuf = null;
    _fillIndicesBuf = null;
    _staticVertsBuf = null;
    _staticIndicesBuf = null;
    _strokeVertsBuf = null;
    _strokeIndicesBuf = null;
    _imageVertsBuf = null;
    _imageIndicesBuf = null;
    _fullscreenCoverVertsBuf = null;
    _gradLutTexture = null;
    _fillLutBindingSet = null;
    _strokeLutBindingSet = null;
    _imageTextures.clear();
    _imageBindingSets.clear();
  }

  /// Decodes `.vgpu` [bytes] and uploads all static buffers & textures to GPU.
  static Future<FlutterGpuAnimation> fromBytes(
    Uint8List bytes, {
    FlutterGpuPipelineCache? pipelines,
    VgpuImageDecodeErrorCallback? onImageDecodeError,
  }) async {
    final Future<FlutterGpuPipelineCache>? cacheFuture =
        pipelines == null ? FlutterGpuPipelineCache.load() : null;
    final VgpuData data;
    try {
      data = VgpuCodec.decode(bytes);
    } catch (_) {
      cacheFuture?.ignore();
      rethrow;
    }
    final FlutterGpuPipelineCache cache = pipelines ?? await cacheFuture!;
    return fromVgpuData(
      data,
      pipelines: cache,
      onImageDecodeError: onImageDecodeError,
    );
  }

  /// Uploads a decoded [VgpuData] into GPU `DeviceBuffer`s and textures.
  static Future<FlutterGpuAnimation> fromVgpuData(
    VgpuData data, {
    required FlutterGpuPipelineCache pipelines,
    VgpuImageDecodeErrorCallback? onImageDecodeError,
  }) async {
    if (pipelines.isDisposed) {
      throw StateError('FlutterGpuPipelineCache has been disposed.');
    }
    final gpu.GpuContext ctx = pipelines.gpuContext;

    gpu.DeviceBuffer uploadOrDummy(TypedData list) => list.lengthInBytes == 0
        ? pipelines.dummyStorageBuffer
        : ctx.createDeviceBufferWithCopy(ByteData.sublistView(list));

    final (
      gpu.Texture gradLutTex,
      gpu.BindingSet fillLutSet,
      gpu.BindingSet strokeLutSet,
    ) = _uploadGradLut(ctx, data, pipelines);

    final ({
      List<gpu.Texture> textures,
      List<gpu.BindingSet> bindingSets,
      List<String> warnings,
    }) decodedImages = await _decodeEmbeddedImages(
      data,
      pipelines,
      onImageDecodeError,
    );

    final (
      bool hasOffscreen,
      int topLevelOffscreens,
      bool hasTopLevelProgBlend,
    ) = _scanOffscreenCommands(data);

    // Fullscreen cover quad in design space with generous margin for inverted clips & stencil clear
    final double pad = math.max(data.width, data.height) * 4.0 + 1024.0;
    final Float32List fsVerts = Float32List.fromList(<double>[
      -pad,
      -pad,
      data.width + pad,
      -pad,
      data.width + pad,
      data.height + pad,
      -pad,
      -pad,
      data.width + pad,
      data.height + pad,
      -pad,
      data.height + pad,
    ]);
    final gpu.DeviceBuffer fsCoverBuf =
        ctx.createDeviceBufferWithCopy(fsVerts.buffer.asByteData());

    return FlutterGpuAnimation._(
      data: data,
      pipelines: pipelines,
      trackHeadersBuf: uploadOrDummy(data.trackHeaders),
      keyframeFloatsBuf: uploadOrDummy(data.keyframeFloats),
      motionSamplesBuf: uploadOrDummy(data.motionSamples),
      nodeStaticsBuf: uploadOrDummy(data.nodeStatics),
      drawDefsBuf: uploadOrDummy(data.drawDefs),
      repeaterDefsBuf: uploadOrDummy(data.repeaterDefs),
      morphGroupsBuf: uploadOrDummy(data.morphGroups),
      morphVertMapBuf: uploadOrDummy(data.morphVertMap),
      morphPosesBuf: uploadOrDummy(data.morphPosesHalf ?? data.morphPoses),
      morphClipEntriesBuf: uploadOrDummy(data.morphClipEntries),
      skinGroupsBuf: uploadOrDummy(data.skinGroups),
      skinTendonsBuf: uploadOrDummy(data.skinTendons),
      skinVerticesBuf: uploadOrDummy(data.skinVertices),
      skinVertMapBuf: uploadOrDummy(data.skinVertMap),
      fillVertsBuf: uploadOrDummy(data.fillVertices),
      fillIndicesBuf: uploadOrDummy(data.fillIndices),
      staticVertsBuf: uploadOrDummy(data.staticFillVertices),
      staticIndicesBuf: uploadOrDummy(data.staticFillIndices),
      strokeVertsBuf: uploadOrDummy(data.strokeVertices),
      strokeIndicesBuf: uploadOrDummy(data.strokeIndices),
      imageVertsBuf: uploadOrDummy(data.imageVertices),
      imageIndicesBuf: uploadOrDummy(data.imageIndices),
      gradLutTexture: gradLutTex,
      fillLutBindingSet: fillLutSet,
      strokeLutBindingSet: strokeLutSet,
      imageTextures: decodedImages.textures,
      imageBindingSets: decodedImages.bindingSets,
      hasOffscreenCommands: hasOffscreen,
      topLevelOffscreenCount: topLevelOffscreens,
      hasTopLevelProgBlend: hasTopLevelProgBlend,
      fullscreenCoverVertsBuf: fsCoverBuf,
      loadWarnings: decodedImages.warnings,
    );
  }
}

(gpu.Texture gradLutTex, gpu.BindingSet fillLutSet, gpu.BindingSet strokeLutSet)
    _uploadGradLut(
  gpu.GpuContext ctx,
  VgpuData data,
  FlutterGpuPipelineCache pipelines,
) {
  if (data.gradLutRows <= 0 ||
      data.gradLutRgba.length < 256 * data.gradLutRows * 4) {
    return (
      pipelines.dummyTexture,
      pipelines.dummyFillLutBindingSet,
      pipelines.dummyStrokeLutBindingSet,
    );
  }
  final gpu.Texture gradLutTex = ctx.createTexture(
    gpu.StorageMode.hostVisible,
    256,
    data.gradLutRows,
    format: gpu.PixelFormat.r8g8b8a8UNormInt,
    enableShaderReadUsage: true,
  )..overwrite(ByteData.sublistView(data.gradLutRgba));
  final gpu.TextureBinding binding = gpu.TextureBinding(
    gradLutTex,
    sampler: FlutterGpuPipelineCache.linearClampSampler,
  );
  final gpu.BindingSet fillLutSet = ctx.createBindingSet(
    textures: <gpu.UniformSlot, gpu.TextureBinding>{
      pipelines.fillPipeline.fragmentShader.getUniformSlot('grad_lut'): binding,
    },
  );
  final gpu.BindingSet strokeLutSet = ctx.createBindingSet(
    textures: <gpu.UniformSlot, gpu.TextureBinding>{
      pipelines.strokePipeline.fragmentShader.getUniformSlot('grad_lut'):
          binding,
    },
  );
  return (gradLutTex, fillLutSet, strokeLutSet);
}

typedef _DecodedEmbeddedImage = ({
  gpu.Texture texture,
  gpu.BindingSet bindingSet,
  String? warning,
  Object? error,
  StackTrace? stackTrace,
});

Future<({ByteData rgba, int width, int height})?> _decodeVgpuImageAssetRgba(
  VgpuImageAsset asset,
) async {
  if (asset.format == CodecImageFormat.rgba8888 &&
      asset.width > 0 &&
      asset.height > 0 &&
      asset.bytes.length >= asset.width * asset.height * 4) {
    return (
      rgba: ByteData.sublistView(
        asset.bytes,
        0,
        asset.width * asset.height * 4,
      ),
      width: asset.width,
      height: asset.height,
    );
  }
  if (asset.bytes.isEmpty) return null;
  final ui.Codec codec = await ui.instantiateImageCodec(asset.bytes);
  try {
    final ui.FrameInfo frameInfo = await codec.getNextFrame();
    final ui.Image uiImg = frameInfo.image;
    try {
      final ByteData? rgba =
          await uiImg.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) return null;
      return (rgba: rgba, width: uiImg.width, height: uiImg.height);
    } finally {
      uiImg.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Future<List<ByteData>> _decodeContiguousValidMipLevels(
  List<VgpuImageAsset> mipLevels,
  int baseWidth,
  int baseHeight,
) async {
  final int maxMips = gpu.Texture.fullMipCount(baseWidth, baseHeight);
  final int targetCount = math.min(mipLevels.length, maxMips - 1);
  if (targetCount <= 0) return const <ByteData>[];

  final List<({ByteData rgba, int width, int height})?> decoded =
      await Future.wait(
    List<Future<({ByteData rgba, int width, int height})?>>.generate(
      targetCount,
      (int i) async {
        try {
          return await _decodeVgpuImageAssetRgba(mipLevels[i]);
        } catch (_) {
          return null;
        }
      },
    ),
  );

  final List<ByteData> valid = <ByteData>[];
  for (int i = 0; i < decoded.length; i++) {
    final ({ByteData rgba, int width, int height})? item = decoded[i];
    final int level = i + 1;
    final int expW = math.max(1, baseWidth >> level);
    final int expH = math.max(1, baseHeight >> level);
    if (item == null ||
        item.width != expW ||
        item.height != expH ||
        item.rgba.lengthInBytes != expW * expH * 4) {
      break;
    }
    valid.add(item.rgba);
  }
  return valid;
}

Future<_DecodedEmbeddedImage> _decodeSingleEmbeddedImage(
  int imgIdx,
  VgpuImageAsset asset,
  gpu.GpuContext ctx,
  FlutterGpuPipelineCache pipelines,
  gpu.UniformSlot imgSlot,
) async {
  gpu.Texture tex = pipelines.dummyTexture;
  int uploadedMipCount = 1;
  String? warning;
  Object? capturedError;
  StackTrace? capturedStack;
  try {
    final ({ByteData rgba, int width, int height})? base =
        await _decodeVgpuImageAssetRgba(asset);
    if (base != null) {
      final List<ByteData> mips =
          asset.mipLevels.isNotEmpty && ctx.doesSupportManuallyMippedTextures
              ? await _decodeContiguousValidMipLevels(
                  asset.mipLevels,
                  base.width,
                  base.height,
                )
              : const <ByteData>[];
      uploadedMipCount = 1 + mips.length;
      tex = ctx.createTexture(
        gpu.StorageMode.hostVisible,
        base.width,
        base.height,
        format: gpu.PixelFormat.r8g8b8a8UNormInt,
        enableShaderReadUsage: true,
        mipLevelCount: uploadedMipCount,
      );
      tex.overwrite(base.rgba, mipLevel: 0);
      for (int i = 0; i < mips.length; i++) {
        tex.overwrite(mips[i], mipLevel: i + 1);
      }
    } else if (asset.bytes.isNotEmpty &&
        asset.format != CodecImageFormat.rgba8888) {
      final StateError err = StateError(
        'Embedded VGPU image #$imgIdx produced null rawRgba ByteData.',
      );
      warning = err.message;
      capturedError = err;
      capturedStack = StackTrace.current;
    }
  } catch (error, stackTrace) {
    warning =
        'Failed to decode embedded VGPU image #$imgIdx (${asset.format.name}): $error';
    capturedError = error;
    capturedStack = stackTrace;
    tex = pipelines.dummyTexture;
    uploadedMipCount = 1;
  }

  final gpu.BindingSet bindingSet = ctx.createBindingSet(
    textures: <gpu.UniformSlot, gpu.TextureBinding>{
      imgSlot: gpu.TextureBinding(
        tex,
        sampler: uploadedMipCount > 1
            ? FlutterGpuPipelineCache.trilinearClampSampler
            : FlutterGpuPipelineCache.linearClampSampler,
      ),
    },
  );
  return (
    texture: tex,
    bindingSet: bindingSet,
    warning: warning,
    error: capturedError,
    stackTrace: capturedStack,
  );
}

Future<
    ({
      List<gpu.Texture> textures,
      List<gpu.BindingSet> bindingSets,
      List<String> warnings,
    })> _decodeEmbeddedImages(
  VgpuData data,
  FlutterGpuPipelineCache pipelines,
  VgpuImageDecodeErrorCallback? onImageDecodeError,
) async {
  if (data.images.isEmpty) {
    return (
      textures: <gpu.Texture>[],
      bindingSets: <gpu.BindingSet>[],
      warnings: <String>[],
    );
  }
  final gpu.GpuContext ctx = pipelines.gpuContext;
  final gpu.UniformSlot imgSlot =
      pipelines.imagePipeline.fragmentShader.getUniformSlot('img_tex');

  final List<_DecodedEmbeddedImage> decoded = await Future.wait(
    List<Future<_DecodedEmbeddedImage>>.generate(
      data.images.length,
      (int imgIdx) => _decodeSingleEmbeddedImage(
        imgIdx,
        data.images[imgIdx],
        ctx,
        pipelines,
        imgSlot,
      ),
    ),
  );

  final List<gpu.Texture> textures = <gpu.Texture>[];
  final List<gpu.BindingSet> bindingSets = <gpu.BindingSet>[];
  final List<String> warnings = <String>[];
  for (int imgIdx = 0; imgIdx < decoded.length; imgIdx++) {
    final _DecodedEmbeddedImage item = decoded[imgIdx];
    textures.add(item.texture);
    bindingSets.add(item.bindingSet);
    final String? warning = item.warning;
    if (warning != null) {
      warnings.add(warning);
      dev.log(
        warning,
        name: 'vector_animations_gpu',
        error: item.error,
        stackTrace: item.stackTrace,
      );
      onImageDecodeError?.call(
        imgIdx,
        item.error!,
        item.stackTrace ?? StackTrace.empty,
      );
    }
  }
  return (textures: textures, bindingSets: bindingSets, warnings: warnings);
}

(int offDepth, int topLevelOffscreens) _enterOffscreenScan(
  int slot,
  int offDepth,
  int topLevelOffscreens,
) {
  if (slot != 0) return (offDepth, topLevelOffscreens);
  return (
    offDepth + 1,
    offDepth == 0 ? topLevelOffscreens + 1 : topLevelOffscreens,
  );
}

(bool hasOffscreen, int topLevelOffscreens, bool hasTopLevelProgBlend)
    _scanOffscreenCommands(VgpuData data) {
  bool hasOffscreen = false;
  int topLevelOffscreens = 0;
  bool hasTopLevelProgBlend = false;
  int offDepth = 0;
  final Int32List cmds = data.commands;
  for (int i = 0; i < data.commandCount; i++) {
    final int off = i * kVgpuCommandStride;
    final int op = cmds[off];
    if (op == VgpuCmdOp.beginOffscreen) {
      hasOffscreen = true;
      (offDepth, topLevelOffscreens) = _enterOffscreenScan(
        cmds[off + 1],
        offDepth,
        topLevelOffscreens,
      );
    } else if (op == VgpuCmdOp.compositeOffscreen) {
      hasOffscreen = true;
      if (offDepth == 1 && _isProgCompositeCmd(cmds, off)) {
        hasTopLevelProgBlend = true;
      }
      if (_closesOffscreenBlock(cmds, i, data.commandCount, offDepth)) {
        offDepth--;
      }
    }
  }
  return (hasOffscreen, topLevelOffscreens, hasTopLevelProgBlend);
}

/// Stateful per-instance Flutter GPU renderer driving compute evaluation +
/// hardware MSAA/stencil rendering into a [gpu.GpuImageSurface].
final class FlutterGpuRenderer {
  /// Creates a [FlutterGpuRenderer] for [animation].
  ///
  /// When the active GPU does not support compute shaders (or when
  /// [forceCpuComputeFallback] is true in tests), node/instance/morph/skin
  /// evaluation automatically falls back to host-visible CPU evaluation and
  /// uploads directly into the GPU instance & dynamic vertex buffers.
  FlutterGpuRenderer(
    this.animation, {
    this.sampleCount = 4,
    this.onStateMachineDecodeError,
    @visibleForTesting bool forceCpuComputeFallback = false,
  }) : _useCompute =
            animation.pipelines.supportsCompute && !forceCpuComputeFallback {
    if (animation.isDisposed) {
      throw StateError(
          'Cannot create FlutterGpuRenderer for a disposed FlutterGpuAnimation.');
    }
    if (animation.pipelines.isDisposed) {
      throw StateError(
          'Cannot create FlutterGpuRenderer with a disposed FlutterGpuPipelineCache.');
    }
    final gpu.GpuContext ctx = animation.pipelines.gpuContext;
    final VgpuData d = animation.data;

    _hostBuffer = ctx.createHostBuffer(blockLengthInBytes: 65536);

    final int nodeLocalBytes = math.max(1, d.nodeCount) * 32;
    final int instanceOutBytes = math.max(1, d.instanceCount) * 96;
    final int morphOutBytes = math.max(1, d.morphVertCount) * 8;

    _nodeLocalsBuf = ctx.createDeviceBuffer(
      _useCompute ? gpu.StorageMode.devicePrivate : gpu.StorageMode.hostVisible,
      nodeLocalBytes,
    );
    _instanceOutBuf = ctx.createDeviceBuffer(
      _useCompute ? gpu.StorageMode.devicePrivate : gpu.StorageMode.hostVisible,
      instanceOutBytes,
    );
    _dynamicMorphVertBuf = ctx.createDeviceBuffer(
      _useCompute ? gpu.StorageMode.devicePrivate : gpu.StorageMode.hostVisible,
      morphOutBytes,
    );

    if (_useCompute) {
      _buildComputeBindingSets();
    } else {
      _cpuNodeLocals = Float32List(math.max(1, d.nodeCount) * 8);
      _cpuInstanceOut = Float32List(math.max(1, d.instanceCount) * 24);
      _cpuMorphVerts = Float32List(math.max(1, d.morphVertCount) * 2);
    }

    _fillVertsView = gpu.BufferView(
      animation._fillVertsBuf!,
      offsetInBytes: 0,
      lengthInBytes: animation._fillVertsBuf!.sizeInBytes,
    );
    _dynamicMorphView = gpu.BufferView(
      _dynamicMorphVertBuf!,
      offsetInBytes: 0,
      lengthInBytes: _dynamicMorphVertBuf!.sizeInBytes,
    );
    _staticVertsView = gpu.BufferView(
      animation._staticVertsBuf!,
      offsetInBytes: 0,
      lengthInBytes: animation._staticVertsBuf!.sizeInBytes,
    );
    _strokeVertsView = gpu.BufferView(
      animation._strokeVertsBuf!,
      offsetInBytes: 0,
      lengthInBytes: animation._strokeVertsBuf!.sizeInBytes,
    );
    _imageVertsView = gpu.BufferView(
      animation._imageVertsBuf!,
      offsetInBytes: 0,
      lengthInBytes: animation._imageVertsBuf!.sizeInBytes,
    );
    _fsCoverView = gpu.BufferView(
      animation._fullscreenCoverVertsBuf!,
      offsetInBytes: 0,
      lengthInBytes: animation._fullscreenCoverVertsBuf!.sizeInBytes,
    );
    _instZeroView = gpu.BufferView(
      _instanceOutBuf!,
      offsetInBytes: 0,
      lengthInBytes: 96,
    );
    _prebakeCommandViews();
  }

  void _prebakeCommandViews() {
    final VgpuData d = animation.data;
    final int cmdCount = d.commandCount;
    final Int32List cmds = d.commands;
    _cmdIdxView0 = List<gpu.BufferView?>.filled(cmdCount, null);
    _cmdIdxView1 = List<gpu.BufferView?>.filled(cmdCount, null);
    _cmdInstView = List<gpu.BufferView?>.filled(cmdCount, null);

    gpu.BufferView idxView(gpu.DeviceBuffer buf, int off, int cnt) =>
        gpu.BufferView(buf, offsetInBytes: off * 4, lengthInBytes: cnt * 4);
    gpu.BufferView instView(int off, int cnt) => gpu.BufferView(
          _instanceOutBuf!,
          offsetInBytes: off * 96,
          lengthInBytes: cnt * 96,
        );

    void bakeCoverAndSingleInst(
      int ci,
      int covOff,
      int covCnt,
      int instOff,
      int instCnt,
    ) {
      _cmdIdxView1[ci] = idxView(animation._fillIndicesBuf!, covOff, covCnt);
      if (instCnt == 1) {
        _cmdInstView[ci] = instView(instOff, 1);
      }
    }

    for (int ci = 0; ci < cmdCount; ci++) {
      final int off = ci * kVgpuCommandStride;
      switch (cmds[off]) {
        case VgpuCmdOp.drawStaticBatch:
          _cmdIdxView0[ci] = idxView(
              animation._staticIndicesBuf!, cmds[off + 1], cmds[off + 2]);
        case VgpuCmdOp.drawFillDirect:
          _cmdIdxView0[ci] =
              idxView(animation._fillIndicesBuf!, cmds[off + 1], cmds[off + 2]);
          _cmdInstView[ci] = instView(cmds[off + 3], cmds[off + 4]);
        case VgpuCmdOp.drawFillStencilCover:
          _cmdIdxView0[ci] =
              idxView(animation._fillIndicesBuf!, cmds[off + 1], cmds[off + 2]);
          bakeCoverAndSingleInst(
            ci,
            cmds[off + 3],
            cmds[off + 4],
            cmds[off + 5],
            cmds[off + 6],
          );
        case VgpuCmdOp.drawStroke:
          _cmdIdxView0[ci] = idxView(
              animation._strokeIndicesBuf!, cmds[off + 1], cmds[off + 2]);
          if (cmds[off + 7] == 0) {
            _cmdInstView[ci] = instView(cmds[off + 3], cmds[off + 4]);
          } else {
            bakeCoverAndSingleInst(
              ci,
              cmds[off + 8],
              cmds[off + 9],
              cmds[off + 3],
              cmds[off + 4],
            );
          }
        case VgpuCmdOp.drawImage:
          _cmdIdxView0[ci] = idxView(
              animation._imageIndicesBuf!, cmds[off + 1], cmds[off + 2]);
          _cmdInstView[ci] = instView(cmds[off + 3], cmds[off + 4]);
      }
    }
    if (kFlutterMemoryAllocationsEnabled) {
      FlutterMemoryAllocations.instance.dispatchObjectCreated(
        library: 'package:vector_animations_gpu/vector_animations_gpu.dart',
        className: '$FlutterGpuRenderer',
        object: this,
      );
    }
  }

  /// Target animation asset.
  final FlutterGpuAnimation animation;

  /// MSAA sample count (`4` for hardware 4× MSAA, `1` to disable MSAA).
  final int sampleCount;

  /// Optional callback invoked if `stateMachineBytes` fails to decode.
  final VgpuStateMachineDecodeErrorCallback? onStateMachineDecodeError;

  final bool _useCompute;
  bool _isDisposed = false;

  /// Whether [dispose] has been called on this renderer.
  bool get isDisposed => _isDisposed;

  /// Whether this renderer is evaluating tracks/morphs/skins on CPU and
  /// uploading via host-visible buffers instead of GPU compute shaders.
  bool get isUsingCpuComputeFallback => !_useCompute;

  gpu.HostBuffer? _hostBuffer;
  gpu.DeviceBuffer? _nodeLocalsBuf;
  gpu.DeviceBuffer? _instanceOutBuf;
  gpu.DeviceBuffer? _dynamicMorphVertBuf;
  Float32List? _cpuNodeLocals;
  Float32List? _cpuInstanceOut;
  Float32List? _cpuMorphVerts;

  gpu.BufferView? _fillVertsView;
  gpu.BufferView? _dynamicMorphView;
  gpu.BufferView? _staticVertsView;
  gpu.BufferView? _strokeVertsView;
  gpu.BufferView? _imageVertsView;
  gpu.BufferView? _fsCoverView;
  gpu.BufferView? _instZeroView;
  List<gpu.BufferView?> _cmdIdxView0 = const <gpu.BufferView?>[];
  List<gpu.BufferView?> _cmdIdxView1 = const <gpu.BufferView?>[];
  List<gpu.BufferView?> _cmdInstView = const <gpu.BufferView?>[];

  gpu.BindingSet? _nodeEvalSet;
  gpu.BindingSet? _instanceEvalSet;
  gpu.BindingSet? _morphEvalSet;
  gpu.BindingSet? _skinEvalSet;

  gpu.GpuImageSurface? _surface;
  gpu.Texture? _msaaColorTex;
  gpu.Texture? _depthStencilTex;
  final List<gpu.Texture> _offscreenPool = <gpu.Texture>[];
  gpu.Texture? _blurScratchTex;
  gpu.Texture? _chunkAccumA;
  gpu.Texture? _chunkAccumB;
  gpu.Texture? _offscreenMsaa;
  gpu.Texture? _offscreenDs;
  int _surfaceW = 0;
  int _surfaceH = 0;
  double _lastRenderedFrame = double.nan;
  int _lastRenderedWidth = 0;
  int _lastRenderedHeight = 0;
  int _lastRenderedRevision = -1;
  int _stateRevision = 0;

  // Per-pass binding dedup & offscreen pool cursor (reset each pass/frame).
  int _boundPipelineTag = 0;
  int _boundSlot0Tag = 0;
  int _boundTexTag = 0;
  int _boundBlendTag = 0;
  int _boundStencilTag = 0;
  int _offscreenPoolCursor = 0;

  // Reusable uniform byte scratch (zero GC per frame): 10 vec4s (40 floats)
  // supporting up to 8 simultaneously blended clips (`clip0..clip7`).
  final Float32List _frameUniformScratch = Float32List(40);
  StateMachineRunner? _stateMachine;
  ViewModelRuntime? _viewModelRuntime;
  Object? _stateMachineDecodeError;
  bool _stateMachineInitialized = false;
  List<(int clipIdx, double frame, double weight)> _activeClips =
      const <(int, double, double)>[];

  /// Releases all GPU surfaces, offscreen/MSAA/depth-stencil textures,
  /// per-instance buffers, binding sets, and state machine references owned by
  /// this renderer. Safe to call multiple times.
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    if (kFlutterMemoryAllocationsEnabled) {
      FlutterMemoryAllocations.instance.dispatchObjectDisposed(object: this);
    }
    _surface = null;
    _surfaceW = 0;
    _surfaceH = 0;
    _lastRenderedFrame = double.nan;
    _lastRenderedWidth = 0;
    _lastRenderedHeight = 0;
    _lastRenderedRevision = -1;
    _msaaColorTex = null;
    _depthStencilTex = null;
    _offscreenPool.clear();
    _blurScratchTex = null;
    _chunkAccumA = null;
    _chunkAccumB = null;
    _offscreenMsaa = null;
    _offscreenDs = null;
    _nodeEvalSet = null;
    _instanceEvalSet = null;
    _morphEvalSet = null;
    _skinEvalSet = null;
    _hostBuffer = null;
    _nodeLocalsBuf = null;
    _instanceOutBuf = null;
    _dynamicMorphVertBuf = null;
    _cpuNodeLocals = null;
    _cpuInstanceOut = null;
    _cpuMorphVerts = null;
    _fillVertsView = null;
    _dynamicMorphView = null;
    _staticVertsView = null;
    _strokeVertsView = null;
    _imageVertsView = null;
    _fsCoverView = null;
    _instZeroView = null;
    _cmdIdxView0 = const <gpu.BufferView?>[];
    _cmdIdxView1 = const <gpu.BufferView?>[];
    _cmdInstView = const <gpu.BufferView?>[];
    _imageOverrideSets.clear();
    _hiddenImageIndices.clear();
    _stateMachine = null;
    _viewModelRuntime = null;
    _activeClips = const <(int, double, double)>[];
  }

  /// Error captured if decoding [VgpuData.stateMachineBytes] failed, or `null`
  /// if none occurred.
  Object? get stateMachineDecodeError {
    stateMachine;
    return _stateMachineDecodeError;
  }

  /// Optional live [ViewModelRuntime] decoded from `.vgpu` metadata, enabling
  /// ViewModel-gated state machine transitions on Flutter GPU.
  ViewModelRuntime? get viewModelRuntime {
    stateMachine;
    return _viewModelRuntime;
  }

  /// Optional interactive [StateMachineRunner] decoded from `.vgpu` metadata
  /// (`H-GPU-6`), enabling multi-clip GPU blending via `node_eval.comp` and
  /// `instance_eval.comp`.
  StateMachineRunner? get stateMachine {
    if (_isDisposed) return null;
    if (_stateMachineInitialized) return _stateMachine;
    _stateMachineInitialized = true;
    final Uint8List? smBytes = animation.data.stateMachineBytes;
    if (smBytes == null || smBytes.isEmpty) return null;
    try {
      final VectorAnimationData meta =
          const VectorAnimationsCodec().decode(smBytes);
      if (meta.viewModels.isNotEmpty) {
        _viewModelRuntime = ViewModelRuntime(meta);
      }
      if (meta.stateMachines.isNotEmpty) {
        final StateMachineData sm = meta.stateMachines.first;
        final int compIdx = sm.compositionIndex >= 0 &&
                sm.compositionIndex < meta.compositions.length
            ? sm.compositionIndex
            : meta.defaultCompositionIndex;
        _stateMachine = StateMachineRunner(
          meta,
          sm,
          stateMachineIndex: 0,
          vmRuntime: _viewModelRuntime,
          vmContext: _viewModelRuntime?.defaultInstanceForComposition(compIdx),
        );
      }
    } catch (error, stackTrace) {
      _stateMachineDecodeError = error;
      _stateMachine = null;
      _viewModelRuntime = null;
      dev.log(
        'Failed to decode VGPU stateMachineBytes: $error',
        name: 'vector_animations_gpu',
        error: error,
        stackTrace: stackTrace,
      );
      onStateMachineDecodeError?.call(error, stackTrace);
    }
    return _stateMachine;
  }

  /// Advances the interactive state machine by [dtSeconds] and updates the
  /// active clip blend slots uploaded to GPU compute shaders (`H-GPU-6`).
  List<(int clipIdx, double frame, double weight)> advanceStateMachine(
    double dtSeconds,
  ) {
    final StateMachineRunner? sm = stateMachine;
    if (sm == null) return const <(int, double, double)>[];
    _activeClips = sm.advance(dtSeconds);
    _viewModelRuntime?.consumeTriggers();
    _stateRevision++;
    return _activeClips;
  }

  /// Explicitly sets up to 8 active `(clipIndex, frame, weight)` blend tuples
  /// for GPU multi-clip evaluation (`H-GPU-6`). Pass empty to revert to single-clip.
  void setActiveClips(List<(int clipIdx, double frame, double weight)> clips) {
    _activeClips = clips;
    _stateRevision++;
  }

  final Float32List _blitUniformScratch = Float32List(24);
  final Float32List _strokeUniformScratch = Float32List(12);
  final Float32List _dashClipScratch = Float32List(8);
  final Map<int, gpu.BindingSet> _imageOverrideSets = <int, gpu.BindingSet>{};
  final Set<int> _hiddenImageIndices = <int>{};

  /// Dynamically replaces the GPU texture for embedded image [imageIndex]
  /// from raw RGBA8888 pixel bytes (`width * height * 4` bytes).
  void setImageRgba(int imageIndex, Uint8List rgba, int width, int height) {
    final gpu.Texture tex = animation.pipelines.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      width,
      height,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableShaderReadUsage: true,
    )..overwrite(ByteData.sublistView(rgba, 0, width * height * 4));
    setImageTexture(imageIndex, tex);
  }

  /// Dynamically replaces the GPU texture for embedded image [imageIndex]
  /// (pass `null` to restore the compiled texture).
  void setImageTexture(int imageIndex, gpu.Texture? texture) {
    if (texture == null) {
      _imageOverrideSets.remove(imageIndex);
    } else {
      final gpu.GpuContext ctx = animation.pipelines.gpuContext;
      _imageOverrideSets[imageIndex] = ctx.createBindingSet(
        textures: <gpu.UniformSlot, gpu.TextureBinding>{
          animation.pipelines.imagePipeline.fragmentShader
              .getUniformSlot('img_tex'): gpu.TextureBinding(
            texture,
            sampler: FlutterGpuPipelineCache.linearClampSampler,
          ),
        },
      );
    }
    _stateRevision++;
  }

  /// Dynamically hides or shows embedded image sprites by [imageIndex].
  void setHidden(int imageIndex, bool hidden) {
    if (hidden) {
      _hiddenImageIndices.add(imageIndex);
    } else {
      _hiddenImageIndices.remove(imageIndex);
    }
    _stateRevision++;
  }

  /// Clears all runtime image and visibility overrides.
  void clearOverrides() {
    _imageOverrideSets.clear();
    _hiddenImageIndices.clear();
    _stateRevision++;
  }

  final ByteData _bitsScratch = ByteData(4);

  // Reusable stencil & blend configurations
  static gpu.ColorBlendEquation _blendEq(
    gpu.BlendFactor srcColor,
    gpu.BlendFactor dstColor, [
    gpu.BlendFactor srcAlpha = gpu.BlendFactor.one,
    gpu.BlendFactor dstAlpha = gpu.BlendFactor.oneMinusSourceAlpha,
  ]) =>
      gpu.ColorBlendEquation(
        colorBlendOperation: gpu.BlendOperation.add,
        sourceColorBlendFactor: srcColor,
        destinationColorBlendFactor: dstColor,
        alphaBlendOperation: gpu.BlendOperation.add,
        sourceAlphaBlendFactor: srcAlpha,
        destinationAlphaBlendFactor: dstAlpha,
      );

  static gpu.StencilConfig _stencilKeepOp(
    gpu.CompareFunction cmp,
    gpu.StencilOperation passOp,
    int readMask,
    int writeMask,
  ) =>
      gpu.StencilConfig(
        compareFunction: cmp,
        stencilFailureOperation: gpu.StencilOperation.keep,
        depthFailureOperation: gpu.StencilOperation.keep,
        depthStencilPassOperation: passOp,
        readMask: readMask,
        writeMask: writeMask,
      );

  static gpu.StencilConfig _stencilZeroMask(int writeMask) => gpu.StencilConfig(
        compareFunction: gpu.CompareFunction.always,
        stencilFailureOperation: gpu.StencilOperation.zero,
        depthFailureOperation: gpu.StencilOperation.zero,
        depthStencilPassOperation: gpu.StencilOperation.zero,
        readMask: 0x00,
        writeMask: writeMask,
      );

  static final gpu.ColorBlendEquation _noColorWriteBlend = _blendEq(
    gpu.BlendFactor.zero,
    gpu.BlendFactor.one,
    gpu.BlendFactor.zero,
    gpu.BlendFactor.one,
  );

  static final gpu.ColorBlendEquation _srcOverBlend = _blendEq(
    gpu.BlendFactor.one,
    gpu.BlendFactor.oneMinusSourceAlpha,
  );

  static final gpu.ColorBlendEquation _plusBlend = _blendEq(
    gpu.BlendFactor.one,
    gpu.BlendFactor.one,
    gpu.BlendFactor.one,
    gpu.BlendFactor.one,
  );

  static final gpu.ColorBlendEquation _multiplyBlend = _blendEq(
    gpu.BlendFactor.destinationColor,
    gpu.BlendFactor.oneMinusSourceAlpha,
  );

  static final gpu.ColorBlendEquation _screenBlend = _blendEq(
    gpu.BlendFactor.one,
    gpu.BlendFactor.oneMinusSourceColor,
  );

  static final gpu.ColorBlendEquation _dstInBlend = _blendEq(
    gpu.BlendFactor.zero,
    gpu.BlendFactor.sourceAlpha,
    gpu.BlendFactor.zero,
    gpu.BlendFactor.sourceAlpha,
  );

  static final gpu.ColorBlendEquation _dstOutBlend = _blendEq(
    gpu.BlendFactor.zero,
    gpu.BlendFactor.oneMinusSourceAlpha,
    gpu.BlendFactor.zero,
    gpu.BlendFactor.oneMinusSourceAlpha,
  );

  static final gpu.StencilConfig _stencilAlwaysKeep = _stencilKeepOp(
    gpu.CompareFunction.always,
    gpu.StencilOperation.keep,
    0x00,
    0x00,
  );

  static final gpu.StencilConfig _stencilFanEvenOddUnclipped = _stencilKeepOp(
    gpu.CompareFunction.always,
    gpu.StencilOperation.invert,
    0x00,
    0x01,
  );

  static final gpu.StencilConfig _stencilFanNonZeroFrontUnclipped =
      _stencilKeepOp(
    gpu.CompareFunction.always,
    gpu.StencilOperation.incrementWrap,
    0x00,
    0x3F,
  );

  static final gpu.StencilConfig _stencilFanNonZeroBackUnclipped =
      _stencilKeepOp(
    gpu.CompareFunction.always,
    gpu.StencilOperation.decrementWrap,
    0x00,
    0x3F,
  );

  static final gpu.StencilConfig _stencilCoverNonZero = _stencilKeepOp(
    gpu.CompareFunction.notEqual,
    gpu.StencilOperation.zero,
    0x3F,
    0x3F,
  );

  static final gpu.StencilConfig _stencilCoverEvenOdd = _stencilKeepOp(
    gpu.CompareFunction.notEqual,
    gpu.StencilOperation.zero,
    0x01,
    0x3F,
  );

  static final gpu.StencilConfig _stencilStrokeGuardClear =
      _stencilZeroMask(0x01);

  static final Map<int, gpu.StencilConfig> _directClipStencilCache =
      <int, gpu.StencilConfig>{};
  static final Map<int, gpu.StencilConfig> _fanEvenOddClipCache =
      <int, gpu.StencilConfig>{};
  static final Map<int, gpu.StencilConfig> _fanNzFrontClipCache =
      <int, gpu.StencilConfig>{};
  static final Map<int, gpu.StencilConfig> _fanNzBackClipCache =
      <int, gpu.StencilConfig>{};
  static final Map<int, gpu.StencilConfig> _strokeGuardClipCache =
      <int, gpu.StencilConfig>{};

  static gpu.StencilConfig _directClipStencil(int clipMask) =>
      _directClipStencilCache.putIfAbsent(
        clipMask,
        () => _stencilKeepOp(
          gpu.CompareFunction.equal,
          gpu.StencilOperation.keep,
          clipMask,
          0x00,
        ),
      );

  static gpu.StencilConfig _fanEvenOddStencil(int clipMask) => clipMask == 0
      ? _stencilFanEvenOddUnclipped
      : _fanEvenOddClipCache.putIfAbsent(
          clipMask,
          () => _stencilKeepOp(
            gpu.CompareFunction.equal,
            gpu.StencilOperation.invert,
            clipMask,
            0x01,
          ),
        );

  static gpu.StencilConfig _fanNzFrontStencil(int clipMask) => clipMask == 0
      ? _stencilFanNonZeroFrontUnclipped
      : _fanNzFrontClipCache.putIfAbsent(
          clipMask,
          () => _stencilKeepOp(
            gpu.CompareFunction.equal,
            gpu.StencilOperation.incrementWrap,
            clipMask,
            0x3F,
          ),
        );

  static gpu.StencilConfig _fanNzBackStencil(int clipMask) => clipMask == 0
      ? _stencilFanNonZeroBackUnclipped
      : _fanNzBackClipCache.putIfAbsent(
          clipMask,
          () => _stencilKeepOp(
            gpu.CompareFunction.equal,
            gpu.StencilOperation.decrementWrap,
            clipMask,
            0x3F,
          ),
        );

  static gpu.StencilConfig _strokeGuardStencil(int clipMask) =>
      _strokeGuardClipCache.putIfAbsent(
        clipMask,
        () => _stencilKeepOp(
          gpu.CompareFunction.equal,
          gpu.StencilOperation.invert,
          clipMask | 0x01,
          0x01,
        ),
      );

  void _buildComputeBindingSets() {
    final FlutterGpuPipelineCache p = animation.pipelines;
    final gpu.GpuContext ctx = p.gpuContext;

    gpu.BufferView whole(gpu.DeviceBuffer b) =>
        gpu.BufferView(b, offsetInBytes: 0, lengthInBytes: b.sizeInBytes);

    final gpu.Shader nodeShader = p.nodeEvalPipeline!.shader;
    _nodeEvalSet = ctx.createBindingSet(
      storageBuffers: <gpu.StorageBufferSlot, gpu.BufferView>{
        nodeShader.getStorageBufferSlot('TrackHeaders'):
            whole(animation._trackHeadersBuf!),
        nodeShader.getStorageBufferSlot('KeyframeFloats'):
            whole(animation._keyframeFloatsBuf!),
        nodeShader.getStorageBufferSlot('MotionSamples'):
            whole(animation._motionSamplesBuf!),
        nodeShader.getStorageBufferSlot('NodeStatics'):
            whole(animation._nodeStaticsBuf!),
        nodeShader.getStorageBufferSlot('NodeLocals'): whole(_nodeLocalsBuf!),
      },
    );

    final gpu.Shader instShader = p.instanceEvalPipeline!.shader;
    _instanceEvalSet = ctx.createBindingSet(
      storageBuffers: <gpu.StorageBufferSlot, gpu.BufferView>{
        instShader.getStorageBufferSlot('TrackHeaders'):
            whole(animation._trackHeadersBuf!),
        instShader.getStorageBufferSlot('KeyframeFloats'):
            whole(animation._keyframeFloatsBuf!),
        instShader.getStorageBufferSlot('NodeStatics'):
            whole(animation._nodeStaticsBuf!),
        instShader.getStorageBufferSlot('NodeLocals'): whole(_nodeLocalsBuf!),
        instShader.getStorageBufferSlot('DrawDefs'):
            whole(animation._drawDefsBuf!),
        instShader.getStorageBufferSlot('RepeaterDefs'):
            whole(animation._repeaterDefsBuf!),
        instShader.getStorageBufferSlot('InstanceOut'): whole(_instanceOutBuf!),
      },
    );

    if (animation.data.morphVertMap.isNotEmpty) {
      final gpu.Shader morphShader = p.morphEvalPipeline!.shader;
      _morphEvalSet = ctx.createBindingSet(
        storageBuffers: <gpu.StorageBufferSlot, gpu.BufferView>{
          morphShader.getStorageBufferSlot('TrackHeaders'):
              whole(animation._trackHeadersBuf!),
          morphShader.getStorageBufferSlot('KeyframeFloats'):
              whole(animation._keyframeFloatsBuf!),
          morphShader.getStorageBufferSlot('MorphGroups'):
              whole(animation._morphGroupsBuf!),
          morphShader.getStorageBufferSlot('MorphVertMap'):
              whole(animation._morphVertMapBuf!),
          morphShader.getStorageBufferSlot('MorphPoses'):
              whole(animation._morphPosesBuf!),
          morphShader.getStorageBufferSlot('DynamicVertices'):
              whole(_dynamicMorphVertBuf!),
          morphShader.getStorageBufferSlot('MorphClips'):
              whole(animation._morphClipEntriesBuf!),
        },
      );
    }

    if (animation.data.skinVertCount > 0 && p.skinEvalPipeline != null) {
      final gpu.Shader skinShader = p.skinEvalPipeline!.shader;
      _skinEvalSet = ctx.createBindingSet(
        storageBuffers: <gpu.StorageBufferSlot, gpu.BufferView>{
          skinShader.getStorageBufferSlot('NodeStatics'):
              whole(animation._nodeStaticsBuf!),
          skinShader.getStorageBufferSlot('NodeLocals'): whole(_nodeLocalsBuf!),
          skinShader.getStorageBufferSlot('SkinGroups'):
              whole(animation._skinGroupsBuf!),
          skinShader.getStorageBufferSlot('SkinTendons'):
              whole(animation._skinTendonsBuf!),
          skinShader.getStorageBufferSlot('SkinVertices'):
              whole(animation._skinVerticesBuf!),
          skinShader.getStorageBufferSlot('SkinVertMap'):
              whole(animation._skinVertMapBuf!),
          skinShader.getStorageBufferSlot('DynamicVertices'):
              whole(_dynamicMorphVertBuf!),
        },
      );
    }
  }

  static gpu.PixelFormat _resolveColorFormat(gpu.GpuContext ctx) {
    final gpu.PixelFormat fmt = ctx.defaultColorFormat;
    // On Apple wide-gamut displays (macOS/iOS), Impeller's swapchain format can
    // be kB10G10R10A10XR, which Flutter GPU maps to PixelFormat.unknown.
    return fmt != gpu.PixelFormat.unknown
        ? fmt
        : gpu.PixelFormat.r8g8b8a8UNormInt;
  }

  static gpu.PixelFormat _resolveDepthStencilFormat(gpu.GpuContext ctx) {
    final gpu.PixelFormat fmt = ctx.defaultDepthStencilFormat;
    return fmt != gpu.PixelFormat.unknown
        ? fmt
        : gpu.PixelFormat.d32FloatS8UInt;
  }

  void _ensureSurface(int width, int height) {
    if (_surface != null && _surfaceW == width && _surfaceH == height) {
      return;
    }
    final gpu.GpuContext ctx = animation.pipelines.gpuContext;
    final gpu.PixelFormat colorFormat = _resolveColorFormat(ctx);
    final gpu.PixelFormat dsFormat = _resolveDepthStencilFormat(ctx);
    if (_surface == null) {
      _surface = ctx.createImageSurface(width, height, format: colorFormat);
    } else {
      _surface!.resize(width, height);
    }
    _surfaceW = width;
    _surfaceH = height;
    _stateRevision++;

    final bool msaa = sampleCount == 4;

    // Because all offscreen passes (track mattes, blurs, tints) execute BEFORE
    // the single main RenderPass, the main pass NEVER splits and ALWAYS runs
    // in 4x MSAA deviceTransient tile memory!
    _msaaColorTex = msaa
        ? ctx.createTexture(
            gpu.StorageMode.deviceTransient,
            width,
            height,
            format: colorFormat,
            sampleCount: 4,
            enableRenderTargetUsage: true,
            enableShaderReadUsage: false,
          )
        : null;

    _depthStencilTex = ctx.createTexture(
      gpu.StorageMode.deviceTransient,
      width,
      height,
      format: dsFormat,
      sampleCount: msaa ? 4 : 1,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: false,
    );

    _offscreenPool.clear();
    _blurScratchTex = null;
    _chunkAccumA = null;
    _chunkAccumB = null;
    if (animation.hasOffscreenCommands) {
      _offscreenMsaa = msaa
          ? ctx.createTexture(
              gpu.StorageMode.deviceTransient,
              width,
              height,
              format: colorFormat,
              sampleCount: 4,
              enableRenderTargetUsage: true,
              enableShaderReadUsage: false,
            )
          : null;
      _offscreenDs = ctx.createTexture(
        gpu.StorageMode.deviceTransient,
        width,
        height,
        format: dsFormat,
        sampleCount: msaa ? 4 : 1,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: false,
      );
    }
  }

  gpu.Texture _ensureOffscreenPoolTex(int idx) {
    final gpu.GpuContext ctx = animation.pipelines.gpuContext;
    final gpu.PixelFormat colorFormat = _resolveColorFormat(ctx);
    while (_offscreenPool.length <= idx) {
      _offscreenPool.add(
        ctx.createTexture(
          gpu.StorageMode.devicePrivate,
          _surfaceW,
          _surfaceH,
          format: colorFormat,
          enableRenderTargetUsage: true,
          enableShaderReadUsage: true,
        ),
      );
    }
    return _offscreenPool[idx];
  }

  gpu.Texture _ensureBlurScratchTex() {
    if (_blurScratchTex != null) return _blurScratchTex!;
    final gpu.GpuContext ctx = animation.pipelines.gpuContext;
    final gpu.PixelFormat colorFormat = _resolveColorFormat(ctx);
    _blurScratchTex = ctx.createTexture(
      gpu.StorageMode.devicePrivate,
      _surfaceW,
      _surfaceH,
      format: colorFormat,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    return _blurScratchTex!;
  }

  gpu.Texture _ensureChunkAccumTex(bool isB) {
    final gpu.Texture? existing = isB ? _chunkAccumB : _chunkAccumA;
    if (existing != null) return existing;
    final gpu.GpuContext ctx = animation.pipelines.gpuContext;
    final gpu.PixelFormat colorFormat = _resolveColorFormat(ctx);
    final gpu.Texture tex = ctx.createTexture(
      gpu.StorageMode.devicePrivate,
      _surfaceW,
      _surfaceH,
      format: colorFormat,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    if (isB) {
      _chunkAccumB = tex;
    } else {
      _chunkAccumA = tex;
    }
    return tex;
  }

  ui.Image? _tryCachedFrame(double frame, int w, int h) {
    if (_surface == null ||
        _lastRenderedWidth != w ||
        _lastRenderedHeight != h ||
        _lastRenderedFrame != frame ||
        _lastRenderedRevision != _stateRevision) {
      return null;
    }
    return _surface!.currentImage;
  }

  /// Records GPU compute + render passes for [frame] into a `(width × height)`
  /// surface, submits the [gpu.CommandBuffer], and returns the presented
  /// [ui.Image] (ready for `canvas.drawImage`).
  ///
  /// When [onComplete] is provided, it is wired to `CommandBuffer.submit`.
  ui.Image? renderFrame(
    double frame,
    int width,
    int height, {
    void Function(bool success)? onComplete,
  }) {
    if (_isDisposed || animation.isDisposed || animation.pipelines.isDisposed) {
      onComplete?.call(false);
      return null;
    }
    final int w = math.max(1, width);
    final int h = math.max(1, height);
    final ui.Image? cached =
        onComplete == null ? _tryCachedFrame(frame, w, h) : null;
    if (cached != null) return cached;

    dev.Timeline.startSync('VGPU.renderFrame');
    _ensureSurface(w, h);
    _hostBuffer!.reset();

    final VgpuData d = animation.data;
    final _FrameViewport vp = _computeFrameViewport(d, w, h);
    final (double effectiveMainFrame, int morphDispatchCount) =
        _populateFrameUniforms(frame, vp);
    final gpu.CommandBuffer cb =
        animation.pipelines.gpuContext.createCommandBuffer();

    // 1. GPU compute evaluation pass (or CPU host-buffer fallback)
    if (_useCompute) {
      dev.Timeline.startSync('VGPU.computePass');
      _encodeComputePass(cb, morphDispatchCount);
      dev.Timeline.finishSync();
    } else {
      dev.Timeline.startSync('VGPU.cpuFallbackEval');
      _evaluateOnCpuAndUpload(d, effectiveMainFrame, vp);
      dev.Timeline.finishSync();
    }

    // 2. Hardware render pass (pre-pass offscreens + 4x MSAA main pass)
    dev.Timeline.startSync('VGPU.acquireNextFrame');
    final gpu.GpuSurfaceFrame surfaceFrame = _surface!.acquireNextFrame();
    dev.Timeline.finishSync();
    final _FrameRenderCtx rc = _FrameRenderCtx(
      cb: cb,
      frame: frame,
      width: w,
      height: h,
      scissor: vp.scissor,
      prebaked: animation.hasOffscreenCommands
          ? <int, (gpu.Texture, gpu.Texture)>{}
          : null,
    );

    if (!animation.hasOffscreenCommands) {
      _renderSingleMainPass(rc, surfaceFrame);
    } else if (animation.topLevelOffscreenCount > _kMaxSinglePassOffscreens ||
        animation.hasTopLevelProgBlend) {
      _renderChunkedOffscreens(rc, surfaceFrame);
    } else {
      _offscreenPoolCursor = 0;
      _prebakeOffscreenRange(rc, 0, d.commandCount);
      _renderSingleMainPass(rc, surfaceFrame);
    }

    dev.Timeline.startSync('VGPU.presentAndSubmit');
    surfaceFrame.present(cb);
    cb.submit(completionCallback: onComplete);
    dev.Timeline.finishSync();
    dev.Timeline.finishSync();
    _lastRenderedFrame = frame;
    _lastRenderedWidth = w;
    _lastRenderedHeight = h;
    _lastRenderedRevision = _stateRevision;
    return _surface!.currentImage;
  }

  /// Renders a frame and awaits full GPU command buffer completion (useful for
  /// deterministic RMS tests and end-to-end GPU raster benchmarks).
  Future<ui.Image?> renderFrameAsync(
    double frame,
    int width,
    int height,
  ) {
    if (_isDisposed || animation.isDisposed || animation.pipelines.isDisposed) {
      return Future<ui.Image?>.value(null);
    }
    final Completer<ui.Image?> completer = Completer<ui.Image?>();
    ui.Image? img;
    img = renderFrame(
      frame,
      width,
      height,
      onComplete: (bool ok) {
        if (!completer.isCompleted) {
          if (!ok) img?.dispose();
          completer.complete(ok ? img : null);
        }
      },
    );
    return completer.future;
  }

  void _writeBlitColorUniforms(int c0, int c1, int colorMatrixOffset) {
    final Float32List kf = animation.data.keyframeFloats;
    if (colorMatrixOffset >= 0 && colorMatrixOffset + 20 <= kf.length) {
      // Unpack 4x5 row-major matrix (biases already normalized to [0..1])
      // into color0/color1/cmRow2/cmRow3 + cmBias.
      for (int row = 0; row < 4; row++) {
        final int src = colorMatrixOffset + row * 5;
        final int dst = 4 + row * 4;
        _blitUniformScratch[dst + 0] = kf[src + 0];
        _blitUniformScratch[dst + 1] = kf[src + 1];
        _blitUniformScratch[dst + 2] = kf[src + 2];
        _blitUniformScratch[dst + 3] = kf[src + 3];
        _blitUniformScratch[20 + row] = kf[src + 4];
      }
      return;
    }
    _blitUniformScratch[4] = ((c0 >>> 16) & 0xFF) / 255.0;
    _blitUniformScratch[5] = ((c0 >>> 8) & 0xFF) / 255.0;
    _blitUniformScratch[6] = (c0 & 0xFF) / 255.0;
    _blitUniformScratch[7] = ((c0 >>> 24) & 0xFF) / 255.0;
    _blitUniformScratch[8] = ((c1 >>> 16) & 0xFF) / 255.0;
    _blitUniformScratch[9] = ((c1 >>> 8) & 0xFF) / 255.0;
    _blitUniformScratch[10] = (c1 & 0xFF) / 255.0;
    _blitUniformScratch[11] = ((c1 >>> 24) & 0xFF) / 255.0;
    _blitUniformScratch.fillRange(12, 24, 0.0);
  }

  void _drawBlitQuad(
    gpu.RenderPass rp, {
    required gpu.Texture srcTex,
    required gpu.Texture matteTex,
    required double mode,
    required double alphaOrSigma,
    required double dirX,
    required double dirY,
    required int c0,
    required int c1,
    required int blendIdx,
    required int clipMask,
    int colorMatrixOffset = -1,
  }) {
    final FlutterGpuPipelineCache p = animation.pipelines;
    rp.bindPipeline(p.blitPipeline);
    rp.bindVertexBuffer(p.fullscreenQuadView, slot: 0);
    final bool invalidMatrix = mode == 10.0 &&
        (colorMatrixOffset < 0 ||
            colorMatrixOffset + 20 > animation.data.keyframeFloats.length);
    _blitUniformScratch[0] = invalidMatrix ? 0.0 : mode;
    _blitUniformScratch[1] = alphaOrSigma;
    _blitUniformScratch[2] = dirX;
    _blitUniformScratch[3] = dirY;
    _writeBlitColorUniforms(c0, c1, invalidMatrix ? -1 : colorMatrixOffset);

    rp.bindUniform(
      p.blitParamsSlot,
      _hostBuffer!.emplace(_blitUniformScratch.buffer.asByteData()),
    );
    rp.bindTexture(
      p.blitSrcTexSlot,
      srcTex,
      sampler: FlutterGpuPipelineCache.linearClampSampler,
    );
    rp.bindTexture(
      p.blitMatteTexSlot,
      matteTex,
      sampler: FlutterGpuPipelineCache.linearClampSampler,
    );
    rp.setColorBlendEnable(true);
    rp.setColorBlendEquation(_blendEquationFor(blendIdx));
    if (clipMask == 0) {
      rp.setStencilConfig(_stencilAlwaysKeep);
    } else {
      rp.setStencilReference(clipMask);
      rp.setStencilConfig(_directClipStencil(clipMask));
    }
    rp.draw(6);
  }

  double _i2f(int bits) {
    _bitsScratch.setInt32(0, bits, Endian.little);
    return _bitsScratch.getFloat32(0, Endian.little);
  }

  int _f2i(double value) {
    _bitsScratch.setFloat32(0, value, Endian.little);
    return _bitsScratch.getInt32(0, Endian.little);
  }

  int _f2u(double value) {
    _bitsScratch.setFloat32(0, value, Endian.little);
    return _bitsScratch.getUint32(0, Endian.little);
  }

  double _u2f(int bits) {
    _bitsScratch.setUint32(0, bits & 0xFFFFFFFF, Endian.little);
    return _bitsScratch.getFloat32(0, Endian.little);
  }

  static gpu.ColorBlendEquation _blendEquationFor(int blendIdx) {
    if (blendIdx < 0 || blendIdx >= CodecBlendMode.values.length) {
      return _srcOverBlend;
    }
    return switch (CodecBlendMode.values[blendIdx]) {
      CodecBlendMode.plus => _plusBlend,
      CodecBlendMode.multiply => _multiplyBlend,
      CodecBlendMode.screen => _screenBlend,
      CodecBlendMode.dstIn => _dstInBlend,
      CodecBlendMode.dstOut => _dstOutBlend,
      _ => _srcOverBlend,
    };
  }
}
