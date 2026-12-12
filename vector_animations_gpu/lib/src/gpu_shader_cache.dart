// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Shared Flutter GPU shader library, compute pipelines, render pipelines, and
/// reusable fullscreen quad geometry shared across all `.vgpu` animations.
library;

import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_gpu/gpu.dart' as gpu;

/// Default Flutter asset key for the compiled shared shader bundle.
const String kVectorGpuShaderBundleAsset =
    'packages/vector_animations_gpu/assets/vector_gpu.shaderbundle';

/// Caches compiled Flutter GPU compute & render pipelines for a [gpu.GpuContext].
final class FlutterGpuPipelineCache {
  FlutterGpuPipelineCache._({
    required this.gpuContext,
    required gpu.ShaderLibrary library,
    required this.supportsCompute,
    required gpu.ComputePipeline? nodeEvalPipeline,
    required gpu.ComputePipeline? instanceEvalPipeline,
    required gpu.ComputePipeline? morphEvalPipeline,
    required gpu.ComputePipeline? skinEvalPipeline,
    required gpu.RenderPipeline fillPipeline,
    required gpu.RenderPipeline staticFillPipeline,
    required gpu.RenderPipeline stencilPipeline,
    required gpu.RenderPipeline strokePipeline,
    required gpu.RenderPipeline imagePipeline,
    required gpu.RenderPipeline imageMorphPipeline,
    required gpu.RenderPipeline blitPipeline,
    required gpu.DeviceBuffer fullscreenQuadVertices,
    required gpu.Texture dummyTexture,
    required gpu.DeviceBuffer dummyStorageBuffer,
    required gpu.BindingSet dummyFillLutBindingSet,
    required gpu.BindingSet dummyStrokeLutBindingSet,
    required gpu.UniformSlot? nodeEvalFrameSlot,
    required gpu.UniformSlot? instanceEvalFrameSlot,
    required gpu.UniformSlot? morphEvalFrameSlot,
    required gpu.UniformSlot? skinEvalFrameSlot,
    required gpu.UniformSlot blitParamsSlot,
    required gpu.UniformSlot blitSrcTexSlot,
    required gpu.UniformSlot blitMatteTexSlot,
    required gpu.BufferView fullscreenQuadView,
  })  : _library = library,
        _nodeEvalPipeline = nodeEvalPipeline,
        _instanceEvalPipeline = instanceEvalPipeline,
        _morphEvalPipeline = morphEvalPipeline,
        _skinEvalPipeline = skinEvalPipeline,
        _fillPipeline = fillPipeline,
        _staticFillPipeline = staticFillPipeline,
        _stencilPipeline = stencilPipeline,
        _strokePipeline = strokePipeline,
        _imagePipeline = imagePipeline,
        _imageMorphPipeline = imageMorphPipeline,
        _blitPipeline = blitPipeline,
        _fullscreenQuadVertices = fullscreenQuadVertices,
        _dummyTexture = dummyTexture,
        _dummyStorageBuffer = dummyStorageBuffer,
        _dummyFillLutBindingSet = dummyFillLutBindingSet,
        _dummyStrokeLutBindingSet = dummyStrokeLutBindingSet,
        _nodeEvalFrameSlot = nodeEvalFrameSlot,
        _instanceEvalFrameSlot = instanceEvalFrameSlot,
        _morphEvalFrameSlot = morphEvalFrameSlot,
        _skinEvalFrameSlot = skinEvalFrameSlot,
        _blitParamsSlot = blitParamsSlot,
        _blitSrcTexSlot = blitSrcTexSlot,
        _blitMatteTexSlot = blitMatteTexSlot,
        _fullscreenQuadView = fullscreenQuadView;

  static FlutterGpuPipelineCache? _shared;
  static Future<FlutterGpuPipelineCache>? _loading;
  static int _loadGeneration = 0;

  bool _isDisposed = false;

  /// Whether [dispose] has been called on this pipeline cache.
  bool get isDisposed => _isDisposed;

  T _require<T>(T? value) {
    if (_isDisposed || value == null) {
      throw StateError('FlutterGpuPipelineCache has been disposed.');
    }
    return value;
  }

  /// Active GPU context.
  final gpu.GpuContext gpuContext;

  gpu.ShaderLibrary? _library;
  gpu.ComputePipeline? _nodeEvalPipeline;
  gpu.ComputePipeline? _instanceEvalPipeline;
  gpu.ComputePipeline? _morphEvalPipeline;
  gpu.ComputePipeline? _skinEvalPipeline;
  gpu.RenderPipeline? _fillPipeline;
  gpu.RenderPipeline? _staticFillPipeline;
  gpu.RenderPipeline? _stencilPipeline;
  gpu.RenderPipeline? _strokePipeline;
  gpu.RenderPipeline? _imagePipeline;
  gpu.RenderPipeline? _imageMorphPipeline;
  gpu.RenderPipeline? _blitPipeline;
  gpu.DeviceBuffer? _fullscreenQuadVertices;
  gpu.Texture? _dummyTexture;
  gpu.DeviceBuffer? _dummyStorageBuffer;
  gpu.BindingSet? _dummyFillLutBindingSet;
  gpu.BindingSet? _dummyStrokeLutBindingSet;
  gpu.UniformSlot? _nodeEvalFrameSlot;
  gpu.UniformSlot? _instanceEvalFrameSlot;
  gpu.UniformSlot? _morphEvalFrameSlot;
  gpu.UniformSlot? _skinEvalFrameSlot;
  gpu.UniformSlot? _blitParamsSlot;
  gpu.UniformSlot? _blitSrcTexSlot;
  gpu.UniformSlot? _blitMatteTexSlot;
  gpu.BufferView? _fullscreenQuadView;

  /// Loaded shared `.shaderbundle`.
  gpu.ShaderLibrary get library => _require(_library);

  /// Whether GPU compute shaders are active on this device.
  final bool supportsCompute;

  /// Compute pipeline: evaluates node tracks & local 2D affine transforms.
  gpu.ComputePipeline? get nodeEvalPipeline =>
      _isDisposed ? null : _nodeEvalPipeline;

  /// Compute pipeline: composes world transforms, repeaters & paint tracks.
  gpu.ComputePipeline? get instanceEvalPipeline =>
      _isDisposed ? null : _instanceEvalPipeline;

  /// Compute pipeline: interpolates morph path vertices into vertex buffer.
  gpu.ComputePipeline? get morphEvalPipeline =>
      _isDisposed ? null : _morphEvalPipeline;

  /// Compute pipeline: evaluates 4-bone 2D affine LBS skinning into vertex buffer.
  gpu.ComputePipeline? get skinEvalPipeline =>
      _isDisposed ? null : _skinEvalPipeline;

  /// Render pipeline: direct convex fills & stencil cover quads (solid/gradient).
  gpu.RenderPipeline get fillPipeline => _require(_fillPipeline);

  /// Render pipeline: merged static solid batches (1 draw call).
  gpu.RenderPipeline get staticFillPipeline => _require(_staticFillPipeline);

  /// Render pipeline: vertex-only stencil fan & clip mask pass.
  gpu.RenderPipeline get stencilPipeline => _require(_stencilPipeline);

  /// Render pipeline: pre-tessellated strokes (dynamic width, trim, dashes).
  gpu.RenderPipeline get strokePipeline => _require(_strokePipeline);

  /// Render pipeline: embedded raster bitmap quads & static UV meshes.
  gpu.RenderPipeline get imagePipeline => _require(_imagePipeline);

  /// Render pipeline: GPU-morphed deformable UV triangle meshes (slot 0 =
  /// dynamic positions from `MorphEval`, slot 1 = static UVs, slot 2 = instance).
  gpu.RenderPipeline get imageMorphPipeline => _require(_imageMorphPipeline);

  /// Render pipeline: offscreen compositing (mattes, blur, tint, opacity).
  gpu.RenderPipeline get blitPipeline => _require(_blitPipeline);

  /// Fullscreen NDC quad (`pos.xy, uv.xy`, 6 vertices = 96 bytes).
  gpu.DeviceBuffer get fullscreenQuadVertices =>
      _require(_fullscreenQuadVertices);

  /// 1×1 opaque white texture used when an animation has no gradient LUT or matte.
  gpu.Texture get dummyTexture => _require(_dummyTexture);

  /// Tiny 64-byte dummy buffer for empty SSBO slots (satisfies reflection validation).
  gpu.DeviceBuffer get dummyStorageBuffer => _require(_dummyStorageBuffer);

  /// Pre-bound `grad_lut` binding set for `FillFrag` pointing to [dummyTexture].
  gpu.BindingSet get dummyFillLutBindingSet =>
      _require(_dummyFillLutBindingSet);

  /// Pre-bound `grad_lut` binding set for `StrokeFrag` pointing to [dummyTexture].
  gpu.BindingSet get dummyStrokeLutBindingSet =>
      _require(_dummyStrokeLutBindingSet);

  /// Cached `FrameParams` uniform slot for `NodeEval`.
  gpu.UniformSlot? get nodeEvalFrameSlot =>
      _isDisposed ? null : _nodeEvalFrameSlot;

  /// Cached `FrameParams` uniform slot for `InstanceEval`.
  gpu.UniformSlot? get instanceEvalFrameSlot =>
      _isDisposed ? null : _instanceEvalFrameSlot;

  /// Cached `FrameParams` uniform slot for `MorphEval`.
  gpu.UniformSlot? get morphEvalFrameSlot =>
      _isDisposed ? null : _morphEvalFrameSlot;

  /// Cached `FrameParams` uniform slot for `SkinEval`.
  gpu.UniformSlot? get skinEvalFrameSlot =>
      _isDisposed ? null : _skinEvalFrameSlot;

  /// Cached `BlitParams` uniform slot for `BlitFrag`.
  gpu.UniformSlot get blitParamsSlot => _require(_blitParamsSlot);

  /// Cached `src_tex` texture slot for `BlitFrag`.
  gpu.UniformSlot get blitSrcTexSlot => _require(_blitSrcTexSlot);

  /// Cached `matte_tex` texture slot for `BlitFrag`.
  gpu.UniformSlot get blitMatteTexSlot => _require(_blitMatteTexSlot);

  /// Cached full-buffer view for [fullscreenQuadVertices].
  gpu.BufferView get fullscreenQuadView => _require(_fullscreenQuadView);

  /// Linear-clamped sampler used for gradient LUT and single-mip textures.
  static final gpu.SamplerOptions linearClampSampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    mipFilter: gpu.MipFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  /// Releases all references to compiled pipelines, dummy textures, and shared
  /// device buffers held by this cache. Safe to call multiple times.
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    if (identical(_shared, this)) {
      _shared = null;
    }
    _library = null;
    _nodeEvalPipeline = null;
    _instanceEvalPipeline = null;
    _morphEvalPipeline = null;
    _skinEvalPipeline = null;
    _fillPipeline = null;
    _staticFillPipeline = null;
    _stencilPipeline = null;
    _strokePipeline = null;
    _imagePipeline = null;
    _imageMorphPipeline = null;
    _blitPipeline = null;
    _fullscreenQuadVertices = null;
    _dummyTexture = null;
    _dummyStorageBuffer = null;
    _dummyFillLutBindingSet = null;
    _dummyStrokeLutBindingSet = null;
    _nodeEvalFrameSlot = null;
    _instanceEvalFrameSlot = null;
    _morphEvalFrameSlot = null;
    _skinEvalFrameSlot = null;
    _blitParamsSlot = null;
    _blitSrcTexSlot = null;
    _blitMatteTexSlot = null;
    _fullscreenQuadView = null;
  }

  /// Clears the shared cached [FlutterGpuPipelineCache] and any in-flight load
  /// so subsequent calls to [load] start fresh.
  static void clearCache({bool disposeShared = false}) {
    _loadGeneration++;
    final FlutterGpuPipelineCache? prev = _shared;
    _shared = null;
    _loading = null;
    if (disposeShared) {
      prev?.dispose();
    }
  }

  /// Loads (or returns cached) [FlutterGpuPipelineCache] from Flutter assets or
  /// explicit [bundleBytes].
  static Future<FlutterGpuPipelineCache> load({
    ByteData? bundleBytes,
    String assetKey = kVectorGpuShaderBundleAsset,
  }) {
    if (bundleBytes != null) {
      return _loadFromBytesDirect(bundleBytes);
    }
    final FlutterGpuPipelineCache? cached = _shared;
    if (cached != null && !cached.isDisposed) {
      return Future<FlutterGpuPipelineCache>.value(cached);
    }
    final Future<FlutterGpuPipelineCache>? inFlight = _loading;
    if (inFlight != null) {
      return inFlight;
    }
    final int gen = _loadGeneration;
    final Future<FlutterGpuPipelineCache> pending = () async {
      try {
        final FlutterGpuPipelineCache cache = await _loadInternal(assetKey);
        if (_loadGeneration == gen) {
          _shared = cache;
        }
        return cache;
      } finally {
        if (_loadGeneration == gen) {
          _loading = null;
        }
      }
    }();
    _loading = pending;
    return pending;
  }

  static Future<FlutterGpuPipelineCache> _loadFromBytesDirect(
    ByteData bundleBytes,
  ) async {
    final gpu.ShaderLibrary? lib =
        await gpu.ShaderLibrary.fromBytes(bundleBytes);
    if (lib == null) {
      throw StateError('Invalid Flutter GPU shader bundle bytes.');
    }
    return _createFromLibrary(lib);
  }

  static Future<FlutterGpuPipelineCache> _loadInternal(String assetKey) async {
    gpu.ShaderLibrary? lib;
    try {
      final ByteData bd = await rootBundle.load(assetKey);
      lib = await gpu.ShaderLibrary.fromBytes(bd);
    } catch (_) {
      if (assetKey == kVectorGpuShaderBundleAsset) {
        try {
          final ByteData bd =
              await rootBundle.load('assets/vector_gpu.shaderbundle');
          lib = await gpu.ShaderLibrary.fromBytes(bd);
        } catch (_) {
          lib = await gpu.ShaderLibrary.fromAsset(assetKey);
        }
      } else {
        lib = await gpu.ShaderLibrary.fromAsset(assetKey);
      }
    }
    if (lib == null) {
      throw StateError(
        'Failed to load Flutter GPU shader bundle ($assetKey).',
      );
    }
    return _createFromLibrary(lib);
  }

  /// Initializes from pre-loaded `.shaderbundle` bytes.
  static Future<FlutterGpuPipelineCache> fromBytes(ByteData bytes) async {
    final gpu.ShaderLibrary? lib = await gpu.ShaderLibrary.fromBytes(bytes);
    if (lib == null) {
      throw StateError('Invalid Flutter GPU shader bundle bytes.');
    }
    final FlutterGpuPipelineCache cache = _createFromLibrary(lib);
    if (_shared == null || _shared!.isDisposed) {
      _shared = cache;
    }
    return cache;
  }

  static FlutterGpuPipelineCache _createFromLibrary(gpu.ShaderLibrary lib) {
    final gpu.GpuContext ctx = gpu.gpuContext;
    final bool compute = ctx.supportsCompute;

    final gpu.ComputePipeline? nodeEval =
        compute ? ctx.createComputePipeline(lib['NodeEval']!) : null;
    final gpu.ComputePipeline? instanceEval =
        compute ? ctx.createComputePipeline(lib['InstanceEval']!) : null;
    final gpu.ComputePipeline? morphEval =
        compute ? ctx.createComputePipeline(lib['MorphEval']!) : null;
    final gpu.ComputePipeline? skinEval = compute && lib['SkinEval'] != null
        ? ctx.createComputePipeline(lib['SkinEval']!)
        : null;

    // Shared 96-byte InstanceOut vertex buffer attribute definitions
    const gpu.VertexAttribute attrXform0 = gpu.VertexAttribute(
      name: 'i_xform0',
      offsetInBytes: 0,
      format: gpu.VertexFormat.float32x4,
    );
    const gpu.VertexAttribute attrXform1 = gpu.VertexAttribute(
      name: 'i_xform1',
      offsetInBytes: 16,
      format: gpu.VertexFormat.float32x4,
    );
    const gpu.VertexAttribute attrColor = gpu.VertexAttribute(
      name: 'i_color',
      offsetInBytes: 32,
      format: gpu.VertexFormat.float32x4,
    );
    const gpu.VertexAttribute attrGrad = gpu.VertexAttribute(
      name: 'i_grad',
      offsetInBytes: 48,
      format: gpu.VertexFormat.float32x4,
    );
    const gpu.VertexAttribute attrTrim = gpu.VertexAttribute(
      name: 'i_trim',
      offsetInBytes: 64,
      format: gpu.VertexFormat.float32x4,
    );
    const gpu.VertexAttribute attrMeta = gpu.VertexAttribute(
      name: 'i_meta',
      offsetInBytes: 80,
      format: gpu.VertexFormat.float32x4,
    );

    final gpu.RenderPipeline fillPipeline = ctx.createRenderPipeline(
      lib['FillVert']!,
      lib['FillFrag']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 8,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(
                name: 'position',
                offsetInBytes: 0,
                format: gpu.VertexFormat.float32x2,
              ),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 96,
            stepMode: gpu.VertexStepMode.instance,
            attributes: <gpu.VertexAttribute>[
              attrXform0,
              attrXform1,
              attrColor,
              attrGrad,
              attrMeta,
            ],
          ),
        ],
      ),
    );

    final gpu.RenderPipeline staticFillPipeline = ctx.createRenderPipeline(
      lib['StaticFillVert']!,
      lib['StaticFillFrag']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 24,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(
                name: 'position',
                offsetInBytes: 0,
                format: gpu.VertexFormat.float32x2,
              ),
              gpu.VertexAttribute(
                name: 'color',
                offsetInBytes: 8,
                format: gpu.VertexFormat.float32x4,
              ),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 96,
            stepMode: gpu.VertexStepMode.instance,
            attributes: <gpu.VertexAttribute>[
              attrXform0,
              attrXform1,
            ],
          ),
        ],
      ),
    );

    final gpu.RenderPipeline stencilPipeline = ctx.createRenderPipeline(
      lib['StencilVert']!,
      lib['StencilFrag']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 8,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(
                name: 'position',
                offsetInBytes: 0,
                format: gpu.VertexFormat.float32x2,
              ),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 96,
            stepMode: gpu.VertexStepMode.instance,
            attributes: <gpu.VertexAttribute>[
              attrXform0,
              attrXform1,
            ],
          ),
        ],
      ),
    );

    final gpu.RenderPipeline strokePipeline = ctx.createRenderPipeline(
      lib['StrokeVert']!,
      lib['StrokeFrag']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 32,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(
                name: 'position',
                offsetInBytes: 0,
                format: gpu.VertexFormat.float32x2,
              ),
              gpu.VertexAttribute(
                name: 'offset_dir',
                offsetInBytes: 8,
                format: gpu.VertexFormat.float32x2,
              ),
              gpu.VertexAttribute(
                name: 'arc_info',
                offsetInBytes: 16,
                format: gpu.VertexFormat.float32x4,
              ),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 96,
            stepMode: gpu.VertexStepMode.instance,
            attributes: <gpu.VertexAttribute>[
              attrXform0,
              attrXform1,
              attrColor,
              attrGrad,
              attrTrim,
              attrMeta,
            ],
          ),
        ],
      ),
    );

    final gpu.RenderPipeline imagePipeline = ctx.createRenderPipeline(
      lib['ImageVert']!,
      lib['ImageFrag']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 16,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(
                name: 'position',
                offsetInBytes: 0,
                format: gpu.VertexFormat.float32x2,
              ),
              gpu.VertexAttribute(
                name: 'uv',
                offsetInBytes: 8,
                format: gpu.VertexFormat.float32x2,
              ),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 96,
            stepMode: gpu.VertexStepMode.instance,
            attributes: <gpu.VertexAttribute>[
              attrXform0,
              attrXform1,
            ],
          ),
        ],
      ),
    );

    final gpu.RenderPipeline imageMorphPipeline = ctx.createRenderPipeline(
      lib['ImageVert']!,
      lib['ImageFrag']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 8,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(
                name: 'position',
                offsetInBytes: 0,
                format: gpu.VertexFormat.float32x2,
              ),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 16,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(
                name: 'uv',
                offsetInBytes: 8,
                format: gpu.VertexFormat.float32x2,
              ),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 96,
            stepMode: gpu.VertexStepMode.instance,
            attributes: <gpu.VertexAttribute>[
              attrXform0,
              attrXform1,
            ],
          ),
        ],
      ),
    );

    final gpu.RenderPipeline blitPipeline = ctx.createRenderPipeline(
      lib['BlitVert']!,
      lib['BlitFrag']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 16,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(
                name: 'position',
                offsetInBytes: 0,
                format: gpu.VertexFormat.float32x2,
              ),
              gpu.VertexAttribute(
                name: 'uv',
                offsetInBytes: 8,
                format: gpu.VertexFormat.float32x2,
              ),
            ],
          ),
        ],
      ),
    );

    // Fullscreen NDC quad: (-1,+1) top-left -> uv (0,0), (+1,-1) bottom-right -> uv (1,1)
    final Float32List quad = Float32List.fromList(<double>[
      -1.0,
      1.0,
      0.0,
      0.0,
      1.0,
      1.0,
      1.0,
      0.0,
      1.0,
      -1.0,
      1.0,
      1.0,
      -1.0,
      1.0,
      0.0,
      0.0,
      1.0,
      -1.0,
      1.0,
      1.0,
      -1.0,
      -1.0,
      0.0,
      1.0,
    ]);
    final gpu.DeviceBuffer fullscreenQuad =
        ctx.createDeviceBufferWithCopy(quad.buffer.asByteData());

    final gpu.Texture dummyTex = ctx.createTexture(
      gpu.StorageMode.hostVisible,
      1,
      1,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableShaderReadUsage: true,
    )..overwrite(
        Uint8List.fromList(<int>[255, 255, 255, 255]).buffer.asByteData());

    final gpu.DeviceBuffer dummySsbo =
        ctx.createDeviceBufferWithCopy(ByteData(256));

    final gpu.BindingSet dummyFillLutSet = ctx.createBindingSet(
      textures: <gpu.UniformSlot, gpu.TextureBinding>{
        fillPipeline.fragmentShader.getUniformSlot('grad_lut'):
            gpu.TextureBinding(dummyTex, sampler: linearClampSampler),
      },
    );
    final gpu.BindingSet dummyStrokeLutSet = ctx.createBindingSet(
      textures: <gpu.UniformSlot, gpu.TextureBinding>{
        strokePipeline.fragmentShader.getUniformSlot('grad_lut'):
            gpu.TextureBinding(dummyTex, sampler: linearClampSampler),
      },
    );

    return FlutterGpuPipelineCache._(
      gpuContext: ctx,
      library: lib,
      supportsCompute: compute,
      nodeEvalPipeline: nodeEval,
      instanceEvalPipeline: instanceEval,
      morphEvalPipeline: morphEval,
      skinEvalPipeline: skinEval,
      fillPipeline: fillPipeline,
      staticFillPipeline: staticFillPipeline,
      stencilPipeline: stencilPipeline,
      strokePipeline: strokePipeline,
      imagePipeline: imagePipeline,
      imageMorphPipeline: imageMorphPipeline,
      blitPipeline: blitPipeline,
      fullscreenQuadVertices: fullscreenQuad,
      dummyTexture: dummyTex,
      dummyStorageBuffer: dummySsbo,
      dummyFillLutBindingSet: dummyFillLutSet,
      dummyStrokeLutBindingSet: dummyStrokeLutSet,
      nodeEvalFrameSlot: nodeEval?.shader.getUniformSlot('FrameParams'),
      instanceEvalFrameSlot: instanceEval?.shader.getUniformSlot('FrameParams'),
      morphEvalFrameSlot: morphEval?.shader.getUniformSlot('FrameParams'),
      skinEvalFrameSlot: skinEval?.shader.getUniformSlot('FrameParams'),
      blitParamsSlot: blitPipeline.fragmentShader.getUniformSlot('BlitParams'),
      blitSrcTexSlot: blitPipeline.fragmentShader.getUniformSlot('src_tex'),
      blitMatteTexSlot: blitPipeline.fragmentShader.getUniformSlot('matte_tex'),
      fullscreenQuadView: gpu.BufferView(
        fullscreenQuad,
        offsetInBytes: 0,
        lengthInBytes: fullscreenQuad.sizeInBytes,
      ),
    );
  }
}
