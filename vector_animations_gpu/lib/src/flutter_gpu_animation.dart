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
    final FlutterGpuPipelineCache cache =
        pipelines ?? await FlutterGpuPipelineCache.load();
    final VgpuData data = VgpuCodec.decode(bytes);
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
    final List<String> warnings = <String>[];

    gpu.DeviceBuffer uploadOrDummy(TypedData list) {
      if (list.lengthInBytes == 0) {
        return pipelines.dummyStorageBuffer;
      }
      return ctx.createDeviceBufferWithCopy(
        ByteData.sublistView(list),
      );
    }

    // Upload gradient LUT texture (256 × gradLutRows)
    final gpu.Texture gradLutTex;
    final gpu.BindingSet fillLutSet;
    final gpu.BindingSet strokeLutSet;
    if (data.gradLutRows > 0 &&
        data.gradLutRgba.length >= 256 * data.gradLutRows * 4) {
      gradLutTex = ctx.createTexture(
        gpu.StorageMode.hostVisible,
        256,
        data.gradLutRows,
        format: gpu.PixelFormat.r8g8b8a8UNormInt,
        enableShaderReadUsage: true,
      )..overwrite(ByteData.sublistView(data.gradLutRgba));
      fillLutSet = ctx.createBindingSet(
        textures: <gpu.UniformSlot, gpu.TextureBinding>{
          pipelines.fillPipeline.fragmentShader.getUniformSlot('grad_lut'):
              gpu.TextureBinding(
            gradLutTex,
            sampler: FlutterGpuPipelineCache.linearClampSampler,
          ),
        },
      );
      strokeLutSet = ctx.createBindingSet(
        textures: <gpu.UniformSlot, gpu.TextureBinding>{
          pipelines.strokePipeline.fragmentShader.getUniformSlot('grad_lut'):
              gpu.TextureBinding(
            gradLutTex,
            sampler: FlutterGpuPipelineCache.linearClampSampler,
          ),
        },
      );
    } else {
      gradLutTex = pipelines.dummyTexture;
      fillLutSet = pipelines.dummyFillLutBindingSet;
      strokeLutSet = pipelines.dummyStrokeLutBindingSet;
    }

    // Decode embedded raster images into GPU textures
    final List<gpu.Texture> imgTextures = <gpu.Texture>[];
    final List<gpu.BindingSet> imgSets = <gpu.BindingSet>[];
    for (int imgIdx = 0; imgIdx < data.images.length; imgIdx++) {
      final VgpuImageAsset asset = data.images[imgIdx];
      gpu.Texture tex = pipelines.dummyTexture;
      try {
        if (asset.format == CodecImageFormat.rgba8888 &&
            asset.width > 0 &&
            asset.height > 0 &&
            asset.bytes.length >= asset.width * asset.height * 4) {
          tex = ctx.createTexture(
            gpu.StorageMode.hostVisible,
            asset.width,
            asset.height,
            format: gpu.PixelFormat.r8g8b8a8UNormInt,
            enableShaderReadUsage: true,
          )..overwrite(
              ByteData.sublistView(
                asset.bytes,
                0,
                asset.width * asset.height * 4,
              ),
            );
        } else if (asset.bytes.isNotEmpty) {
          final ui.Codec codec = await ui.instantiateImageCodec(asset.bytes);
          try {
            final ui.FrameInfo frameInfo = await codec.getNextFrame();
            final ui.Image uiImg = frameInfo.image;
            try {
              final ByteData? rgba =
                  await uiImg.toByteData(format: ui.ImageByteFormat.rawRgba);
              if (rgba != null) {
                tex = ctx.createTexture(
                  gpu.StorageMode.hostVisible,
                  uiImg.width,
                  uiImg.height,
                  format: gpu.PixelFormat.r8g8b8a8UNormInt,
                  enableShaderReadUsage: true,
                )..overwrite(rgba);
              } else {
                final StateError err = StateError(
                  'Embedded VGPU image #$imgIdx produced null rawRgba ByteData.',
                );
                warnings.add(err.message);
                dev.log(
                  err.message,
                  name: 'vector_animations_gpu',
                  error: err,
                );
                onImageDecodeError?.call(imgIdx, err, StackTrace.current);
              }
            } finally {
              uiImg.dispose();
            }
          } finally {
            codec.dispose();
          }
        }
      } catch (error, stackTrace) {
        final String msg =
            'Failed to decode embedded VGPU image #$imgIdx (${asset.format.name}): $error';
        warnings.add(msg);
        dev.log(
          msg,
          name: 'vector_animations_gpu',
          error: error,
          stackTrace: stackTrace,
        );
        onImageDecodeError?.call(imgIdx, error, stackTrace);
        tex = pipelines.dummyTexture;
      }
      imgTextures.add(tex);
      imgSets.add(
        ctx.createBindingSet(
          textures: <gpu.UniformSlot, gpu.TextureBinding>{
            pipelines.imagePipeline.fragmentShader.getUniformSlot('img_tex'):
                gpu.TextureBinding(
              tex,
              sampler: FlutterGpuPipelineCache.linearClampSampler,
            ),
          },
        ),
      );
    }

    bool hasOffscreen = false;
    int topLevelOffscreens = 0;
    int offDepth = 0;
    for (int i = 0; i < data.commandCount; i++) {
      final int off = i * kVgpuCommandStride;
      final int op = data.commands[off];
      if (op == VgpuCmdOp.beginOffscreen) {
        hasOffscreen = true;
        if (data.commands[off + 1] == 0) {
          if (offDepth == 0) topLevelOffscreens++;
          offDepth++;
        }
      } else if (op == VgpuCmdOp.compositeOffscreen) {
        hasOffscreen = true;
        final int blitMode = data.commands[off + 3];
        final bool isMultiStageEffect = offDepth == 1 &&
            blitMode >= 5 &&
            i + 1 < data.commandCount &&
            data.commands[(i + 1) * kVgpuCommandStride] ==
                VgpuCmdOp.compositeOffscreen;
        if (!isMultiStageEffect && offDepth > 0) {
          offDepth--;
        }
      }
    }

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
      morphPosesBuf: uploadOrDummy(data.morphPoses),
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
      imageTextures: imgTextures,
      imageBindingSets: imgSets,
      hasOffscreenCommands: hasOffscreen,
      topLevelOffscreenCount: topLevelOffscreens,
      fullscreenCoverVertsBuf: fsCoverBuf,
      loadWarnings: warnings,
    );
  }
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
          _cmdIdxView1[ci] =
              idxView(animation._fillIndicesBuf!, cmds[off + 3], cmds[off + 4]);
          if (cmds[off + 6] == 1) {
            _cmdInstView[ci] = instView(cmds[off + 5], 1);
          }
        case VgpuCmdOp.drawStroke:
          _cmdIdxView0[ci] = idxView(
              animation._strokeIndicesBuf!, cmds[off + 1], cmds[off + 2]);
          if (cmds[off + 7] == 0) {
            _cmdInstView[ci] = instView(cmds[off + 3], cmds[off + 4]);
          } else {
            _cmdIdxView1[ci] = idxView(
                animation._fillIndicesBuf!, cmds[off + 8], cmds[off + 9]);
            if (cmds[off + 4] == 1) {
              _cmdInstView[ci] = instView(cmds[off + 3], 1);
            }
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
    if (!_stateMachineInitialized) {
      _stateMachineInitialized = true;
      final Uint8List? smBytes = animation.data.stateMachineBytes;
      if (smBytes != null && smBytes.isNotEmpty) {
        try {
          final VectorAnimationData meta =
              const VectorAnimationsCodec().decode(smBytes);
          if (meta.viewModels.isNotEmpty) {
            _viewModelRuntime = ViewModelRuntime(meta);
          }
          if (meta.stateMachines.isNotEmpty) {
            final StateMachineData sm = meta.stateMachines.first;
            final int compIdx = (sm.compositionIndex >= 0 &&
                    sm.compositionIndex < meta.compositions.length)
                ? sm.compositionIndex
                : meta.defaultCompositionIndex;
            _stateMachine = StateMachineRunner(
              meta,
              sm,
              stateMachineIndex: 0,
              vmRuntime: _viewModelRuntime,
              vmContext:
                  _viewModelRuntime?.defaultInstanceForComposition(compIdx),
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
      }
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
    return _activeClips;
  }

  /// Explicitly sets up to 8 active `(clipIndex, frame, weight)` blend tuples
  /// for GPU multi-clip evaluation (`H-GPU-6`). Pass empty to revert to single-clip.
  void setActiveClips(List<(int clipIdx, double frame, double weight)> clips) {
    _activeClips = clips;
  }

  final Float32List _blitUniformScratch = Float32List(12);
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
  }

  /// Dynamically hides or shows embedded image sprites by [imageIndex].
  void setHidden(int imageIndex, bool hidden) {
    if (hidden) {
      _hiddenImageIndices.add(imageIndex);
    } else {
      _hiddenImageIndices.remove(imageIndex);
    }
  }

  /// Clears all runtime image and visibility overrides.
  void clearOverrides() {
    _imageOverrideSets.clear();
    _hiddenImageIndices.clear();
  }

  final ByteData _bitsScratch = ByteData(4);

  // Reusable stencil & blend configurations
  static final gpu.ColorBlendEquation _noColorWriteBlend =
      gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: gpu.BlendFactor.zero,
    destinationColorBlendFactor: gpu.BlendFactor.one,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: gpu.BlendFactor.zero,
    destinationAlphaBlendFactor: gpu.BlendFactor.one,
  );

  static final gpu.ColorBlendEquation _srcOverBlend = gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: gpu.BlendFactor.one,
    destinationColorBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: gpu.BlendFactor.one,
    destinationAlphaBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
  );

  static final gpu.ColorBlendEquation _plusBlend = gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: gpu.BlendFactor.one,
    destinationColorBlendFactor: gpu.BlendFactor.one,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: gpu.BlendFactor.one,
    destinationAlphaBlendFactor: gpu.BlendFactor.one,
  );

  static final gpu.ColorBlendEquation _multiplyBlend = gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: gpu.BlendFactor.destinationColor,
    destinationColorBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: gpu.BlendFactor.one,
    destinationAlphaBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
  );

  static final gpu.ColorBlendEquation _screenBlend = gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: gpu.BlendFactor.one,
    destinationColorBlendFactor: gpu.BlendFactor.oneMinusSourceColor,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: gpu.BlendFactor.one,
    destinationAlphaBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
  );

  static final gpu.ColorBlendEquation _dstInBlend = gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: gpu.BlendFactor.zero,
    destinationColorBlendFactor: gpu.BlendFactor.sourceAlpha,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: gpu.BlendFactor.zero,
    destinationAlphaBlendFactor: gpu.BlendFactor.sourceAlpha,
  );

  static final gpu.ColorBlendEquation _dstOutBlend = gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: gpu.BlendFactor.zero,
    destinationColorBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: gpu.BlendFactor.zero,
    destinationAlphaBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
  );

  static final gpu.StencilConfig _stencilAlwaysKeep = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.always,
    stencilFailureOperation: gpu.StencilOperation.keep,
    depthFailureOperation: gpu.StencilOperation.keep,
    depthStencilPassOperation: gpu.StencilOperation.keep,
    readMask: 0x00,
    writeMask: 0x00,
  );

  static final gpu.StencilConfig _stencilFanEvenOddUnclipped =
      gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.always,
    stencilFailureOperation: gpu.StencilOperation.keep,
    depthFailureOperation: gpu.StencilOperation.keep,
    depthStencilPassOperation: gpu.StencilOperation.invert,
    readMask: 0x00,
    writeMask: 0x01,
  );

  static final gpu.StencilConfig _stencilFanNonZeroFrontUnclipped =
      gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.always,
    stencilFailureOperation: gpu.StencilOperation.keep,
    depthFailureOperation: gpu.StencilOperation.keep,
    depthStencilPassOperation: gpu.StencilOperation.incrementWrap,
    readMask: 0x00,
    writeMask: 0x3F,
  );

  static final gpu.StencilConfig _stencilFanNonZeroBackUnclipped =
      gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.always,
    stencilFailureOperation: gpu.StencilOperation.keep,
    depthFailureOperation: gpu.StencilOperation.keep,
    depthStencilPassOperation: gpu.StencilOperation.decrementWrap,
    readMask: 0x00,
    writeMask: 0x3F,
  );

  static final gpu.StencilConfig _stencilCoverNonZero = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.notEqual,
    stencilFailureOperation: gpu.StencilOperation.keep,
    depthFailureOperation: gpu.StencilOperation.keep,
    depthStencilPassOperation: gpu.StencilOperation.zero,
    readMask: 0x3F,
    writeMask: 0x3F,
  );

  static final gpu.StencilConfig _stencilCoverEvenOdd = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.notEqual,
    stencilFailureOperation: gpu.StencilOperation.keep,
    depthFailureOperation: gpu.StencilOperation.keep,
    depthStencilPassOperation: gpu.StencilOperation.zero,
    readMask: 0x01,
    writeMask: 0x3F,
  );

  static final gpu.StencilConfig _stencilStrokeGuardClear = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.always,
    stencilFailureOperation: gpu.StencilOperation.zero,
    depthFailureOperation: gpu.StencilOperation.zero,
    depthStencilPassOperation: gpu.StencilOperation.zero,
    readMask: 0x00,
    writeMask: 0x01,
  );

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
        () => gpu.StencilConfig(
          compareFunction: gpu.CompareFunction.equal,
          stencilFailureOperation: gpu.StencilOperation.keep,
          depthFailureOperation: gpu.StencilOperation.keep,
          depthStencilPassOperation: gpu.StencilOperation.keep,
          readMask: clipMask,
          writeMask: 0x00,
        ),
      );

  static gpu.StencilConfig _fanEvenOddStencil(int clipMask) => clipMask == 0
      ? _stencilFanEvenOddUnclipped
      : _fanEvenOddClipCache.putIfAbsent(
          clipMask,
          () => gpu.StencilConfig(
            compareFunction: gpu.CompareFunction.equal,
            stencilFailureOperation: gpu.StencilOperation.keep,
            depthFailureOperation: gpu.StencilOperation.keep,
            depthStencilPassOperation: gpu.StencilOperation.invert,
            readMask: clipMask,
            writeMask: 0x01,
          ),
        );

  static gpu.StencilConfig _fanNzFrontStencil(int clipMask) => clipMask == 0
      ? _stencilFanNonZeroFrontUnclipped
      : _fanNzFrontClipCache.putIfAbsent(
          clipMask,
          () => gpu.StencilConfig(
            compareFunction: gpu.CompareFunction.equal,
            stencilFailureOperation: gpu.StencilOperation.keep,
            depthFailureOperation: gpu.StencilOperation.keep,
            depthStencilPassOperation: gpu.StencilOperation.incrementWrap,
            readMask: clipMask,
            writeMask: 0x3F,
          ),
        );

  static gpu.StencilConfig _fanNzBackStencil(int clipMask) => clipMask == 0
      ? _stencilFanNonZeroBackUnclipped
      : _fanNzBackClipCache.putIfAbsent(
          clipMask,
          () => gpu.StencilConfig(
            compareFunction: gpu.CompareFunction.equal,
            stencilFailureOperation: gpu.StencilOperation.keep,
            depthFailureOperation: gpu.StencilOperation.keep,
            depthStencilPassOperation: gpu.StencilOperation.decrementWrap,
            readMask: clipMask,
            writeMask: 0x3F,
          ),
        );

  static gpu.StencilConfig _strokeGuardStencil(int clipMask) =>
      _strokeGuardClipCache.putIfAbsent(
        clipMask,
        () => gpu.StencilConfig(
          compareFunction: gpu.CompareFunction.equal,
          stencilFailureOperation: gpu.StencilOperation.keep,
          depthFailureOperation: gpu.StencilOperation.keep,
          depthStencilPassOperation: gpu.StencilOperation.invert,
          readMask: clipMask | 0x01,
          writeMask: 0x01,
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
    dev.Timeline.startSync('VGPU.renderFrame');
    final int w = math.max(1, width);
    final int h = math.max(1, height);
    _ensureSurface(w, h);
    _hostBuffer!.reset();

    final VgpuData d = animation.data;
    final FlutterGpuPipelineCache p = animation.pipelines;
    final gpu.GpuContext ctx = p.gpuContext;

    // BoxFit.contain viewport transform (design space -> OpenGL/Impeller NDC: +Y up)
    final double srcW = d.width > 0 ? d.width : w.toDouble();
    final double srcH = d.height > 0 ? d.height : h.toDouble();
    final double fitScale = math.min(w / srcW, h / srcH);
    final double padX = (w - srcW * fitScale) * 0.5;
    final double padY = (h - srcH * fitScale) * 0.5;
    final double scaleX = (2.0 * fitScale) / w;
    final double scaleY = -(2.0 * fitScale) / h;
    final double offsetX = (2.0 * padX) / w - 1.0;
    final double offsetY = 1.0 - (2.0 * padY) / h;

    final int scX = padX.floor().clamp(0, w);
    final int scY = padY.floor().clamp(0, h);
    final int scW = (srcW * fitScale).ceil().clamp(0, w - scX);
    final int scH = (srcH * fitScale).ceil().clamp(0, h - scY);
    final gpu.Scissor artboardScissor = d.clipToBounds
        ? gpu.Scissor(x: scX, y: scY, width: scW, height: scH)
        : gpu.Scissor(x: 0, y: 0, width: w, height: h);

    final double effectiveMainFrame =
        _activeClips.isNotEmpty ? _activeClips.last.$2 : frame;
    _frameUniformScratch[0] = scaleX;
    _frameUniformScratch[1] = scaleY;
    _frameUniformScratch[2] = offsetX;
    _frameUniformScratch[3] = offsetY;
    _frameUniformScratch[4] = effectiveMainFrame;
    _frameUniformScratch[5] = d.nodeCount.toDouble();
    _frameUniformScratch[6] = d.instanceCount.toDouble();
    final int morphDispatchCount = d.morphVertMap.length ~/ 2;
    _frameUniformScratch[7] = morphDispatchCount.toDouble();
    for (int i = 8; i < 40; i++) {
      _frameUniformScratch[i] = 0.0;
    }
    if (d.clipCount > 1 && _activeClips.isNotEmpty) {
      final int nClips = math.min(_activeClips.length, 8);
      for (int i = 0; i < nClips; i++) {
        final (int cIdx, double cFrame, double cWeight) = _activeClips[i];
        _frameUniformScratch[8 + i * 4 + 0] =
            cIdx.clamp(0, d.clipCount - 1).toDouble();
        _frameUniformScratch[8 + i * 4 + 1] = cFrame;
        _frameUniformScratch[8 + i * 4 + 2] = cWeight;
      }
      _frameUniformScratch[11] = d.clipCount.toDouble();
      _frameUniformScratch[15] = d.clipTrackStride.toDouble();
    }
    _frameUniformScratch[19] = d.skinVertCount.toDouble();

    final gpu.CommandBuffer cb = ctx.createCommandBuffer();

    // -------------------------------------------------------------------------
    // 1. GPU COMPUTE EVALUATION PASS (OR CPU HOST-BUFFER FALLBACK)
    // -------------------------------------------------------------------------
    if (_useCompute) {
      dev.Timeline.startSync('VGPU.computePass');
      final gpu.BufferView frameUbo = _hostBuffer!.emplace(
        _frameUniformScratch.buffer.asByteData(),
      );
      final gpu.ComputePass cp = cb.createComputePass();
      if (d.nodeCount > 0) {
        cp.bindPipeline(p.nodeEvalPipeline!);
        cp.bindSet(_nodeEvalSet!);
        cp.bindUniform(p.nodeEvalFrameSlot!, frameUbo);
        cp.dispatch((d.nodeCount + 63) >> 6);
      }
      if (d.instanceCount > 0) {
        cp.bindPipeline(p.instanceEvalPipeline!);
        cp.bindSet(_instanceEvalSet!);
        cp.bindUniform(p.instanceEvalFrameSlot!, frameUbo);
        cp.dispatch((d.instanceCount + 63) >> 6);
      }
      if (morphDispatchCount > 0 && _morphEvalSet != null) {
        cp.bindPipeline(p.morphEvalPipeline!);
        cp.bindSet(_morphEvalSet!);
        cp.bindUniform(p.morphEvalFrameSlot!, frameUbo);
        cp.dispatch((morphDispatchCount + 63) >> 6);
      }
      if (d.skinVertCount > 0 && _skinEvalSet != null) {
        cp.bindPipeline(p.skinEvalPipeline!);
        cp.bindSet(_skinEvalSet!);
        cp.bindUniform(p.skinEvalFrameSlot!, frameUbo);
        cp.dispatch((d.skinVertCount + 63) >> 6);
      }
      cp.end();
      dev.Timeline.finishSync();
    } else {
      dev.Timeline.startSync('VGPU.cpuFallbackEval');
      _evaluateOnCpuAndUpload(
        d,
        effectiveMainFrame,
        scaleX,
        scaleY,
        offsetX,
        offsetY,
      );
      dev.Timeline.finishSync();
    }

    // -------------------------------------------------------------------------
    // 2. HARDWARE RENDER PASS (PRE-PASS OFFSCREENS + SINGLE 4x MSAA MAIN PASS)
    // -------------------------------------------------------------------------
    dev.Timeline.startSync('VGPU.acquireNextFrame');
    final gpu.GpuSurfaceFrame surfaceFrame = _surface!.acquireNextFrame();
    dev.Timeline.finishSync();
    final bool msaa = sampleCount == 4;

    gpu.RenderPass openPassForTarget({
      required gpu.Texture resolveTex,
      required gpu.Texture? msaaTex,
      required gpu.Texture dsTex,
      gpu.LoadAction colorLoadAction = gpu.LoadAction.clear,
    }) {
      final gpu.ColorAttachment colorAtt = msaa && msaaTex != null
          ? gpu.ColorAttachment(
              texture: msaaTex,
              resolveTexture: resolveTex,
              loadAction: gpu.LoadAction.clear,
              storeAction: gpu.StoreAction.multisampleResolve,
            )
          : gpu.ColorAttachment(
              texture: resolveTex,
              loadAction: colorLoadAction,
              storeAction: gpu.StoreAction.store,
            );
      // NOTE: Impeller's Vulkan backend uses depthLoadAction for the combined
      // depth-stencil attachment clear op, so BOTH depthLoadAction and
      // stencilLoadAction MUST be LoadAction.clear!
      final gpu.DepthStencilAttachment dsAtt = gpu.DepthStencilAttachment(
        texture: dsTex,
        depthLoadAction: gpu.LoadAction.clear,
        depthStoreAction: gpu.StoreAction.dontCare,
        stencilLoadAction: gpu.LoadAction.clear,
        stencilStoreAction: gpu.StoreAction.dontCare,
        stencilClearValue: 0,
      );
      final gpu.RenderPass rp = cb.createRenderPass(
        gpu.RenderTarget.singleColor(colorAtt, depthStencilAttachment: dsAtt),
      );
      rp.setScissor(artboardScissor);
      rp.setCullMode(gpu.CullMode.none);
      rp.setWindingOrder(gpu.WindingOrder.clockwise);
      rp.setPrimitiveType(gpu.PrimitiveType.triangle);
      rp.setColorBlendEnable(true);
      rp.setColorBlendEquation(_srcOverBlend);
      rp.setStencilConfig(_stencilAlwaysKeep);
      return rp;
    }

    // Reusable full-buffer views (pre-cached in constructor)
    final gpu.BufferView fillVertsView = _fillVertsView!;
    final gpu.BufferView dynamicMorphView = _dynamicMorphView!;
    final gpu.BufferView staticVertsView = _staticVertsView!;
    final gpu.BufferView strokeVertsView = _strokeVertsView!;
    final gpu.BufferView imageVertsView = _imageVertsView!;
    final gpu.BufferView fsCoverView = _fsCoverView!;
    final gpu.BufferView instZeroView = _instZeroView!;

    gpu.BufferView instanceView(int instOffset, int instCount) =>
        gpu.BufferView(
          _instanceOutBuf!,
          offsetInBytes: instOffset * 96,
          lengthInBytes: instCount * 96,
        );

    gpu.BufferView indexView(gpu.DeviceBuffer buf, int idxOff, int idxCnt) =>
        gpu.BufferView(
          buf,
          offsetInBytes: idxOff * 4,
          lengthInBytes: idxCnt * 4,
        );

    final Int32List cmds = d.commands;
    final int cmdCount = d.commandCount;

    void encodeCmdRange(
      gpu.RenderPass rp,
      int startCmd,
      int endCmd, {
      Map<int, (gpu.Texture src, gpu.Texture matte)>? prebakedComposites,
    }) {
      int boundPipelineTag = 0;
      int boundSlot0Tag = 0;
      int boundTexTag = 0;
      int boundBlendTag = CodecBlendMode.srcOver.index;
      int boundStencilTag =
          0; // 0 = alwaysKeep, 1..255 = directClip, -1 = custom

      void resetPassState() {
        boundPipelineTag = 0;
        boundSlot0Tag = 0;
        boundTexTag = 0;
        boundBlendTag = -1;
        boundStencilTag = -1;
      }

      void ensurePipeline(int tag, {int desiredTexTag = 0, int imageIdx = -1}) {
        if (boundPipelineTag != tag) {
          rp.clearBindings();
          boundSlot0Tag = 0;
          boundTexTag = 0;
          switch (tag) {
            case 1:
              rp.bindPipeline(p.staticFillPipeline);
            case 2:
              rp.bindPipeline(p.fillPipeline);
            case 3:
              rp.bindPipeline(p.stencilPipeline);
            case 4:
              rp.bindPipeline(p.strokePipeline);
            case 5:
              rp.bindPipeline(p.imagePipeline);
            case 6:
              rp.bindPipeline(p.imageMorphPipeline);
          }
          boundPipelineTag = tag;
        }
        if (desiredTexTag != 0 && boundTexTag != desiredTexTag) {
          if (desiredTexTag == 1) {
            rp.bindSet(animation.fillLutBindingSet, slot: 0);
          } else if (desiredTexTag == 2) {
            rp.bindSet(animation.strokeLutBindingSet, slot: 0);
          } else if (imageIdx >= 0) {
            rp.bindSet(animation.imageBindingSets[imageIdx], slot: 0);
          }
          boundTexTag = desiredTexTag;
        }
      }

      void applyBlend(int blendIdx) {
        if (boundBlendTag != blendIdx) {
          rp.setColorBlendEquation(_blendEquationFor(blendIdx));
          boundBlendTag = blendIdx;
        }
      }

      void applyNoColorWrite() {
        if (boundBlendTag != -2) {
          rp.setColorBlendEquation(_noColorWriteBlend);
          boundBlendTag = -2;
        }
      }

      void applyDirectClipStencil(int clipMask) {
        if (boundStencilTag == clipMask) return;
        if (clipMask == 0) {
          rp.setStencilConfig(_stencilAlwaysKeep);
        } else {
          rp.setStencilReference(clipMask);
          rp.setStencilConfig(_directClipStencil(clipMask));
        }
        boundStencilTag = clipMask;
      }

      int skipDepth = 0;
      for (int ci = startCmd; ci < endCmd; ci++) {
        final int off = ci * kVgpuCommandStride;
        final int op = cmds[off];

        if (prebakedComposites != null) {
          if (op == VgpuCmdOp.beginOffscreen) {
            if (cmds[off + 1] == 0) {
              skipDepth++;
            }
            continue;
          }
          if (op == VgpuCmdOp.compositeOffscreen) {
            if (skipDepth > 1) {
              skipDepth--;
              continue;
            }
            if (skipDepth == 1) {
              final int bMode = cmds[off + 3];
              final bool hasNextStage = bMode >= 5 &&
                  ci + 1 < endCmd &&
                  cmds[(ci + 1) * kVgpuCommandStride] ==
                      VgpuCmdOp.compositeOffscreen;
              if (!hasNextStage) {
                skipDepth = 0;
              }
            }
            final (gpu.Texture srcTex, gpu.Texture matteTex)? pair =
                prebakedComposites[ci];
            if (pair != null) {
              final int blitMode = cmds[off + 3];
              final int blendIdx = cmds[off + 4];
              final int clipMask = cmds[off + 5];
              final double param0 = _i2f(cmds[off + 6]);
              final double param1 = _i2f(cmds[off + 7]);
              int c0 = cmds[off + 8];
              final int c1 = cmds[off + 9];
              final int c2 = cmds[off + 10];
              final int c3 = cmds[off + 11];
              double effMode = blitMode.toDouble();
              double alphaOrSigma = blitMode == 5 ? param1 : param0;
              if (blitMode == 0 && cmds[off + 7] > 0) {
                // Animated group opacity track stored as (gpuTrackIdx + 1) in
                // arg[7], with optional timeRemap track in arg[8] and
                // timeSlot (fps or offset) in arg[9].
                final int trOp = cmds[off + 7] - 1;
                final int trRemap = cmds[off + 8];
                final double tSlot = _i2f(cmds[off + 9]);
                final double effFrame = trRemap >= 0
                    ? _evalMultiClipScalarTrack(d, trRemap, frame, 0.0) * tSlot
                    : (frame - tSlot);
                alphaOrSigma = _evalMultiClipScalarTrack(
                  d,
                  trOp,
                  effFrame,
                  param0,
                ).clamp(0.0, 1.0);
              }
              if (blitMode == 5) {
                // Full 2D blur already prebaked in Pass A via `runSeparableBlur`;
                // blit the finished blurred texture directly onto the main pass.
                effMode = 0.0;
                alphaOrSigma = param0;
              }
              double dirX = 0.0;
              double dirY = 0.0;
              if (blitMode == 7) {
                double dx = 0.0;
                double dy = 0.0;
                if (c1 != 0) {
                  // Packed signed 12.4 fixed-point (dx, dy) in design pixels
                  final int rawDx = (c1 >>> 16) & 0xFFFF;
                  final int rawDy = c1 & 0xFFFF;
                  dx = (rawDx >= 0x8000 ? rawDx - 0x10000 : rawDx) / 16.0;
                  dy = (rawDy >= 0x8000 ? rawDy - 0x10000 : rawDy) / 16.0;
                }
                if (c2 != 0) {
                  final double effFrame = frame - _i2f(c3);
                  final int trPosPlus1 = c2 & 0x3FF;
                  final int trColPlus1 = (c2 >>> 10) & 0x3FF;
                  if (trPosPlus1 > 0) {
                    final (double vx, double vy) = _evalMultiClipVec2Track(
                      d,
                      trPosPlus1 - 1,
                      effFrame,
                      dx,
                      dy,
                    );
                    dx = vx;
                    dy = vy;
                  }
                  if (trColPlus1 > 0) {
                    c0 = _evalMultiClipColorTrack(
                      d,
                      trColPlus1 - 1,
                      effFrame,
                      c0,
                    );
                  }
                }
                dirX = dx / (d.width > 1e-3 ? d.width : w.toDouble());
                dirY = dy / (d.height > 1e-3 ? d.height : h.toDouble());
              }
              rp.clearBindings();
              resetPassState();
              _drawBlitQuad(
                rp,
                srcTex: pair.$1,
                matteTex: pair.$2,
                mode: effMode,
                alphaOrSigma: alphaOrSigma,
                dirX: dirX,
                dirY: dirY,
                c0: c0,
                c1: c1,
                blendIdx: blendIdx,
                clipMask: clipMask,
              );
              rp.clearBindings();
              resetPassState();
            }
            continue;
          }
          if (skipDepth > 0) continue;
        }

        switch (op) {
          case VgpuCmdOp.drawStaticBatch:
            final int idxCnt = cmds[off + 2];
            final int blendIdx = cmds[off + 3];
            final int clipMask = cmds[off + 4];
            ensurePipeline(1, desiredTexTag: 0);
            if (boundSlot0Tag != 1) {
              rp.bindVertexBuffer(staticVertsView, slot: 0);
              boundSlot0Tag = 1;
            }
            rp.bindVertexBuffer(instZeroView, slot: 1);
            rp.bindIndexBuffer(_cmdIdxView0[ci]!, gpu.IndexType.int32);
            applyBlend(blendIdx);
            applyDirectClipStencil(clipMask);
            rp.drawIndexed(idxCnt);

          case VgpuCmdOp.drawFillDirect:
            final int idxCnt = cmds[off + 2];
            final int instCnt = cmds[off + 4];
            final int blendIdx = cmds[off + 5];
            final int clipMask = cmds[off + 6];
            final bool isMorph = cmds[off + 7] != 0;
            ensurePipeline(2, desiredTexTag: 1);
            final int desiredSlot0 = isMorph ? 3 : 2;
            if (boundSlot0Tag != desiredSlot0) {
              rp.bindVertexBuffer(
                isMorph ? dynamicMorphView : fillVertsView,
                slot: 0,
              );
              boundSlot0Tag = desiredSlot0;
            }
            rp.bindVertexBuffer(_cmdInstView[ci]!, slot: 1);
            rp.bindIndexBuffer(_cmdIdxView0[ci]!, gpu.IndexType.int32);
            applyBlend(blendIdx);
            applyDirectClipStencil(clipMask);
            rp.drawIndexed(idxCnt, instanceCount: instCnt);

          case VgpuCmdOp.drawFillStencilCover:
            final int fanIdxCnt = cmds[off + 2];
            final int covIdxCnt = cmds[off + 4];
            final int instOff = cmds[off + 5];
            final int instCnt = cmds[off + 6];
            final bool isEvenOdd = cmds[off + 7] == PathFillRule.evenOdd.index;
            final int blendIdx = cmds[off + 8];
            final int clipMask = cmds[off + 9];
            final bool isMorph = cmds[off + 10] != 0;

            final gpu.BufferView fanIdxView = _cmdIdxView0[ci]!;
            final gpu.BufferView covIdxView = _cmdIdxView1[ci]!;
            final gpu.BufferView? singleInstView = _cmdInstView[ci];

            for (int k = 0; k < instCnt; k++) {
              final gpu.BufferView curInst =
                  singleInstView ?? instanceView(instOff + k, 1);

              // Step 1: Stencil fan into winding bits 0x3F (respecting clipMask!)
              ensurePipeline(3, desiredTexTag: 0);
              final int fanSlot0 = isMorph ? 3 : 2;
              if (boundSlot0Tag != fanSlot0) {
                rp.bindVertexBuffer(
                  isMorph ? dynamicMorphView : fillVertsView,
                  slot: 0,
                );
                boundSlot0Tag = fanSlot0;
              }
              rp.bindVertexBuffer(curInst, slot: 1);
              rp.bindIndexBuffer(fanIdxView, gpu.IndexType.int32);
              applyNoColorWrite();

              rp.setStencilReference(clipMask);
              if (isEvenOdd) {
                rp.setStencilConfig(
                  _fanEvenOddStencil(clipMask),
                  targetFace: gpu.StencilFace.both,
                );
              } else {
                rp.setStencilConfig(
                  _fanNzFrontStencil(clipMask),
                  targetFace: gpu.StencilFace.front,
                );
                rp.setStencilConfig(
                  _fanNzBackStencil(clipMask),
                  targetFace: gpu.StencilFace.back,
                );
              }
              rp.drawIndexed(fanIdxCnt);

              // Step 2: Cover quad shades non-zero winding & clears bits 0x3F!
              ensurePipeline(2, desiredTexTag: 1);
              if (boundSlot0Tag != 2) {
                rp.bindVertexBuffer(fillVertsView, slot: 0);
                boundSlot0Tag = 2;
              }
              rp.bindVertexBuffer(curInst, slot: 1);
              rp.bindIndexBuffer(covIdxView, gpu.IndexType.int32);
              applyBlend(blendIdx);
              rp.setStencilReference(0);
              rp.setStencilConfig(
                isEvenOdd ? _stencilCoverEvenOdd : _stencilCoverNonZero,
                targetFace: gpu.StencilFace.both,
              );
              rp.drawIndexed(covIdxCnt);
              boundStencilTag = -1;
            }

          case VgpuCmdOp.drawStroke:
            final int idxCnt = cmds[off + 2];
            final int instOff = cmds[off + 3];
            final int instCnt = cmds[off + 4];
            final int blendIdx = cmds[off + 5];
            final int clipMask = cmds[off + 6];
            final bool needsGuard = cmds[off + 7] != 0;
            final int covIdxCnt = cmds[off + 9];

            final gpu.BufferView stIdxView = _cmdIdxView0[ci]!;

            if (!needsGuard) {
              ensurePipeline(4, desiredTexTag: 2);
              if (boundSlot0Tag != 4) {
                rp.bindVertexBuffer(strokeVertsView, slot: 0);
                boundSlot0Tag = 4;
              }
              rp.bindVertexBuffer(_cmdInstView[ci]!, slot: 1);
              rp.bindIndexBuffer(stIdxView, gpu.IndexType.int32);
              applyBlend(blendIdx);
              applyDirectClipStencil(clipMask);
              rp.drawIndexed(idxCnt, instanceCount: instCnt);
            } else {
              final gpu.BufferView covIdxView = _cmdIdxView1[ci]!;
              final gpu.BufferView? singleInstView = _cmdInstView[ci];
              for (int k = 0; k < instCnt; k++) {
                final gpu.BufferView curInst =
                    singleInstView ?? instanceView(instOff + k, 1);
                ensurePipeline(4, desiredTexTag: 2);
                if (boundSlot0Tag != 4) {
                  rp.bindVertexBuffer(strokeVertsView, slot: 0);
                  boundSlot0Tag = 4;
                }
                rp.bindVertexBuffer(curInst, slot: 1);
                rp.bindIndexBuffer(stIdxView, gpu.IndexType.int32);
                applyBlend(blendIdx);
                rp.setStencilReference(clipMask);
                rp.setStencilConfig(
                  _strokeGuardStencil(clipMask),
                  targetFace: gpu.StencilFace.both,
                );
                rp.drawIndexed(idxCnt);

                ensurePipeline(3, desiredTexTag: 0);
                if (boundSlot0Tag != 2) {
                  rp.bindVertexBuffer(fillVertsView, slot: 0);
                  boundSlot0Tag = 2;
                }
                rp.bindVertexBuffer(curInst, slot: 1);
                rp.bindIndexBuffer(covIdxView, gpu.IndexType.int32);
                applyNoColorWrite();
                rp.setStencilReference(0);
                rp.setStencilConfig(
                  _stencilStrokeGuardClear,
                  targetFace: gpu.StencilFace.both,
                );
                rp.drawIndexed(covIdxCnt);
                boundStencilTag = -1;
              }
            }

          case VgpuCmdOp.drawImage:
            final int idxCnt = cmds[off + 2];
            final int instCnt = cmds[off + 4];
            final int imgIdx = cmds[off + 5];
            final int blendIdx = cmds[off + 6];
            final int clipMask = cmds[off + 7];
            final bool isMorph = cmds[off + 8] != 0;
            final int morphOutBase = cmds[off + 9];
            final int uvVertBase = cmds[off + 10];
            if (_hiddenImageIndices.contains(imgIdx) ||
                imgIdx < 0 ||
                imgIdx >= animation.imageBindingSets.length) {
              break;
            }
            final int pipeTag = isMorph ? 6 : 5;
            final gpu.BindingSet? overrideSet = _imageOverrideSets[imgIdx];
            if (overrideSet != null) {
              ensurePipeline(pipeTag, desiredTexTag: 0);
              rp.bindSet(overrideSet, slot: 0);
              boundTexTag = -1;
            } else {
              ensurePipeline(pipeTag,
                  desiredTexTag: 100 + imgIdx, imageIdx: imgIdx);
            }
            if (isMorph) {
              final int posByteOff = morphOutBase * 8;
              final int posByteLen =
                  _dynamicMorphVertBuf!.sizeInBytes - posByteOff;
              final int uvByteOff = uvVertBase * 16;
              final int uvByteLen =
                  animation._imageVertsBuf!.sizeInBytes - uvByteOff;
              rp.bindVertexBuffer(
                gpu.BufferView(
                  _dynamicMorphVertBuf!,
                  offsetInBytes: posByteOff,
                  lengthInBytes: posByteLen,
                ),
                slot: 0,
              );
              rp.bindVertexBuffer(
                gpu.BufferView(
                  animation._imageVertsBuf!,
                  offsetInBytes: uvByteOff,
                  lengthInBytes: uvByteLen,
                ),
                slot: 1,
              );
              rp.bindVertexBuffer(_cmdInstView[ci]!, slot: 2);
              boundSlot0Tag = -1;
            } else {
              if (boundSlot0Tag != 5) {
                rp.bindVertexBuffer(imageVertsView, slot: 0);
                boundSlot0Tag = 5;
              }
              rp.bindVertexBuffer(_cmdInstView[ci]!, slot: 1);
            }
            rp.bindIndexBuffer(_cmdIdxView0[ci]!, gpu.IndexType.int32);
            applyBlend(blendIdx);
            applyDirectClipStencil(clipMask);
            rp.drawIndexed(idxCnt, instanceCount: instCnt);

          case VgpuCmdOp.pushClip:
            boundBlendTag = -1;
            boundStencilTag = -1;
            final int fanIdxOff = cmds[off + 1];
            final int fanIdxCnt = cmds[off + 2];
            final int instOff = cmds[off + 5];
            final bool isEvenOdd = cmds[off + 6] == PathFillRule.evenOdd.index;
            final MaskMode mode = MaskMode.values[cmds[off + 7]];
            final bool inverted = cmds[off + 8] != 0;
            final int clipBit = cmds[off + 9];
            final bool isMorph = cmds[off + 11] != 0;

            final gpu.BufferView maskInst = instanceView(instOff, 1);

            ensurePipeline(3, desiredTexTag: 0);
            rp.bindVertexBuffer(
              isMorph ? dynamicMorphView : fillVertsView,
              slot: 0,
            );
            boundSlot0Tag = isMorph ? 3 : 2;
            rp.bindVertexBuffer(maskInst, slot: 1);
            rp.bindIndexBuffer(
              indexView(animation._fillIndicesBuf!, fanIdxOff, fanIdxCnt),
              gpu.IndexType.int32,
            );
            rp.setColorBlendEnable(true);
            rp.setColorBlendEquation(_noColorWriteBlend);
            rp.setStencilReference(0);
            if (isEvenOdd) {
              rp.setStencilConfig(
                gpu.StencilConfig(
                  compareFunction: gpu.CompareFunction.always,
                  stencilFailureOperation: gpu.StencilOperation.keep,
                  depthFailureOperation: gpu.StencilOperation.keep,
                  depthStencilPassOperation: gpu.StencilOperation.invert,
                  readMask: 0x00,
                  writeMask: 0x01,
                ),
                targetFace: gpu.StencilFace.both,
              );
            } else {
              rp.setStencilConfig(
                gpu.StencilConfig(
                  compareFunction: gpu.CompareFunction.always,
                  stencilFailureOperation: gpu.StencilOperation.keep,
                  depthFailureOperation: gpu.StencilOperation.keep,
                  depthStencilPassOperation: gpu.StencilOperation.incrementWrap,
                  readMask: 0x00,
                  writeMask: 0x3F,
                ),
                targetFace: gpu.StencilFace.front,
              );
              rp.setStencilConfig(
                gpu.StencilConfig(
                  compareFunction: gpu.CompareFunction.always,
                  stencilFailureOperation: gpu.StencilOperation.keep,
                  depthFailureOperation: gpu.StencilOperation.keep,
                  depthStencilPassOperation: gpu.StencilOperation.decrementWrap,
                  readMask: 0x00,
                  writeMask: 0x3F,
                ),
                targetFace: gpu.StencilFace.back,
              );
            }
            rp.drawIndexed(fanIdxCnt);

            rp.bindVertexBuffer(fsCoverView, slot: 0);
            boundSlot0Tag = 6;
            rp.bindVertexBuffer(instZeroView, slot: 1);
            final int wMask = isEvenOdd ? 0x01 : 0x3F;
            final gpu.CompareFunction insideCmp = inverted
                ? gpu.CompareFunction.equal
                : gpu.CompareFunction.notEqual;
            final gpu.CompareFunction outsideCmp = inverted
                ? gpu.CompareFunction.notEqual
                : gpu.CompareFunction.equal;

            switch (mode) {
              case MaskMode.add:
              case MaskMode.none:
                rp.setStencilReference(0);
                rp.setStencilConfig(
                  gpu.StencilConfig(
                    compareFunction: insideCmp,
                    stencilFailureOperation: gpu.StencilOperation.keep,
                    depthFailureOperation: gpu.StencilOperation.keep,
                    depthStencilPassOperation: gpu.StencilOperation.zero,
                    readMask: wMask,
                    writeMask: clipBit,
                  ),
                  targetFace: gpu.StencilFace.both,
                );
                rp.draw(6);
                rp.setStencilConfig(
                  gpu.StencilConfig(
                    compareFunction: insideCmp,
                    stencilFailureOperation: gpu.StencilOperation.keep,
                    depthFailureOperation: gpu.StencilOperation.keep,
                    depthStencilPassOperation: gpu.StencilOperation.invert,
                    readMask: wMask,
                    writeMask: clipBit,
                  ),
                  targetFace: gpu.StencilFace.both,
                );
                rp.draw(6);
              case MaskMode.subtract:
                rp.setStencilReference(0);
                rp.setStencilConfig(
                  gpu.StencilConfig(
                    compareFunction: insideCmp,
                    stencilFailureOperation: gpu.StencilOperation.keep,
                    depthFailureOperation: gpu.StencilOperation.keep,
                    depthStencilPassOperation: gpu.StencilOperation.zero,
                    readMask: wMask,
                    writeMask: clipBit,
                  ),
                  targetFace: gpu.StencilFace.both,
                );
                rp.draw(6);
              case MaskMode.intersect:
                rp.setStencilReference(0);
                rp.setStencilConfig(
                  gpu.StencilConfig(
                    compareFunction: outsideCmp,
                    stencilFailureOperation: gpu.StencilOperation.keep,
                    depthFailureOperation: gpu.StencilOperation.keep,
                    depthStencilPassOperation: gpu.StencilOperation.zero,
                    readMask: wMask,
                    writeMask: clipBit,
                  ),
                  targetFace: gpu.StencilFace.both,
                );
                rp.draw(6);
              case MaskMode.difference:
                rp.setStencilReference(0);
                rp.setStencilConfig(
                  gpu.StencilConfig(
                    compareFunction: insideCmp,
                    stencilFailureOperation: gpu.StencilOperation.keep,
                    depthFailureOperation: gpu.StencilOperation.keep,
                    depthStencilPassOperation: gpu.StencilOperation.invert,
                    readMask: wMask,
                    writeMask: clipBit,
                  ),
                  targetFace: gpu.StencilFace.both,
                );
                rp.draw(6);
            }

            rp.setStencilReference(0);
            rp.setStencilConfig(
              gpu.StencilConfig(
                compareFunction: gpu.CompareFunction.always,
                stencilFailureOperation: gpu.StencilOperation.zero,
                depthFailureOperation: gpu.StencilOperation.zero,
                depthStencilPassOperation: gpu.StencilOperation.zero,
                readMask: 0x00,
                writeMask: 0x3F,
              ),
              targetFace: gpu.StencilFace.both,
            );
            rp.draw(6);

          case VgpuCmdOp.popClip:
            boundBlendTag = -1;
            boundStencilTag = -1;
            final int clipBit = cmds[off + 1];
            ensurePipeline(3, desiredTexTag: 0);
            rp.bindVertexBuffer(fsCoverView, slot: 0);
            boundSlot0Tag = 6;
            rp.bindVertexBuffer(instZeroView, slot: 1);
            rp.setColorBlendEnable(true);
            rp.setColorBlendEquation(_noColorWriteBlend);
            rp.setStencilReference(0);
            rp.setStencilConfig(
              gpu.StencilConfig(
                compareFunction: gpu.CompareFunction.always,
                stencilFailureOperation: gpu.StencilOperation.zero,
                depthFailureOperation: gpu.StencilOperation.zero,
                depthStencilPassOperation: gpu.StencilOperation.zero,
                readMask: 0x00,
                writeMask: clipBit,
              ),
              targetFace: gpu.StencilFace.both,
            );
            rp.draw(6);
        }
      }
    }

    // Pass A + Pass B: Pre-render offscreen subtrees (including nested mattes
    // inside animated-opacity groups up to depth 2), reusing blur scratch and
    // inner pool textures. When a document has <= 24 top-level offscreen
    // blocks, all prebakes run first so Pass B runs unbroken in 4x MSAA tile
    // memory. For mega-offscreen documents (e.g. >100 feathered shapes), Pass B
    // runs in bounded chunks via ping-pong `LoadAction.clear` + blit carryover
    // (preserving full 4x MSAA and keeping the offscreen pool at ~12 textures).
    const int kMaxSinglePassOffscreens = 24;
    const int kChunkOffscreenBudget = 8;
    bool isProgBlend(int blendIdx) =>
        blendIdx >= CodecBlendMode.overlay.index &&
        blendIdx <= CodecBlendMode.luminosity.index;
    bool hasTopLevelProgBlend = false;
    if (animation.hasOffscreenCommands) {
      int scanDepth = 0;
      for (int ci = 0; ci < cmdCount; ci++) {
        final int off = ci * kVgpuCommandStride;
        final int op = cmds[off];
        if (op == VgpuCmdOp.beginOffscreen && cmds[off + 1] == 0) {
          scanDepth++;
        } else if (op == VgpuCmdOp.compositeOffscreen) {
          final int bMode = cmds[off + 3];
          if (scanDepth == 1 && bMode == 0 && isProgBlend(cmds[off + 4])) {
            hasTopLevelProgBlend = true;
            break;
          }
          final bool hasNextStage = scanDepth == 1 &&
              bMode >= 5 &&
              ci + 1 < cmdCount &&
              cmds[(ci + 1) * kVgpuCommandStride] ==
                  VgpuCmdOp.compositeOffscreen;
          if (!hasNextStage && scanDepth > 0) {
            scanDepth--;
          }
        }
      }
    }
    final bool useChunkedOffscreens = animation.hasOffscreenCommands &&
        (animation.topLevelOffscreenCount > kMaxSinglePassOffscreens ||
            hasTopLevelProgBlend);

    if (animation.hasOffscreenCommands) {
      final Map<int, (gpu.Texture src, gpu.Texture matte)> prebakedMap =
          <int, (gpu.Texture, gpu.Texture)>{};
      int poolCursor = 0;

      gpu.Texture runSeparableBlur(
        gpu.Texture inputTex,
        double sigma, {
        bool preserveInput = false,
      }) {
        final gpu.Texture hBlurTex = _ensureBlurScratchTex();
        final gpu.Texture dstTex =
            preserveInput ? _ensureOffscreenPoolTex(poolCursor++) : inputTex;
        gpu.Texture cur = inputTex;
        final List<double> stages = sigma > 12.0
            ? <double>[8.0, math.sqrt(sigma * sigma - 64.0)]
            : <double>[sigma];
        for (final double s in stages) {
          final gpu.RenderPass hPass = openPassForTarget(
            resolveTex: hBlurTex,
            msaaTex: _offscreenMsaa,
            dsTex: _offscreenDs!,
          );
          _drawBlitQuad(
            hPass,
            srcTex: cur,
            matteTex: p.dummyTexture,
            mode: 5.0,
            alphaOrSigma: s,
            dirX: 1.0 / w,
            dirY: 0.0,
            c0: 0,
            c1: 0,
            blendIdx: CodecBlendMode.srcOver.index,
            clipMask: 0,
          );
          hPass.end();
          final gpu.RenderPass vPass = openPassForTarget(
            resolveTex: dstTex,
            msaaTex: _offscreenMsaa,
            dsTex: _offscreenDs!,
          );
          _drawBlitQuad(
            vPass,
            srcTex: hBlurTex,
            matteTex: p.dummyTexture,
            mode: 5.0,
            alphaOrSigma: s,
            dirX: 0.0,
            dirY: 1.0 / h,
            c0: 0,
            c1: 0,
            blendIdx: CodecBlendMode.srcOver.index,
            clipMask: 0,
          );
          vPass.end();
          cur = dstTex;
        }
        return cur;
      }

      void prebakeRange(int start, int end) {
        int i = start;
        while (i < end) {
          final int off = i * kVgpuCommandStride;
          if (cmds[off] == VgpuCmdOp.beginOffscreen && cmds[off + 1] == 0) {
            final List<(int slot, int start, int end)> subPasses =
                <(int, int, int)>[];
            int curSlot = 0;
            int curStart = i + 1;
            int depth = 1;
            i++;
            int compIdx = -1;
            while (i < end) {
              final int op2 = cmds[i * kVgpuCommandStride];
              if (op2 == VgpuCmdOp.beginOffscreen) {
                final int slot2 = cmds[i * kVgpuCommandStride + 1];
                if (slot2 == 0) {
                  depth++;
                } else if (depth == 1) {
                  subPasses.add((curSlot, curStart, i));
                  curSlot = slot2;
                  curStart = i + 1;
                }
              } else if (op2 == VgpuCmdOp.compositeOffscreen) {
                if (depth == 1) {
                  subPasses.add((curSlot, curStart, i));
                  compIdx = i;
                  break;
                } else {
                  depth--;
                }
              }
              i++;
            }
            if (compIdx >= 0) {
              final List<int> compIndices = <int>[compIdx];
              while (cmds[i * kVgpuCommandStride + 3] >= 5 &&
                  i + 1 < end &&
                  cmds[(i + 1) * kVgpuCommandStride] ==
                      VgpuCmdOp.compositeOffscreen) {
                i++;
                compIndices.add(i);
              }

              // Allocate output target textures for this block first so any
              // inner nested offscreen textures can be recycled immediately
              // after each subpass resolves.
              gpu.Texture srcTex = p.dummyTexture;
              gpu.Texture matteTex = p.dummyTexture;
              bool hasSlot0 = false;
              bool hasMatteSlot = false;
              for (final (int slot, int _, int _) in subPasses) {
                if (slot == 0) {
                  hasSlot0 = true;
                } else {
                  hasMatteSlot = true;
                }
              }
              if (hasSlot0) {
                srcTex = _ensureOffscreenPoolTex(poolCursor++);
              }
              if (hasMatteSlot) {
                matteTex = _ensureOffscreenPoolTex(poolCursor++);
              }

              final int innerCursorStart = poolCursor;
              for (final (int slot, int s, int e) in subPasses) {
                prebakeRange(s, e);
                final gpu.Texture dstTex = slot == 0 ? srcTex : matteTex;
                final gpu.RenderPass opPass = openPassForTarget(
                  resolveTex: dstTex,
                  msaaTex: _offscreenMsaa,
                  dsTex: _offscreenDs!,
                );
                encodeCmdRange(
                  opPass,
                  s,
                  e,
                  prebakedComposites: prebakedMap,
                );
                opPass.end();
                poolCursor = innerCursorStart;
                prebakedMap.removeWhere((int k, _) => k >= s && k < e);
              }

              gpu.Texture curFgTex = srcTex;
              for (int ciIdx = 0; ciIdx < compIndices.length; ciIdx++) {
                final int cIdx = compIndices[ciIdx];
                final bool isLast = ciIdx == compIndices.length - 1;
                final int cOff = cIdx * kVgpuCommandStride;
                final int blitMode = cmds[cOff + 3];
                final double param0 = _i2f(cmds[cOff + 6]);
                final double param1 = _i2f(cmds[cOff + 7]);
                final int c0 = cmds[cOff + 8];
                final int c1 = cmds[cOff + 9];
                final int c2 = cmds[cOff + 10];
                final int c3 = cmds[cOff + 11];
                final double designScale = d.width > 1e-3 ? (w / d.width) : 1.0;

                double evalBlurSigmaPx() {
                  double sigma = param1;
                  if (c0 > 0) {
                    final int trSig = c0 - 1;
                    final int trRemap = c1;
                    final double tSlot = _i2f(c2);
                    final double effFrame = trRemap >= 0
                        ? _evalMultiClipScalarTrack(d, trRemap, frame, 0.0) *
                            tSlot
                        : (frame - tSlot);
                    sigma = _evalMultiClipScalarTrack(
                      d,
                      trSig,
                      effFrame,
                      param1,
                    );
                  }
                  return sigma * designScale;
                }

                if (blitMode == 7) {
                  double shSigma = param1;
                  final int trSigPlus1 = (c2 >>> 20) & 0x3FF;
                  if (trSigPlus1 > 0) {
                    shSigma = _evalMultiClipScalarTrack(
                      d,
                      trSigPlus1 - 1,
                      frame - _i2f(c3),
                      param1,
                    );
                  }
                  final double shSigmaPx = shSigma * designScale;
                  final gpu.Texture shadowSrc = shSigmaPx > 0.05
                      ? runSeparableBlur(srcTex, shSigmaPx, preserveInput: true)
                      : srcTex;
                  prebakedMap[cIdx] = (shadowSrc, matteTex);
                  continue;
                }

                if (!isLast) {
                  if (blitMode == 5) {
                    final double sigPx = evalBlurSigmaPx();
                    if (sigPx > 0.05) {
                      curFgTex = runSeparableBlur(curFgTex, sigPx);
                    }
                  } else {
                    final gpu.Texture nextTex =
                        _ensureOffscreenPoolTex(poolCursor++);
                    final gpu.RenderPass midPass = openPassForTarget(
                      resolveTex: nextTex,
                      msaaTex: _offscreenMsaa,
                      dsTex: _offscreenDs!,
                    );
                    _drawBlitQuad(
                      midPass,
                      srcTex: curFgTex,
                      matteTex: matteTex,
                      mode: blitMode.toDouble(),
                      alphaOrSigma: param0,
                      dirX: 0.0,
                      dirY: 0.0,
                      c0: c0,
                      c1: c1,
                      blendIdx: CodecBlendMode.srcOver.index,
                      clipMask: 0,
                    );
                    midPass.end();
                    curFgTex = nextTex;
                  }
                  continue;
                }

                gpu.Texture finalSrc = curFgTex;
                if (blitMode == 5) {
                  final double sigPx = evalBlurSigmaPx();
                  if (sigPx > 0.05) {
                    finalSrc = runSeparableBlur(curFgTex, sigPx);
                  }
                }
                prebakedMap[cIdx] = (finalSrc, matteTex);
              }
            }
          }
          i++;
        }
      }

      if (!useChunkedOffscreens) {
        prebakeRange(0, cmdCount);
        dev.Timeline.startSync('VGPU.mainRenderPass');
        final gpu.RenderPass mainRp = openPassForTarget(
          resolveTex: surfaceFrame.colorTexture,
          msaaTex: _msaaColorTex,
          dsTex: _depthStencilTex!,
        );
        encodeCmdRange(mainRp, 0, cmdCount, prebakedComposites: prebakedMap);
        mainRp.end();
        dev.Timeline.finishSync();
      } else {
        dev.Timeline.startSync('VGPU.mainRenderPass');
        // Each chunk is `(start, end, progBlendCompIdx)`. When
        // `progBlendCompIdx >= 0`, the chunk consists solely of a top-level
        // offscreen block whose `compositeOffscreen` requires programmable
        // W3C blending against `prevAccum`.
        final List<(int start, int end, int progCompIdx)> chunks =
            <(int, int, int)>[];
        int chunkStart = 0;
        int clipDepth = 0;
        int offDepth = 0;
        int curTopOffStart = -1;
        int chunkOffscreens = 0;
        for (int ci = 0; ci < cmdCount; ci++) {
          final int off = ci * kVgpuCommandStride;
          final int op = cmds[off];
          if (op == VgpuCmdOp.pushClip && offDepth == 0) {
            clipDepth++;
          } else if (op == VgpuCmdOp.popClip && offDepth == 0) {
            if (clipDepth > 0) clipDepth--;
          } else if (op == VgpuCmdOp.beginOffscreen && cmds[off + 1] == 0) {
            if (offDepth == 0) {
              curTopOffStart = ci;
              chunkOffscreens++;
            }
            offDepth++;
          } else if (op == VgpuCmdOp.compositeOffscreen) {
            final int bMode = cmds[off + 3];
            final int blendIdx = cmds[off + 4];
            final bool hasNextStage = offDepth == 1 &&
                bMode >= 5 &&
                ci + 1 < cmdCount &&
                cmds[(ci + 1) * kVgpuCommandStride] ==
                    VgpuCmdOp.compositeOffscreen;
            if (!hasNextStage && offDepth > 0) {
              if (offDepth == 1 &&
                  clipDepth == 0 &&
                  bMode == 0 &&
                  isProgBlend(blendIdx) &&
                  curTopOffStart >= chunkStart) {
                if (curTopOffStart > chunkStart) {
                  chunks.add((chunkStart, curTopOffStart, -1));
                }
                chunks.add((curTopOffStart, ci + 1, ci));
                chunkStart = ci + 1;
                chunkOffscreens = 0;
                offDepth = 0;
                curTopOffStart = -1;
                continue;
              }
              offDepth--;
              if (offDepth == 0) curTopOffStart = -1;
            }
          }
          final bool isEnd = ci == cmdCount - 1;
          if (isEnd ||
              (clipDepth == 0 &&
                  offDepth == 0 &&
                  chunkOffscreens >= kChunkOffscreenBudget)) {
            if (chunkStart <= ci) {
              chunks.add((chunkStart, ci + 1, -1));
            }
            chunkStart = ci + 1;
            chunkOffscreens = 0;
          }
        }

        gpu.Texture? prevAccum;
        bool useB = false;
        for (int idx = 0; idx < chunks.length; idx++) {
          final (int cStart, int cEnd, int progCompIdx) = chunks[idx];
          final bool isLastChunk = idx == chunks.length - 1;
          prebakedMap.clear();
          poolCursor = 0;
          prebakeRange(cStart, cEnd);

          final gpu.Texture dstTex = isLastChunk
              ? surfaceFrame.colorTexture
              : _ensureChunkAccumTex(useB);
          final gpu.RenderPass chunkRp = openPassForTarget(
            resolveTex: dstTex,
            msaaTex: isLastChunk ? _msaaColorTex : _offscreenMsaa,
            dsTex: isLastChunk ? _depthStencilTex! : _offscreenDs!,
          );
          if (progCompIdx >= 0) {
            final (gpu.Texture, gpu.Texture)? pair = prebakedMap[progCompIdx];
            final int cOff = progCompIdx * kVgpuCommandStride;
            final int blendIdx = cmds[cOff + 4];
            final double param0 = _i2f(cmds[cOff + 6]);
            double alpha = param0;
            if (cmds[cOff + 7] > 0) {
              final int trOp = cmds[cOff + 7] - 1;
              final int trRemap = cmds[cOff + 8];
              final double tSlot = _i2f(cmds[cOff + 9]);
              final double effFrame = trRemap >= 0
                  ? _evalMultiClipScalarTrack(d, trRemap, frame, 0.0) * tSlot
                  : (frame - tSlot);
              alpha = _evalMultiClipScalarTrack(d, trOp, effFrame, param0)
                  .clamp(0.0, 1.0);
            }
            if (pair != null) {
              _drawBlitQuad(
                chunkRp,
                srcTex: pair.$1,
                matteTex: prevAccum ?? p.dummyTexture,
                mode: prevAccum != null ? (100.0 + blendIdx) : 0.0,
                alphaOrSigma: alpha,
                dirX: 0.0,
                dirY: 0.0,
                c0: 0,
                c1: 0,
                blendIdx: CodecBlendMode.srcOver.index,
                clipMask: 0,
              );
            }
          } else {
            if (prevAccum != null) {
              _drawBlitQuad(
                chunkRp,
                srcTex: prevAccum,
                matteTex: p.dummyTexture,
                mode: 0.0,
                alphaOrSigma: 1.0,
                dirX: 0.0,
                dirY: 0.0,
                c0: 0,
                c1: 0,
                blendIdx: CodecBlendMode.srcOver.index,
                clipMask: 0,
              );
              chunkRp.clearBindings();
            }
            encodeCmdRange(
              chunkRp,
              cStart,
              cEnd,
              prebakedComposites: prebakedMap,
            );
          }
          chunkRp.end();
          prevAccum = dstTex;
          useB = !useB;
        }
        dev.Timeline.finishSync();
      }
    } else {
      // Pass B: Single unbroken 4x MSAA main RenderPass!
      dev.Timeline.startSync('VGPU.mainRenderPass');
      final gpu.RenderPass mainRp = openPassForTarget(
        resolveTex: surfaceFrame.colorTexture,
        msaaTex: _msaaColorTex,
        dsTex: _depthStencilTex!,
      );
      encodeCmdRange(mainRp, 0, cmdCount);
      mainRp.end();
      dev.Timeline.finishSync();
    }
    dev.Timeline.startSync('VGPU.presentAndSubmit');
    surfaceFrame.present(cb);
    cb.submit(completionCallback: onComplete);
    dev.Timeline.finishSync();
    dev.Timeline.finishSync();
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
          completer.complete(ok ? img : null);
        }
      },
    );
    return completer.future;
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
  }) {
    final FlutterGpuPipelineCache p = animation.pipelines;
    rp.bindPipeline(p.blitPipeline);
    rp.bindVertexBuffer(p.fullscreenQuadView, slot: 0);
    _blitUniformScratch[0] = mode;
    _blitUniformScratch[1] = alphaOrSigma;
    _blitUniformScratch[2] = dirX;
    _blitUniformScratch[3] = dirY;
    _blitUniformScratch[4] = ((c0 >>> 16) & 0xFF) / 255.0;
    _blitUniformScratch[5] = ((c0 >>> 8) & 0xFF) / 255.0;
    _blitUniformScratch[6] = (c0 & 0xFF) / 255.0;
    _blitUniformScratch[7] = ((c0 >>> 24) & 0xFF) / 255.0;
    _blitUniformScratch[8] = ((c1 >>> 16) & 0xFF) / 255.0;
    _blitUniformScratch[9] = ((c1 >>> 8) & 0xFF) / 255.0;
    _blitUniformScratch[10] = (c1 & 0xFF) / 255.0;
    _blitUniformScratch[11] = ((c1 >>> 24) & 0xFF) / 255.0;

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
      rp.setStencilConfig(
        gpu.StencilConfig(
          compareFunction: gpu.CompareFunction.equal,
          stencilFailureOperation: gpu.StencilOperation.keep,
          depthFailureOperation: gpu.StencilOperation.keep,
          depthStencilPassOperation: gpu.StencilOperation.keep,
          readMask: clipMask,
          writeMask: 0x00,
        ),
      );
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

  /// CPU host-buffer fallback mirroring `node_eval.comp`, `instance_eval.comp`,
  /// `morph_eval.comp`, and `skin_eval.comp` when `supportsCompute == false`.
  void _evaluateOnCpuAndUpload(
    VgpuData d,
    double mainFrame,
    double scaleX,
    double scaleY,
    double offsetX,
    double offsetY,
  ) {
    final Float32List nodeLocals = _cpuNodeLocals!;
    final Float32List instOut = _cpuInstanceOut!;
    final Float32List morphVerts = _cpuMorphVerts!;
    final Float32List nodes = d.nodeStatics;
    final Float32List draws = d.drawDefs;
    final Float32List reps = d.repeaterDefs;
    final Float32List motion = d.motionSamples;

    // 1. NodeEval (10 vec4s = 40 floats per node -> 8 floats per node local)
    for (int ni = 0; ni < d.nodeCount; ni++) {
      final int nb = ni * 40;
      final int flags = _f2i(nodes[nb + 21]);
      final int motionCount = _f2i(nodes[nb + 22]);

      final int trPos = _f2i(nodes[nb + 24]);
      final int trPosX = _f2i(nodes[nb + 25]);
      final int trPosY = _f2i(nodes[nb + 26]);
      final int trAnchor = _f2i(nodes[nb + 27]);
      final int trScale = _f2i(nodes[nb + 28]);
      final int trScaleX = _f2i(nodes[nb + 29]);
      final int trScaleY = _f2i(nodes[nb + 30]);
      final int trRot = _f2i(nodes[nb + 31]);
      final int trSkew = _f2i(nodes[nb + 32]);
      final int trSkewAxis = _f2i(nodes[nb + 33]);
      final int trOpacity = _f2i(nodes[nb + 34]);
      final int trVisible = _f2i(nodes[nb + 35]);
      final int trAffine = _f2i(nodes[nb + 36]);
      final int trMotion = _f2i(nodes[nb + 37]);
      final int trSolo = _f2i(nodes[nb + 38]);
      final int trTimeRemap = _f2i(nodes[nb + 39]);

      double f = mainFrame;
      if (trTimeRemap >= 0) {
        f = _evalMultiClipScalarTrack(d, trTimeRemap, mainFrame, 0.0) *
            nodes[nb + 18];
        final double nearInt = f.roundToDouble();
        if ((f - nearInt).abs() < 1e-3) f = nearInt;
      } else {
        f = f - nodes[nb + 18];
      }

      final double inFrame = nodes[nb + 10];
      final double outFrame = nodes[nb + 11];
      final double defaultVis = (flags & 1) != 0 ? 1.0 : 0.0;
      final bool baseVis = trVisible >= 0
          ? _evalMultiClipScalarTrack(d, trVisible, f, defaultVis) >= 0.5
          : ((flags & 1) != 0);
      final bool vis = baseVis && f >= inFrame && f < outFrame;

      final double opacity =
          _evalMultiClipScalarTrack(d, trOpacity, f, nodes[nb + 9])
              .clamp(0.0, 1.0);
      int soloChild = _f2i(nodes[nb + 23]);
      if (trSolo >= 0) {
        soloChild =
            _evalMultiClipScalarTrack(d, trSolo, f, soloChild.toDouble())
                .round();
      }

      double r00 = 1.0, r01 = 0.0, r02 = 0.0;
      double r10 = 0.0, r11 = 1.0, r12 = 0.0;

      if (motionCount > 0 && trMotion >= 0) {
        final double mp =
            _evalMultiClipScalarTrack(d, trMotion, f, 0.0).clamp(0.0, 1.0);
        final double fIdx = mp * (motionCount - 1);
        final int i0 = fIdx.floor().clamp(0, motionCount - 1);
        final int i1 = math.min(i0 + 1, motionCount - 1);
        final double frac = fIdx - i0;
        final int mBase = nodes[nb + 19].round();
        final int o0 = (mBase + i0) * 4;
        final int o1 = (mBase + i1) * 4;
        final double mx = motion[o0] + (motion[o1] - motion[o0]) * frac;
        final double my =
            motion[o0 + 1] + (motion[o1 + 1] - motion[o0 + 1]) * frac;
        r02 = mx;
        r12 = my;
        if ((flags & 4) != 0) {
          final double a0 = motion[o0 + 2];
          double da = motion[o1 + 2] - a0;
          if (da > math.pi) da -= 2.0 * math.pi;
          if (da < -math.pi) da += 2.0 * math.pi;
          final double ang = -(a0 + da * frac);
          final double c = math.cos(ang);
          final double s = math.sin(ang);
          r00 = c;
          r01 = -s;
          r10 = s;
          r11 = c;
        }
      }

      final bool hasAffine = ((flags & 2) != 0) || trAffine >= 0;
      if (hasAffine) {
        double a = nodes[nb + 12];
        double b = nodes[nb + 13];
        double c = nodes[nb + 14];
        double dd = nodes[nb + 15];
        double tx = nodes[nb + 16];
        double ty = nodes[nb + 17];
        if (trAffine >= 0 && trAffine * 4 + 3 < d.trackHeaders.length) {
          final (int k0, int k1, double u) =
              _findKeyframeSpanCpu(d, trAffine, f);
          final Float32List kf = d.keyframeFloats;
          a = kf[k0 + 6] + (kf[k1 + 6] - kf[k0 + 6]) * u;
          b = kf[k0 + 7] + (kf[k1 + 7] - kf[k0 + 7]) * u;
          c = kf[k0 + 8] + (kf[k1 + 8] - kf[k0 + 8]) * u;
          dd = kf[k0 + 9] + (kf[k1 + 9] - kf[k0 + 9]) * u;
          tx = kf[k0 + 10] + (kf[k1 + 10] - kf[k0 + 10]) * u;
          ty = kf[k0 + 11] + (kf[k1 + 11] - kf[k0 + 11]) * u;
        }
        final double n00 = r00 * a + r01 * b;
        final double n01 = r00 * c + r01 * dd;
        final double n02 = r00 * tx + r01 * ty + r02;
        final double n10 = r10 * a + r11 * b;
        final double n11 = r10 * c + r11 * dd;
        final double n12 = r10 * tx + r11 * ty + r12;
        r00 = n00;
        r01 = n01;
        r02 = n02;
        r10 = n10;
        r11 = n11;
        r12 = n12;
      } else {
        var (double px, double py) =
            _evalMultiClipVec2Track(d, trPos, f, nodes[nb + 0], nodes[nb + 1]);
        if (trPosX >= 0) px = _evalMultiClipScalarTrack(d, trPosX, f, px);
        if (trPosY >= 0) py = _evalMultiClipScalarTrack(d, trPosY, f, py);
        final (double ax, double ay) = _evalMultiClipVec2Track(
            d, trAnchor, f, nodes[nb + 2], nodes[nb + 3]);
        var (double sx, double sy) = _evalMultiClipVec2Track(
            d, trScale, f, nodes[nb + 4], nodes[nb + 5]);
        if (trScaleX >= 0) sx = _evalMultiClipScalarTrack(d, trScaleX, f, sx);
        if (trScaleY >= 0) sy = _evalMultiClipScalarTrack(d, trScaleY, f, sy);
        final double rot =
            _evalMultiClipScalarTrack(d, trRot, f, nodes[nb + 6]);
        final double skw =
            _evalMultiClipScalarTrack(d, trSkew, f, nodes[nb + 7]);
        final double skwAx =
            _evalMultiClipScalarTrack(d, trSkewAxis, f, nodes[nb + 8]);

        final double cr = math.cos(rot);
        final double sr = math.sin(rot);
        double m00 = cr, m01 = -sr, m02 = px;
        double m10 = sr, m11 = cr, m12 = py;

        if (skw.abs() > 1e-6) {
          final double ca = math.cos(skwAx);
          final double sa = math.sin(skwAx);
          final double t = math.tan(skw);
          final double s00 = 1.0 - ca * sa * t;
          final double s01 = ca * ca * t;
          final double s10 = -sa * sa * t;
          final double s11 = 1.0 + ca * sa * t;
          final double t00 = m00 * s00 + m01 * s10;
          final double t01 = m00 * s01 + m01 * s11;
          final double t10 = m10 * s00 + m11 * s10;
          final double t11 = m10 * s01 + m11 * s11;
          m00 = t00;
          m01 = t01;
          m10 = t10;
          m11 = t11;
        }

        // * S(sx, sy) * T(-ax, -ay)
        final double o00 = m00 * sx;
        final double o01 = m01 * sy;
        final double o02 = m00 * (-sx * ax) + m01 * (-sy * ay) + m02;
        final double o10 = m10 * sx;
        final double o11 = m11 * sy;
        final double o12 = m10 * (-sx * ax) + m11 * (-sy * ay) + m12;

        final double n00 = r00 * o00 + r01 * o10;
        final double n01 = r00 * o01 + r01 * o11;
        final double n02 = r00 * o02 + r01 * o12 + r02;
        final double n10 = r10 * o00 + r11 * o10;
        final double n11 = r10 * o01 + r11 * o11;
        final double n12 = r10 * o02 + r11 * o12 + r12;
        r00 = n00;
        r01 = n01;
        r02 = n02;
        r10 = n10;
        r11 = n11;
        r12 = n12;
      }

      final int packedFlags = (vis ? 1 : 0) | ((soloChild & 0x7FFF) << 1);
      final int lo = ni * 8;
      nodeLocals[lo + 0] = r00;
      nodeLocals[lo + 1] = r01;
      nodeLocals[lo + 2] = r02;
      nodeLocals[lo + 3] = opacity;
      nodeLocals[lo + 4] = r10;
      nodeLocals[lo + 5] = r11;
      nodeLocals[lo + 6] = r12;
      nodeLocals[lo + 7] = _i2f(packedFlags);
    }

    // 2. InstanceEval (9 vec4s = 36 floats per draw -> 24 floats per InstanceOut)
    for (int di = 0; di < d.instanceCount; di++) {
      final int ob = di * 24;
      if (di == 0) {
        instOut[0] = scaleX;
        instOut[1] = 0.0;
        instOut[2] = offsetX;
        instOut[3] = 1.0;
        instOut[4] = 0.0;
        instOut[5] = scaleY;
        instOut[6] = offsetY;
        instOut[7] = 1.0;
        instOut[8] = 1.0;
        instOut[9] = 1.0;
        instOut[10] = 1.0;
        instOut[11] = 1.0;
        instOut[12] = 0.0;
        instOut[13] = 0.0;
        instOut[14] = 0.0;
        instOut[15] = 0.0;
        instOut[16] = 0.0;
        instOut[17] = 1.0;
        instOut[18] = 0.0;
        instOut[19] = 0.0;
        instOut[20] = -1.0;
        instOut[21] = 0.0;
        instOut[22] = 0.0;
        instOut[23] = 0.0;
        continue;
      }

      final int db = di * 36;
      final int nodeIdx = _f2i(draws[db + 16]);
      final int repIdx = _f2i(draws[db + 17]);
      final int copyIdx = _f2i(draws[db + 18]);
      final int packedMeta = _f2i(draws[db + 19]);

      double w00 = 1.0, w01 = 0.0, w02 = 0.0;
      double w10 = 0.0, w11 = 1.0, w12 = 0.0;
      double alpha = 1.0;
      bool visible = true;
      double f = mainFrame;

      if (repIdx >= 0 && repIdx * 16 + 15 < reps.length) {
        final int rb = repIdx * 16;
        final int trCopies = _f2i(reps[rb + 11]);
        final int trOffset = _f2i(reps[rb + 12]);
        final double copies =
            _evalMultiClipScalarTrack(d, trCopies, f, reps[rb + 0])
                .roundToDouble();
        final double off =
            _evalMultiClipScalarTrack(d, trOffset, f, reps[rb + 1]);
        if (copyIdx >= copies || copies <= 0.0) {
          visible = false;
        } else {
          final double k = copyIdx + off;
          final double frac = copyIdx / math.max(copies, 1.0);
          alpha *= reps[rb + 2] + (reps[rb + 3] - reps[rb + 2]) * frac;
          final double sx = (reps[rb + 8] - 1.0).abs() > 1e-6
              ? math.pow(math.max(reps[rb + 8], 1e-5), k).toDouble()
              : 1.0;
          final double sy = (reps[rb + 9] - 1.0).abs() > 1e-6
              ? math.pow(math.max(reps[rb + 9], 1e-5), k).toDouble()
              : 1.0;
          final double rot = reps[rb + 10] * k;
          final double cr = math.cos(rot);
          final double sr = math.sin(rot);
          final double ax = reps[rb + 4];
          final double ay = reps[rb + 5];
          final double px = reps[rb + 6];
          final double py = reps[rb + 7];
          w00 = cr * sx;
          w01 = -sr * sy;
          w02 = px * k + ax - (cr * sx * ax - sr * sy * ay);
          w10 = sr * sx;
          w11 = cr * sy;
          w12 = py * k + ay - (sr * sx * ax + cr * sy * ay);
        }
      }

      if (nodeIdx >= 0 && nodeIdx < d.nodeCount) {
        final int nb = nodeIdx * 40;
        final int trTimeRemap = _f2i(nodes[nb + 39]);
        if (trTimeRemap >= 0) {
          f = _evalMultiClipScalarTrack(d, trTimeRemap, mainFrame, 0.0) *
              nodes[nb + 18];
          final double nearInt = f.roundToDouble();
          if ((f - nearInt).abs() < 1e-3) f = nearInt;
        } else {
          f = f - nodes[nb + 18];
        }
      }

      int cur = nodeIdx;
      int childOrdinal = -1;
      bool childNeedsSoloCheck = false;
      for (int depth = 0;
          depth < 24 && cur >= 0 && cur < d.nodeCount;
          depth++) {
        final int lo = cur * 8;
        final int lflags = _f2i(nodeLocals[lo + 7]);
        if ((lflags & 1) == 0) {
          visible = false;
          break;
        }
        if (childNeedsSoloCheck) {
          final int activeSolo = (lflags >> 1) & 0x7FFF;
          if (childOrdinal != activeSolo) {
            visible = false;
            break;
          }
        }
        alpha *= nodeLocals[lo + 3];
        final double l00 = nodeLocals[lo + 0];
        final double l01 = nodeLocals[lo + 1];
        final double l02 = nodeLocals[lo + 2];
        final double l10 = nodeLocals[lo + 4];
        final double l11 = nodeLocals[lo + 5];
        final double l12 = nodeLocals[lo + 6];
        final double n00 = l00 * w00 + l01 * w10;
        final double n01 = l00 * w01 + l01 * w11;
        final double n02 = l00 * w02 + l01 * w12 + l02;
        final double n10 = l10 * w00 + l11 * w10;
        final double n11 = l10 * w01 + l11 * w11;
        final double n12 = l10 * w02 + l11 * w12 + l12;
        w00 = n00;
        w01 = n01;
        w02 = n02;
        w10 = n10;
        w11 = n11;
        w12 = n12;

        final int nb = cur * 40;
        final int nflags = _f2i(nodes[nb + 21]);
        childNeedsSoloCheck = (nflags & 16) != 0;
        childOrdinal = _f2i(nodes[nb + 23]);
        cur = _f2i(nodes[nb + 20]);
      }

      final int trColor = _f2i(draws[db + 20]);
      final int trPaintOp = _f2i(draws[db + 21]);
      final int trStrokeW = _f2i(draws[db + 22]);
      final int trDashOff = _f2i(draws[db + 23]);
      final int trGradStart = _f2i(draws[db + 24]);
      final int trGradEnd = _f2i(draws[db + 25]);
      final int trTrimStart = _f2i(draws[db + 26]);
      final int trTrimEnd = _f2i(draws[db + 27]);
      final int trTrimOff = _f2i(draws[db + 28]);

      final double paintOp =
          _evalMultiClipScalarTrack(d, trPaintOp, f, draws[db + 8])
              .clamp(0.0, 1.0);
      alpha *= paintOp;

      final double baseStrokeW = draws[db + 9];
      final double strokeW =
          _evalMultiClipScalarTrack(d, trStrokeW, f, baseStrokeW);
      final double strokeScale =
          baseStrokeW > 1e-5 ? (strokeW / baseStrokeW) : 1.0;
      if (baseStrokeW > 0.0 && strokeW <= 1e-4) {
        visible = false;
      }

      if (!visible || alpha <= 1e-4) {
        instOut[ob + 0] = 0.0;
        instOut[ob + 1] = 0.0;
        instOut[ob + 2] = 2.0;
        instOut[ob + 3] = -1.0;
        instOut[ob + 4] = 0.0;
        instOut[ob + 5] = 0.0;
        instOut[ob + 6] = 2.0;
        for (int k = 7; k < 20; k++) {
          instOut[ob + k] = 0.0;
        }
        instOut[ob + 20] = -1.0;
        instOut[ob + 21] = 0.0;
        instOut[ob + 22] = 0.0;
        instOut[ob + 23] = 0.0;
        continue;
      }

      final double ndc00 = w00 * scaleX;
      final double ndc01 = w01 * scaleX;
      final double ndc02 = w02 * scaleX + offsetX;
      final double ndc10 = w10 * scaleY;
      final double ndc11 = w11 * scaleY;
      final double ndc12 = w12 * scaleY + offsetY;

      double colR = draws[db + 0];
      double colG = draws[db + 1];
      double colB = draws[db + 2];
      double colA = draws[db + 3];
      if (trColor >= 0) {
        final int fb = ((colA * 255).round().clamp(0, 255) << 24) |
            ((colR * 255).round().clamp(0, 255) << 16) |
            ((colG * 255).round().clamp(0, 255) << 8) |
            (colB * 255).round().clamp(0, 255);
        final int evalC = _evalMultiClipColorTrack(d, trColor, f, fb);
        colA = ((evalC >>> 24) & 0xFF) / 255.0;
        colR = ((evalC >>> 16) & 0xFF) / 255.0;
        colG = ((evalC >>> 8) & 0xFF) / 255.0;
        colB = (evalC & 0xFF) / 255.0;
      }

      final (double gsx, double gsy) = _evalMultiClipVec2Track(
          d, trGradStart, f, draws[db + 4], draws[db + 5]);
      final (double gex, double gey) = _evalMultiClipVec2Track(
          d, trGradEnd, f, draws[db + 6], draws[db + 7]);
      double gRad = draws[db + 11];
      final int gradKind = (packedMeta >> 12) & 7;
      if (gradKind == 1 && (trGradStart >= 0 || trGradEnd >= 0)) {
        final double dx = gex - gsx;
        final double dy = gey - gsy;
        gRad = math.sqrt(dx * dx + dy * dy);
      }
      final double focalOffX = draws[db + 34];
      final double focalOffY = draws[db + 35];

      final double trimS =
          _evalMultiClipScalarTrack(d, trTrimStart, f, draws[db + 12]);
      final double trimE =
          _evalMultiClipScalarTrack(d, trTrimEnd, f, draws[db + 13]);
      final double trimO =
          _evalMultiClipScalarTrack(d, trTrimOff, f, draws[db + 14]);
      final double tMin = math.min(trimS, trimE).clamp(0.0, 1.0);
      final double tMax = math.max(trimS, trimE).clamp(0.0, 1.0);
      final double trimSpan = tMax - tMin;
      double outTrimS = 0.0;
      double outTrimE = 1.0;
      if ((packedMeta & (1 << 18)) != 0) {
        if (trimSpan <= 1e-4) {
          outTrimS = 1.0;
          outTrimE = 0.0;
        } else if (trimSpan >= 0.9999) {
          outTrimS = 0.0;
          outTrimE = 1.0;
        } else {
          double ns = tMin + trimO;
          double ne = tMax + trimO;
          final double shift = ns.floorToDouble();
          ns -= shift;
          ne -= shift;
          if (ne <= 1.00001) {
            outTrimS = ns;
            outTrimE = math.min(ne, 1.0);
          } else {
            outTrimS = ns;
            outTrimE = ne - 1.0;
          }
        }
      }

      final int trDashArray = _f2i(draws[db + 32]);
      final int trGradRowV = _f2i(draws[db + 33]);
      final double dashOff =
          _evalMultiClipScalarTrack(d, trDashOff, f, draws[db + 10]);
      final (double rawDashOn, double rawDashPer) = _evalMultiClipVec2Track(
        d,
        trDashArray,
        f,
        draws[db + 29],
        draws[db + 15],
      );
      final double dashOn = math.max(rawDashOn, 0.0);
      final double dashPeriod = math.max(rawDashPer, 0.0);

      double gradRowV = draws[db + 30];
      if (gradRowV >= 0.0) {
        final int stride = d.clipTrackStride;
        if (trGradRowV >= 0 &&
            d.clipCount > 1 &&
            stride > 0 &&
            trGradRowV < stride &&
            _activeClips.isNotEmpty) {
          double rowA = gradRowV;
          double rowB = -1.0;
          double mixW = 0.0;
          final int nClips = math.min(_activeClips.length, 8);
          for (int i = 0; i < nClips; i++) {
            final (int cid, double cFrame, double cw) = _activeClips[i];
            if (cw <= 1e-4 || cid < 0 || cid >= d.clipCount) continue;
            final int ti = cid * stride + trGradRowV;
            if (ti * 4 + 1 < d.trackHeaders.length &&
                d.trackHeaders[ti * 4 + 1] > 0) {
              final double cv = _evalScalarTrack(d, ti, cFrame, gradRowV);
              if (cw >= 0.9999) {
                rowA = cv;
                rowB = -1.0;
                mixW = 0.0;
              } else {
                rowB = cv;
                mixW = cw.clamp(0.0, 1.0);
              }
            }
          }
          gradRowV = rowA;
          colR = rowA;
          colG = rowB;
          colB = mixW;
          colA = gradKind == 1 ? focalOffY : 0.0;
        } else {
          gradRowV = _evalMultiClipScalarTrack(d, trGradRowV, f, gradRowV);
          colR = gradRowV;
          colG = -1.0;
          colB = 0.0;
          colA = gradKind == 1 ? focalOffY : 0.0;
        }
      }

      final double tileMode = ((packedMeta >> 15) & 3).toDouble();
      final double gradKindAndTile = gradKind + tileMode * 8.0;
      final double capFlag = draws[db + 31];
      final double capSignedHalfW = capFlag > 0.5
          ? (strokeW * 0.5)
          : (capFlag < -0.5 ? (-strokeW * 0.5) : 0.0);

      instOut[ob + 0] = ndc00;
      instOut[ob + 1] = ndc01;
      instOut[ob + 2] = ndc02;
      instOut[ob + 3] = alpha;
      instOut[ob + 4] = ndc10;
      instOut[ob + 5] = ndc11;
      instOut[ob + 6] = ndc12;
      instOut[ob + 7] = strokeScale;
      instOut[ob + 8] = colR;
      instOut[ob + 9] = colG;
      instOut[ob + 10] = colB;
      instOut[ob + 11] = colA;
      instOut[ob + 12] = gsx;
      instOut[ob + 13] = gsy;
      instOut[ob + 14] = gradKind == 1 ? gRad : gex;
      instOut[ob + 15] = gradKind == 1 ? focalOffX : gey;
      instOut[ob + 16] = outTrimS;
      instOut[ob + 17] = outTrimE;
      instOut[ob + 18] = dashOff;
      instOut[ob + 19] = dashPeriod;
      instOut[ob + 20] = gradRowV;
      instOut[ob + 21] = gradKindAndTile;
      instOut[ob + 22] = dashOn;
      instOut[ob + 23] = capSignedHalfW;
    }

    if (d.instanceCount > 0) {
      _instanceOutBuf!.overwrite(instOut.buffer.asByteData());
      _instanceOutBuf!.flush();
    }

    // 3. MorphEval
    final int morphDispatchCount = d.morphVertMap.length ~/ 2;
    if (morphDispatchCount > 0) {
      final Uint32List groups = d.morphGroups;
      final Uint32List vmap = d.morphVertMap;
      final Float32List poses = d.morphPoses;
      final Uint32List mclips = d.morphClipEntries;

      (double, double) evalMorphPose(
        int trackIdx,
        int poseBase,
        int poseVertCount,
        int localV,
        double f,
      ) {
        final (int idx0, int idx1, double u) =
            _findMorphKeySpanCpu(d, trackIdx, f);
        final int p0 = (poseBase + idx0 * poseVertCount + localV) * 2;
        final int p1 = (poseBase + idx1 * poseVertCount + localV) * 2;
        return (
          poses[p0] + (poses[p1] - poses[p0]) * u,
          poses[p0 + 1] + (poses[p1 + 1] - poses[p0 + 1]) * u,
        );
      }

      for (int gi = 0; gi < morphDispatchCount; gi++) {
        final int grpIdx = vmap[gi * 2];
        final int localV = vmap[gi * 2 + 1];
        final int gb = grpIdx * 8;
        final int trackIdx = groups[gb + 0];
        final int poseVertCount = groups[gb + 1];
        final int poseBase = groups[gb + 2];
        final int outBase = groups[gb + 3];
        final int rawTrRemap = groups[gb + 4];
        final int trTimeRemap =
            rawTrRemap >= 0x80000000 ? rawTrRemap - 0x100000000 : rawTrRemap;
        final double timeSlot = _u2f(groups[gb + 5]);
        final int restPoseOrClipBase = groups[gb + 6];
        final int ownerClip = groups[gb + 7];

        double vx;
        double vy;
        if (ownerClip == 0xFFFFFFFE) {
          final int rp = (poseBase + localV) * 2;
          vx = poses[rp];
          vy = poses[rp + 1];
          if (d.clipCount > 1 && _activeClips.isNotEmpty) {
            final int nClips = math.min(_activeClips.length, 8);
            for (int ci = 0; ci < nClips; ci++) {
              final (int cid, double cFrame, double cw) = _activeClips[ci];
              if (cw <= 1e-4 || cid < 0 || cid >= d.clipCount) continue;
              final int ceIdx = (restPoseOrClipBase + cid) * 2;
              final int ceTrack = mclips[ceIdx];
              if (ceTrack != 0xFFFFFFFF) {
                final (double mx, double my) = evalMorphPose(
                  ceTrack,
                  mclips[ceIdx + 1],
                  poseVertCount,
                  localV,
                  cFrame,
                );
                final double w = cw.clamp(0.0, 1.0);
                vx += (mx - vx) * w;
                vy += (my - vy) * w;
              }
            }
          } else {
            final int ceIdx = restPoseOrClipBase * 2;
            final int ceTrack = mclips[ceIdx];
            if (ceTrack != 0xFFFFFFFF) {
              double f0 = mainFrame;
              if (trTimeRemap >= 0) {
                f0 =
                    _evalScalarTrack(d, trTimeRemap, mainFrame, 0.0) * timeSlot;
                final double nearInt = f0.roundToDouble();
                if ((f0 - nearInt).abs() < 1e-3) f0 = nearInt;
              } else {
                f0 -= timeSlot;
              }
              (vx, vy) = evalMorphPose(
                ceTrack,
                mclips[ceIdx + 1],
                poseVertCount,
                localV,
                f0,
              );
            }
          }
        } else if (restPoseOrClipBase > 0 &&
            ((d.clipCount > 1 && _activeClips.isNotEmpty) || ownerClip > 0)) {
          final int rp =
              (poseBase + restPoseOrClipBase * poseVertCount + localV) * 2;
          vx = poses[rp];
          vy = poses[rp + 1];
          if (d.clipCount > 1 && _activeClips.isNotEmpty) {
            final int nClips = math.min(_activeClips.length, 8);
            for (int ci = 0; ci < nClips; ci++) {
              final (int cid, double cFrame, double cw) = _activeClips[ci];
              if (cw <= 1e-4 || cid != ownerClip) continue;
              final (double mx, double my) = evalMorphPose(
                trackIdx,
                poseBase,
                poseVertCount,
                localV,
                cFrame,
              );
              final double w = cw.clamp(0.0, 1.0);
              vx += (mx - vx) * w;
              vy += (my - vy) * w;
            }
          }
        } else {
          double f0 = mainFrame;
          if (trTimeRemap >= 0) {
            f0 = _evalScalarTrack(d, trTimeRemap, mainFrame, 0.0) * timeSlot;
            final double nearInt = f0.roundToDouble();
            if ((f0 - nearInt).abs() < 1e-3) f0 = nearInt;
          } else {
            f0 -= timeSlot;
          }
          (vx, vy) = evalMorphPose(
            trackIdx,
            poseBase,
            poseVertCount,
            localV,
            f0,
          );
        }

        final int outOff = (outBase + localV) * 2;
        morphVerts[outOff] = vx;
        morphVerts[outOff + 1] = vy;
      }
    }

    // 4. SkinEval
    if (d.skinVertCount > 0) {
      final Uint32List sGroups = d.skinGroups;
      final Float32List sTendons = d.skinTendons;
      final Float32List sVerts = d.skinVertices;
      final Uint32List sVmap = d.skinVertMap;

      (double, double, double, double, double, double) computeWorld(
        int nodeIdx,
      ) {
        double w00 = 1.0, w01 = 0.0, w02 = 0.0;
        double w10 = 0.0, w11 = 1.0, w12 = 0.0;
        int cur = nodeIdx;
        for (int depth = 0;
            depth < 24 && cur >= 0 && cur < d.nodeCount;
            depth++) {
          final int lo = cur * 8;
          final double l00 = nodeLocals[lo + 0];
          final double l01 = nodeLocals[lo + 1];
          final double l02 = nodeLocals[lo + 2];
          final double l10 = nodeLocals[lo + 4];
          final double l11 = nodeLocals[lo + 5];
          final double l12 = nodeLocals[lo + 6];
          final double n00 = l00 * w00 + l01 * w10;
          final double n01 = l00 * w01 + l01 * w11;
          final double n02 = l00 * w02 + l01 * w12 + l02;
          final double n10 = l10 * w00 + l11 * w10;
          final double n11 = l10 * w01 + l11 * w11;
          final double n12 = l10 * w02 + l11 * w12 + l12;
          w00 = n00;
          w01 = n01;
          w02 = n02;
          w10 = n10;
          w11 = n11;
          w12 = n12;
          cur = _f2i(nodes[cur * 40 + 20]);
        }
        return (w00, w01, w02, w10, w11, w12);
      }

      for (int si = 0; si < d.skinVertCount; si++) {
        final int grpIdx = sVmap[si * 2];
        final int localV = sVmap[si * 2 + 1];
        final int gb = grpIdx * 4;
        final int rawShapeNode = sGroups[gb + 0];
        final int shapeNodeIdx = rawShapeNode >= 0x80000000
            ? rawShapeNode - 0x100000000
            : rawShapeNode;
        final int tendonOff = sGroups[gb + 1];
        final int tendonCnt = sGroups[gb + 2];
        final int outIdx = (sGroups[gb + 3] + localV) * 2;

        final double baseX = sVerts[si * 4 + 0];
        final double baseY = sVerts[si * 4 + 1];
        final int pIdxs = _f2u(sVerts[si * 4 + 2]);
        final int pVals = _f2u(sVerts[si * 4 + 3]);

        double is00 = 1.0, is01 = 0.0, is02 = 0.0;
        double is10 = 0.0, is11 = 1.0, is12 = 0.0;
        if (shapeNodeIdx >= 0) {
          final (
            double sw00,
            double sw01,
            double sw02,
            double sw10,
            double sw11,
            double sw12
          ) = computeWorld(shapeNodeIdx);
          final double det = sw00 * sw11 - sw01 * sw10;
          if (det.abs() > 1e-12) {
            final double invDet = 1.0 / det;
            final double ia = sw11 * invDet;
            final double ic = -sw01 * invDet;
            final double ib = -sw10 * invDet;
            final double id = sw00 * invDet;
            is00 = ia;
            is01 = ic;
            is02 = -(ia * sw02 + ic * sw12);
            is10 = ib;
            is11 = id;
            is12 = -(ib * sw02 + id * sw12);
          }
        }

        double acc00 = 0.0, acc01 = 0.0, acc02 = 0.0;
        double acc10 = 0.0, acc11 = 0.0, acc12 = 0.0;
        double wSum = 0.0;
        for (int k = 0; k < 4; k++) {
          final int shift = k * 8;
          final int wByte = (pVals >>> shift) & 0xFF;
          if (wByte == 0) continue;
          final int bIdx = (pIdxs >>> shift) & 0xFF;
          if (bIdx >= tendonCnt) continue;
          final double w = wByte / 255.0;
          final int tb = (tendonOff + bIdx) * 8;
          final double t00 = sTendons[tb + 0];
          final double t01 = sTendons[tb + 1];
          final double t02 = sTendons[tb + 2];
          final int boneNode = _f2i(sTendons[tb + 3]);
          final double t10 = sTendons[tb + 4];
          final double t11 = sTendons[tb + 5];
          final double t12 = sTendons[tb + 6];
          double bm00 = t00, bm01 = t01, bm02 = t02;
          double bm10 = t10, bm11 = t11, bm12 = t12;
          if (boneNode >= 0) {
            final (
              double bw00,
              double bw01,
              double bw02,
              double bw10,
              double bw11,
              double bw12
            ) = computeWorld(boneNode);
            bm00 = bw00 * t00 + bw01 * t10;
            bm01 = bw00 * t01 + bw01 * t11;
            bm02 = bw00 * t02 + bw01 * t12 + bw02;
            bm10 = bw10 * t00 + bw11 * t10;
            bm11 = bw10 * t01 + bw11 * t11;
            bm12 = bw10 * t02 + bw11 * t12 + bw12;
          }
          acc00 += bm00 * w;
          acc01 += bm01 * w;
          acc02 += bm02 * w;
          acc10 += bm10 * w;
          acc11 += bm11 * w;
          acc12 += bm12 * w;
          wSum += w;
        }

        if (wSum < 1e-4) {
          morphVerts[outIdx] = baseX;
          morphVerts[outIdx + 1] = baseY;
        } else {
          final double wx = acc00 * baseX + acc01 * baseY + acc02;
          final double wy = acc10 * baseX + acc11 * baseY + acc12;
          morphVerts[outIdx] = is00 * wx + is01 * wy + is02;
          morphVerts[outIdx + 1] = is10 * wx + is11 * wy + is12;
        }
      }
    }

    if (morphDispatchCount > 0 || d.skinVertCount > 0) {
      _dynamicMorphVertBuf!.overwrite(morphVerts.buffer.asByteData());
      _dynamicMorphVertBuf!.flush();
    }
  }

  static (int k0, int k1, double u) _findKeyframeSpanCpu(
    VgpuData d,
    int trackIdx,
    double frame,
  ) {
    final int base = d.trackHeaders[trackIdx * 4];
    final int cnt = d.trackHeaders[trackIdx * 4 + 1];
    final int stride = d.trackHeaders[trackIdx * 4 + 3];
    final Float32List kf = d.keyframeFloats;
    if (cnt <= 1 || frame <= kf[base]) return (base, base, 0.0);
    final int last = base + (cnt - 1) * stride;
    if (frame >= kf[last]) return (last, last, 0.0);
    int lo = 0;
    int hi = cnt - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      if (kf[base + mid * stride] <= frame) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final int k0 = base + lo * stride;
    final int k1 = base + hi * stride;
    final double mode = kf[k0 + 1];
    if (mode < 0.5) return (k0, k1, 0.0);
    final double t0 = kf[k0];
    final double t1 = kf[k1];
    double u = t1 > t0 ? ((frame - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
    if (mode > 1.5) {
      u = _solveCubicEase(u, kf[k0 + 2], kf[k0 + 3], kf[k0 + 4], kf[k0 + 5]);
    }
    return (k0, k1, u);
  }

  static (int idx0, int idx1, double u) _findMorphKeySpanCpu(
    VgpuData d,
    int trackIdx,
    double frame,
  ) {
    final int base = d.trackHeaders[trackIdx * 4];
    final int cnt = d.trackHeaders[trackIdx * 4 + 1];
    final int stride = d.trackHeaders[trackIdx * 4 + 3];
    final Float32List kf = d.keyframeFloats;
    if (cnt <= 1 || frame <= kf[base]) return (0, 0, 0.0);
    if (frame >= kf[base + (cnt - 1) * stride]) return (cnt - 1, cnt - 1, 0.0);
    int lo = 0;
    int hi = cnt - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      if (kf[base + mid * stride] <= frame) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final int k0 = base + lo * stride;
    final int k1 = base + hi * stride;
    final double mode = kf[k0 + 1];
    if (mode < 0.5) return (lo, hi, 0.0);
    final double t0 = kf[k0];
    final double t1 = kf[k1];
    double u = t1 > t0 ? ((frame - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
    if (mode > 1.5) {
      u = _solveCubicEase(u, kf[k0 + 2], kf[k0 + 3], kf[k0 + 4], kf[k0 + 5]);
    }
    return (lo, hi, u);
  }

  double _evalMultiClipScalarTrack(
    VgpuData d,
    int trackIdx,
    double frame,
    double fallback,
  ) {
    if (trackIdx < 0) return fallback;
    final int stride = d.clipTrackStride;
    if (d.clipCount <= 1 ||
        stride <= 0 ||
        trackIdx >= stride ||
        _activeClips.isEmpty) {
      return _evalScalarTrack(d, trackIdx, frame, fallback);
    }
    double val = fallback;
    for (final (int cid, double cFrame, double cw) in _activeClips) {
      if (cw <= 1e-4 || cid < 0 || cid >= d.clipCount) continue;
      final int ti = cid * stride + trackIdx;
      if (ti * 4 + 1 < d.trackHeaders.length &&
          d.trackHeaders[ti * 4 + 1] > 0) {
        final double cv = _evalScalarTrack(d, ti, cFrame, fallback);
        val = val + (cv - val) * cw.clamp(0.0, 1.0);
      }
    }
    return val;
  }

  (double, double) _evalMultiClipVec2Track(
    VgpuData d,
    int trackIdx,
    double frame,
    double fallbackX,
    double fallbackY,
  ) {
    if (trackIdx < 0) return (fallbackX, fallbackY);
    final int stride = d.clipTrackStride;
    if (d.clipCount <= 1 ||
        stride <= 0 ||
        trackIdx >= stride ||
        _activeClips.isEmpty) {
      return _evalVec2Track(d, trackIdx, frame, fallbackX, fallbackY);
    }
    double vx = fallbackX;
    double vy = fallbackY;
    for (final (int cid, double cFrame, double cw) in _activeClips) {
      if (cw <= 1e-4 || cid < 0 || cid >= d.clipCount) continue;
      final int ti = cid * stride + trackIdx;
      if (ti * 4 + 1 < d.trackHeaders.length &&
          d.trackHeaders[ti * 4 + 1] > 0) {
        final (double cx, double cy) =
            _evalVec2Track(d, ti, cFrame, fallbackX, fallbackY);
        final double w = cw.clamp(0.0, 1.0);
        vx = vx + (cx - vx) * w;
        vy = vy + (cy - vy) * w;
      }
    }
    return (vx, vy);
  }

  int _evalMultiClipColorTrack(
    VgpuData d,
    int trackIdx,
    double frame,
    int fallbackArgb,
  ) {
    if (trackIdx < 0) return fallbackArgb;
    final int stride = d.clipTrackStride;
    if (d.clipCount <= 1 ||
        stride <= 0 ||
        trackIdx >= stride ||
        _activeClips.isEmpty) {
      return _evalColorTrack(d, trackIdx, frame, fallbackArgb);
    }
    double a = ((fallbackArgb >>> 24) & 0xFF).toDouble();
    double r = ((fallbackArgb >>> 16) & 0xFF).toDouble();
    double g = ((fallbackArgb >>> 8) & 0xFF).toDouble();
    double b = (fallbackArgb & 0xFF).toDouble();
    for (final (int cid, double cFrame, double cw) in _activeClips) {
      if (cw <= 1e-4 || cid < 0 || cid >= d.clipCount) continue;
      final int ti = cid * stride + trackIdx;
      if (ti * 4 + 1 < d.trackHeaders.length &&
          d.trackHeaders[ti * 4 + 1] > 0) {
        final int c = _evalColorTrack(d, ti, cFrame, fallbackArgb);
        final double w = cw.clamp(0.0, 1.0);
        a = a + (((c >>> 24) & 0xFF) - a) * w;
        r = r + (((c >>> 16) & 0xFF) - r) * w;
        g = g + (((c >>> 8) & 0xFF) - g) * w;
        b = b + ((c & 0xFF) - b) * w;
      }
    }
    return (a.round().clamp(0, 255) << 24) |
        (r.round().clamp(0, 255) << 16) |
        (g.round().clamp(0, 255) << 8) |
        b.round().clamp(0, 255);
  }

  static double _evalScalarTrack(
    VgpuData d,
    int trackIdx,
    double frame,
    double fallback,
  ) {
    if (trackIdx < 0 || trackIdx * 4 + 3 >= d.trackHeaders.length) {
      return fallback;
    }
    final int base = d.trackHeaders[trackIdx * 4];
    final int cnt = d.trackHeaders[trackIdx * 4 + 1];
    final int stride = d.trackHeaders[trackIdx * 4 + 3];
    if (cnt <= 0 || base + 6 >= d.keyframeFloats.length) return fallback;
    final Float32List kf = d.keyframeFloats;
    if (cnt == 1 || frame <= kf[base]) return kf[base + 6];
    final int last = base + (cnt - 1) * stride;
    if (frame >= kf[last]) return kf[last + 6];
    int lo = 0;
    int hi = cnt - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      if (kf[base + mid * stride] <= frame) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final int k0 = base + lo * stride;
    final int k1 = base + hi * stride;
    final double mode = kf[k0 + 1];
    if (mode < 0.5) return kf[k0 + 6];
    final double t0 = kf[k0];
    final double t1 = kf[k1];
    double u = t1 > t0 ? ((frame - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
    if (mode > 1.5) {
      u = _solveCubicEase(u, kf[k0 + 2], kf[k0 + 3], kf[k0 + 4], kf[k0 + 5]);
    }
    return kf[k0 + 6] + (kf[k1 + 6] - kf[k0 + 6]) * u;
  }

  static (double, double) _evalVec2Track(
    VgpuData d,
    int trackIdx,
    double frame,
    double fallbackX,
    double fallbackY,
  ) {
    if (trackIdx < 0 || trackIdx * 4 + 3 >= d.trackHeaders.length) {
      return (fallbackX, fallbackY);
    }
    final int base = d.trackHeaders[trackIdx * 4];
    final int cnt = d.trackHeaders[trackIdx * 4 + 1];
    final int stride = d.trackHeaders[trackIdx * 4 + 3];
    if (cnt <= 0 || base + 7 >= d.keyframeFloats.length) {
      return (fallbackX, fallbackY);
    }
    final Float32List kf = d.keyframeFloats;
    if (cnt == 1 || frame <= kf[base]) return (kf[base + 6], kf[base + 7]);
    final int last = base + (cnt - 1) * stride;
    if (frame >= kf[last]) return (kf[last + 6], kf[last + 7]);
    int lo = 0;
    int hi = cnt - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      if (kf[base + mid * stride] <= frame) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final int k0 = base + lo * stride;
    final int k1 = base + hi * stride;
    final double mode = kf[k0 + 1];
    if (mode < 0.5) return (kf[k0 + 6], kf[k0 + 7]);
    final double t0 = kf[k0];
    final double t1 = kf[k1];
    double u = t1 > t0 ? ((frame - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
    if (mode > 1.5) {
      u = _solveCubicEase(u, kf[k0 + 2], kf[k0 + 3], kf[k0 + 4], kf[k0 + 5]);
    }
    final double p0x = kf[k0 + 6];
    final double p0y = kf[k0 + 7];
    final double p1x = kf[k1 + 6];
    final double p1y = kf[k1 + 7];
    final int vtype = d.trackHeaders[trackIdx * 4 + 2];
    if (vtype == 5 && k0 + 11 < kf.length) {
      final double outX = kf[k0 + 8];
      final double outY = kf[k0 + 9];
      final double inX = kf[k0 + 10];
      final double inY = kf[k0 + 11];
      if (outX * outX + outY * outY + inX * inX + inY * inY > 1e-8) {
        final double su = u.clamp(0.0, 1.0);
        final double mu = 1.0 - su;
        final double c1x = p0x + outX;
        final double c1y = p0y + outY;
        final double c2x = p1x + inX;
        final double c2y = p1y + inY;
        final double b0 = mu * mu * mu;
        final double b1 = 3.0 * mu * mu * su;
        final double b2 = 3.0 * mu * su * su;
        final double b3 = su * su * su;
        return (
          b0 * p0x + b1 * c1x + b2 * c2x + b3 * p1x,
          b0 * p0y + b1 * c1y + b2 * c2y + b3 * p1y,
        );
      }
    }
    return (
      p0x + (p1x - p0x) * u,
      p0y + (p1y - p0y) * u,
    );
  }

  static int _evalColorTrack(
    VgpuData d,
    int trackIdx,
    double frame,
    int fallbackArgb,
  ) {
    if (trackIdx < 0 || trackIdx * 4 + 3 >= d.trackHeaders.length) {
      return fallbackArgb;
    }
    final int base = d.trackHeaders[trackIdx * 4];
    final int cnt = d.trackHeaders[trackIdx * 4 + 1];
    final int stride = d.trackHeaders[trackIdx * 4 + 3];
    if (cnt <= 0 || base + 9 >= d.keyframeFloats.length) return fallbackArgb;
    final Float32List kf = d.keyframeFloats;
    int packRgba(double r, double g, double b, double a) {
      final int ia = (a * 255.0).round().clamp(0, 255);
      final int ir = (r * 255.0).round().clamp(0, 255);
      final int ig = (g * 255.0).round().clamp(0, 255);
      final int ib = (b * 255.0).round().clamp(0, 255);
      return (ia << 24) | (ir << 16) | (ig << 8) | ib;
    }

    if (cnt == 1 || frame <= kf[base]) {
      return packRgba(kf[base + 6], kf[base + 7], kf[base + 8], kf[base + 9]);
    }
    final int last = base + (cnt - 1) * stride;
    if (frame >= kf[last]) {
      return packRgba(kf[last + 6], kf[last + 7], kf[last + 8], kf[last + 9]);
    }
    int lo = 0;
    int hi = cnt - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      if (kf[base + mid * stride] <= frame) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final int k0 = base + lo * stride;
    final int k1 = base + hi * stride;
    final double mode = kf[k0 + 1];
    if (mode < 0.5) {
      return packRgba(kf[k0 + 6], kf[k0 + 7], kf[k0 + 8], kf[k0 + 9]);
    }
    final double t0 = kf[k0];
    final double t1 = kf[k1];
    double u = t1 > t0 ? ((frame - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
    if (mode > 1.5) {
      u = _solveCubicEase(u, kf[k0 + 2], kf[k0 + 3], kf[k0 + 4], kf[k0 + 5]);
    }
    return packRgba(
      kf[k0 + 6] + (kf[k1 + 6] - kf[k0 + 6]) * u,
      kf[k0 + 7] + (kf[k1 + 7] - kf[k0 + 7]) * u,
      kf[k0 + 8] + (kf[k1 + 8] - kf[k0 + 8]) * u,
      kf[k0 + 9] + (kf[k1 + 9] - kf[k0 + 9]) * u,
    );
  }

  static double _solveCubicEase(
    double x,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;
    if ((x1 - y1).abs() < 1e-5 && (x2 - y2).abs() < 1e-5) return x;
    final double ax = 3.0 * x1 - 3.0 * x2 + 1.0;
    final double bx = 3.0 * x2 - 6.0 * x1;
    final double cx = 3.0 * x1;
    double t = x;
    for (int i = 0; i < 6; i++) {
      final double xt = ((ax * t + bx) * t + cx) * t - x;
      final double dxt = (3.0 * ax * t + 2.0 * bx) * t + cx;
      if (dxt.abs() < 1e-6) break;
      t = (t - xt / dxt).clamp(0.0, 1.0);
    }
    final double mt = 1.0 - t;
    return 3.0 * mt * mt * t * y1 + 3.0 * mt * t * t * y2 + t * t * t;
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
