// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Compiles an optimized [IrDocument] into a GPU-ready `.vgpu` binary asset
/// targeting Flutter GPU (`package:flutter_gpu/gpu.dart`).
///
/// Exploits AOT pre-tessellation, static batch coalescing, GPU compute
/// animation & morph evaluation (`NodeEval`, `InstanceEval`, `MorphEval`),
/// hardware instancing for Repeaters, hardware stencil-then-cover fills &
/// vector masks, 256×N gradient LUT textures, and native raster bitmap quads.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';
import 'codec_emitter.dart';

part 'flutter_gpu_backend_geometry.dart';
part 'flutter_gpu_backend_mipmaps.dart';
part 'flutter_gpu_backend_morph.dart';
part 'flutter_gpu_backend_parametric.dart';
part 'flutter_gpu_backend_scene.dart';
part 'flutter_gpu_backend_shapes.dart';
part 'flutter_gpu_backend_skinning.dart';
part 'flutter_gpu_backend_static_batch.dart';
part 'flutter_gpu_backend_strokes.dart';
part 'flutter_gpu_backend_tracks.dart';

/// Configuration options for [FlutterGpuBackend].
final class FlutterGpuOptions {
  /// Creates a [FlutterGpuOptions].
  const FlutterGpuOptions({
    this.flattenTolerance = 0.12,
    this.maxSubdivisionsPerCurve = 24,
    this.clipIndex = 0,
    this.compress = true,
    this.enableStaticBatching = true,
    this.enableEarClipping = true,
    this.enableStateMachine,
    this.halfMorphPoses,
    this.maxCompression,
    this.rawImageTrailer = true,
    this.generateImageMipmaps = false,
  });

  /// Maximum chord error in design units when flattening Bézier curves.
  final double flattenTolerance;

  /// Hard upper bound on subdivisions per Bézier segment.
  final int maxSubdivisionsPerCurve;

  /// Animation clip index to lower into `.vgpu` (defaults to clip 0).
  final int clipIndex;

  /// Whether to zlib-compress the emitted `.vgpu` payload.
  final bool compress;

  /// Whether consecutive fully static solid shapes are coalesced into a single
  /// pre-transformed draw call (`VgpuCmdOp.drawStaticBatch`).
  final bool enableStaticBatching;

  /// Whether simple non-self-intersecting concave polygons are ear-clip
  /// triangulated AOT into direct draws / static batches instead of 2-pass
  /// hardware stencil-then-cover.
  final bool enableEarClipping;

  /// Controls multi-clip interactive StateMachine packing (`H-GPU-6`).
  ///
  /// - `true`: pack all clips and `stateMachineBytes` for GPU state machines.
  /// - `false`: single-clip [clipIndex] only (maximum static batching).
  /// - `null` (default): auto-enable for compact interactive state-machine
  ///   widgets (`nodes <= 32`).
  final bool? enableStateMachine;

  /// Controls IEEE 754 `fp16` packing of `morphPoses`
  /// (`kVgpuFlagHalfMorphPoses`).
  ///
  /// - `true`: pack morph poses as `fp16` `vec2` pairs when all coordinates
  ///   fit within `±65504.0`, halving GPU VRAM and `.vgpu` disk size.
  /// - `false`: emit full `float32` morph poses.
  /// - `null` (default): auto-enable when `doc.codecFlags` enables
  ///   [CodecFlags.fp16Paths] (i.e., `OptimizationGoal.size`).
  final bool? halfMorphPoses;

  /// Controls maximum zlib compression level (level 9) for `.vgpu` payloads.
  ///
  /// - `true`: use zlib level 9 (`maxCompression: true`).
  /// - `false`: use default zlib compression level 6.
  /// - `null` (default): auto-enable when `doc.codecFlags` enables
  ///   [CodecFlags.fp16Paths] (i.e., `OptimizationGoal.size`).
  final bool? maxCompression;

  /// Whether pre-compressed embedded images (PNG/JPEG/WebP, `>= 256` bytes)
  /// bypass zlib and are stored verbatim in a `.vgpu` trailing section
  /// (`kVgpuFlagRawImageTrailer`).
  final bool rawImageTrailer;

  /// Whether to generate compile-time Lanczos-3 mipmap pyramids for embedded
  /// raster images (`kVgpuFlagHasImageMipmaps`, `L-ENG-3`).
  ///
  /// Defaults to `false` to avoid `+33%` asset-size overhead when sprites are
  /// drawn near 1:1 scale. Enable for SVGA or bitmap-heavy assets containing
  /// high-frequency textures that are heavily downscaled at runtime.
  final bool generateImageMipmaps;
}

/// Output produced by [FlutterGpuBackend.emit].
final class FlutterGpuOutput {
  /// Creates a [FlutterGpuOutput].
  const FlutterGpuOutput({
    required this.data,
    required this.bytes,
    required this.drawCommandCount,
    required this.staticBatchCount,
    required this.vertexCount,
    required this.trackCount,
    required this.warnings,
  });

  /// Decoded [VgpuData] structure.
  final VgpuData data;

  /// Serialized `.vgpu` binary bytes.
  final Uint8List bytes;

  /// Number of recorded GPU commands in the command tape.
  final int drawCommandCount;

  /// Number of merged static batch draw calls.
  final int staticBatchCount;

  /// Total static + stroke + fill + image vertices pre-tessellated AOT.
  final int vertexCount;

  /// Number of GPU compute keyframe tracks emitted.
  final int trackCount;

  /// Advisory warnings for any unsupported or approximated IR features.
  final List<String> warnings;
}

/// Compiles an [IrDocument] into a compact `.vgpu` binary stream for Flutter GPU.
final class FlutterGpuBackend {
  /// Creates a [FlutterGpuBackend].
  const FlutterGpuBackend({this.options = const FlutterGpuOptions()});

  /// Backend code-generation options.
  final FlutterGpuOptions options;

  /// Compiles [doc] into [FlutterGpuOutput].
  FlutterGpuOutput emit(IrDocument doc) {
    if (doc.compositions.isEmpty) {
      throw StateError('IrDocument contains no compositions.');
    }

    final _GpuEmitter em = _GpuEmitter(doc: doc, options: options);
    return em.build();
  }
}

// =============================================================================
// INTERNAL EMITTER
// =============================================================================

final class _GpuEmitter {
  _GpuEmitter({required this.doc, required this.options});

  final IrDocument doc;
  final FlutterGpuOptions options;

  final List<String> warnings = <String>[];

  // Track tables (for GPU compute shaders)
  final List<int> trackHeaders = <int>[]; // 4 u32 per track
  final List<double> kfFloats = <double>[];
  final Map<int, int> _irTrackToGpuTrack = <int, int>{};
  final Map<(TrackTargetKind, int, int, AnimatedProperty), int>
      _multiClipTrackSlots =
      <(TrackTargetKind, int, int, AnimatedProperty), int>{};
  int _multiClipCount = 1;
  int _multiClipStride = 0;

  // Motion path samples (vec4: x, y, angle, 0)
  final List<double> motionSamples = <double>[];
  final Map<int, (int start, int count)> _motionCache = <int, (int, int)>{};

  // Flat scene nodes (10 vec4 = 40 floats per node)
  final List<double> nodeStatics = <double>[];
  final List<bool> _nodeWorldTransformStatic = <bool>[];
  final List<Affine2D> _nodeWorldAffine = <Affine2D>[];
  int nodeCount = 0;

  // Draw instances (8 vec4 = 32 floats per instance; index 0 is reserved root viewport)
  final List<double> drawDefs = <double>[];
  int instanceCount = 0;

  // Repeaters (4 vec4 = 16 floats per repeater)
  final List<double> repeaterDefs = <double>[];
  int repeaterCount = 0;

  // Morph tables
  final List<int> morphGroups = <int>[]; // 8 u32 (2 uvec4) per group
  final List<int> morphVertMap = <int>[]; // 2 u32 per morphed vertex
  final List<double> morphPoses = <double>[]; // 2 f32 per pose vertex
  final List<int> morphClipEntries = <int>[]; // 2 u32 per (group, clip)
  int morphVertCount = 0;
  final Map<
          (int geomId, int isStroke, int strokeHash, int trRemap, int timeKey),
          _MorphMeshInfo>
      _morphMeshCache = <(int, int, int, int, int), _MorphMeshInfo>{};

  // GPU skeletal skinning tables (`SkinEval`, writes into shared DynamicVertices)
  final List<int> skinGroups =
      <int>[]; // 4 u32 per group: [shapeNodeIdx, tendonOff, tendonCnt, outBase]
  final List<double> skinTendons = <double>[]; // 8 f32 (2 vec4) per tendon
  final List<double> skinVertices =
      <double>[]; // 4 f32 (1 vec4) per skinned vertex
  final List<int> skinVertMap =
      <int>[]; // 2 u32 per skinned vertex: [groupIdx, localVertIdx]
  int skinVertCount = 0;
  final Map<int, IrGeometrySkin> _skinByGeomId = <int, IrGeometrySkin>{};
  final List<_PendingGpuSkinGroup> _pendingSkinGroups =
      <_PendingGpuSkinGroup>[];

  // Geometry vertex/index buffers
  final List<double> fillVerts = <double>[]; // 2 f32 per vert
  final List<int> fillIndices = <int>[];
  final List<double> staticVerts =
      <double>[]; // 6 f32 per vert (x, y, r, g, b, a)
  final List<int> staticIndices = <int>[];
  final List<double> strokeVerts =
      <double>[]; // 8 f32 per vert (x, y, dx, dy, normArc, rawArc, normDenom, isClosed)
  final List<int> strokeIndices = <int>[];
  final List<double> imageVerts = <double>[]; // 4 f32 per vert (x, y, u, v)
  final List<int> imageIndices = <int>[];

  // Gradient LUT (256 RGBA8 pixels per row)
  final List<int> gradLutBytes = <int>[];
  final Map<int, int> _shaderIdToLutRow = <int, int>{};
  final Map<int, int> _shaderIdToGradRowVTrack = <int, int>{};
  int gradLutRows = 0;

  // Command tape (12 int32s per command)
  final List<int> commands = <int>[];

  // Active static batch coalescing state
  int? _openStaticBatchCmdOffset;
  int _openStaticBlendMode = -1;
  int _openStaticClipMask = -1;
  int _staticBatchCount = 0;

  // Track lookup for active clip (and per-clip lookups when multi-clip SM is enabled)
  late final IrAnimation? _clip;
  late final List<IrTrack> _irTracks;
  final Map<(TrackTargetKind, int, int, AnimatedProperty), int> _trackLookup =
      <(TrackTargetKind, int, int, AnimatedProperty), int>{};
  final List<Map<(TrackTargetKind, int, int, AnimatedProperty), IrTrack>>
      _clipTrackLookups =
      <Map<(TrackTargetKind, int, int, AnimatedProperty), IrTrack>>[];

  // Precomp-flattening: maps (compIdx, nodeId) -> children list
  final List<Map<int, List<IrNode>>> _childrenByComp =
      <Map<int, List<IrNode>>>[];
  final List<Map<int, IrNode>> _nodeByIdByComp = <Map<int, IrNode>>[];
  final List<List<IrNode>> _rootsByComp = <List<IrNode>>[];

  // Clip stencil bit stack (`0x80` outer, `0x40` inner)
  int _activeClipMask = 0;
  int _clipDepth = 0;

  // Offscreen slot allocator (0 = main offscreen, 1 = matte offscreen)
  int _offscreenDepth = 0;

  // Scratch for int<->float bit reinterpret
  final ByteData _bits = ByteData(4);

  /// Artboard-scaled flattening tolerance (keeps small viewBoxes like 24x24
  /// razor-smooth when scaled to 256x256–512x512).
  double _effectiveTol = 0.20;

  double _i2f(int v) {
    _bits.setInt32(0, v, Endian.little);
    return _bits.getFloat32(0, Endian.little);
  }

  double _u2f(int v) {
    _bits.setUint32(0, v & 0xFFFFFFFF, Endian.little);
    return _bits.getFloat32(0, Endian.little);
  }

  int _f2i(double v) {
    _bits.setFloat32(0, v, Endian.little);
    return _bits.getInt32(0, Endian.little);
  }

  int _f2u(double v) {
    _bits.setFloat32(0, v, Endian.little);
    return _bits.getUint32(0, Endian.little);
  }

  FlutterGpuOutput build() {
    _initActiveClipTracks();
    final int rootCompIdx =
        doc.defaultCompositionIndex.clamp(0, doc.compositions.length - 1);
    final int totalRootNodes = doc.compositions[rootCompIdx].nodes.length;
    final bool packMultiClipSm = doc.stateMachines.isNotEmpty &&
        doc.animations.length > 1 &&
        (options.enableStateMachine ?? (totalRootNodes <= 64));

    _emitDocumentCompatibilityWarnings(totalRootNodes, packMultiClipSm);
    final Uint8List? stateMachineBytes =
        packMultiClipSm ? _packMultiClipStateMachine() : null;

    _allocDrawDefZero();
    _buildGradientLutsAndTracks();
    _buildCompositionHierarchies();

    final IrComposition rootComp = doc.compositions[rootCompIdx];
    final double width = doc.width > 0
        ? doc.width
        : (rootComp.width > 0 ? rootComp.width : 512.0);
    final double height = doc.height > 0
        ? doc.height
        : (rootComp.height > 0 ? rootComp.height : 512.0);
    _effectiveTol = options.flattenTolerance *
        (math.min(width, height) / 512.0).clamp(0.015, 1.0);
    final double fps = _clip?.fps ?? doc.fps;

    for (final IrGeometrySkin skin in doc.skins) {
      _skinByGeomId[skin.geometryId] = skin;
    }

    final Map<int, int> rootCompGpuNodes = <int, int>{};
    for (final IrNode root in _rootsByComp[rootCompIdx]) {
      _emitSubtree(
        compIdx: rootCompIdx,
        node: root,
        gpuParentIdx: -1,
        parentIsSolo: false,
        soloOrdinal: 0,
        staticWorldAffine: Affine2D.identity,
        staticWorldOpacity: 1.0,
        ancestorIsStatic: true,
        timeOffset: 0.0,
        timeRemapGpuTrack: -1,
        timeRemapFps: fps,
        drawingAsMatte: false,
        compGpuNodes: rootCompGpuNodes,
      );
    }

    _resolveSkinTendons();
    _closeStaticBatch();
    if (options.enableStaticBatching) {
      _coalesceStaticBatches();
    }
    _pruneDeadNodes();

    final List<VgpuImageAsset> gpuImages = _buildVgpuImages(
      doc.images,
      generateMipmaps: options.generateImageMipmaps,
    );

    final VgpuData data = VgpuData(
      width: width,
      height: height,
      fps: fps,
      inPoint: _clip?.inPoint ?? doc.inPoint,
      outPoint: _clip?.outPoint ?? doc.outPoint,
      clipToBounds: doc.compositions[rootCompIdx].clipToBounds,
      nodeCount: nodeCount,
      instanceCount: instanceCount,
      repeaterCount: repeaterCount,
      morphVertCount: morphVertCount,
      gradLutRows: gradLutRows,
      trackHeaders: Uint32List.fromList(trackHeaders),
      keyframeFloats: Float32List.fromList(kfFloats),
      motionSamples: Float32List.fromList(motionSamples),
      nodeStatics: Float32List.fromList(nodeStatics),
      drawDefs: Float32List.fromList(drawDefs),
      repeaterDefs: Float32List.fromList(repeaterDefs),
      morphGroups: Uint32List.fromList(morphGroups),
      morphVertMap: Uint32List.fromList(morphVertMap),
      morphPoses: Float32List.fromList(morphPoses),
      fillVertices: Float32List.fromList(fillVerts),
      fillIndices: Uint32List.fromList(fillIndices),
      staticFillVertices: Float32List.fromList(staticVerts),
      staticFillIndices: Uint32List.fromList(staticIndices),
      strokeVertices: Float32List.fromList(strokeVerts),
      strokeIndices: Uint32List.fromList(strokeIndices),
      imageVertices: Float32List.fromList(imageVerts),
      imageIndices: Uint32List.fromList(imageIndices),
      gradLutRgba: Uint8List.fromList(gradLutBytes),
      commands: Int32List.fromList(commands),
      images: gpuImages,
      clipCount: _multiClipCount,
      clipTrackStride: _multiClipStride,
      stateMachineBytes: stateMachineBytes,
      skinVertCount: skinVertCount,
      skinGroups: Uint32List.fromList(skinGroups),
      skinTendons: Float32List.fromList(skinTendons),
      skinVertices: Float32List.fromList(skinVertices),
      skinVertMap: Uint32List.fromList(skinVertMap),
      morphClipEntries: Uint32List.fromList(morphClipEntries),
    );

    final bool sizeMode = (doc.codecFlags & CodecFlags.fp16Paths) != 0;
    final Uint8List bytes = VgpuCodec.encode(
      data,
      compress: options.compress,
      maxCompression: options.maxCompression ?? sizeMode,
      halfMorphPoses: options.halfMorphPoses ?? sizeMode,
      rawImageTrailer: options.rawImageTrailer,
    );
    final int totalVerts = (fillVerts.length ~/ 2) +
        (staticVerts.length ~/ 6) +
        (strokeVerts.length ~/ 8) +
        (imageVerts.length ~/ 4) +
        morphVertCount;

    return FlutterGpuOutput(
      data: data,
      bytes: bytes,
      drawCommandCount: data.commandCount,
      staticBatchCount: _staticBatchCount,
      vertexCount: totalVerts,
      trackCount: trackHeaders.length ~/ 4,
      warnings: warnings,
    );
  }

  void _initActiveClipTracks() {
    _clip = doc.animations.isNotEmpty
        ? doc.animations[options.clipIndex.clamp(0, doc.animations.length - 1)]
        : null;
    _irTracks = _clip?.tracks ?? const <IrTrack>[];
    for (int i = 0; i < _irTracks.length; i++) {
      final IrTrack tr = _irTracks[i];
      final int keyComp =
          tr.targetKind == TrackTargetKind.node ? tr.compositionIndex : 0;
      _trackLookup[(tr.targetKind, keyComp, tr.targetId, tr.property)] = i;
    }
  }

  void _emitDocumentCompatibilityWarnings(
    int totalRootNodes,
    bool packMultiClipSm,
  ) {
    if (doc.stateMachines.isNotEmpty &&
        doc.animations.length > 1 &&
        options.enableStateMachine == null &&
        totalRootNodes > 64) {
      warnings.add(
        'Multi-clip StateMachine packing auto-disabled in VGPU because root '
        'composition has $totalRootNodes nodes (> 64); pass '
        'FlutterGpuOptions(enableStateMachine: true) to override.',
      );
    }
    final List<(int count, String message)> featureWarnings = <(int, String)>[
      (
        doc.dataBindings.length,
        'Document contains ${doc.dataBindings.length} DataBind(s) which are '
            'not evaluated in VGPU.',
      ),
      (
        doc.artboardLists.length,
        'Document contains ${doc.artboardLists.length} ArtboardList(s) which '
            'are not supported in VGPU.',
      ),
      (
        doc.nestedStateMachines.length,
        'Document contains ${doc.nestedStateMachines.length} '
            'NestedStateMachine(s) which are not supported in VGPU.',
      ),
      (
        doc.followPaths.length,
        'Document contains ${doc.followPaths.length} FollowPathConstraint(s) '
            'which are not supported in VGPU.',
      ),
      (
        doc.liveConstraints.length,
        'Document contains ${doc.liveConstraints.length} LiveConstraint(s) '
            'which are not supported in VGPU.',
      ),
    ];
    for (final (int count, String msg) in featureWarnings) {
      if (count > 0) warnings.add(msg);
    }
    if (doc.viewModels.isNotEmpty && !packMultiClipSm) {
      warnings.add(
        'Document contains ${doc.viewModels.length} ViewModel(s) which are '
        'omitted when multi-clip StateMachine packing is disabled in VGPU.',
      );
    }
    if (doc.vmListenerActions.isNotEmpty ||
        doc.stateMachines.any((IrStateMachine sm) => sm.listeners.isNotEmpty)) {
      warnings.add(
        'StateMachine / ViewModel pointer listeners are not supported in VGPU.',
      );
    }
  }

  Uint8List _packMultiClipStateMachine() {
    for (final IrStateMachine sm in doc.stateMachines) {
      _warnIfStateMachineExceedsBlendCap(sm);
    }
    _multiClipCount = doc.animations.length;
    for (final IrAnimation anim in doc.animations) {
      final Map<(TrackTargetKind, int, int, AnimatedProperty), IrTrack> cMap =
          <(TrackTargetKind, int, int, AnimatedProperty), IrTrack>{};
      for (final IrTrack tr in anim.tracks) {
        final int keyComp =
            tr.targetKind == TrackTargetKind.node ? tr.compositionIndex : 0;
        final (TrackTargetKind, int, int, AnimatedProperty) key =
            (tr.targetKind, keyComp, tr.targetId, tr.property);
        cMap[key] = tr;
        if (tr.property != AnimatedProperty.pathVertices) {
          _multiClipTrackSlots.putIfAbsent(
            key,
            () => _multiClipTrackSlots.length,
          );
        }
      }
      _clipTrackLookups.add(cMap);
    }
    _multiClipStride = _multiClipTrackSlots.length;
    if (_multiClipStride > 0) {
      _packMultiClipTrackTable();
    }
    final IrDocument metaDoc = IrDocument(
      width: doc.width,
      height: doc.height,
      fps: doc.fps,
      inPoint: doc.inPoint,
      outPoint: doc.outPoint,
      sourceFormat: doc.sourceFormat,
      defaultCompositionIndex: doc.defaultCompositionIndex,
      compositions: <IrComposition>[
        for (final IrComposition c in doc.compositions)
          IrComposition(
            name: c.name,
            width: c.width,
            height: c.height,
            clipToBounds: c.clipToBounds,
          ),
      ],
      animations: <IrAnimation>[
        for (final IrAnimation a in doc.animations)
          IrAnimation(
            name: a.name,
            compositionIndex: a.compositionIndex,
            fps: a.fps,
            inPoint: a.inPoint,
            outPoint: a.outPoint,
            loopMode: a.loopMode,
          ),
      ],
      stateMachines: doc.stateMachines,
      viewModelEnums: doc.viewModelEnums,
      viewModels: doc.viewModels,
      viewModelInstances: doc.viewModelInstances,
      compositionViewModelIds: doc.compositionViewModelIds,
      vmTransitionConditions: doc.vmTransitionConditions,
      vmListenerActions: doc.vmListenerActions,
    );
    return const CodecEmitter().emitBytes(metaDoc);
  }

  void _warnIfStateMachineExceedsBlendCap(IrStateMachine sm) {
    int maxBlendChildren = 0;
    int maxConcurrentSlots = 0;
    for (final IrStateMachineLayer layer in sm.layers) {
      int layerMaxSlots = 1;
      for (final IrState st in layer.states) {
        maxBlendChildren = math.max(maxBlendChildren, st.blendChildren.length);
        layerMaxSlots = math.max(layerMaxSlots, st.blendChildren.length);
      }
      maxConcurrentSlots += layerMaxSlots;
    }
    if (sm.layers.length > 8 ||
        maxBlendChildren > 8 ||
        maxConcurrentSlots > 8) {
      warnings.add(
        'StateMachine "${sm.name}" may exceed the VGPU 8-slot active clip '
        'blend cap (layers=${sm.layers.length}, '
        'maxBlendChildren=$maxBlendChildren, '
        'maxConcurrentSlots=$maxConcurrentSlots); excess active clips will '
        'be truncated.',
      );
    }
  }

  void _packMultiClipTrackTable() {
    trackHeaders.addAll(
      List<int>.filled(_multiClipCount * _multiClipStride * 4, 0),
    );
    for (int ci = 0; ci < _multiClipCount; ci++) {
      for (final IrTrack tr in doc.animations[ci].tracks) {
        if (tr.property == AnimatedProperty.gradientStops) continue;
        final int keyComp =
            tr.targetKind == TrackTargetKind.node ? tr.compositionIndex : 0;
        final int? slot = _multiClipTrackSlots[(
          tr.targetKind,
          keyComp,
          tr.targetId,
          tr.property
        )];
        if (slot == null) continue;
        final (int kfOff, int kfCnt, int vtype, int stride) =
            _appendTrackKeyframes(tr);
        final int hBase = (ci * _multiClipStride + slot) * 4;
        trackHeaders[hBase + 0] = kfOff;
        trackHeaders[hBase + 1] = kfCnt;
        trackHeaders[hBase + 2] = vtype;
        trackHeaders[hBase + 3] = stride;
      }
    }
  }

  void _buildGradientLutsAndTracks() {
    final Map<int, List<_GradLutEntry>> pendingAnimGrad =
        <int, List<_GradLutEntry>>{};
    final Map<int, Map<int, List<_GradLutEntry>>> pendingMultiClipGrad =
        <int, Map<int, List<_GradLutEntry>>>{};

    for (int sid = 0; sid < doc.shaders.length; sid++) {
      final IrShader sh = doc.shaders[sid];
      if (sh.kind == ShaderKind.customGlsl) {
        warnings.add(
          'Shader #$sid uses ShaderKind.customGlsl '
          '("${sh.customShaderName ?? ''}") which is not supported in VGPU; '
          'falling back to solid/linear fill.',
        );
        continue;
      }
      if (sh.kind != ShaderKind.linearGradient &&
          sh.kind != ShaderKind.radialGradient &&
          sh.kind != ShaderKind.sweepGradient) {
        continue;
      }
      _bakeShaderGradientLut(
        sid,
        sh,
        pendingAnimGrad,
        pendingMultiClipGrad,
      );
    }

    for (final MapEntry<int, List<_GradLutEntry>> e
        in pendingAnimGrad.entries) {
      _shaderIdToGradRowVTrack[e.key] = _internGradRowVTrack(e.value);
    }
    for (final MapEntry<int, Map<int, List<_GradLutEntry>>> e
        in pendingMultiClipGrad.entries) {
      final int sid = e.key;
      final int slot = _multiClipTrackSlots[(
        TrackTargetKind.shader,
        0,
        sid,
        AnimatedProperty.gradientStops
      )]!;
      for (final MapEntry<int, List<_GradLutEntry>> ce in e.value.entries) {
        final int kfOffset = _appendGradRowVKeyframes(ce.value);
        final int hBase = (ce.key * _multiClipStride + slot) * 4;
        trackHeaders[hBase + 0] = kfOffset;
        trackHeaders[hBase + 1] = ce.value.length;
        trackHeaders[hBase + 2] = 0; // scalar
        trackHeaders[hBase + 3] = 7;
      }
      _shaderIdToGradRowVTrack[sid] = slot;
    }
  }

  void _bakeShaderGradientLut(
    int sid,
    IrShader sh,
    Map<int, List<_GradLutEntry>> pendingAnimGrad,
    Map<int, Map<int, List<_GradLutEntry>>> pendingMultiClipGrad,
  ) {
    if (_multiClipCount > 1 && _multiClipStride > 0) {
      final int? slot = _multiClipTrackSlots[(
        TrackTargetKind.shader,
        0,
        sid,
        AnimatedProperty.gradientStops
      )];
      if (slot != null) {
        final Map<int, List<_GradLutEntry>> perClip =
            _bakeMultiClipGradientEntries(sid);
        if (perClip.isNotEmpty) {
          _shaderIdToLutRow[sid] = _bakeGradientLutRow(sh);
          pendingMultiClipGrad[sid] = perClip;
          return;
        }
      }
    }
    final int? stopsIrIdx = _lookupIrTrack(
      TrackTargetKind.shader,
      0,
      sid,
      AnimatedProperty.gradientStops,
    );
    if (stopsIrIdx != null && _irTracks[stopsIrIdx].keyframes.length >= 2) {
      final List<_GradLutEntry> entries =
          _bakeAnimatedGradientLutRows(_irTracks[stopsIrIdx]);
      if (entries.isNotEmpty) {
        _shaderIdToLutRow[sid] = entries.first.$2;
        pendingAnimGrad[sid] = entries;
        return;
      }
    }
    _shaderIdToLutRow[sid] = _bakeGradientLutRow(sh);
  }

  Map<int, List<_GradLutEntry>> _bakeMultiClipGradientEntries(int sid) {
    final Map<int, List<_GradLutEntry>> perClip = <int, List<_GradLutEntry>>{};
    for (int ci = 0; ci < _multiClipCount; ci++) {
      final IrTrack? tr = _clipTrackLookups[ci]
          [(TrackTargetKind.shader, 0, sid, AnimatedProperty.gradientStops)];
      if (tr == null || tr.keyframes.isEmpty) continue;
      final List<_GradLutEntry> entries = _bakeAnimatedGradientLutRows(tr);
      if (entries.isNotEmpty) perClip[ci] = entries;
    }
    return perClip;
  }

  void _buildCompositionHierarchies() {
    for (final IrComposition comp in doc.compositions) {
      final Map<int, IrNode> byId = <int, IrNode>{};
      final Map<int, List<IrNode>> kids = <int, List<IrNode>>{};
      final List<IrNode> roots = <IrNode>[];
      for (final IrNode n in comp.nodes) {
        byId[n.id] = n;
        kids[n.id] = <IrNode>[];
      }
      for (final IrNode n in comp.nodes) {
        if (n.parentId >= 0 && kids.containsKey(n.parentId)) {
          kids[n.parentId]!.add(n);
        } else {
          roots.add(n);
        }
      }
      _nodeByIdByComp.add(byId);
      _childrenByComp.add(kids);
      _rootsByComp.add(roots);
    }
  }
}

final class _Contour {
  const _Contour(this.points, {required this.closed});
  final List<(double, double)> points;
  final bool closed;
}

typedef _StencilMeshInfo = _MorphMeshInfo;

final class _MorphMeshInfo {
  const _MorphMeshInfo({
    required this.fanIndexOff,
    required this.fanIndexCnt,
    required this.coverIndexOff,
    required this.coverIndexCnt,
    this.isConvexDirect = false,
  });
  final int fanIndexOff;
  final int fanIndexCnt;
  final int coverIndexOff;
  final int coverIndexCnt;
  final bool isConvexDirect;
}

typedef _NodeEmitCtx = ({
  int compIdx,
  IrNode node,
  int gpuNodeIdx,
  Affine2D worldAffine,
  double worldOpacity,
  bool subtreeIsStatic,
  double timeOffset,
  int timeRemapGpuTrack,
  double timeRemapFps,
  Map<int, int> compGpuNodes,
  int hierarchyDepth,
});

final class _StrokeMeshInfo {
  const _StrokeMeshInfo({
    required this.indexOff,
    required this.indexCnt,
    required this.coverIndexOff,
    required this.coverIndexCnt,
  });
  final int indexOff;
  final int indexCnt;
  final int coverIndexOff;
  final int coverIndexCnt;
}

final class _PendingGpuSkinGroup {
  const _PendingGpuSkinGroup({
    required this.tendonOff,
    required this.skin,
    required this.compGpuNodes,
  });
  final int tendonOff;
  final IrGeometrySkin skin;
  final Map<int, int> compGpuNodes;
}

final class _SkinnedContour {
  const _SkinnedContour({
    required this.baseCoords,
    required this.restCoords,
    required this.packedIdxs,
    required this.packedVals,
    required this.closed,
  });
  final List<double> baseCoords;
  final List<double> restCoords;
  final List<int> packedIdxs;
  final List<int> packedVals;
  final bool closed;
}

const _MorphMeshInfo _emptyMorphMesh = _MorphMeshInfo(
  fanIndexOff: 0,
  fanIndexCnt: 0,
  coverIndexOff: 0,
  coverIndexCnt: 0,
);

/// Mutable 2D axis-aligned bounding box preserving exact `double` NaN
/// comparison semantics (`x < minX`, never `math.min`/`math.max`).
final class _Bounds2D {
  double minX = double.infinity;
  double minY = double.infinity;
  double maxX = double.negativeInfinity;
  double maxY = double.negativeInfinity;

  void include(double x, double y) {
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
  }

  void includePoints(Iterable<(double, double)> pts) {
    for (final (double x, double y) in pts) {
      include(x, y);
    }
  }

  void includeFlatCoords(List<double> coords) {
    for (int i = 0; i + 1 < coords.length; i += 2) {
      include(coords[i], coords[i + 1]);
    }
  }

  void includeContours(Iterable<_Contour> contours) {
    for (final _Contour c in contours) {
      includePoints(c.points);
    }
  }

  bool contains(double x, double y) =>
      x >= minX && x <= maxX && y >= minY && y <= maxY;

  bool overlaps(_Bounds2D other) => !(maxX < other.minX ||
      other.maxX < minX ||
      maxY < other.minY ||
      other.maxY < minY);
}
