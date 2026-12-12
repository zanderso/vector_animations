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

import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';
import 'codec_emitter.dart';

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

    // Multi-clip StateMachine packing (`H-GPU-6`): when the document has
    // interactive state machines and multiple clips, pack all clips' tracks
    // into a regular `(clipCount * clipTrackStride)` table so `node_eval.comp`
    // and `instance_eval.comp` can blend up to 4 active clips natively on GPU!
    Uint8List? stateMachineBytes;
    final int totalRootNodes = doc.compositions.isNotEmpty
        ? doc
            .compositions[doc.defaultCompositionIndex
                .clamp(0, doc.compositions.length - 1)]
            .nodes
            .length
        : 0;
    final bool packMultiClipSm = doc.stateMachines.isNotEmpty &&
        doc.animations.length > 1 &&
        (options.enableStateMachine ?? (totalRootNodes <= 64));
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
    if (doc.dataBindings.isNotEmpty) {
      warnings.add(
        'Document contains ${doc.dataBindings.length} DataBind(s) which are '
        'not evaluated in VGPU.',
      );
    }
    if (doc.artboardLists.isNotEmpty) {
      warnings.add(
        'Document contains ${doc.artboardLists.length} ArtboardList(s) which '
        'are not supported in VGPU.',
      );
    }
    if (doc.nestedStateMachines.isNotEmpty) {
      warnings.add(
        'Document contains ${doc.nestedStateMachines.length} '
        'NestedStateMachine(s) which are not supported in VGPU.',
      );
    }
    if (doc.followPaths.isNotEmpty) {
      warnings.add(
        'Document contains ${doc.followPaths.length} FollowPathConstraint(s) '
        'which are not supported in VGPU.',
      );
    }
    if (doc.liveConstraints.isNotEmpty) {
      warnings.add(
        'Document contains ${doc.liveConstraints.length} LiveConstraint(s) '
        'which are not supported in VGPU.',
      );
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
    if (packMultiClipSm) {
      for (final IrStateMachine sm in doc.stateMachines) {
        int maxBlendChildren = 0;
        int maxConcurrentSlots = 0;
        for (final IrStateMachineLayer layer in sm.layers) {
          int layerMaxSlots = 1;
          for (final IrState st in layer.states) {
            if (st.blendChildren.length > maxBlendChildren) {
              maxBlendChildren = st.blendChildren.length;
            }
            if (st.blendChildren.length > layerMaxSlots) {
              layerMaxSlots = st.blendChildren.length;
            }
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
          if (tr.property == AnimatedProperty.pathVertices) {
            continue;
          }
          _multiClipTrackSlots.putIfAbsent(
            key,
            () => _multiClipTrackSlots.length,
          );
        }
        _clipTrackLookups.add(cMap);
      }
      _multiClipStride = _multiClipTrackSlots.length;
      if (_multiClipStride > 0) {
        // Reserve `clipCount * clipTrackStride` header entries (4 u32 each)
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
      // Emit compact metadata-only VANIM stream for `StateMachineRunner`
      // including ViewModel schema & conditions (Rewards Task 4.3).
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
      stateMachineBytes = const CodecEmitter().emitBytes(metaDoc);
    }

    // Reserve instance 0 for identity viewport transform (merged static batches)
    _allocDrawDefZero();

    // Build gradient LUT rows for every gradient shader up-front so gradRowV is exact
    final Map<
        int,
        List<
            (
              double frame,
              int row,
              InterpolationMode mode,
              double x1,
              double y1,
              double x2,
              double y2
            )>> pendingAnimGradTracks = <int,
        List<
            (
              double,
              int,
              InterpolationMode,
              double,
              double,
              double,
              double
            )>>{};
    final Map<
        int,
        Map<
            int,
            List<
                (
                  double frame,
                  int row,
                  InterpolationMode mode,
                  double x1,
                  double y1,
                  double x2,
                  double y2
                )>>> pendingMultiClipGradTracks = <int,
        Map<
            int,
            List<
                (
                  double,
                  int,
                  InterpolationMode,
                  double,
                  double,
                  double,
                  double
                )>>>{};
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
      if (sh.kind == ShaderKind.linearGradient ||
          sh.kind == ShaderKind.radialGradient ||
          sh.kind == ShaderKind.sweepGradient) {
        if (_multiClipCount > 1 && _multiClipStride > 0) {
          final int? slot = _multiClipTrackSlots[(
            TrackTargetKind.shader,
            0,
            sid,
            AnimatedProperty.gradientStops
          )];
          if (slot != null) {
            final Map<
                int,
                List<
                    (
                      double,
                      int,
                      InterpolationMode,
                      double,
                      double,
                      double,
                      double
                    )>> perClip = <int,
                List<
                    (
                      double,
                      int,
                      InterpolationMode,
                      double,
                      double,
                      double,
                      double
                    )>>{};
            for (int ci = 0; ci < _multiClipCount; ci++) {
              final IrTrack? tr = _clipTrackLookups[ci][(
                TrackTargetKind.shader,
                0,
                sid,
                AnimatedProperty.gradientStops
              )];
              if (tr == null || tr.keyframes.isEmpty) continue;
              final List<
                  (
                    double,
                    int,
                    InterpolationMode,
                    double,
                    double,
                    double,
                    double
                  )> entries = _bakeAnimatedGradientLutRows(tr);
              if (entries.isNotEmpty) {
                perClip[ci] = entries;
              }
            }
            if (perClip.isNotEmpty) {
              _shaderIdToLutRow[sid] = _bakeGradientLutRow(sh);
              pendingMultiClipGradTracks[sid] = perClip;
              continue;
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
          final List<
              (
                double,
                int,
                InterpolationMode,
                double,
                double,
                double,
                double
              )> entries = _bakeAnimatedGradientLutRows(_irTracks[stopsIrIdx]);
          if (entries.isNotEmpty) {
            _shaderIdToLutRow[sid] = entries.first.$2;
            pendingAnimGradTracks[sid] = entries;
            continue;
          }
        }
        _shaderIdToLutRow[sid] = _bakeGradientLutRow(sh);
      }
    }
    // Now that total gradLutRows is final, intern scalar gradRowV GPU tracks
    for (final MapEntry<
        int,
        List<
            (
              double,
              int,
              InterpolationMode,
              double,
              double,
              double,
              double
            )>> e in pendingAnimGradTracks.entries) {
      _shaderIdToGradRowVTrack[e.key] = _internGradRowVTrack(e.value);
    }
    for (final MapEntry<
        int,
        Map<
            int,
            List<
                (
                  double,
                  int,
                  InterpolationMode,
                  double,
                  double,
                  double,
                  double
                )>>> e in pendingMultiClipGradTracks.entries) {
      final int sid = e.key;
      final int slot = _multiClipTrackSlots[(
        TrackTargetKind.shader,
        0,
        sid,
        AnimatedProperty.gradientStops
      )]!;
      final double denom = math.max(gradLutRows, 1).toDouble();
      for (final MapEntry<
          int,
          List<
              (
                double,
                int,
                InterpolationMode,
                double,
                double,
                double,
                double
              )>> ce in e.value.entries) {
        final int ci = ce.key;
        final int kfOffset = kfFloats.length;
        for (final (
              double frame,
              int row,
              InterpolationMode mode,
              double x1,
              double y1,
              double x2,
              double y2
            ) in ce.value) {
          final double m = switch (mode) {
            InterpolationMode.hold => 0.0,
            InterpolationMode.linear => 1.0,
            InterpolationMode.cubicBezier => 2.0,
          };
          kfFloats
            ..add(frame)
            ..add(m)
            ..add(x1)
            ..add(y1)
            ..add(x2)
            ..add(y2)
            ..add((row + 0.5) / denom);
        }
        final int hBase = (ci * _multiClipStride + slot) * 4;
        trackHeaders[hBase + 0] = kfOffset;
        trackHeaders[hBase + 1] = ce.value.length;
        trackHeaders[hBase + 2] = 0; // scalar
        trackHeaders[hBase + 3] = 7;
      }
      _shaderIdToGradRowVTrack[sid] = slot;
    }

    // Build hierarchy index per composition
    for (int ci = 0; ci < doc.compositions.length; ci++) {
      final IrComposition comp = doc.compositions[ci];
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

    final int rootCompIdx =
        doc.defaultCompositionIndex.clamp(0, doc.compositions.length - 1);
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
    final double inPoint = _clip?.inPoint ?? doc.inPoint;
    final double outPoint = _clip?.outPoint ?? doc.outPoint;

    // Index per-geometry skeletal skins for GPU `SkinEval` lowering
    for (final IrGeometrySkin skin in doc.skins) {
      _skinByGeomId[skin.geometryId] = skin;
    }

    // Emit root composition tree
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

    final List<VgpuImageAsset> gpuImages = doc.images
        .map(
          (IrImageAsset img) => VgpuImageAsset(
            format: img.format,
            width: img.width,
            height: img.height,
            bytes: img.bytes,
          ),
        )
        .toList(growable: false);

    final VgpuData data = VgpuData(
      width: width,
      height: height,
      fps: fps,
      inPoint: inPoint,
      outPoint: outPoint,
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

    final Uint8List bytes = VgpuCodec.encode(data, compress: options.compress);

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

  // ---------------------------------------------------------------------------
  // TRACK PACKING
  // ---------------------------------------------------------------------------

  int? _lookupIrTrack(
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) =>
      _trackLookup[(
        kind,
        kind == TrackTargetKind.node ? compIdx : 0,
        targetId,
        prop,
      )];

  IrTrack? _lookupTrackInClip(
    int clipIdx,
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) {
    final int keyComp = kind == TrackTargetKind.node ? compIdx : 0;
    if (_clipTrackLookups.isNotEmpty &&
        clipIdx >= 0 &&
        clipIdx < _clipTrackLookups.length) {
      return _clipTrackLookups[clipIdx][(kind, keyComp, targetId, prop)];
    }
    if (clipIdx == 0) {
      final int? idx = _trackLookup[(kind, keyComp, targetId, prop)];
      return idx != null ? _irTracks[idx] : null;
    }
    return null;
  }

  bool _hasAnyClipTrack(
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) {
    if (_clipTrackLookups.isNotEmpty) {
      final int keyComp = kind == TrackTargetKind.node ? compIdx : 0;
      final (TrackTargetKind, int, int, AnimatedProperty) key =
          (kind, keyComp, targetId, prop);
      for (final Map<(TrackTargetKind, int, int, AnimatedProperty), IrTrack> m
          in _clipTrackLookups) {
        if (m.containsKey(key)) return true;
      }
      return false;
    }
    return _lookupIrTrack(kind, compIdx, targetId, prop) != null;
  }

  int _internTrackFromIr(IrTrack tr) {
    final int gpuIdx = trackHeaders.length ~/ 4;
    final (int kfOff, int kfCnt, int vtype, int stride) =
        _appendTrackKeyframes(tr);
    trackHeaders
      ..add(kfOff)
      ..add(kfCnt)
      ..add(vtype)
      ..add(stride);
    return gpuIdx;
  }

  int _findGpuTrack(
    TrackTargetKind kind,
    int compIdx,
    int targetId,
    AnimatedProperty prop,
  ) {
    if (_multiClipStride > 0 &&
        prop != AnimatedProperty.pathVertices &&
        prop != AnimatedProperty.gradientStops) {
      final int keyComp = kind == TrackTargetKind.node ? compIdx : 0;
      final int? slot = _multiClipTrackSlots[(kind, keyComp, targetId, prop)];
      if (slot != null) return slot;
    }
    final int? irIdx = _lookupIrTrack(kind, compIdx, targetId, prop);
    if (irIdx == null) return -1;
    return _internTrack(irIdx);
  }

  (int kfOffset, int kfCount, int vtype, int stride) _appendTrackKeyframes(
    IrTrack tr, {
    double frameShift = 0.0,
  }) {
    final int kfOffset = kfFloats.length;

    bool hasSpatial = false;
    if (tr.valueType == KeyframeValueType.vec2) {
      for (final IrKeyframe kf in tr.keyframes) {
        if (kf.hasSpatialTangents) {
          hasSpatial = true;
          break;
        }
      }
    }

    final int vtype;
    final int stride;
    switch (tr.valueType) {
      case KeyframeValueType.scalar:
        vtype = 0;
        stride = 7;
      case KeyframeValueType.vec2:
        vtype = hasSpatial ? 5 : 1;
        stride = hasSpatial ? 12 : 8;
      case KeyframeValueType.color:
        vtype = 2;
        stride = 10;
      case KeyframeValueType.floatList:
        if (tr.property == AnimatedProperty.affineMatrix) {
          vtype = 3;
          stride = 12;
        } else if (tr.property == AnimatedProperty.dashArray) {
          vtype = 1;
          stride = 8;
        } else {
          // Morph track: only 6-float keyframe timing/easing header in kfFloats!
          vtype = 6;
          stride = 6;
        }
      case KeyframeValueType.boolVal:
      case KeyframeValueType.intVal:
        vtype = 4;
        stride = 7;
    }

    bool warnedMultiSegmentDash = false;
    for (final IrKeyframe kf in tr.keyframes) {
      final double mode = switch (kf.interpolation) {
        InterpolationMode.hold => 0.0,
        InterpolationMode.linear => 1.0,
        InterpolationMode.cubicBezier => 2.0,
      };
      kfFloats
        ..add(kf.frame + frameShift)
        ..add(mode)
        ..add(kf.easingX1)
        ..add(kf.easingY1)
        ..add(kf.easingX2)
        ..add(kf.easingY2);

      switch (vtype) {
        case 0:
          kfFloats.add(kf.scalarValue);
        case 1:
          if (tr.property == AnimatedProperty.dashArray) {
            final List<double> da = kf.floatListValue ?? const <double>[];
            if (da.length > 2 && !warnedMultiSegmentDash) {
              warnedMultiSegmentDash = true;
              warnings.add(
                'Animated dashArray track on paint #${tr.targetId} has '
                '${da.length} segments; VGPU truncates dynamic dashArray to '
                '2 segments (on, off).',
              );
            }
            final double dashOn = da.isNotEmpty ? da[0].abs() : 0.0;
            final double dashOffLen = da.length > 1 ? da[1].abs() : dashOn;
            kfFloats
              ..add(dashOn)
              ..add(dashOn + dashOffLen);
          } else {
            kfFloats
              ..add(kf.vec2X)
              ..add(kf.vec2Y);
          }
        case 2:
          final int c = kf.colorValue;
          kfFloats
            ..add(((c >>> 16) & 0xFF) / 255.0)
            ..add(((c >>> 8) & 0xFF) / 255.0)
            ..add((c & 0xFF) / 255.0)
            ..add(((c >>> 24) & 0xFF) / 255.0);
        case 3:
          final List<double> m =
              kf.floatListValue ?? const <double>[1, 0, 0, 1, 0, 0];
          for (int i = 0; i < 6; i++) {
            kfFloats.add(i < m.length ? m[i] : (i == 0 || i == 3 ? 1.0 : 0.0));
          }
        case 4:
          kfFloats.add(
            tr.valueType == KeyframeValueType.boolVal
                ? (kf.boolValue ? 1.0 : 0.0)
                : kf.intValue.toDouble(),
          );
        case 5:
          kfFloats
            ..add(kf.vec2X)
            ..add(kf.vec2Y)
            ..add(kf.spatialOutX)
            ..add(kf.spatialOutY)
            ..add(kf.spatialInX)
            ..add(kf.spatialInY);
        case 6:
          // Timing-only header for morph tracks; pose coords live in morphPoses
          break;
      }
    }
    return (kfOffset, tr.keyframes.length, vtype, stride);
  }

  int _internTrack(int irIdx, {double frameShift = 0.0}) {
    if (frameShift.abs() < 1e-5) {
      final int? existing = _irTrackToGpuTrack[irIdx];
      if (existing != null) return existing;
    }

    final IrTrack tr = _irTracks[irIdx];
    final int gpuIdx = trackHeaders.length ~/ 4;
    final (int kfOffset, int kfCount, int vtype, int stride) =
        _appendTrackKeyframes(tr, frameShift: frameShift);

    trackHeaders
      ..add(kfOffset)
      ..add(kfCount)
      ..add(vtype)
      ..add(stride);
    if (frameShift.abs() < 1e-5) {
      _irTrackToGpuTrack[irIdx] = gpuIdx;
    }
    return gpuIdx;
  }

  // ---------------------------------------------------------------------------
  // GRADIENT LUT (256 RGBA8 texels per row)
  // ---------------------------------------------------------------------------

  int _bakeGradientLutRow(IrShader sh) {
    return _bakeGradientStopsRow(sh.colors, sh.stops);
  }

  int _bakeGradientStopsRow(List<int> colors, List<double> stops) {
    final int row = gradLutRows++;
    const int width = 256;

    if (colors.isEmpty) {
      for (int i = 0; i < width; i++) {
        gradLutBytes.addAll(const <int>[255, 255, 255, 255]);
      }
      return row;
    }

    final List<double> normStops = stops.length == colors.length
        ? stops
        : List<double>.generate(
            colors.length,
            (int i) => colors.length <= 1 ? 0.0 : i / (colors.length - 1),
          );

    for (int x = 0; x < width; x++) {
      final double t = x / (width - 1);
      int c0 = colors.first;
      int c1 = colors.first;
      double frac = 0.0;

      if (t <= normStops.first) {
        c0 = c1 = colors.first;
      } else if (t >= normStops.last) {
        c0 = c1 = colors.last;
      } else {
        for (int s = 0; s < normStops.length - 1; s++) {
          if (t >= normStops[s] && t <= normStops[s + 1]) {
            c0 = colors[s];
            c1 = colors[s + 1];
            final double span = normStops[s + 1] - normStops[s];
            frac = span > 1e-6 ? (t - normStops[s]) / span : 0.0;
            break;
          }
        }
      }

      int lerpCh(int a, int b) => (a + (b - a) * frac).round().clamp(0, 255);
      final int r = lerpCh((c0 >>> 16) & 0xFF, (c1 >>> 16) & 0xFF);
      final int g = lerpCh((c0 >>> 8) & 0xFF, (c1 >>> 8) & 0xFF);
      final int b = lerpCh(c0 & 0xFF, c1 & 0xFF);
      final int a = lerpCh((c0 >>> 24) & 0xFF, (c1 >>> 24) & 0xFF);
      gradLutBytes
        ..add(r)
        ..add(g)
        ..add(b)
        ..add(a);
    }
    return row;
  }

  List<(double, int, InterpolationMode, double, double, double, double)>
      _bakeAnimatedGradientLutRows(IrTrack tr) {
    final List<IrKeyframe> kfs = tr.keyframes;
    final List<(double, int, InterpolationMode, double, double, double, double)>
        out =
        <(double, int, InterpolationMode, double, double, double, double)>[];

    int bakeFromPacked(List<double> a, List<double> b, double u) {
      final int n = math.min(a.length, b.length) ~/ 5;
      final List<int> cols = List<int>.filled(n, 0xFFFFFFFF);
      final List<double> stps = List<double>.filled(n, 0.0);
      for (int i = 0; i < n; i++) {
        final int o = i * 5;
        stps[i] = (a[o] + (b[o] - a[o]) * u).clamp(0.0, 1.0);
        final int ri = ((a[o + 1] + (b[o + 1] - a[o + 1]) * u) * 255.0)
            .round()
            .clamp(0, 255);
        final int gi = ((a[o + 2] + (b[o + 2] - a[o + 2]) * u) * 255.0)
            .round()
            .clamp(0, 255);
        final int bi = ((a[o + 3] + (b[o + 3] - a[o + 3]) * u) * 255.0)
            .round()
            .clamp(0, 255);
        final int ai = ((a[o + 4] + (b[o + 4] - a[o + 4]) * u) * 255.0)
            .round()
            .clamp(0, 255);
        cols[i] = (ai << 24) | (ri << 16) | (gi << 8) | bi;
      }
      return _bakeGradientStopsRow(cols, stps);
    }

    for (int i = 0; i < kfs.length; i++) {
      final IrKeyframe kf = kfs[i];
      final List<double>? av = kf.floatListValue;
      if (av == null || av.length < 5) continue;
      final int row = bakeFromPacked(av, av, 0.0);
      if (i + 1 >= kfs.length) {
        out.add((kf.frame, row, InterpolationMode.hold, 0, 0, 1, 1));
        break;
      }
      final IrKeyframe nxt = kfs[i + 1];
      final List<double>? bv = nxt.floatListValue;
      bool offsetsMove = false;
      if (bv != null &&
          kf.interpolation != InterpolationMode.hold &&
          bv.length >= 5) {
        final int n = math.min(av.length, bv.length) ~/ 5;
        for (int s = 0; s < n; s++) {
          if ((bv[s * 5] - av[s * 5]).abs() > 0.02) {
            offsetsMove = true;
            break;
          }
        }
      }
      if (!offsetsMove || bv == null || out.length >= 28) {
        out.add((
          kf.frame,
          row,
          kf.interpolation,
          kf.easingX1,
          kf.easingY1,
          kf.easingX2,
          kf.easingY2,
        ));
      } else {
        // Subdivide moving-stop spans into 4 sub-rows so gradient bands slide cleanly
        const int steps = 4;
        out.add((kf.frame, row, InterpolationMode.linear, 0, 0, 1, 1));
        for (int s = 1; s < steps; s++) {
          final double raw = s / steps;
          final double u = kf.interpolation == InterpolationMode.cubicBezier
              ? _solveCubicEaseCpu(
                  raw, kf.easingX1, kf.easingY1, kf.easingX2, kf.easingY2)
              : raw;
          final int subRow = bakeFromPacked(av, bv, u);
          final double subFrame = kf.frame + (nxt.frame - kf.frame) * raw;
          out.add((subFrame, subRow, InterpolationMode.linear, 0, 0, 1, 1));
        }
      }
    }
    return out;
  }

  int _internGradRowVTrack(
    List<(double, int, InterpolationMode, double, double, double, double)>
        entries,
  ) {
    final int gpuIdx = trackHeaders.length ~/ 4;
    final int kfOffset = kfFloats.length;
    final double denom = math.max(gradLutRows, 1).toDouble();
    for (final (
          double frame,
          int row,
          InterpolationMode mode,
          double x1,
          double y1,
          double x2,
          double y2
        ) in entries) {
      final double m = switch (mode) {
        InterpolationMode.hold => 0.0,
        InterpolationMode.linear => 1.0,
        InterpolationMode.cubicBezier => 2.0,
      };
      kfFloats
        ..add(frame)
        ..add(m)
        ..add(x1)
        ..add(y1)
        ..add(x2)
        ..add(y2)
        ..add((row + 0.5) / denom);
    }
    trackHeaders
      ..add(kfOffset)
      ..add(entries.length)
      ..add(0) // scalar
      ..add(7);
    return gpuIdx;
  }

  // ---------------------------------------------------------------------------
  // MOTION PATH SAMPLING (65 uniform arc-length samples)
  // ---------------------------------------------------------------------------

  (int start, int count) _internMotionPath(int geomId) {
    final (int, int)? cached = _motionCache[geomId];
    if (cached != null) return cached;
    if (geomId < 0 || geomId >= doc.geometries.length) return (0, 0);

    final List<_Contour> contours = _flattenGeometry(doc.geometries[geomId]);
    final List<(double, double)> pts = <(double, double)>[];
    for (final _Contour c in contours) {
      pts.addAll(c.points);
      if (c.closed && c.points.isNotEmpty) {
        pts.add(c.points.first);
      }
    }
    if (pts.length < 2) return (0, 0);

    final List<double> cum = <double>[0.0];
    double total = 0.0;
    for (int i = 1; i < pts.length; i++) {
      final double dx = pts[i].$1 - pts[i - 1].$1;
      final double dy = pts[i].$2 - pts[i - 1].$2;
      total += math.sqrt(dx * dx + dy * dy);
      cum.add(total);
    }
    if (total < 1e-6) return (0, 0);

    const int nSamples = 65;
    final int start = motionSamples.length ~/ 4;
    for (int s = 0; s < nSamples; s++) {
      final double target = total * (s / (nSamples - 1));
      int seg = 0;
      while (seg + 1 < cum.length - 1 && cum[seg + 1] < target) {
        seg++;
      }
      final double segLen = cum[seg + 1] - cum[seg];
      final double u =
          segLen > 1e-6 ? ((target - cum[seg]) / segLen).clamp(0.0, 1.0) : 0.0;
      final double x = pts[seg].$1 + (pts[seg + 1].$1 - pts[seg].$1) * u;
      final double y = pts[seg].$2 + (pts[seg + 1].$2 - pts[seg].$2) * u;
      // Tangent angle matching dart:ui PathMetric tangent angle (-atan2(dy, dx))
      final double dx = pts[seg + 1].$1 - pts[seg].$1;
      final double dy = pts[seg + 1].$2 - pts[seg].$2;
      final double angle = -math.atan2(dy, dx);
      motionSamples
        ..add(x)
        ..add(y)
        ..add(angle)
        ..add(0.0);
    }
    _motionCache[geomId] = (start, nSamples);
    return (start, nSamples);
  }

  // ---------------------------------------------------------------------------
  // SCENE TREE LOWERING
  // ---------------------------------------------------------------------------

  static bool _isProgrammableBlend(CodecBlendMode bm) =>
      bm.index >= CodecBlendMode.overlay.index &&
      bm.index <= CodecBlendMode.luminosity.index;

  void _emitSubtree({
    required int compIdx,
    required IrNode node,
    required int gpuParentIdx,
    required bool parentIsSolo,
    required int soloOrdinal,
    required Affine2D staticWorldAffine,
    required double staticWorldOpacity,
    required bool ancestorIsStatic,
    required double timeOffset,
    required int timeRemapGpuTrack,
    required double timeRemapFps,
    required bool drawingAsMatte,
    required Map<int, int> compGpuNodes,
    int hierarchyDepth = 0,
  }) {
    if (node.isMatteSource && !drawingAsMatte) return;
    if (hierarchyDepth == 24) {
      warnings.add(
        'Node "${node.name ?? node.id}" at hierarchy depth ${hierarchyDepth + 1} '
        'exceeds the VGPU 24-level parent transform chain cap; ancestor '
        'transforms beyond 24 levels will be truncated.',
      );
    }

    // Look up node-level tracks
    final int trPos = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.position);
    final int trPosX = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.positionX);
    final int trPosY = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.positionY);
    final int trAnchor = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.anchor);
    final int trScale = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.scale);
    final int trScaleX = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.scaleX);
    final int trScaleY = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.scaleY);
    final int trRot = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.rotation);
    final int trSkew = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.skew);
    final int trSkewAxis = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.skewAxis);
    final int trOpacity = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.opacity);
    final int trVisible = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.visible);
    final int trAffine = _findGpuTrack(
        TrackTargetKind.node, compIdx, node.id, AnimatedProperty.affineMatrix);
    final int trMotion = _findGpuTrack(TrackTargetKind.node, compIdx, node.id,
        AnimatedProperty.motionPathProgress);
    final int trSolo = _findGpuTrack(TrackTargetKind.node, compIdx, node.id,
        AnimatedProperty.soloActiveChild);

    int motionStart = 0;
    int motionCount = 0;
    if (node.motionPathGeometryId != null && trMotion >= 0) {
      final (int ms, int mc) = _internMotionPath(node.motionPathGeometryId!);
      motionStart = ms;
      motionCount = mc;
    }

    final bool nodeHasAnimTracks = trPos >= 0 ||
        trPosX >= 0 ||
        trPosY >= 0 ||
        trAnchor >= 0 ||
        trScale >= 0 ||
        trScaleX >= 0 ||
        trScaleY >= 0 ||
        trRot >= 0 ||
        trSkew >= 0 ||
        trSkewAxis >= 0 ||
        trOpacity >= 0 ||
        trVisible >= 0 ||
        trAffine >= 0 ||
        trMotion >= 0 ||
        trSolo >= 0;

    final double docIn = _clip?.inPoint ?? doc.inPoint;
    final double docOut = _clip?.outPoint ?? doc.outPoint;
    final bool hasLifetimeCutoff =
        node.inFrame > docIn + 1e-4 || node.outFrame < docOut - 1e-4;

    final bool subtreeIsStatic = ancestorIsStatic &&
        !nodeHasAnimTracks &&
        !hasLifetimeCutoff &&
        !parentIsSolo &&
        node.kind != NodeKind.solo &&
        node.visible &&
        node.masks.isEmpty &&
        node.matteMode == MatteMode.none &&
        node.blendMode == CodecBlendMode.srcOver;

    final Affine2D localAffine = Affine2D.fromTransform(node.transform);
    final Affine2D worldAffine = staticWorldAffine.multiply(localAffine);
    final double worldOpacity = staticWorldOpacity * node.opacity;

    // Emit flat GPU NodeStatic record (10 vec4s = 40 floats)
    final int gpuNodeIdx = nodeCount++;
    if (!drawingAsMatte) {
      compGpuNodes.putIfAbsent(node.id, () => gpuNodeIdx);
    }
    final bool nodeHasTransformTracks = trPos >= 0 ||
        trPosX >= 0 ||
        trPosY >= 0 ||
        trAnchor >= 0 ||
        trScale >= 0 ||
        trScaleX >= 0 ||
        trScaleY >= 0 ||
        trRot >= 0 ||
        trSkew >= 0 ||
        trSkewAxis >= 0 ||
        trAffine >= 0 ||
        trMotion >= 0;
    final bool parentTransformStatic =
        gpuParentIdx < 0 ? true : _nodeWorldTransformStatic[gpuParentIdx];
    _nodeWorldTransformStatic.add(
      parentTransformStatic &&
          !nodeHasTransformTracks &&
          !parentIsSolo &&
          node.kind != NodeKind.solo,
    );
    _nodeWorldAffine.add(worldAffine);
    final IrTransform t = node.transform;
    final List<double>? af = t.affineMatrix;
    final bool hasAffine = af != null && af.length == 6;
    int flags = 0;
    if (node.visible) flags |= 1;
    if (hasAffine) flags |= 2;
    if (node.motionAutoOrient) flags |= 4;
    if (node.kind == NodeKind.solo) flags |= 8;
    if (parentIsSolo) flags |= 16;

    // Nodes whose lifespan extends to (or beyond) the composition outPoint
    // remain visible at the terminal frame (`frame == docOut`, e.g. slider at
    // 1.0 or oneShot completion), while nodes with earlier cutoffs still hide
    // strictly at `frame >= outFrame`.
    final double localOut =
        timeRemapGpuTrack >= 0 ? 1e9 : (docOut - timeOffset);
    final double safeOutFrame =
        (!node.outFrame.isFinite || node.outFrame >= localOut - 1e-4)
            ? 1e9
            : node.outFrame;
    final double timeSlot = timeRemapGpuTrack >= 0 ? timeRemapFps : timeOffset;

    // Detect group-level opacity isolation (e.g. SVG `<g opacity="...">` with
    // multiple overlapping children): render subtree at full opacity into an
    // offscreen texture, then composite once at the group's evaluated opacity.
    final List<IrNode> directKids =
        _childrenByComp[compIdx][node.id] ?? const <IrNode>[];
    IrEffect? preBlurFx;
    IrEffect? preTintFx;
    IrEffect? preShadowFx;
    IrEffect? preFillFx;
    IrEffect? preColorMatFx;
    for (final int fxId in node.effectIds) {
      if (fxId < 0 || fxId >= doc.effects.length) continue;
      final IrEffect fx = doc.effects[fxId];
      if (fx.kind == EffectKind.gaussianBlur) preBlurFx = fx;
      if (fx.kind == EffectKind.tint) preTintFx = fx;
      if (fx.kind == EffectKind.dropShadow) preShadowFx = fx;
      if (fx.kind == EffectKind.fillOverlay) preFillFx = fx;
      if (fx.kind == EffectKind.colorMatrix) preColorMatFx = fx;
    }
    bool subtreeHasLayerEffects(int cIdx, IrNode rootNode,
        [Set<int>? visitedComps]) {
      final List<IrNode>? kids = _childrenByComp[cIdx][rootNode.id];
      if (kids != null) {
        for (final IrNode k in kids) {
          for (final int fxId in k.effectIds) {
            if (fxId >= 0 && fxId < doc.effects.length) {
              final EffectKind kind = doc.effects[fxId].kind;
              if (kind == EffectKind.gaussianBlur ||
                  kind == EffectKind.tint ||
                  kind == EffectKind.dropShadow ||
                  kind == EffectKind.fillOverlay ||
                  kind == EffectKind.colorMatrix) {
                return true;
              }
            }
          }
          if (k.kind == NodeKind.precomp &&
              k.precompIndex != null &&
              k.precompIndex! >= 0 &&
              k.precompIndex! < doc.compositions.length) {
            final Set<int> seen = visitedComps ?? <int>{cIdx};
            if (seen.add(k.precompIndex!)) {
              for (final IrNode sr in _rootsByComp[k.precompIndex!]) {
                if (subtreeHasLayerEffects(k.precompIndex!, sr, seen)) {
                  return true;
                }
              }
            }
          }
          if (subtreeHasLayerEffects(cIdx, k, visitedComps)) return true;
        }
      }
      return false;
    }

    final bool wantsGroupOpacityLayer = !drawingAsMatte &&
        node.kind == NodeKind.group &&
        directKids.length > 1 &&
        (node.opacity < 0.9999 || trOpacity >= 0) &&
        node.matteMode == MatteMode.none &&
        preBlurFx == null &&
        preTintFx == null &&
        preShadowFx == null &&
        preFillFx == null &&
        preColorMatFx == null &&
        !subtreeHasLayerEffects(compIdx, node);
    final bool needsGroupOpacityLayer =
        wantsGroupOpacityLayer && _offscreenDepth < 2;
    if (wantsGroupOpacityLayer && _offscreenDepth >= 2) {
      warnings.add(
        'Group opacity isolation on node "${node.name ?? node.id}" degraded '
        'to per-child opacity in VGPU because offscreen nesting depth reached '
        'the cap (2).',
      );
    }

    final double emittedNodeOpacity =
        needsGroupOpacityLayer ? 1.0 : node.opacity;
    final int emittedTrOpacity = needsGroupOpacityLayer ? -1 : trOpacity;

    nodeStatics
      // d0: pos, anchor
      ..add(t.posX)
      ..add(t.posY)
      ..add(t.anchorX)
      ..add(t.anchorY)
      // d1: scale, rot, skew
      ..add(t.scaleX)
      ..add(t.scaleY)
      ..add(t.rotation)
      ..add(t.skew)
      // d2: skewAxis, opacity, inFrame, outFrame
      ..add(t.skewAxis)
      ..add(emittedNodeOpacity)
      ..add(node.inFrame)
      ..add(safeOutFrame)
      // d3: affine (a, b, c, d)
      ..add(hasAffine ? af[0] : 1.0)
      ..add(hasAffine ? af[1] : 0.0)
      ..add(hasAffine ? af[2] : 0.0)
      ..add(hasAffine ? af[3] : 1.0)
      // d4: affine (tx, ty), timeSlot, motionSampleStart
      ..add(hasAffine ? af[4] : 0.0)
      ..add(hasAffine ? af[5] : 0.0)
      ..add(timeSlot)
      ..add(motionStart.toDouble())
      // d5: int (parentIdx, flags, motionCount, soloChildOrOrdinal)
      ..add(_i2f(gpuParentIdx))
      ..add(_i2f(flags))
      ..add(_i2f(motionCount))
      ..add(
          _i2f(node.kind == NodeKind.solo ? node.soloActiveChild : soloOrdinal))
      // d6: trPos, trPosX, trPosY, trAnchor
      ..add(_i2f(trPos))
      ..add(_i2f(trPosX))
      ..add(_i2f(trPosY))
      ..add(_i2f(trAnchor))
      // d7: trScale, trScaleX, trScaleY, trRot
      ..add(_i2f(trScale))
      ..add(_i2f(trScaleX))
      ..add(_i2f(trScaleY))
      ..add(_i2f(trRot))
      // d8: trSkew, trSkewAxis, trOpacity, trVisible
      ..add(_i2f(trSkew))
      ..add(_i2f(trSkewAxis))
      ..add(_i2f(emittedTrOpacity))
      ..add(_i2f(trVisible))
      // d9: trAffine, trMotion, trSolo, trTimeRemap
      ..add(_i2f(trAffine))
      ..add(_i2f(trMotion))
      ..add(_i2f(trSolo))
      ..add(_i2f(timeRemapGpuTrack));

    if (needsGroupOpacityLayer) {
      if (_isProgrammableBlend(node.blendMode) &&
          (_offscreenDepth > 0 || _clipDepth > 0)) {
        warnings.add(
          'Programmable blend mode "${node.blendMode.name}" on group '
          '"${node.name ?? node.id}" is nested/clipped '
          '(offscreenDepth=$_offscreenDepth, clipDepth=$_clipDepth) and will '
          'fall back to srcOver in VGPU.',
        );
      }
      _closeStaticBatch();
      _offscreenDepth++;
      final int savedClipMask = _activeClipMask;
      final int savedClipDepth = _clipDepth;
      _activeClipMask = 0;
      _clipDepth = 0;

      _emitCmd(VgpuCmdOp.beginOffscreen, 0);
      _emitNodeBodyAndChildren(
        compIdx: compIdx,
        node: node,
        gpuNodeIdx: gpuNodeIdx,
        worldAffine: worldAffine,
        worldOpacity: staticWorldOpacity,
        subtreeIsStatic: false,
        timeOffset: timeOffset,
        timeRemapGpuTrack: timeRemapGpuTrack,
        timeRemapFps: timeRemapFps,
        compGpuNodes: compGpuNodes,
        hierarchyDepth: hierarchyDepth,
      );
      _closeStaticBatch();

      _activeClipMask = savedClipMask;
      _clipDepth = savedClipDepth;
      _offscreenDepth--;

      _emitCmd(
        VgpuCmdOp.compositeOffscreen,
        0, // srcSlot
        -1, // matteSlot
        0, // blitMode = alpha blit
        node.blendMode.index,
        _activeClipMask,
        _f2i(node.opacity),
        trOpacity >= 0 ? (trOpacity + 1) : 0,
        timeRemapGpuTrack,
        _f2i(timeSlot),
        0,
      );
      return;
    }

    // Check for track matte
    final bool wantsMatte = !drawingAsMatte &&
        node.matteMode != MatteMode.none &&
        node.matteSourceNodeId >= 0 &&
        _nodeByIdByComp[compIdx].containsKey(node.matteSourceNodeId);
    final bool hasMatte = wantsMatte && _offscreenDepth < 2;
    if (wantsMatte && _offscreenDepth >= 2) {
      warnings.add(
        'Track matte (${node.matteMode.name}) on node "${node.name ?? node.id}" '
        'skipped in VGPU because offscreen nesting depth reached the cap (2).',
      );
    }

    if (hasMatte) {
      if (_isProgrammableBlend(node.blendMode)) {
        warnings.add(
          'Programmable blend mode "${node.blendMode.name}" on track-matted '
          'node "${node.name ?? node.id}" is not supported in VGPU and will '
          'fall back to srcOver.',
        );
      }
      _closeStaticBatch();
      _offscreenDepth++;
      final int savedClipMask = _activeClipMask;
      final int savedClipDepth = _clipDepth;
      _activeClipMask = 0;
      _clipDepth = 0;

      // Render matte target subtree into offscreen slot 0 with `srcOver`
      // (`compositeOffscreen` applies `node.blendMode` against the real backdrop).
      _emitCmd(VgpuCmdOp.beginOffscreen, 0);
      _emitNodeBodyAndChildren(
        compIdx: compIdx,
        node: node,
        gpuNodeIdx: gpuNodeIdx,
        worldAffine: worldAffine,
        worldOpacity: worldOpacity,
        subtreeIsStatic: false,
        timeOffset: timeOffset,
        timeRemapGpuTrack: timeRemapGpuTrack,
        timeRemapFps: timeRemapFps,
        compGpuNodes: compGpuNodes,
        ignoreNodeBlendMode: true,
        hierarchyDepth: hierarchyDepth,
      );
      _closeStaticBatch();

      // Render matte source subtree into offscreen slot 1
      _emitCmd(VgpuCmdOp.beginOffscreen, 1);
      final IrNode matteSrc = _nodeByIdByComp[compIdx][node.matteSourceNodeId]!;
      _emitSubtree(
        compIdx: compIdx,
        node: matteSrc,
        gpuParentIdx: gpuParentIdx,
        parentIsSolo: false,
        soloOrdinal: 0,
        staticWorldAffine: staticWorldAffine,
        staticWorldOpacity: staticWorldOpacity,
        ancestorIsStatic: false,
        timeOffset: timeOffset,
        timeRemapGpuTrack: timeRemapGpuTrack,
        timeRemapFps: timeRemapFps,
        drawingAsMatte: true,
        compGpuNodes: compGpuNodes,
        hierarchyDepth: hierarchyDepth,
      );
      _closeStaticBatch();

      _activeClipMask = savedClipMask;
      _clipDepth = savedClipDepth;
      _offscreenDepth--;

      final int blitMode = switch (node.matteMode) {
        MatteMode.alpha => 1,
        MatteMode.alphaInverted => 2,
        MatteMode.luma => 3,
        MatteMode.lumaInverted => 4,
        MatteMode.none => 0,
      };
      _emitCmd(
        VgpuCmdOp.compositeOffscreen,
        0, // srcSlot
        1, // matteSlot
        blitMode,
        node.blendMode.index,
        _activeClipMask,
        _f2i(1.0), // alpha
        0,
        0,
        0,
        0,
      );
      return;
    }

    // Check for layer-level blur / dropShadow / tint effects
    IrEffect? blurFx;
    IrEffect? tintFx;
    IrEffect? shadowFx;
    IrEffect? fillOverlayFx;
    IrEffect? colorMatrixFx;
    int shadowFxId = -1;
    for (final int fxId in node.effectIds) {
      if (fxId < 0 || fxId >= doc.effects.length) continue;
      final IrEffect fx = doc.effects[fxId];
      if (fx.kind == EffectKind.gaussianBlur) blurFx = fx;
      if (fx.kind == EffectKind.tint) tintFx = fx;
      if (fx.kind == EffectKind.dropShadow) {
        shadowFx = fx;
        shadowFxId = fxId;
      }
      if (fx.kind == EffectKind.fillOverlay) fillOverlayFx = fx;
      if (fx.kind == EffectKind.colorMatrix) colorMatrixFx = fx;
    }

    final bool hasPostEffects = blurFx != null ||
        tintFx != null ||
        shadowFx != null ||
        fillOverlayFx != null ||
        colorMatrixFx != null;
    if (hasPostEffects && _offscreenDepth > 0) {
      warnings.add(
        'Post-effects on node "${node.name ?? node.id}" skipped in VGPU '
        'because offscreen depth is $_offscreenDepth (> 0).',
      );
    }

    if (hasPostEffects && _offscreenDepth == 0) {
      if (_isProgrammableBlend(node.blendMode)) {
        warnings.add(
          'Programmable blend mode "${node.blendMode.name}" on post-effect '
          'node "${node.name ?? node.id}" is not supported in VGPU and will '
          'fall back to srcOver.',
        );
      }
      _closeStaticBatch();
      _offscreenDepth++;
      final int savedClipMask = _activeClipMask;
      final int savedClipDepth = _clipDepth;
      _activeClipMask = 0;
      _clipDepth = 0;

      _emitCmd(VgpuCmdOp.beginOffscreen, 0);
      _emitNodeBodyAndChildren(
        compIdx: compIdx,
        node: node,
        gpuNodeIdx: gpuNodeIdx,
        worldAffine: worldAffine,
        worldOpacity: worldOpacity,
        subtreeIsStatic: false,
        timeOffset: timeOffset,
        timeRemapGpuTrack: timeRemapGpuTrack,
        timeRemapFps: timeRemapFps,
        compGpuNodes: compGpuNodes,
        hierarchyDepth: hierarchyDepth,
      );
      _closeStaticBatch();

      _activeClipMask = savedClipMask;
      _clipDepth = savedClipDepth;
      _offscreenDepth--;

      if (shadowFx != null) {
        final double dx = shadowFx.params.isNotEmpty ? shadowFx.params[0] : 0.0;
        final double dy = shadowFx.params.length > 1 ? shadowFx.params[1] : 0.0;
        final double sigma =
            shadowFx.params.length > 2 ? shadowFx.params[2] : 2.0;
        final int argb = shadowFx.intParams.isNotEmpty
            ? shadowFx.intParams.first
            : 0x80000000;
        final int dxQ = (dx * 16.0).round().clamp(-32768, 32767) & 0xFFFF;
        final int dyQ = (dy * 16.0).round().clamp(-32768, 32767) & 0xFFFF;
        final int packedOffset = (dxQ << 16) | dyQ;
        final int trPos = shadowFxId >= 0
            ? _findGpuTrack(TrackTargetKind.effect, compIdx, shadowFxId,
                AnimatedProperty.position)
            : -1;
        final int trCol = shadowFxId >= 0
            ? _findGpuTrack(TrackTargetKind.effect, compIdx, shadowFxId,
                AnimatedProperty.color)
            : -1;
        final int trSig = shadowFxId >= 0
            ? _findGpuTrack(TrackTargetKind.effect, compIdx, shadowFxId,
                AnimatedProperty.blurSigmaX)
            : -1;
        int packShadowTrack(int tr, String propName) {
          if (tr < 0) return 0;
          if (tr >= 1023) {
            warnings.add(
              'dropShadow $propName track index ($tr) on node '
              '"${node.name ?? node.id}" exceeds the 10-bit VGPU packed track '
              'limit (< 1023); falling back to static value.',
            );
            return 0;
          }
          return tr + 1;
        }

        final int packedTracks = packShadowTrack(trPos, 'position') |
            (packShadowTrack(trCol, 'color') << 10) |
            (packShadowTrack(trSig, 'blurSigma') << 20);
        _emitCmd(
          VgpuCmdOp.compositeOffscreen,
          0,
          -1,
          7, // shadow tint + blur + offset
          node.blendMode.index,
          _activeClipMask,
          _f2i(1.0),
          _f2i(sigma),
          argb,
          packedOffset,
          packedTracks,
          _f2i(timeSlot),
        );
      }

      // Emit all remaining post-effects in document order (`H-SVG-7` multi-pass
      // filter DAGs). If only dropShadow was present, follow with a plain alpha
      // blit of the foreground `SourceGraphic`.
      int fgPasses = 0;
      for (final int fxId in node.effectIds) {
        if (fxId < 0 || fxId >= doc.effects.length) continue;
        final IrEffect fx = doc.effects[fxId];
        if (fx.kind == EffectKind.fillOverlay) {
          final double op =
              fx.params.isNotEmpty ? fx.params[0].clamp(0.0, 1.0) : 1.0;
          final int rawC =
              fx.intParams.isNotEmpty ? fx.intParams.first : 0xFFFFFFFF;
          final int a = (((rawC >>> 24) & 0xFF) * op).round().clamp(0, 255);
          final int argb = (a << 24) | (rawC & 0x00FFFFFF);
          _emitCmd(
            VgpuCmdOp.compositeOffscreen,
            0,
            -1,
            8, // fillOverlay (srcATop)
            node.blendMode.index,
            _activeClipMask,
            _f2i(1.0),
            0,
            argb,
            0,
            0,
          );
          fgPasses++;
        } else if (fx.kind == EffectKind.colorMatrix &&
            fx.params.length >= 20) {
          final List<double> m = fx.params;
          const List<int> offDiagIndices = <int>[
            1,
            2,
            3,
            5,
            7,
            8,
            10,
            11,
            13,
            15,
            16,
            17,
          ];
          final bool hasOffDiag =
              offDiagIndices.any((int idx) => m[idx].abs() > 1e-4);
          final bool hasOutOfRangeScale = m[0] < -1e-4 ||
              m[0] > 1.0 + 1e-4 ||
              m[6] < -1e-4 ||
              m[6] > 1.0 + 1e-4 ||
              m[12] < -1e-4 ||
              m[12] > 1.0 + 1e-4 ||
              m[18] < -1e-4 ||
              m[18] > 1.0 + 1e-4;
          final bool hasOutOfRangeBias = m[4] < -1e-4 ||
              m[4] > 255.0 + 1e-4 ||
              m[9] < -1e-4 ||
              m[9] > 255.0 + 1e-4 ||
              m[14] < -1e-4 ||
              m[14] > 255.0 + 1e-4 ||
              m[19].abs() > 1e-4;
          if (hasOffDiag || hasOutOfRangeScale || hasOutOfRangeBias) {
            final List<String> reasons = <String>[];
            if (hasOffDiag) reasons.add('off-diagonal terms');
            if (hasOutOfRangeScale) reasons.add('out-of-[0,1] scale terms');
            if (hasOutOfRangeBias) reasons.add('out-of-range/alpha bias terms');
            warnings.add(
              'EffectKind.colorMatrix on node "${node.name ?? node.id}" '
              'contains ${reasons.join(', ')}; VGPU approximates colorMatrix '
              'with clamped [0,1] diagonal scale + non-negative RGB bias only.',
            );
          }
          final int rS = (m[0] * 255.0).round().clamp(0, 255);
          final int gS = (m[6] * 255.0).round().clamp(0, 255);
          final int bS = (m[12] * 255.0).round().clamp(0, 255);
          final int aS = (m[18] * 255.0).round().clamp(0, 255);
          final int rB = m[4].round().clamp(0, 255);
          final int gB = m[9].round().clamp(0, 255);
          final int bB = m[14].round().clamp(0, 255);
          _emitCmd(
            VgpuCmdOp.compositeOffscreen,
            0,
            -1,
            9, // colorMatrix scale+bias
            node.blendMode.index,
            _activeClipMask,
            _f2i(1.0),
            0,
            (aS << 24) | (rS << 16) | (gS << 8) | bS,
            (0xFF << 24) | (rB << 16) | (gB << 8) | bB,
            0,
          );
          fgPasses++;
        } else if (fx.kind == EffectKind.gaussianBlur) {
          final double sigma = fx.params.isNotEmpty ? fx.params[0] : 2.0;
          final double sigmaY = fx.params.length > 1 ? fx.params[1] : sigma;
          final int trSig = _findGpuTrack(
            TrackTargetKind.effect,
            compIdx,
            fxId,
            AnimatedProperty.blurSigmaX,
          );
          final int trSigY = _findGpuTrack(
            TrackTargetKind.effect,
            compIdx,
            fxId,
            AnimatedProperty.blurSigmaY,
          );
          if ((sigma - sigmaY).abs() > 1e-3 || trSigY >= 0) {
            warnings.add(
              'Anisotropic gaussianBlur (sigmaX=$sigma, sigmaY=$sigmaY) on '
              'node "${node.name ?? node.id}" is approximated as isotropic '
              '(sigmaX) in VGPU.',
            );
          }
          _emitCmd(
            VgpuCmdOp.compositeOffscreen,
            0,
            -1,
            5, // separable 2-pass blur
            node.blendMode.index,
            _activeClipMask,
            _f2i(1.0),
            _f2i(sigma),
            trSig >= 0 ? (trSig + 1) : 0,
            timeRemapGpuTrack,
            _f2i(timeSlot),
          );
          fgPasses++;
        } else if (fx.kind == EffectKind.tint) {
          final double amt = fx.params.isNotEmpty ? fx.params[0] : 1.0;
          final int blk =
              fx.intParams.isNotEmpty ? fx.intParams[0] : 0xFF000000;
          final int wht =
              fx.intParams.length > 1 ? fx.intParams[1] : 0xFFFFFFFF;
          _emitCmd(
            VgpuCmdOp.compositeOffscreen,
            0,
            -1,
            6, // tint
            node.blendMode.index,
            _activeClipMask,
            _f2i(1.0),
            _f2i(amt),
            blk,
            wht,
            0,
          );
          fgPasses++;
        }
      }
      if (fgPasses == 0) {
        _emitCmd(
          VgpuCmdOp.compositeOffscreen,
          0,
          -1,
          0, // alpha blit
          node.blendMode.index,
          _activeClipMask,
          _f2i(1.0),
          0,
          0,
          0,
          0,
        );
      }
      return;
    }

    // Standard inline emission (with optional hardware stencil masks)
    _emitNodeBodyAndChildren(
      compIdx: compIdx,
      node: node,
      gpuNodeIdx: gpuNodeIdx,
      worldAffine: worldAffine,
      worldOpacity: worldOpacity,
      subtreeIsStatic: subtreeIsStatic,
      timeOffset: timeOffset,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeRemapFps: timeRemapFps,
      drawingAsMatte: drawingAsMatte,
      compGpuNodes: compGpuNodes,
      hierarchyDepth: hierarchyDepth,
    );
  }

  void _emitNodeBodyAndChildren({
    required int compIdx,
    required IrNode node,
    required int gpuNodeIdx,
    required Affine2D worldAffine,
    required double worldOpacity,
    required bool subtreeIsStatic,
    required double timeOffset,
    required int timeRemapGpuTrack,
    required double timeRemapFps,
    required Map<int, int> compGpuNodes,
    bool drawingAsMatte = false,
    bool ignoreNodeBlendMode = false,
    int hierarchyDepth = 0,
  }) {
    // Push hardware stencil vector masks (`IrMask`)
    int pushedClipBit = 0;
    if (node.masks.isNotEmpty && _clipDepth >= 2) {
      if (node.masks.any((IrMask m) => m.mode != MaskMode.none)) {
        warnings.add(
          'Vector mask(s) on node "${node.name ?? node.id}" skipped in VGPU '
          'because hardware stencil clip depth reached the cap (2).',
        );
      }
    }
    if (node.masks.isNotEmpty && _clipDepth < 2) {
      _closeStaticBatch();
      pushedClipBit = _clipDepth == 0 ? 0x80 : 0x40;
      final int parentClipMask = _activeClipMask;
      bool firstMask = true;
      for (final IrMask mask in node.masks) {
        if (mask.mode == MaskMode.none) continue;
        if (mask.geometryId < 0 || mask.geometryId >= doc.geometries.length) {
          continue;
        }
        final IrGeometry g = doc.geometries[mask.geometryId];
        final bool hasMultiMorph = _hasAnyClipTrack(
          TrackTargetKind.geometry,
          compIdx,
          mask.geometryId,
          AnimatedProperty.pathVertices,
        );
        final int trMorph = _findGpuTrack(
          TrackTargetKind.geometry,
          compIdx,
          mask.geometryId,
          AnimatedProperty.pathVertices,
        );
        final bool maskAnimParam = !hasMultiMorph &&
            _hasAnimatedParametricTracks(compIdx, mask.geometryId, null);
        final _StencilMeshInfo mesh;
        final bool isMorph = hasMultiMorph || trMorph >= 0;
        bool isDynamicVerts = isMorph || maskAnimParam;
        if (isMorph) {
          final double timeSlot =
              timeRemapGpuTrack >= 0 ? timeRemapFps : timeOffset;
          final _MorphMeshInfo mi = _internMorphFill(
            mask.geometryId,
            trMorph,
            timeRemapGpuTrack: timeRemapGpuTrack,
            timeSlot: timeSlot,
          );
          mesh = _StencilMeshInfo(
            fanIndexOff: mi.fanIndexOff,
            fanIndexCnt: mi.fanIndexCnt,
            coverIndexOff: mi.coverIndexOff,
            coverIndexCnt: mi.coverIndexCnt,
          );
        } else if (maskAnimParam) {
          final double timeSlot =
              timeRemapGpuTrack >= 0 ? timeRemapFps : timeOffset;
          final _MorphMeshInfo mi = _internAnimatedParametricFill(
            compIdx: compIdx,
            geomId: mask.geometryId,
            roundFxId: null,
            baseRoundRadius: 0.0,
            timeRemapGpuTrack: timeRemapGpuTrack,
            timeSlot: timeSlot,
          );
          mesh = _StencilMeshInfo(
            fanIndexOff: mi.fanIndexOff,
            fanIndexCnt: mi.fanIndexCnt,
            coverIndexOff: mi.coverIndexOff,
            coverIndexCnt: mi.coverIndexCnt,
          );
        } else if (_skinByGeomId.containsKey(mask.geometryId)) {
          final _MorphMeshInfo mi = _internSkinnedFill(
            gpuNodeIdx: gpuNodeIdx,
            geomIds: <int>[mask.geometryId],
            compGpuNodes: compGpuNodes,
          );
          mesh = _StencilMeshInfo(
            fanIndexOff: mi.fanIndexOff,
            fanIndexCnt: mi.fanIndexCnt,
            coverIndexOff: mi.coverIndexOff,
            coverIndexCnt: mi.coverIndexCnt,
          );
          isDynamicVerts = true;
        } else {
          final List<_Contour> contours = _flattenGeometry(g);
          mesh = _emitStencilFillMesh(contours);
        }
        if (mesh.fanIndexCnt == 0) continue;

        final int maskInst = _allocSimpleNodeInstance(gpuNodeIdx);
        // First mask writes into `pushedClipBit`; when the first mask is
        // `subtract`, start from the full canvas by emitting `add` with
        // flipped `inverted` so everything outside the subtracted mask is kept.
        final int effectiveMode =
            firstMask ? MaskMode.add.index : mask.mode.index;
        final bool effectiveInverted =
            (firstMask && mask.mode == MaskMode.subtract)
                ? !mask.inverted
                : mask.inverted;
        _emitCmd(
          VgpuCmdOp.pushClip,
          mesh.fanIndexOff,
          mesh.fanIndexCnt,
          mesh.coverIndexOff,
          mesh.coverIndexCnt,
          maskInst,
          g.fillRule.index,
          effectiveMode,
          effectiveInverted ? 1 : 0,
          pushedClipBit,
          parentClipMask,
          isDynamicVerts ? 1 : 0,
        );
        firstMask = false;
      }
      if (!firstMask) {
        _activeClipMask |= pushedClipBit;
        _clipDepth++;
      } else {
        pushedClipBit = 0;
      }
    }

    // Emit node content by kind
    switch (node.kind) {
      case NodeKind.shape:
        _emitShapeNode(
          compIdx: compIdx,
          node: node,
          gpuNodeIdx: gpuNodeIdx,
          worldAffine: worldAffine,
          worldOpacity: worldOpacity,
          subtreeIsStatic: subtreeIsStatic,
          timeOffset: timeOffset,
          timeRemapGpuTrack: timeRemapGpuTrack,
          timeRemapFps: timeRemapFps,
          compGpuNodes: compGpuNodes,
          ignoreNodeBlendMode: ignoreNodeBlendMode,
        );
      case NodeKind.image:
        _emitImageNode(
          compIdx: compIdx,
          node: node,
          gpuNodeIdx: gpuNodeIdx,
          compGpuNodes: compGpuNodes,
          timeRemapGpuTrack: timeRemapGpuTrack,
          timeSlot: timeRemapGpuTrack >= 0 ? timeRemapFps : timeOffset,
        );
      case NodeKind.precomp:
        if (node.precompIndex != null &&
            node.precompIndex! >= 0 &&
            node.precompIndex! < doc.compositions.length) {
          final int subCompIdx = node.precompIndex!;
          final int trRemap = _findGpuTrack(
            TrackTargetKind.node,
            compIdx,
            node.id,
            AnimatedProperty.timeRemap,
          );
          final double subTimeOffset;
          final int effRemap;
          if (timeRemapGpuTrack >= 0 &&
              (trRemap >= 0 || node.precompStartTime.abs() > 1e-4)) {
            effRemap = _composePrecompTimeTrack(
              outerRemapGpuTrack: timeRemapGpuTrack,
              outerTimeOffset: timeOffset,
              innerRemapGpuTrack: trRemap,
              innerStartTime: node.precompStartTime,
              fps: timeRemapFps,
            );
            subTimeOffset = 0.0;
          } else if (trRemap >= 0 && timeOffset.abs() > 1e-4) {
            effRemap = _composePrecompTimeTrack(
              outerRemapGpuTrack: -1,
              outerTimeOffset: timeOffset,
              innerRemapGpuTrack: trRemap,
              innerStartTime: 0.0,
              fps: timeRemapFps,
            );
            subTimeOffset = 0.0;
          } else {
            subTimeOffset =
                trRemap >= 0 ? 0.0 : (timeOffset + node.precompStartTime);
            effRemap = trRemap >= 0 ? trRemap : timeRemapGpuTrack;
          }
          final IrComposition subComp = doc.compositions[subCompIdx];
          final bool isFullCanvasIdentity =
              (subComp.width - doc.width).abs() < 1e-2 &&
                  (subComp.height - doc.height).abs() < 1e-2 &&
                  (worldAffine.a - 1.0).abs() < 1e-4 &&
                  worldAffine.b.abs() < 1e-4 &&
                  worldAffine.c.abs() < 1e-4 &&
                  (worldAffine.d - 1.0).abs() < 1e-4 &&
                  worldAffine.tx.abs() < 1e-2 &&
                  worldAffine.ty.abs() < 1e-2 &&
                  _findGpuTrack(TrackTargetKind.node, compIdx, node.id,
                          AnimatedProperty.position) <
                      0 &&
                  _findGpuTrack(TrackTargetKind.node, compIdx, node.id,
                          AnimatedProperty.scale) <
                      0 &&
                  _findGpuTrack(TrackTargetKind.node, compIdx, node.id,
                          AnimatedProperty.rotation) <
                      0;
          int precompClipBit = 0;
          final bool wantsPrecompClip = subComp.clipToBounds &&
              !isFullCanvasIdentity &&
              subComp.width > 0.0 &&
              subComp.height > 0.0 &&
              subComp.width < 10000.0 &&
              subComp.height < 10000.0;
          if (wantsPrecompClip && _clipDepth >= 2) {
            warnings.add(
              'Precomp clipToBounds on node "${node.name ?? node.id}" skipped '
              'in VGPU because hardware stencil clip depth reached the cap (2).',
            );
          }
          if (wantsPrecompClip && _clipDepth < 2) {
            _closeStaticBatch();
            final _StencilMeshInfo rectMesh = _emitStencilFillMesh(
              _flattenRect(<double>[0.0, 0.0, subComp.width, subComp.height]),
            );
            if (rectMesh.fanIndexCnt > 0) {
              precompClipBit = _clipDepth == 0 ? 0x80 : 0x40;
              final int clipInst = _allocSimpleNodeInstance(gpuNodeIdx);
              _emitCmd(
                VgpuCmdOp.pushClip,
                rectMesh.fanIndexOff,
                rectMesh.fanIndexCnt,
                rectMesh.coverIndexOff,
                rectMesh.coverIndexCnt,
                clipInst,
                PathFillRule.nonZero.index,
                MaskMode.add.index,
                0,
                precompClipBit,
                _activeClipMask,
                0,
              );
              _activeClipMask |= precompClipBit;
              _clipDepth++;
            }
          }
          final Map<int, int> subCompGpuNodes = <int, int>{};
          for (final IrNode subRoot in _rootsByComp[subCompIdx]) {
            _emitSubtree(
              compIdx: subCompIdx,
              node: subRoot,
              gpuParentIdx: gpuNodeIdx,
              parentIsSolo: false,
              soloOrdinal: 0,
              staticWorldAffine: worldAffine,
              staticWorldOpacity: worldOpacity,
              ancestorIsStatic:
                  subtreeIsStatic && trRemap < 0 && precompClipBit == 0,
              timeOffset: subTimeOffset,
              timeRemapGpuTrack: effRemap,
              timeRemapFps: timeRemapFps,
              drawingAsMatte: drawingAsMatte,
              compGpuNodes: subCompGpuNodes,
              hierarchyDepth: hierarchyDepth + 1,
            );
          }
          if (precompClipBit != 0) {
            _closeStaticBatch();
            _emitCmd(VgpuCmdOp.popClip, precompClipBit);
            _activeClipMask &= ~precompClipBit;
            _clipDepth--;
          }
        }
      case NodeKind.text:
        warnings.add('Text node "${node.name ?? node.id}" omitted in VGPU.');
      case NodeKind.group:
      case NodeKind.nullNode:
      case NodeKind.bone:
      case NodeKind.solo:
        break;
    }

    // Emit children
    final List<IrNode> kids =
        _childrenByComp[compIdx][node.id] ?? const <IrNode>[];
    final bool isSolo = node.kind == NodeKind.solo;
    for (int i = 0; i < kids.length; i++) {
      _emitSubtree(
        compIdx: compIdx,
        node: kids[i],
        gpuParentIdx: gpuNodeIdx,
        parentIsSolo: isSolo,
        soloOrdinal: i,
        staticWorldAffine: worldAffine,
        staticWorldOpacity: worldOpacity,
        ancestorIsStatic: subtreeIsStatic,
        timeOffset: timeOffset,
        timeRemapGpuTrack: timeRemapGpuTrack,
        timeRemapFps: timeRemapFps,
        drawingAsMatte: drawingAsMatte,
        compGpuNodes: compGpuNodes,
        hierarchyDepth: hierarchyDepth + 1,
      );
    }

    // Pop hardware stencil clip mask
    if (pushedClipBit != 0) {
      _closeStaticBatch();
      _emitCmd(VgpuCmdOp.popClip, pushedClipBit);
      _activeClipMask &= ~pushedClipBit;
      _clipDepth--;
    }
  }

  // ---------------------------------------------------------------------------
  // SHAPE NODE LOWERING (FILLS, STROKES, TRIM, DASHES, REPEATERS, MORPHS)
  // ---------------------------------------------------------------------------

  void _emitShapeNode({
    required int compIdx,
    required IrNode node,
    required int gpuNodeIdx,
    required Affine2D worldAffine,
    required double worldOpacity,
    required bool subtreeIsStatic,
    required double timeOffset,
    required int timeRemapGpuTrack,
    required double timeRemapFps,
    required Map<int, int> compGpuNodes,
    bool ignoreNodeBlendMode = false,
  }) {
    final double timeSlot = timeRemapGpuTrack >= 0 ? timeRemapFps : timeOffset;
    if (node.geometryIds.isEmpty || node.paintIds.isEmpty) return;

    // Shape-level modifiers: trimPath, roundCorners, repeater
    int? trimFxId;
    int? roundFxId;
    int? repeaterFxId;
    for (final int fxId in node.effectIds) {
      if (fxId < 0 || fxId >= doc.effects.length) continue;
      final EffectKind k = doc.effects[fxId].kind;
      if (k == EffectKind.trimPath) trimFxId = fxId;
      if (k == EffectKind.roundCorners) roundFxId = fxId;
      if (k == EffectKind.repeater) repeaterFxId = fxId;
    }

    final double roundRadius =
        (roundFxId != null && doc.effects[roundFxId].params.isNotEmpty)
            ? doc.effects[roundFxId].params[0]
            : 0.0;

    // Repeater setup
    int gpuRepIdx = -1;
    int maxCopies = 1;
    if (repeaterFxId != null) {
      final IrEffect repFx = doc.effects[repeaterFxId];
      if (repFx.params.length >= 11) {
        final int trCopies = _findGpuTrack(
          TrackTargetKind.effect,
          compIdx,
          repeaterFxId,
          AnimatedProperty.repeaterCopies,
        );
        final int trOffset = _findGpuTrack(
          TrackTargetKind.effect,
          compIdx,
          repeaterFxId,
          AnimatedProperty.repeaterOffset,
        );
        maxCopies = repFx.params[0].round().clamp(1, 128);
        if (trCopies >= 0) {
          final int? irIdx = _lookupIrTrack(
            TrackTargetKind.effect,
            compIdx,
            repeaterFxId,
            AnimatedProperty.repeaterCopies,
          );
          if (irIdx != null) {
            for (final IrKeyframe kf in _irTracks[irIdx].keyframes) {
              maxCopies =
                  math.max(maxCopies, kf.scalarValue.round().clamp(1, 128));
            }
          }
        }
        gpuRepIdx = repeaterCount++;
        repeaterDefs
          ..add(repFx.params[0]) // baseCopies
          ..add(repFx.params[1]) // baseOffset
          ..add(repFx.params[9]) // startOpacity
          ..add(repFx.params[10]) // endOpacity
          ..add(repFx.params[2]) // anchorX
          ..add(repFx.params[3]) // anchorY
          ..add(repFx.params[4]) // posX
          ..add(repFx.params[5]) // posY
          ..add(repFx.params[6]) // scaleX
          ..add(repFx.params[7]) // scaleY
          ..add(repFx.params[8]) // rotation
          ..add(_i2f(trCopies))
          ..add(_i2f(trOffset))
          ..add(maxCopies.toDouble())
          ..add(0.0)
          ..add(0.0);
      }
    }

    // TrimPath setup
    final bool hasTrim = trimFxId != null;
    double baseTrimStart = 0.0;
    double baseTrimEnd = 1.0;
    double baseTrimOffset = 0.0;
    bool trimSequential = false;
    int trTrimStart = -1;
    int trTrimEnd = -1;
    int trTrimOffset = -1;
    if (trimFxId != null) {
      final IrEffect tfx = doc.effects[trimFxId];
      if (tfx.params.length >= 3) {
        baseTrimStart = tfx.params[0];
        baseTrimEnd = tfx.params[1];
        baseTrimOffset = tfx.params[2];
        trimSequential = (tfx.intParams.isNotEmpty ? tfx.intParams.first : 0) ==
            TrimPathMode.individually.index;
      }
      trTrimStart = _findGpuTrack(TrackTargetKind.effect, compIdx, trimFxId,
          AnimatedProperty.trimStart);
      trTrimEnd = _findGpuTrack(
          TrackTargetKind.effect, compIdx, trimFxId, AnimatedProperty.trimEnd);
      trTrimOffset = _findGpuTrack(TrackTargetKind.effect, compIdx, trimFxId,
          AnimatedProperty.trimOffset);
    }

    // Check if single morph path, multi-geometry compound morph path (e.g.
    // compound Lottie letters with hole cutouts where >=1 path animates),
    // or animated parametric geometry (`sizeX`, `sizeY`, `cornerRadius`,
    // `outerRadius`, `innerRadius`, `starPoints`, `starRotation`, `roundRadius`).
    final int? singleGeomId =
        node.geometryIds.length == 1 ? node.geometryIds.first : null;
    final bool isSingleMorph = singleGeomId != null &&
        _hasAnyClipTrack(
          TrackTargetKind.geometry,
          compIdx,
          singleGeomId,
          AnimatedProperty.pathVertices,
        );
    final bool isMultiMorph = !isSingleMorph &&
        node.geometryIds.length > 1 &&
        node.geometryIds.any(
          (int gid) => _hasAnyClipTrack(
            TrackTargetKind.geometry,
            compIdx,
            gid,
            AnimatedProperty.pathVertices,
          ),
        );
    final bool isAnimatedParametric = !isSingleMorph &&
        !isMultiMorph &&
        singleGeomId != null &&
        _hasAnimatedParametricTracks(compIdx, singleGeomId, roundFxId);
    final bool isSkinned = !isSingleMorph &&
        !isMultiMorph &&
        !isAnimatedParametric &&
        node.geometryIds.any(_skinByGeomId.containsKey);

    // Combine static contours across all node.geometryIds (when not morph/animated parametric/skinned)
    final List<_Contour> combinedContours = <_Contour>[];
    PathFillRule combinedFillRule = PathFillRule.nonZero;
    if (!isSingleMorph &&
        !isMultiMorph &&
        !isAnimatedParametric &&
        !isSkinned) {
      for (final int gid in node.geometryIds) {
        if (gid < 0 || gid >= doc.geometries.length) continue;
        final IrGeometry g = doc.geometries[gid];
        if (g.fillRule == PathFillRule.evenOdd) {
          combinedFillRule = PathFillRule.evenOdd;
        }
        combinedContours.addAll(_flattenGeometry(g, roundRadius: roundRadius));
      }
    } else if (isMultiMorph || isSkinned) {
      for (final int gid in node.geometryIds) {
        if (gid < 0 || gid >= doc.geometries.length) continue;
        if (doc.geometries[gid].fillRule == PathFillRule.evenOdd) {
          combinedFillRule = PathFillRule.evenOdd;
        }
      }
    } else {
      final IrGeometry g = doc.geometries[singleGeomId!];
      combinedFillRule = g.fillRule;
    }

    // Emit each paint pass on this shape
    for (final int pid in node.paintIds) {
      if (pid < 0 || pid >= doc.paints.length) continue;
      final IrPaint paint = doc.paints[pid];

      final int trColor = _findGpuTrack(
          TrackTargetKind.paint, compIdx, pid, AnimatedProperty.color);
      final int trPaintOp = _findGpuTrack(
          TrackTargetKind.paint, compIdx, pid, AnimatedProperty.opacity);
      final int trStrokeW = _findGpuTrack(
          TrackTargetKind.paint, compIdx, pid, AnimatedProperty.strokeWidth);
      final int trDashOff = _findGpuTrack(
          TrackTargetKind.paint, compIdx, pid, AnimatedProperty.dashOffset);
      final int trDashArray = _findGpuTrack(
          TrackTargetKind.paint, compIdx, pid, AnimatedProperty.dashArray);

      int trGradStart = -1;
      int trGradEnd = -1;
      int trGradRowV = -1;
      IrShader? gradShader;
      int gradLutRow = -1;
      if (paint.shaderId != null &&
          paint.shaderId! >= 0 &&
          paint.shaderId! < doc.shaders.length) {
        final int sid = paint.shaderId!;
        final IrShader sh = doc.shaders[sid];
        if (_shaderIdToLutRow.containsKey(sid)) {
          gradShader = sh;
          gradLutRow = _shaderIdToLutRow[sid]!;
          trGradStart = _findGpuTrack(TrackTargetKind.shader, compIdx, sid,
              AnimatedProperty.gradientStart);
          trGradEnd = _findGpuTrack(TrackTargetKind.shader, compIdx, sid,
              AnimatedProperty.gradientEnd);
          trGradRowV = _shaderIdToGradRowVTrack[sid] ?? -1;
        }
      }

      final bool paintIsStatic = trColor < 0 &&
          trPaintOp < 0 &&
          trStrokeW < 0 &&
          trDashOff < 0 &&
          trDashArray < 0 &&
          trGradStart < 0 &&
          trGradEnd < 0 &&
          trGradRowV < 0 &&
          gradShader == null &&
          paint.blendMode == CodecBlendMode.srcOver;

      final CodecBlendMode effBlend =
          (!ignoreNodeBlendMode && node.blendMode != CodecBlendMode.srcOver)
              ? node.blendMode
              : paint.blendMode;
      final bool isProgBlend = _isProgrammableBlend(effBlend);
      final bool useProgBlendOffscreen =
          isProgBlend && _offscreenDepth == 0 && _clipDepth == 0;
      if (isProgBlend && (_offscreenDepth > 0 || _clipDepth > 0)) {
        warnings.add(
          'Programmable blend mode "${effBlend.name}" on node '
          '"${node.name ?? node.id}" is nested/clipped '
          '(offscreenDepth=$_offscreenDepth, clipDepth=$_clipDepth) and will '
          'fall back to srcOver in VGPU.',
        );
      }
      final CodecBlendMode drawBlend =
          useProgBlendOffscreen ? CodecBlendMode.srcOver : effBlend;

      // ---- FILL PAINT ----
      if (paint.style == CodecPaintStyle.fill) {
        if (isSingleMorph ||
            isMultiMorph ||
            isAnimatedParametric ||
            isSkinned) {
          final _MorphMeshInfo mi;
          if (isSkinned) {
            mi = _internSkinnedFill(
              gpuNodeIdx: gpuNodeIdx,
              geomIds: node.geometryIds,
              compGpuNodes: compGpuNodes,
            );
          } else if (isMultiMorph) {
            mi = _internMultiMorphFill(
              compIdx: compIdx,
              geomIds: node.geometryIds,
              roundRadius: roundRadius,
              timeRemapGpuTrack: timeRemapGpuTrack,
              timeSlot: timeSlot,
            );
          } else if (isSingleMorph) {
            final int gid = node.geometryIds.first;
            mi = _internMorphFill(
              gid,
              _findGpuTrack(
                TrackTargetKind.geometry,
                compIdx,
                gid,
                AnimatedProperty.pathVertices,
              ),
              timeRemapGpuTrack: timeRemapGpuTrack,
              timeSlot: timeSlot,
            );
          } else {
            final int gid = node.geometryIds.first;
            mi = _internAnimatedParametricFill(
              compIdx: compIdx,
              geomId: gid,
              roundFxId: roundFxId,
              baseRoundRadius: roundRadius,
              timeRemapGpuTrack: timeRemapGpuTrack,
              timeSlot: timeSlot,
            );
          }
          if (mi.fanIndexCnt == 0) continue;

          final int firstInst = _allocPaintInstances(
            gpuNodeIdx: gpuNodeIdx,
            gpuRepIdx: gpuRepIdx,
            maxCopies: maxCopies,
            paint: paint,
            gradShader: gradShader,
            gradLutRow: gradLutRow,
            baseStrokeWidth: 0.0,
            hasTrim: false,
            baseTrimStart: 0.0,
            baseTrimEnd: 1.0,
            baseTrimOffset: 0.0,
            trColor: trColor,
            trPaintOp: trPaintOp,
            trStrokeW: -1,
            trDashOff: -1,
            trGradStart: trGradStart,
            trGradEnd: trGradEnd,
            trGradRowV: trGradRowV,
            trTrimStart: -1,
            trTrimEnd: -1,
            trTrimOffset: -1,
          );
          _closeStaticBatch();
          if (useProgBlendOffscreen) _emitCmd(VgpuCmdOp.beginOffscreen, 0);
          _emitCmd(
            VgpuCmdOp.drawFillStencilCover,
            mi.fanIndexOff,
            mi.fanIndexCnt,
            mi.coverIndexOff,
            mi.coverIndexCnt,
            firstInst,
            maxCopies,
            combinedFillRule.index,
            drawBlend.index,
            useProgBlendOffscreen ? 0 : _activeClipMask,
            1, // isMorph
          );
          if (useProgBlendOffscreen) {
            _emitCmd(
              VgpuCmdOp.compositeOffscreen,
              0,
              -1,
              0,
              effBlend.index,
              _activeClipMask,
              _f2i(1.0),
              0,
              0,
              0,
              0,
            );
          }
          continue;
        }

        if (combinedContours.isEmpty) continue;

        // Check if single convex contour -> direct triangle fan (zero stencil!)
        final bool isSimpleConvex = combinedContours.length == 1 &&
            _isConvexPolygon(combinedContours.first.points);
        // Flutter GPU backend-specific optimization: AOT ear-clip simple
        // non-self-intersecting concave polygons (and outer+hole contours via
        // hole-bridging) so they bypass 2-pass stencil-then-cover and merge
        // into static batches when static!
        List<(double, double)>? earClipVerts;
        List<int>? earClipTris;
        if (!isSimpleConvex && options.enableEarClipping) {
          if (combinedContours.length == 1) {
            final List<int>? tris =
                _earClipSimplePolygon(combinedContours.first.points);
            if (tris != null) {
              earClipVerts = combinedContours.first.points;
              earClipTris = tris;
            }
          } else if (combinedContours.length >= 2 &&
              combinedContours.length <= 24) {
            final (List<(double, double)>, List<int>)? bridged =
                _earClipContoursWithHoles(combinedContours, combinedFillRule);
            if (bridged != null) {
              earClipVerts = bridged.$1;
              earClipTris = bridged.$2;
            }
          }
        }
        final bool isDirectMesh = isSimpleConvex || earClipTris != null;

        final bool canMergeStatic = options.enableStaticBatching &&
            isDirectMesh &&
            subtreeIsStatic &&
            paintIsStatic &&
            gpuRepIdx < 0 &&
            !hasTrim &&
            effBlend == CodecBlendMode.srcOver;

        if (canMergeStatic) {
          final double effAlpha = (((paint.color >>> 24) & 0xFF) / 255.0) *
              paint.opacity *
              worldOpacity;
          if (effAlpha > 1e-4) {
            final double r = ((paint.color >>> 16) & 0xFF) / 255.0;
            final double g = ((paint.color >>> 8) & 0xFF) / 255.0;
            final double b = (paint.color & 0xFF) / 255.0;
            if (isSimpleConvex) {
              _appendConvexToStaticBatch(
                combinedContours.first.points,
                worldAffine,
                r,
                g,
                b,
                effAlpha.clamp(0.0, 1.0),
                effBlend.index,
              );
            } else {
              _appendTriangulatedToStaticBatch(
                earClipVerts!,
                earClipTris!,
                worldAffine,
                r,
                g,
                b,
                effAlpha.clamp(0.0, 1.0),
                effBlend.index,
              );
            }
          }
          continue;
        }

        final int firstInst = _allocPaintInstances(
          gpuNodeIdx: gpuNodeIdx,
          gpuRepIdx: gpuRepIdx,
          maxCopies: maxCopies,
          paint: paint,
          gradShader: gradShader,
          gradLutRow: gradLutRow,
          baseStrokeWidth: 0.0,
          hasTrim: false,
          baseTrimStart: 0.0,
          baseTrimEnd: 1.0,
          baseTrimOffset: 0.0,
          trColor: trColor,
          trPaintOp: trPaintOp,
          trStrokeW: -1,
          trDashOff: -1,
          trGradStart: trGradStart,
          trGradEnd: trGradEnd,
          trGradRowV: trGradRowV,
          trTrimStart: -1,
          trTrimEnd: -1,
          trTrimOffset: -1,
        );

        _closeStaticBatch();
        if (isDirectMesh) {
          final (int idxOff, int idxCnt) = isSimpleConvex
              ? _emitDirectConvexFillMesh(combinedContours.first.points)
              : _emitDirectTriangulatedFillMesh(
                  earClipVerts!,
                  earClipTris!,
                );
          if (idxCnt > 0) {
            if (useProgBlendOffscreen) _emitCmd(VgpuCmdOp.beginOffscreen, 0);
            _emitCmd(
              VgpuCmdOp.drawFillDirect,
              idxOff,
              idxCnt,
              firstInst,
              maxCopies,
              drawBlend.index,
              useProgBlendOffscreen ? 0 : _activeClipMask,
              0, // isMorph = false
            );
            if (useProgBlendOffscreen) {
              _emitCmd(
                VgpuCmdOp.compositeOffscreen,
                0,
                -1,
                0,
                effBlend.index,
                _activeClipMask,
                _f2i(1.0),
                0,
                0,
                0,
                0,
              );
            }
          }
        } else {
          final _StencilMeshInfo mesh = _emitStencilFillMesh(combinedContours);
          if (mesh.fanIndexCnt > 0) {
            if (useProgBlendOffscreen) _emitCmd(VgpuCmdOp.beginOffscreen, 0);
            _emitCmd(
              VgpuCmdOp.drawFillStencilCover,
              mesh.fanIndexOff,
              mesh.fanIndexCnt,
              mesh.coverIndexOff,
              mesh.coverIndexCnt,
              firstInst,
              maxCopies,
              combinedFillRule.index,
              drawBlend.index,
              useProgBlendOffscreen ? 0 : _activeClipMask,
              0, // isMorph = false
            );
            if (useProgBlendOffscreen) {
              _emitCmd(
                VgpuCmdOp.compositeOffscreen,
                0,
                -1,
                0,
                effBlend.index,
                _activeClipMask,
                _f2i(1.0),
                0,
                0,
                0,
                0,
              );
            }
          }
        }
        continue;
      }

      // ---- STROKE PAINT ----
      if (paint.style == CodecPaintStyle.stroke) {
        if (isSingleMorph ||
            isMultiMorph ||
            isAnimatedParametric ||
            isSkinned) {
          final int gid = node.geometryIds.first;
          final double sw = paint.strokeWidth > 0 ? paint.strokeWidth : 1.0;
          final _MorphMeshInfo mi = isSkinned
              ? _internSkinnedStrokeAsFill(
                  gpuNodeIdx: gpuNodeIdx,
                  geomIds: node.geometryIds,
                  compGpuNodes: compGpuNodes,
                  strokeWidth: sw,
                  cap: paint.strokeCap,
                  join: paint.strokeJoin,
                )
              : isMultiMorph
                  ? _internMultiMorphStrokeAsFill(
                      compIdx: compIdx,
                      geomIds: node.geometryIds,
                      paintId: pid,
                      roundRadius: roundRadius,
                      strokeWidth: sw,
                      dashArray: paint.dashArray,
                      dashOffset: paint.dashOffset,
                      cap: paint.strokeCap,
                      hasTrim: hasTrim,
                      baseTrimStart: baseTrimStart,
                      baseTrimEnd: baseTrimEnd,
                      baseTrimOffset: baseTrimOffset,
                      timeRemapGpuTrack: timeRemapGpuTrack,
                      timeSlot: timeSlot,
                    )
                  : isSingleMorph
                      ? _internMorphStrokeAsFill(
                          gid,
                          _findGpuTrack(
                            TrackTargetKind.geometry,
                            compIdx,
                            gid,
                            AnimatedProperty.pathVertices,
                          ),
                          sw,
                          compIdx: compIdx,
                          paintId: pid,
                          dashArray: paint.dashArray,
                          dashOffset: paint.dashOffset,
                          cap: paint.strokeCap,
                          hasTrim: hasTrim,
                          trimFxId: trimFxId,
                          baseTrimStart: baseTrimStart,
                          baseTrimEnd: baseTrimEnd,
                          baseTrimOffset: baseTrimOffset,
                          timeRemapGpuTrack: timeRemapGpuTrack,
                          timeSlot: timeSlot,
                        )
                      : _internAnimatedParametricStrokeAsFill(
                          compIdx: compIdx,
                          geomId: gid,
                          paintId: pid,
                          roundFxId: roundFxId,
                          baseRoundRadius: roundRadius,
                          trimFxId: trimFxId,
                          baseTrimStart: baseTrimStart,
                          baseTrimEnd: baseTrimEnd,
                          baseTrimOffset: baseTrimOffset,
                          strokeWidth: sw,
                          cap: paint.strokeCap,
                          timeRemapGpuTrack: timeRemapGpuTrack,
                          timeSlot: timeSlot,
                        );
          if (mi.fanIndexCnt == 0) continue;
          final int firstInst = _allocPaintInstances(
            gpuNodeIdx: gpuNodeIdx,
            gpuRepIdx: gpuRepIdx,
            maxCopies: maxCopies,
            paint: paint,
            gradShader: gradShader,
            gradLutRow: gradLutRow,
            baseStrokeWidth: 0.0,
            hasTrim: false,
            baseTrimStart: 0.0,
            baseTrimEnd: 1.0,
            baseTrimOffset: 0.0,
            trColor: trColor,
            trPaintOp: trPaintOp,
            trStrokeW: -1,
            trDashOff: -1,
            trGradStart: trGradStart,
            trGradEnd: trGradEnd,
            trGradRowV: trGradRowV,
            trTrimStart: -1,
            trTrimEnd: -1,
            trTrimOffset: -1,
          );
          _closeStaticBatch();
          if (isProgBlend && _offscreenDepth == 0 && _clipDepth == 0) {
            warnings.add(
              'Programmable blend mode "${effBlend.name}" on dynamic/morphed '
              'stroke "${node.name ?? node.id}" is not supported in VGPU and '
              'will fall back to srcOver.',
            );
          }
          _emitCmd(
            VgpuCmdOp.drawFillStencilCover,
            mi.fanIndexOff,
            mi.fanIndexCnt,
            mi.coverIndexOff,
            mi.coverIndexCnt,
            firstInst,
            maxCopies,
            PathFillRule.nonZero.index,
            effBlend.index,
            _activeClipMask,
            1, // isMorph
          );
          continue;
        }

        if (combinedContours.isEmpty) continue;
        final double baseWidth = paint.strokeWidth > 1e-4
            ? paint.strokeWidth
            : (trStrokeW >= 0 ? 1.0 : 0.0);
        if (baseWidth <= 1e-4) continue;

        final bool hasDash =
            (paint.dashArray != null && paint.dashArray!.isNotEmpty) ||
                trDashArray >= 0;

        // Opaque static stroke without trim/dash/gradient/repeater -> merge into static batch!
        final double effAlpha = (((paint.color >>> 24) & 0xFF) / 255.0) *
            paint.opacity *
            worldOpacity;
        final bool isOpaque = effAlpha >= 0.996 && trColor < 0 && trPaintOp < 0;

        if (options.enableStaticBatching &&
            subtreeIsStatic &&
            paintIsStatic &&
            isOpaque &&
            gpuRepIdx < 0 &&
            !hasTrim &&
            !hasDash &&
            effBlend == CodecBlendMode.srcOver) {
          final double r = ((paint.color >>> 16) & 0xFF) / 255.0;
          final double g = ((paint.color >>> 8) & 0xFF) / 255.0;
          final double b = (paint.color & 0xFF) / 255.0;
          _appendStrokeToStaticBatch(
            combinedContours,
            baseWidth,
            paint.strokeCap,
            paint.strokeJoin,
            paint.miterLimit,
            worldAffine,
            r,
            g,
            b,
            1.0,
            effBlend.index,
          );
          continue;
        }

        final bool expandMultiDash = paint.dashArray != null &&
            paint.dashArray!.length > 2 &&
            trDashArray < 0 &&
            trDashOff < 0 &&
            !hasTrim;
        if (paint.dashArray != null &&
            paint.dashArray!.length > 2 &&
            !expandMultiDash) {
          warnings.add(
            'Multi-segment dashArray (${paint.dashArray!.length} segments) on '
            'node "${node.name ?? node.id}" cannot be statically expanded '
            '(animated dash/trim) and will be truncated to 2 segments in VGPU.',
          );
        }
        final List<_Contour> strokeContours;
        if (expandMultiDash) {
          strokeContours = <_Contour>[];
          for (final _Contour c in combinedContours) {
            final List<List<(double, double)>> dashes = _dashPolyline(
                c.points, c.closed, paint.dashArray!, paint.dashOffset);
            for (final List<(double, double)> dPts in dashes) {
              if (dPts.length >= 2) {
                strokeContours.add(_Contour(dPts, closed: false));
              }
            }
          }
        } else {
          strokeContours = combinedContours;
        }
        final IrPaint effectiveStrokePaint = expandMultiDash
            ? IrPaint(
                style: paint.style,
                color: paint.color,
                opacity: paint.opacity,
                strokeWidth: paint.strokeWidth,
                strokeCap: paint.strokeCap,
                strokeJoin: paint.strokeJoin,
                miterLimit: paint.miterLimit,
                shaderId: paint.shaderId,
                blendMode: paint.blendMode,
              )
            : paint;

        final _StrokeMeshInfo sm = _emitStrokeMesh(
          strokeContours,
          baseWidth: baseWidth,
          cap: paint.strokeCap,
          join: paint.strokeJoin,
          miterLimit: paint.miterLimit,
          trimSequential: trimSequential,
        );
        if (sm.indexCnt == 0) continue;

        final int firstInst = _allocPaintInstances(
          gpuNodeIdx: gpuNodeIdx,
          gpuRepIdx: gpuRepIdx,
          maxCopies: maxCopies,
          paint: effectiveStrokePaint,
          gradShader: gradShader,
          gradLutRow: gradLutRow,
          baseStrokeWidth: baseWidth,
          hasTrim: hasTrim,
          baseTrimStart: baseTrimStart,
          baseTrimEnd: baseTrimEnd,
          baseTrimOffset: baseTrimOffset,
          trColor: trColor,
          trPaintOp: trPaintOp,
          trStrokeW: trStrokeW,
          trDashOff: trDashOff,
          trDashArray: trDashArray,
          trGradStart: trGradStart,
          trGradEnd: trGradEnd,
          trGradRowV: trGradRowV,
          trTrimStart: trTrimStart,
          trTrimEnd: trTrimEnd,
          trTrimOffset: trTrimOffset,
        );

        final bool needsStencilGuard =
            !isOpaque || !subtreeIsStatic || gradShader != null;

        _closeStaticBatch();
        if (useProgBlendOffscreen) _emitCmd(VgpuCmdOp.beginOffscreen, 0);
        _emitCmd(
          VgpuCmdOp.drawStroke,
          sm.indexOff,
          sm.indexCnt,
          firstInst,
          maxCopies,
          drawBlend.index,
          useProgBlendOffscreen ? 0 : _activeClipMask,
          needsStencilGuard ? 1 : 0,
          sm.coverIndexOff,
          sm.coverIndexCnt,
        );
        if (useProgBlendOffscreen) {
          _emitCmd(
            VgpuCmdOp.compositeOffscreen,
            0,
            -1,
            0,
            effBlend.index,
            _activeClipMask,
            _f2i(1.0),
            0,
            0,
            0,
            0,
          );
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // IMAGE NODE LOWERING
  // ---------------------------------------------------------------------------

  void _emitImageNode({
    required int compIdx,
    required IrNode node,
    required int gpuNodeIdx,
    required Map<int, int> compGpuNodes,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int? imgId = node.imageId;
    if (imgId == null || imgId < 0 || imgId >= doc.images.length) return;
    final IrImageAsset asset = doc.images[imgId];
    if (_isProgrammableBlend(node.blendMode)) {
      warnings.add(
        'Programmable blend mode "${node.blendMode.name}" on image node '
        '"${node.name ?? node.id}" is not supported in VGPU and will fall back '
        'to srcOver.',
      );
    }

    // Deformable UV triangle mesh (`GeometryKind.uvMesh`, e.g. Rive `Mesh`)
    if (node.geometryIds.isNotEmpty) {
      final int gid = node.geometryIds.first;
      if (gid >= 0 && gid < doc.geometries.length) {
        final IrGeometry geom = doc.geometries[gid];
        if (geom.kind == GeometryKind.uvMesh &&
            geom.coordinates.length >= 6 &&
            geom.coordinates.length == geom.params.length &&
            geom.indices.length >= 3) {
          final int vertCount = geom.coordinates.length ~/ 2;
          final int vBase = imageVerts.length ~/ 4;
          for (int i = 0; i < vertCount; i++) {
            imageVerts
              ..add(geom.coordinates[i * 2])
              ..add(geom.coordinates[i * 2 + 1])
              ..add(geom.params[i * 2])
              ..add(geom.params[i * 2 + 1]);
          }

          final int morphGpuTrack = _findGpuTrack(
            TrackTargetKind.geometry,
            compIdx,
            gid,
            AnimatedProperty.pathVertices,
          );
          final int? irTrackIdx = _trackLookup[(
            TrackTargetKind.geometry,
            compIdx,
            gid,
            AnimatedProperty.pathVertices,
          )];
          final IrGeometrySkin? uvSkin = _skinByGeomId[gid];

          final int idxOff = imageIndices.length;
          int isMorph = 0;
          int morphOutBase = 0;
          if (morphGpuTrack >= 0 && irTrackIdx != null) {
            final IrTrack tr = _irTracks[irTrackIdx];
            if (tr.keyframes.isNotEmpty) {
              isMorph = 1;
              morphOutBase = morphVertCount;
              final int groupIdx = morphGroups.length ~/ 8;
              final int poseBase = morphPoses.length ~/ 2;
              for (final IrKeyframe kf in tr.keyframes) {
                final List<double> kfCoords = (kf.floatListValue != null &&
                        kf.floatListValue!.length == vertCount * 2)
                    ? kf.floatListValue!
                    : geom.coordinates;
                for (int i = 0; i < vertCount; i++) {
                  morphPoses
                    ..add(kfCoords[i * 2])
                    ..add(kfCoords[i * 2 + 1]);
                }
              }
              int restPoseIdx = 0;
              if (_multiClipCount > 1) {
                restPoseIdx = tr.keyframes.length;
                for (int i = 0; i < vertCount; i++) {
                  morphPoses
                    ..add(geom.coordinates[i * 2])
                    ..add(geom.coordinates[i * 2 + 1]);
                }
              }
              morphGroups
                ..add(morphGpuTrack)
                ..add(vertCount)
                ..add(poseBase)
                ..add(morphOutBase)
                ..add(timeRemapGpuTrack & 0xFFFFFFFF)
                ..add(_f2u(timeSlot))
                ..add(restPoseIdx)
                ..add(0);
              for (int lv = 0; lv < vertCount; lv++) {
                morphVertMap
                  ..add(groupIdx)
                  ..add(lv);
              }
              morphVertCount += vertCount;
            }
          } else if (uvSkin != null &&
              uvSkin.baseCoords.length == vertCount * 2 &&
              uvSkin.packedBoneIndices.length == vertCount &&
              uvSkin.packedWeights.length == vertCount) {
            isMorph = 1;
            morphOutBase = _emitSkinGroupRaw(
              gpuNodeIdx: gpuNodeIdx,
              skin: uvSkin,
              compGpuNodes: compGpuNodes,
              baseCoords: uvSkin.baseCoords,
              packedBoneIdxs: uvSkin.packedBoneIndices,
              packedWeights: uvSkin.packedWeights,
            );
          }

          if (isMorph != 0) {
            for (final int triIdx in geom.indices) {
              imageIndices.add(triIdx);
            }
          } else {
            for (final int triIdx in geom.indices) {
              imageIndices.add(vBase + triIdx);
            }
          }

          final int inst = _allocSimpleNodeInstance(gpuNodeIdx);
          _closeStaticBatch();
          _emitCmd(
            VgpuCmdOp.drawImage,
            idxOff,
            geom.indices.length,
            inst,
            1,
            imgId,
            node.blendMode.index,
            _activeClipMask,
            isMorph,
            morphOutBase,
            vBase,
          );
          return;
        }
      }
    }

    final double w =
        node.imageWidth > 0 ? node.imageWidth : asset.width.toDouble();
    final double h =
        node.imageHeight > 0 ? node.imageHeight : asset.height.toDouble();

    final int vBase = imageVerts.length ~/ 4;
    imageVerts
      ..addAll(<double>[0.0, 0.0, 0.0, 0.0])
      ..addAll(<double>[w, 0.0, 1.0, 0.0])
      ..addAll(<double>[w, h, 1.0, 1.0])
      ..addAll(<double>[0.0, h, 0.0, 1.0]);
    final int idxOff = imageIndices.length;
    imageIndices.addAll(<int>[
      vBase,
      vBase + 1,
      vBase + 2,
      vBase,
      vBase + 2,
      vBase + 3,
    ]);

    final int inst = _allocSimpleNodeInstance(gpuNodeIdx);
    _closeStaticBatch();
    _emitCmd(
      VgpuCmdOp.drawImage,
      idxOff,
      6,
      inst,
      1,
      imgId,
      node.blendMode.index,
      _activeClipMask,
    );
  }

  // ---------------------------------------------------------------------------
  // DRAW INSTANCE ALLOCATION
  // ---------------------------------------------------------------------------

  void _allocDrawDefZero() {
    instanceCount++;
    for (int i = 0; i < 36; i++) {
      drawDefs.add(0.0);
    }
  }

  int _allocSimpleNodeInstance(int gpuNodeIdx) {
    final int id = instanceCount++;
    drawDefs
      // d0: white
      ..addAll(const <double>[1.0, 1.0, 1.0, 1.0])
      // d1: grad
      ..addAll(const <double>[0.0, 0.0, 0.0, 0.0])
      // d2: paintOp=1, baseStrokeW=0, dashOff=0, gradRad=0
      ..addAll(const <double>[1.0, 0.0, 0.0, 0.0])
      // d3: trim=(0,1,0), dashPeriod=0
      ..addAll(const <double>[0.0, 1.0, 0.0, 0.0])
      // d4: nodeIdx, rep=-1, copy=0, packedMeta=0
      ..add(_i2f(gpuNodeIdx))
      ..add(_i2f(-1))
      ..add(_i2f(0))
      ..add(_i2f(0))
      // d5: paint tracks = -1
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      // d6: grad/trim tracks = -1
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      // d7: trTrimOff=-1, dashOn=0, gradRowV=-1, trimFlags=0
      ..add(_i2f(-1))
      ..add(0.0)
      ..add(-1.0)
      ..add(0.0)
      // d8: trDashArray=-1, trGradRowV=-1, reserved=0, 0
      ..add(_i2f(-1))
      ..add(_i2f(-1))
      ..add(0.0)
      ..add(0.0);
    return id;
  }

  int _allocPaintInstances({
    required int gpuNodeIdx,
    required int gpuRepIdx,
    required int maxCopies,
    required IrPaint paint,
    required IrShader? gradShader,
    required int gradLutRow,
    required double baseStrokeWidth,
    required bool hasTrim,
    required double baseTrimStart,
    required double baseTrimEnd,
    required double baseTrimOffset,
    required int trColor,
    required int trPaintOp,
    required int trStrokeW,
    required int trDashOff,
    int trDashArray = -1,
    int trGradRowV = -1,
    required int trGradStart,
    required int trGradEnd,
    required int trTrimStart,
    required int trTrimEnd,
    required int trTrimOffset,
  }) {
    final int firstInst = instanceCount;
    final int c = paint.color;
    final double r = ((c >>> 16) & 0xFF) / 255.0;
    final double g = ((c >>> 8) & 0xFF) / 255.0;
    final double b = (c & 0xFF) / 255.0;
    final double a = ((c >>> 24) & 0xFF) / 255.0;

    double gsx = 0.0, gsy = 0.0, gex = 0.0, gey = 0.0, gradRad = 0.0;
    double focalOffX = 0.0, focalOffY = 0.0;
    int gradKind = 0;
    int tileMode = 0;
    double gradRowV = -1.0;
    if (gradShader != null && gradLutRow >= 0) {
      gsx = gradShader.startX;
      gsy = gradShader.startY;
      gex = gradShader.endX;
      gey = gradShader.endY;
      gradRad = gradShader.radius;
      if (gradShader.kind == ShaderKind.radialGradient && gradRad <= 1e-5) {
        final double dx = gex - gsx;
        final double dy = gey - gsy;
        gradRad = math.sqrt(dx * dx + dy * dy);
      }
      if (gradShader.kind == ShaderKind.radialGradient &&
          gradShader.focalX != null &&
          gradShader.focalY != null) {
        focalOffX = gradShader.focalX! - gsx;
        focalOffY = gradShader.focalY! - gsy;
      }
      gradKind = switch (gradShader.kind) {
        ShaderKind.linearGradient => 0,
        ShaderKind.radialGradient => 1,
        ShaderKind.sweepGradient => 2,
        ShaderKind.customGlsl => 0,
      };
      tileMode = gradShader.tileMode.index;
      gradRowV = (gradLutRow + 0.5) / math.max(gradLutRows, 1);
    }

    double dashOn = 0.0;
    double dashPeriod = 0.0;
    if (paint.dashArray != null && paint.dashArray!.isNotEmpty) {
      final List<double> da = paint.dashArray!;
      dashOn = da[0].abs();
      final double dashOffLen = da.length > 1 ? da[1].abs() : dashOn;
      dashPeriod = dashOn + dashOffLen;
    }

    int packedMeta = 0;
    if (gradLutRow >= 0) packedMeta |= (gradLutRow + 1) & 0xFFF;
    packedMeta |= (gradKind & 7) << 12;
    packedMeta |= (tileMode & 3) << 15;
    if (dashPeriod > 1e-4 || trDashArray >= 0) packedMeta |= 1 << 17;
    if (hasTrim) packedMeta |= 1 << 18;

    for (int copy = 0; copy < maxCopies; copy++) {
      instanceCount++;
      drawDefs
        ..add(r)
        ..add(g)
        ..add(b)
        ..add(a)
        ..add(gsx)
        ..add(gsy)
        ..add(gex)
        ..add(gey)
        ..add(paint.opacity)
        ..add(baseStrokeWidth)
        ..add(paint.dashOffset)
        ..add(gradRad)
        ..add(baseTrimStart)
        ..add(baseTrimEnd)
        ..add(baseTrimOffset)
        ..add(dashPeriod)
        ..add(_i2f(gpuNodeIdx))
        ..add(_i2f(gpuRepIdx))
        ..add(_i2f(copy))
        ..add(_i2f(packedMeta))
        ..add(_i2f(trColor))
        ..add(_i2f(trPaintOp))
        ..add(_i2f(trStrokeW))
        ..add(_i2f(trDashOff))
        ..add(_i2f(trGradStart))
        ..add(_i2f(trGradEnd))
        ..add(_i2f(trTrimStart))
        ..add(_i2f(trTrimEnd))
        ..add(_i2f(trTrimOffset))
        ..add(dashOn)
        ..add(gradRowV)
        ..add(switch (paint.strokeCap) {
          CodecStrokeCap.round => 1.0,
          CodecStrokeCap.square => -1.0,
          CodecStrokeCap.butt => 0.0,
        })
        ..add(_i2f(trDashArray))
        ..add(_i2f(trGradRowV))
        ..add(focalOffX)
        ..add(focalOffY);
    }
    return firstInst;
  }

  // ---------------------------------------------------------------------------
  // COMMAND STREAM & STATIC BATCH COALESCING
  // ---------------------------------------------------------------------------

  void _emitCmd(
    int op, [
    int a1 = 0,
    int a2 = 0,
    int a3 = 0,
    int a4 = 0,
    int a5 = 0,
    int a6 = 0,
    int a7 = 0,
    int a8 = 0,
    int a9 = 0,
    int a10 = 0,
    int a11 = 0,
  ]) {
    commands
      ..add(op)
      ..add(a1)
      ..add(a2)
      ..add(a3)
      ..add(a4)
      ..add(a5)
      ..add(a6)
      ..add(a7)
      ..add(a8)
      ..add(a9)
      ..add(a10)
      ..add(a11);
  }

  void _ensureStaticBatchOpen(int blendMode) {
    if (_openStaticBatchCmdOffset != null &&
        _openStaticBlendMode == blendMode &&
        _openStaticClipMask == _activeClipMask) {
      return;
    }
    _closeStaticBatch();
    _openStaticBatchCmdOffset = commands.length;
    _openStaticBlendMode = blendMode;
    _openStaticClipMask = _activeClipMask;
    _staticBatchCount++;
    _emitCmd(
      VgpuCmdOp.drawStaticBatch,
      staticIndices.length,
      0, // updated as triangles are appended
      blendMode,
      _activeClipMask,
    );
  }

  void _closeStaticBatch() {
    if (_openStaticBatchCmdOffset != null) {
      final int startIdx = commands[_openStaticBatchCmdOffset! + 1];
      final int count = staticIndices.length - startIdx;
      if (count == 0) {
        commands.removeRange(
          _openStaticBatchCmdOffset!,
          _openStaticBatchCmdOffset! + kVgpuCommandStride,
        );
        _staticBatchCount--;
      } else {
        commands[_openStaticBatchCmdOffset! + 2] = count;
      }
      _openStaticBatchCmdOffset = null;
      _openStaticBlendMode = -1;
      _openStaticClipMask = -1;
    }
  }

  /// Conservative world-AABB static-batch coalescing (`H-GPU-2`).
  ///
  /// Merges `drawStaticBatch` commands separated by non-overlapping draw
  /// commands (guaranteed 0.0000 RMS delta since overlapping painter's order is
  /// strictly preserved with a 4 px AA safety margin).
  void _coalesceStaticBatches() {
    final int cmdCount = commands.length ~/ kVgpuCommandStride;
    if (cmdCount < 3 || _staticBatchCount < 2) return;

    const double pad = 4.0;
    final ByteData bitScratch = ByteData(4);
    int f2iBits(double f) {
      bitScratch.setFloat32(0, f, Endian.little);
      return bitScratch.getInt32(0, Endian.little);
    }

    // Build per-command records with exact or conservative world AABBs.
    final List<List<int>> cmdRows = <List<int>>[
      for (int ci = 0; ci < cmdCount; ci++)
        commands.sublist(
            ci * kVgpuCommandStride, (ci + 1) * kVgpuCommandStride),
    ];

    (double, double, double, double)? transformAabb(
      double minX,
      double minY,
      double maxX,
      double maxY,
      Affine2D m,
    ) {
      if (!minX.isFinite || !maxX.isFinite) return null;
      (double, double) tp(double x, double y) =>
          (m.a * x + m.c * y + m.tx, m.b * x + m.d * y + m.ty);
      final List<(double, double)> corners = <(double, double)>[
        tp(minX, minY),
        tp(maxX, minY),
        tp(maxX, maxY),
        tp(minX, maxY),
      ];
      double wMinX = double.infinity, wMinY = double.infinity;
      double wMaxX = double.negativeInfinity, wMaxY = double.negativeInfinity;
      for (final (double x, double y) in corners) {
        if (x < wMinX) wMinX = x;
        if (y < wMinY) wMinY = y;
        if (x > wMaxX) wMaxX = x;
        if (y > wMaxY) wMaxY = y;
      }
      return (wMinX, wMinY, wMaxX, wMaxY);
    }

    (double, double, double, double)? fillVertsRangeAabb(
        int idxOff, int idxCnt) {
      if (idxCnt <= 0) return null;
      double minX = double.infinity, minY = double.infinity;
      double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
      for (int i = idxOff; i < idxOff + idxCnt; i++) {
        final int vi = fillIndices[i] * 2;
        if (vi + 1 >= fillVerts.length) continue;
        final double x = fillVerts[vi], y = fillVerts[vi + 1];
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
      return minX.isFinite ? (minX, minY, maxX, maxY) : null;
    }

    (double, double, double, double)? staticRangeAabb(int idxOff, int idxCnt) {
      if (idxCnt <= 0) return null;
      double minX = double.infinity, minY = double.infinity;
      double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
      for (int i = idxOff; i < idxOff + idxCnt; i++) {
        final int vi = staticIndices[i] * 6;
        if (vi + 1 >= staticVerts.length) continue;
        final double x = staticVerts[vi], y = staticVerts[vi + 1];
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
      return minX.isFinite ? (minX, minY, maxX, maxY) : null;
    }

    (double, double, double, double)? evalGpuNodeConservativeAabb(
      int gpuNodeIdx,
      (double, double, double, double) local,
    ) {
      if (gpuNodeIdx < 0 || gpuNodeIdx >= nodeCount) return null;
      if (_nodeWorldTransformStatic[gpuNodeIdx]) {
        return transformAabb(
          local.$1,
          local.$2,
          local.$3,
          local.$4,
          _nodeWorldAffine[gpuNodeIdx],
        );
      }
      // If parent chain is static and this node has simple TRS tracks (no
      // affine/motion/timeRemap tracks), sample its world AABB conservatively
      // across [inPoint, outPoint] + all keyframe extrema!
      final int nBase = gpuNodeIdx * 40;
      final int parentIdx = f2iBits(nodeStatics[nBase + 20]);
      final int nFlags = f2iBits(nodeStatics[nBase + 21]);
      final int trAffine = f2iBits(nodeStatics[nBase + 36]);
      final int trMotion = f2iBits(nodeStatics[nBase + 37]);
      final int trTimeRemap = f2iBits(nodeStatics[nBase + 39]);
      if (parentIdx >= 0 && !_nodeWorldTransformStatic[parentIdx]) return null;
      if ((nFlags & 2) != 0 ||
          trAffine >= 0 ||
          trMotion >= 0 ||
          trTimeRemap >= 0) {
        return null;
      }
      final Affine2D parentWorld =
          parentIdx >= 0 ? _nodeWorldAffine[parentIdx] : Affine2D.identity;
      final int trPos = f2iBits(nodeStatics[nBase + 24]);
      final int trPosX = f2iBits(nodeStatics[nBase + 25]);
      final int trPosY = f2iBits(nodeStatics[nBase + 26]);
      final int trAnchor = f2iBits(nodeStatics[nBase + 27]);
      final int trScale = f2iBits(nodeStatics[nBase + 28]);
      final int trScaleX = f2iBits(nodeStatics[nBase + 29]);
      final int trScaleY = f2iBits(nodeStatics[nBase + 30]);
      final int trRot = f2iBits(nodeStatics[nBase + 31]);
      final int trSkew = f2iBits(nodeStatics[nBase + 32]);
      if (trSkew >= 0 || nodeStatics[nBase + 7].abs() > 1e-4) return null;

      // Bounding circle of local AABB around anchor handles any rotation conservatively
      final double basePx = nodeStatics[nBase + 0];
      final double basePy = nodeStatics[nBase + 1];
      final double baseAx = nodeStatics[nBase + 2];
      final double baseAy = nodeStatics[nBase + 3];
      final double baseSx = nodeStatics[nBase + 4];
      final double baseSy = nodeStatics[nBase + 5];
      final double baseRot = nodeStatics[nBase + 6];
      if (trAnchor >= 0) return null;

      (double, double) scalarRange(int gpuTr, double fallback) {
        if (gpuTr < 0) return (fallback, fallback);
        final int hOff = gpuTr * 4;
        final int kfBase = trackHeaders[hOff];
        final int kfCnt = trackHeaders[hOff + 1];
        final int stride = trackHeaders[hOff + 3];
        if (kfCnt == 0) return (fallback, fallback);
        double mn = double.infinity, mx = double.negativeInfinity;
        for (int k = 0; k < kfCnt; k++) {
          final double v = kfFloats[kfBase + k * stride + 6];
          if (v < mn) mn = v;
          if (v > mx) mx = v;
        }
        return (mn, mx);
      }

      (double, double, double, double) vec2Range(
          int gpuTr, double fx, double fy) {
        if (gpuTr < 0) return (fx, fx, fy, fy);
        final int hOff = gpuTr * 4;
        final int kfBase = trackHeaders[hOff];
        final int kfCnt = trackHeaders[hOff + 1];
        final int stride = trackHeaders[hOff + 3];
        final int vType = trackHeaders[hOff + 2];
        if (kfCnt == 0) return (fx, fx, fy, fy);
        double mnX = double.infinity, mxX = double.negativeInfinity;
        double mnY = double.infinity, mxY = double.negativeInfinity;
        for (int k = 0; k < kfCnt; k++) {
          final int off = kfBase + k * stride + 6;
          final double x = kfFloats[off], y = kfFloats[off + 1];
          if (x < mnX) mnX = x;
          if (x > mxX) mxX = x;
          if (y < mnY) mnY = y;
          if (y > mxY) mxY = y;
          if (vType == 5) {
            // Spatial Bezier control points bound the curve by convex hull!
            final double c1x = x + kfFloats[off + 2],
                c1y = y + kfFloats[off + 3];
            if (c1x < mnX) mnX = c1x;
            if (c1x > mxX) mxX = c1x;
            if (c1y < mnY) mnY = c1y;
            if (c1y > mxY) mxY = c1y;
          }
        }
        return (mnX, mxX, mnY, mxY);
      }

      final (double pMinX0, double pMaxX0, double pMinY0, double pMaxY0) =
          vec2Range(trPos, basePx, basePy);
      final (double pMinX, double pMaxX) =
          trPosX >= 0 ? scalarRange(trPosX, basePx) : (pMinX0, pMaxX0);
      final (double pMinY, double pMaxY) =
          trPosY >= 0 ? scalarRange(trPosY, basePy) : (pMinY0, pMaxY0);
      final (double sMinX0, double sMaxX0, double sMinY0, double sMaxY0) =
          vec2Range(trScale, baseSx, baseSy);
      final (double sMinX, double sMaxX) =
          trScaleX >= 0 ? scalarRange(trScaleX, baseSx) : (sMinX0, sMaxX0);
      final (double sMinY, double sMaxY) =
          trScaleY >= 0 ? scalarRange(trScaleY, baseSy) : (sMinY0, sMaxY0);
      final double maxAbsSx = math.max(sMinX.abs(), sMaxX.abs());
      final double maxAbsSy = math.max(sMinY.abs(), sMaxY.abs());

      final double dx0 = (local.$1 - baseAx).abs() * maxAbsSx;
      final double dx1 = (local.$3 - baseAx).abs() * maxAbsSx;
      final double dy0 = (local.$2 - baseAy).abs() * maxAbsSy;
      final double dy1 = (local.$4 - baseAy).abs() * maxAbsSy;
      final double maxDx = math.max(dx0, dx1);
      final double maxDy = math.max(dy0, dy1);
      final double rad = (trRot >= 0 || baseRot.abs() > 1e-4)
          ? math.sqrt(maxDx * maxDx + maxDy * maxDy)
          : 0.0;
      final double lMinX = pMinX - (rad > 0.0 ? rad : maxDx);
      final double lMaxX = pMaxX + (rad > 0.0 ? rad : maxDx);
      final double lMinY = pMinY - (rad > 0.0 ? rad : maxDy);
      final double lMaxY = pMaxY + (rad > 0.0 ? rad : maxDy);
      return transformAabb(lMinX, lMinY, lMaxX, lMaxY, parentWorld);
    }

    final List<(double, double, double, double)?> aabbs =
        List<(double, double, double, double)?>.filled(cmdCount, null);
    final List<bool> isBarrier = List<bool>.filled(cmdCount, true);

    for (int ci = 0; ci < cmdCount; ci++) {
      final List<int> r = cmdRows[ci];
      final int op = r[0];
      switch (op) {
        case VgpuCmdOp.drawStaticBatch:
          final (double, double, double, double)? b =
              staticRangeAabb(r[1], r[2]);
          if (b != null && r[4] == 0) {
            aabbs[ci] = b;
            isBarrier[ci] = false;
          }
        case VgpuCmdOp.drawFillDirect:
          if (r[4] == 1 && r[6] == 0) {
            final int firstInst = r[3];
            final int gNode = f2iBits(drawDefs[firstInst * 36 + 16]);
            final int gRep = f2iBits(drawDefs[firstInst * 36 + 17]);
            if (gRep < 0) {
              final (double, double, double, double)? lb =
                  fillVertsRangeAabb(r[1], r[2]);
              if (lb != null) {
                final (double, double, double, double)? wb =
                    evalGpuNodeConservativeAabb(gNode, lb);
                if (wb != null) {
                  aabbs[ci] = wb;
                  isBarrier[ci] = false;
                }
              }
            }
          }
        case VgpuCmdOp.drawFillStencilCover:
          if (r[6] == 1 && r[9] == 0) {
            final int firstInst = r[5];
            final int gNode = f2iBits(drawDefs[firstInst * 36 + 16]);
            final int gRep = f2iBits(drawDefs[firstInst * 36 + 17]);
            if (gRep < 0) {
              final (double, double, double, double)? lb =
                  fillVertsRangeAabb(r[3], r[4]);
              if (lb != null) {
                final (double, double, double, double)? wb =
                    evalGpuNodeConservativeAabb(gNode, lb);
                if (wb != null) {
                  aabbs[ci] = wb;
                  isBarrier[ci] = false;
                }
              }
            }
          }
        case VgpuCmdOp.drawStroke:
          if (r[4] == 1 && r[6] == 0) {
            final int firstInst = r[3];
            final int gNode = f2iBits(drawDefs[firstInst * 36 + 16]);
            final int gRep = f2iBits(drawDefs[firstInst * 36 + 17]);
            if (gRep < 0) {
              final (double, double, double, double)? lb =
                  fillVertsRangeAabb(r[8], r[9]);
              if (lb != null) {
                final (double, double, double, double)? wb =
                    evalGpuNodeConservativeAabb(gNode, lb);
                if (wb != null) {
                  aabbs[ci] = wb;
                  isBarrier[ci] = false;
                }
              }
            }
          }
        case VgpuCmdOp.drawImage:
          if (r[4] == 1 && r[6] == 0) {
            final int firstInst = r[3];
            final int gNode = f2iBits(drawDefs[firstInst * 36 + 16]);
            final int gRep = f2iBits(drawDefs[firstInst * 36 + 17]);
            if (gRep < 0 && r[2] > 0) {
              double minX = double.infinity, minY = double.infinity;
              double maxX = double.negativeInfinity,
                  maxY = double.negativeInfinity;
              for (int i = r[1]; i < r[1] + r[2]; i++) {
                final int vi = imageIndices[i] * 4;
                if (vi + 1 >= imageVerts.length) continue;
                final double x = imageVerts[vi], y = imageVerts[vi + 1];
                if (x < minX) minX = x;
                if (y < minY) minY = y;
                if (x > maxX) maxX = x;
                if (y > maxY) maxY = y;
              }
              if (minX.isFinite) {
                final (double, double, double, double)? wb =
                    evalGpuNodeConservativeAabb(
                        gNode, (minX, minY, maxX, maxY));
                if (wb != null) {
                  aabbs[ci] = wb;
                  isBarrier[ci] = false;
                }
              }
            }
          }
      }
    }

    bool overlaps(
      (double, double, double, double) a,
      (double, double, double, double) b,
    ) =>
        !(a.$3 + pad < b.$1 ||
            b.$3 + pad < a.$1 ||
            a.$4 + pad < b.$2 ||
            b.$4 + pad < a.$2);

    (double, double, double, double) unionBox(
      (double, double, double, double) a,
      (double, double, double, double) b,
    ) =>
        (
          math.min(a.$1, b.$1),
          math.min(a.$2, b.$2),
          math.max(a.$3, b.$3),
          math.max(a.$4, b.$4),
        );

    // Track per-batch list of static index slices so merged batches stay contiguous.
    final Map<int, List<(int start, int count)>> batchSlices =
        <int, List<(int, int)>>{};
    for (int ci = 0; ci < cmdCount; ci++) {
      if (cmdRows[ci][0] == VgpuCmdOp.drawStaticBatch) {
        batchSlices[ci] = <(int, int)>[(cmdRows[ci][1], cmdRows[ci][2])];
      }
    }

    final List<bool> removed = List<bool>.filled(cmdCount, false);
    bool anyMerged = false;

    for (int j = 1; j < cmdCount; j++) {
      if (removed[j] ||
          cmdRows[j][0] != VgpuCmdOp.drawStaticBatch ||
          isBarrier[j] ||
          aabbs[j] == null) {
        continue;
      }
      final int blendJ = cmdRows[j][3];
      final int clipJ = cmdRows[j][4];
      final (double, double, double, double) boxJ = aabbs[j]!;

      // Scan backward for the nearest compatible earlier static batch `i` where
      // no barrier lies in `(i, j)` and either `B` is disjoint from all
      // intervening commands (move B backward into A) OR `A` is disjoint from
      // all intervening commands (move A forward into B).
      for (int i = j - 1; i >= 0; i--) {
        if (removed[i]) continue;
        if (isBarrier[i]) break;
        if (cmdRows[i][0] == VgpuCmdOp.drawStaticBatch &&
            cmdRows[i][3] == blendJ &&
            cmdRows[i][4] == clipJ &&
            aabbs[i] != null) {
          final (double, double, double, double) boxI = aabbs[i]!;
          bool bDisjointFromMid = true;
          bool aDisjointFromMid = true;
          for (int k = i + 1; k < j; k++) {
            if (removed[k]) continue;
            final (double, double, double, double)? bk = aabbs[k];
            if (bk == null) {
              bDisjointFromMid = false;
              aDisjointFromMid = false;
              break;
            }
            if (bDisjointFromMid && overlaps(boxJ, bk)) {
              bDisjointFromMid = false;
            }
            if (aDisjointFromMid && overlaps(boxI, bk)) {
              aDisjointFromMid = false;
            }
            if (!bDisjointFromMid && !aDisjointFromMid) break;
          }
          if (bDisjointFromMid) {
            // Merge B into A (preserving exact order: A's triangles then B's)
            batchSlices[i]!.addAll(batchSlices[j]!);
            aabbs[i] = unionBox(boxI, boxJ);
            removed[j] = true;
            _staticBatchCount--;
            anyMerged = true;
            break;
          } else if (aDisjointFromMid) {
            // Merge A forward into B (preserving exact order: A's triangles then B's)
            batchSlices[j]!.insertAll(0, batchSlices[i]!);
            aabbs[j] = unionBox(boxI, boxJ);
            removed[i] = true;
            _staticBatchCount--;
            anyMerged = true;
            // Continue searching earlier static batches to merge even further!
          }
        }
      }
    }

    if (!anyMerged) return;

    // Rebuild contiguous `staticIndices` and compacted `commands`.
    final List<int> newStaticIndices = <int>[];
    final List<int> newCommands = <int>[];
    for (int ci = 0; ci < cmdCount; ci++) {
      if (removed[ci]) continue;
      final List<int> r = cmdRows[ci];
      if (r[0] == VgpuCmdOp.drawStaticBatch) {
        final int newStart = newStaticIndices.length;
        for (final (int s, int c) in batchSlices[ci]!) {
          for (int k = s; k < s + c; k++) {
            newStaticIndices.add(staticIndices[k]);
          }
        }
        r[1] = newStart;
        r[2] = newStaticIndices.length - newStart;
      }
      newCommands.addAll(r);
    }
    staticIndices
      ..clear()
      ..addAll(newStaticIndices);
    commands
      ..clear()
      ..addAll(newCommands);
  }

  /// Prunes dead static nodes from `nodeStatics` SSBO after static batching
  /// (`H-GPU-1`). Any node not referenced by any `drawDef` (directly or as an
  /// ancestor) is dropped, shrinking `NodeStatics` SSBO size and `node_eval.comp`
  /// workgroups with zero visual change.
  void _pruneDeadNodes() {
    if (nodeCount == 0) return;
    final ByteData bitScratch = ByteData(4);
    int f2iBits(double f) {
      bitScratch.setFloat32(0, f, Endian.little);
      return bitScratch.getInt32(0, Endian.little);
    }

    final List<bool> alive = List<bool>.filled(nodeCount, false);
    // Instance 0 is the reserved identity root viewport for merged static batches
    for (int ii = 1; ii < instanceCount; ii++) {
      final int gNode = f2iBits(drawDefs[ii * 36 + 16]);
      if (gNode >= 0 && gNode < nodeCount) {
        alive[gNode] = true;
      }
    }
    // Keep all skin shape nodes and tendon bone nodes (and their ancestors) alive
    for (int g = 0; g < skinGroups.length; g += 4) {
      final int shapeNode = skinGroups[g].toSigned(32);
      if (shapeNode >= 0 && shapeNode < nodeCount) {
        alive[shapeNode] = true;
      }
    }
    for (int t = 0; t < skinTendons.length; t += 8) {
      final int boneNode = f2iBits(skinTendons[t + 3]);
      if (boneNode >= 0 && boneNode < nodeCount) {
        alive[boneNode] = true;
      }
    }
    // Pre-order guarantees `parentIdx < ni`, so one reverse pass marks all live ancestors.
    for (int ni = nodeCount - 1; ni >= 0; ni--) {
      if (!alive[ni]) continue;
      final int parentIdx = f2iBits(nodeStatics[ni * 40 + 20]);
      if (parentIdx >= 0 && parentIdx < nodeCount) {
        alive[parentIdx] = true;
      }
    }

    final Int32List remap = Int32List(nodeCount);
    int newCount = 0;
    for (int ni = 0; ni < nodeCount; ni++) {
      if (alive[ni]) {
        remap[ni] = newCount++;
      } else {
        remap[ni] = -1;
      }
    }
    if (newCount == nodeCount) return;

    final List<double> compacted = <double>[];
    for (int ni = 0; ni < nodeCount; ni++) {
      if (!alive[ni]) continue;
      final int base = ni * 40;
      for (int k = 0; k < 40; k++) {
        if (k == 20) {
          final int oldParent = f2iBits(nodeStatics[base + 20]);
          final int newParent =
              (oldParent >= 0 && oldParent < nodeCount) ? remap[oldParent] : -1;
          compacted.add(_i2f(newParent));
        } else {
          compacted.add(nodeStatics[base + k]);
        }
      }
    }
    nodeStatics
      ..clear()
      ..addAll(compacted);

    for (int ii = 1; ii < instanceCount; ii++) {
      final int oldNode = f2iBits(drawDefs[ii * 36 + 16]);
      if (oldNode >= 0 && oldNode < nodeCount) {
        drawDefs[ii * 36 + 16] = _i2f(remap[oldNode]);
      }
    }
    for (int g = 0; g < skinGroups.length; g += 4) {
      final int oldShape = skinGroups[g].toSigned(32);
      if (oldShape >= 0 && oldShape < nodeCount) {
        skinGroups[g] = remap[oldShape];
      }
    }
    for (int t = 0; t < skinTendons.length; t += 8) {
      final int oldBone = f2iBits(skinTendons[t + 3]);
      if (oldBone >= 0 && oldBone < nodeCount) {
        skinTendons[t + 3] = _i2f(remap[oldBone]);
      }
    }
    nodeCount = newCount;
  }

  void _appendConvexToStaticBatch(
    List<(double, double)> pts,
    Affine2D world,
    double r,
    double g,
    double b,
    double a,
    int blendMode,
  ) {
    if (pts.length < 3) return;
    _ensureStaticBatchOpen(blendMode);
    final int baseV = staticVerts.length ~/ 6;
    double cx = 0.0, cy = 0.0;
    for (final (double x, double y) in pts) {
      cx += x;
      cy += y;
    }
    cx /= pts.length;
    cy /= pts.length;
    final (double wcx, double wcy) = world.apply(cx, cy);
    staticVerts.addAll(<double>[wcx, wcy, r, g, b, a]);
    for (final (double x, double y) in pts) {
      final (double wx, double wy) = world.apply(x, y);
      staticVerts.addAll(<double>[wx, wy, r, g, b, a]);
    }
    final int n = pts.length;
    for (int i = 0; i < n; i++) {
      final int next = (i + 1) % n;
      staticIndices
        ..add(baseV)
        ..add(baseV + 1 + i)
        ..add(baseV + 1 + next);
    }
  }

  void _appendTriangulatedToStaticBatch(
    List<(double, double)> pts,
    List<int> tris,
    Affine2D world,
    double r,
    double g,
    double b,
    double a,
    int blendMode,
  ) {
    if (pts.length < 3 || tris.length < 3) return;
    _ensureStaticBatchOpen(blendMode);
    final int baseV = staticVerts.length ~/ 6;
    for (final (double x, double y) in pts) {
      final (double wx, double wy) = world.apply(x, y);
      staticVerts.addAll(<double>[wx, wy, r, g, b, a]);
    }
    for (final int idx in tris) {
      staticIndices.add(baseV + idx);
    }
  }

  void _appendStrokeToStaticBatch(
    List<_Contour> contours,
    double width,
    CodecStrokeCap cap,
    CodecStrokeJoin join,
    double miterLimit,
    Affine2D world,
    double r,
    double g,
    double b,
    double a,
    int blendMode,
  ) {
    final List<double> tmpVerts = <double>[];
    final List<int> tmpIndices = <int>[];
    _tessellateStrokeInto(
      contours: contours,
      halfWidth: width * 0.5,
      cap: cap,
      join: join,
      miterLimit: miterLimit,
      trimSequential: false,
      outVerts: tmpVerts,
      outIndices: tmpIndices,
    );
    if (tmpIndices.isEmpty) return;

    _ensureStaticBatchOpen(blendMode);
    final int baseV = staticVerts.length ~/ 6;
    final int vCount = tmpVerts.length ~/ 8;
    for (int i = 0; i < vCount; i++) {
      final double lx = tmpVerts[i * 8 + 0] + tmpVerts[i * 8 + 2];
      final double ly = tmpVerts[i * 8 + 1] + tmpVerts[i * 8 + 3];
      final (double wx, double wy) = world.apply(lx, ly);
      staticVerts.addAll(<double>[wx, wy, r, g, b, a]);
    }
    for (final int idx in tmpIndices) {
      staticIndices.add(baseV + idx);
    }
  }

  // ---------------------------------------------------------------------------
  // GEOMETRY FLATTENING & TESSELLATION
  // ---------------------------------------------------------------------------

  List<_Contour> _flattenGeometry(IrGeometry g, {double roundRadius = 0.0}) {
    switch (g.kind) {
      case GeometryKind.rect:
        return _flattenRect(g.params, extraRound: roundRadius);
      case GeometryKind.ellipse:
        return _flattenEllipse(g.params);
      case GeometryKind.polystar:
        return roundRadius > 0.05
            ? _roundContours(_flattenPolystar(g.params), roundRadius)
            : _flattenPolystar(g.params);
      case GeometryKind.staticPath:
      case GeometryKind.morphPath:
        if (roundRadius > 0.05) {
          final List<_Contour>? rounded =
              _tryRoundPolygonalPath(g.verbs, g.coordinates, roundRadius);
          if (rounded != null) return rounded;
        }
        return _flattenPathVerbs(g.verbs, g.coordinates);
      case GeometryKind.uvMesh:
        return const <_Contour>[];
    }
  }

  /// Rounds polygonal `staticPath`/`morphPath` corners using Lottie's exact
  /// cubic fillet constant (`0.5519`), returning `null` if the path contains
  /// curved segments.
  List<_Contour>? _tryRoundPolygonalPath(
    List<int> verbs,
    List<double> coords,
    double radius,
  ) {
    final List<(double, double)> pts = <(double, double)>[];
    bool closed = false;
    int ci = 0;
    for (final int v in verbs) {
      if (v == PathVerb.moveTo || v == PathVerb.lineTo) {
        if (ci + 2 <= coords.length) pts.add((coords[ci], coords[ci + 1]));
        ci += 2;
      } else if (v == PathVerb.cubicTo) {
        if (ci + 6 <= coords.length && pts.isNotEmpty) {
          final (double prevX, double prevY) = pts.last;
          final double c1x = coords[ci], c1y = coords[ci + 1];
          final double c2x = coords[ci + 2], c2y = coords[ci + 3];
          final double ex = coords[ci + 4], ey = coords[ci + 5];
          if ((c1x - prevX).abs() < 1e-3 &&
              (c1y - prevY).abs() < 1e-3 &&
              (c2x - ex).abs() < 1e-3 &&
              (c2y - ey).abs() < 1e-3) {
            pts.add((ex, ey));
            ci += 6;
          } else {
            return null;
          }
        } else {
          return null;
        }
      } else if (v == PathVerb.close) {
        closed = true;
      } else {
        return null;
      }
    }
    if (closed && pts.length > 1) {
      final double dx = pts.first.$1 - pts.last.$1;
      final double dy = pts.first.$2 - pts.last.$2;
      if (dx * dx + dy * dy < 1e-6) pts.removeLast();
    }
    if (pts.length < 3) return null;
    return _roundContours(<_Contour>[_Contour(pts, closed: closed)], radius);
  }

  List<_Contour> _roundContours(List<_Contour> contours, double radius) {
    if (radius <= 0.05) return contours;
    const double kRoundMagic = 0.5519;
    const int kCornerSegs = 8;
    final List<_Contour> out = <_Contour>[];
    for (final _Contour c in contours) {
      final List<(double, double)> pts = c.points;
      final int n = pts.length;
      if (n < 3) {
        out.add(c);
        continue;
      }
      final List<(double, double)> rPts = <(double, double)>[];
      for (int i = 0; i < n; i++) {
        if (!c.closed && (i == 0 || i == n - 1)) {
          rPts.add(pts[i]);
          continue;
        }
        final (double px, double py) = pts[(i - 1 + n) % n];
        final (double cx, double cy) = pts[i];
        final (double nx, double ny) = pts[(i + 1) % n];
        final double d1x = px - cx, d1y = py - cy;
        final double d2x = nx - cx, d2y = ny - cy;
        final double len1 = math.sqrt(d1x * d1x + d1y * d1y);
        final double len2 = math.sqrt(d2x * d2x + d2y * d2y);
        if (len1 < 1e-4 || len2 < 1e-4) continue;
        final double r1 = math.min(radius, len1 * 0.5);
        final double r2 = math.min(radius, len2 * 0.5);
        final double s1x = cx + d1x / len1 * r1;
        final double s1y = cy + d1y / len1 * r1;
        final double s2x = cx + d2x / len2 * r2;
        final double s2y = cy + d2y / len2 * r2;
        final double c1x = s1x + (cx - s1x) * kRoundMagic;
        final double c1y = s1y + (cy - s1y) * kRoundMagic;
        final double c2x = s2x + (cx - s2x) * kRoundMagic;
        final double c2y = s2y + (cy - s2y) * kRoundMagic;
        for (int k = 0; k <= kCornerSegs; k++) {
          final double t = k / kCornerSegs;
          final double mt = 1.0 - t;
          final double bx = mt * mt * mt * s1x +
              3.0 * mt * mt * t * c1x +
              3.0 * mt * t * t * c2x +
              t * t * t * s2x;
          final double by = mt * mt * mt * s1y +
              3.0 * mt * mt * t * c1y +
              3.0 * mt * t * t * c2y +
              t * t * t * s2y;
          rPts.add((bx, by));
        }
      }
      out.add(_Contour(_dedupPoints(rPts), closed: c.closed));
    }
    return out;
  }

  List<_Contour> _flattenRect(List<double> p, {double extraRound = 0.0}) {
    if (p.length < 4) return const <_Contour>[];
    final double x = p[0], y = p[1], w = p[2], h = p[3];
    final double rx = math
        .max(p.length > 4 ? p[4] : 0.0, extraRound)
        .clamp(0.0, w.abs() * 0.5);
    final double ry = math
        .max(p.length > 5 ? p[5] : rx, extraRound)
        .clamp(0.0, h.abs() * 0.5);

    if (rx <= 1e-4 && ry <= 1e-4) {
      return <_Contour>[
        _Contour(
          <(double, double)>[
            (x, y),
            (x + w, y),
            (x + w, y + h),
            (x, y + h),
          ],
          closed: true,
        ),
      ];
    }

    final int segs = math.max(6, (math.max(rx, ry) * 0.5).ceil().clamp(6, 20));
    final List<(double, double)> pts = <(double, double)>[];
    void addArc(double cx, double cy, double a0, double a1) {
      for (int i = 0; i <= segs; i++) {
        final double ang = a0 + (a1 - a0) * (i / segs);
        pts.add((cx + math.cos(ang) * rx, cy + math.sin(ang) * ry));
      }
    }

    addArc(x + w - rx, y + ry, -math.pi * 0.5, 0.0);
    addArc(x + w - rx, y + h - ry, 0.0, math.pi * 0.5);
    addArc(x + rx, y + h - ry, math.pi * 0.5, math.pi);
    addArc(x + rx, y + ry, math.pi, math.pi * 1.5);
    return <_Contour>[_Contour(_dedupPoints(pts), closed: true)];
  }

  List<_Contour> _flattenEllipse(List<double> p) {
    if (p.length < 4) return const <_Contour>[];
    final double cx = p[0], cy = p[1], rx = p[2].abs(), ry = p[3].abs();
    if (rx <= 1e-5 || ry <= 1e-5) return const <_Contour>[];
    final double maxR = math.max(rx, ry);
    final int rawSegs = (math.pi /
            math
                .acos((maxR - _effectiveTol).clamp(0.0, maxR) / maxR)
                .clamp(0.03, 0.5))
        .ceil()
        .clamp(36, 96);
    final int segs = ((rawSegs + 3) & ~3).clamp(36, 96);
    final List<(double, double)> pts = List<(double, double)>.generate(
      segs,
      (int i) {
        final double ang = -math.pi * 0.5 + (2.0 * math.pi * i) / segs;
        return (cx + math.cos(ang) * rx, cy + math.sin(ang) * ry);
      },
      growable: false,
    );
    return <_Contour>[_Contour(pts, closed: true)];
  }

  List<_Contour> _flattenPolystar(List<double> p) {
    if (p.length < 6) return const <_Contour>[];
    final bool isStar = p[0] >= 0.5;
    final int points = p[1].round().clamp(3, 64);
    final double cx = p[2], cy = p[3];
    final double outerR = p[4];
    final double innerR = p[5];
    final double outerRound = p.length > 6 ? p[6] : 0.0;
    final double innerRound = p.length > 7 ? p[7] : 0.0;
    final double rot = p.length > 8 ? p[8] : 0.0;
    final bool hasRound =
        outerRound.abs() > 1e-4 || (isStar && innerRound.abs() > 1e-4);
    final int count = isStar ? points * 2 : points;
    if (!hasRound) {
      final List<(double, double)> pts = <(double, double)>[];
      for (int i = 0; i < count; i++) {
        final double r = (isStar && i.isOdd) ? innerR : outerR;
        final double ang = rot - math.pi / 2.0 + (2.0 * math.pi * i) / count;
        pts.add((cx + math.cos(ang) * r, cy + math.sin(ang) * r));
      }
      return <_Contour>[_Contour(pts, closed: true)];
    }
    final List<(double x, double y, double tx, double ty)> verts =
        <(double, double, double, double)>[];
    for (int i = 0; i < count; i++) {
      final bool isInner = isStar && i.isOdd;
      final double r = isInner ? innerR : outerR;
      final double round = isInner ? innerRound : outerRound;
      final double ang = rot - math.pi / 2.0 + (2.0 * math.pi * i) / count;
      final double vx = cx + math.cos(ang) * r;
      final double vy = cy + math.sin(ang) * r;
      final double tLen = (math.pi * r / points) * (round / 100.0) * 0.5;
      verts.add((vx, vy, -math.sin(ang) * tLen, math.cos(ang) * tLen));
    }
    final List<(double, double)> pts = <(double, double)>[];
    const int kSub = 10;
    for (int i = 0; i < count; i++) {
      final (double x0, double y0, double tx0, double ty0) = verts[i];
      final (double x1, double y1, double tx1, double ty1) =
          verts[(i + 1) % count];
      final double c1x = x0 + tx0, c1y = y0 + ty0;
      final double c2x = x1 - tx1, c2y = y1 - ty1;
      for (int s = 0; s < kSub; s++) {
        final double t = s / kSub;
        final double mt = 1.0 - t;
        final double mt2 = mt * mt;
        final double t2 = t * t;
        pts.add((
          mt2 * mt * x0 + 3 * mt2 * t * c1x + 3 * mt * t2 * c2x + t2 * t * x1,
          mt2 * mt * y0 + 3 * mt2 * t * c1y + 3 * mt * t2 * c2y + t2 * t * y1,
        ));
      }
    }
    return <_Contour>[_Contour(pts, closed: true)];
  }

  List<_Contour> _flattenPathVerbs(
    List<int> verbs,
    List<double> coords, {
    List<int>? fixedSubdivsPerVerb,
  }) {
    final List<_Contour> contours = <_Contour>[];
    List<(double, double)>? cur;
    double cx = 0.0, cy = 0.0;
    double sx = 0.0, sy = 0.0;
    int ci = 0;

    void finishCurrent({required bool closed}) {
      if (cur != null && cur!.length >= 2) {
        final List<(double, double)> pts =
            fixedSubdivsPerVerb != null ? cur! : _dedupPoints(cur!);
        if (pts.length >= 2) {
          contours.add(_Contour(pts, closed: closed));
        }
      }
      cur = null;
    }

    for (int vi = 0; vi < verbs.length; vi++) {
      final int v = verbs[vi];
      switch (v) {
        case PathVerb.moveTo:
          finishCurrent(closed: false);
          if (ci + 1 < coords.length) {
            cx = sx = coords[ci++];
            cy = sy = coords[ci++];
            cur = <(double, double)>[(cx, cy)];
          }
        case PathVerb.lineTo:
          if (ci + 1 < coords.length) {
            final double x = coords[ci++];
            final double y = coords[ci++];
            cur ??= <(double, double)>[(cx, cy)];
            cur!.add((x, y));
            cx = x;
            cy = y;
          }
        case PathVerb.quadTo:
          if (ci + 3 < coords.length) {
            final double qx = coords[ci++];
            final double qy = coords[ci++];
            final double x = coords[ci++];
            final double y = coords[ci++];
            cur ??= <(double, double)>[(cx, cy)];
            final int n = fixedSubdivsPerVerb != null
                ? fixedSubdivsPerVerb[vi]
                : _quadSubdivCount(cx, cy, qx, qy, x, y);
            for (int k = 1; k <= n; k++) {
              final double t = k / n;
              final double mt = 1.0 - t;
              cur!.add((
                mt * mt * cx + 2.0 * mt * t * qx + t * t * x,
                mt * mt * cy + 2.0 * mt * t * qy + t * t * y,
              ));
            }
            cx = x;
            cy = y;
          }
        case PathVerb.cubicTo:
          if (ci + 5 < coords.length) {
            final double c1x = coords[ci++];
            final double c1y = coords[ci++];
            final double c2x = coords[ci++];
            final double c2y = coords[ci++];
            final double x = coords[ci++];
            final double y = coords[ci++];
            cur ??= <(double, double)>[(cx, cy)];
            final int n = fixedSubdivsPerVerb != null
                ? fixedSubdivsPerVerb[vi]
                : _cubicSubdivCount(cx, cy, c1x, c1y, c2x, c2y, x, y);
            for (int k = 1; k <= n; k++) {
              final double t = k / n;
              final double mt = 1.0 - t;
              final double mt2 = mt * mt;
              final double t2 = t * t;
              cur!.add((
                mt2 * mt * cx +
                    3.0 * mt2 * t * c1x +
                    3.0 * mt * t2 * c2x +
                    t2 * t * x,
                mt2 * mt * cy +
                    3.0 * mt2 * t * c1y +
                    3.0 * mt * t2 * c2y +
                    t2 * t * y,
              ));
            }
            cx = x;
            cy = y;
          }
        case PathVerb.close:
          finishCurrent(closed: true);
          cx = sx;
          cy = sy;
      }
    }
    finishCurrent(closed: false);
    return contours;
  }

  int _quadSubdivCount(
    double x0,
    double y0,
    double cx,
    double cy,
    double x1,
    double y1,
  ) {
    final double ex = 0.5 * (x0 + x1) - cx;
    final double ey = 0.5 * (y0 + y1) - cy;
    final double err = 0.5 * math.sqrt(ex * ex + ey * ey);
    if (err <= 1e-4) return 1;
    if (err <= _effectiveTol) return 4;
    return math
        .sqrt(err / _effectiveTol)
        .ceil()
        .clamp(4, options.maxSubdivisionsPerCurve);
  }

  int _cubicSubdivCount(
    double x0,
    double y0,
    double c1x,
    double c1y,
    double c2x,
    double c2y,
    double x1,
    double y1,
  ) {
    final double d1x = 3.0 * c1x - 2.0 * x0 - x1;
    final double d1y = 3.0 * c1y - 2.0 * y0 - y1;
    final double d2x = 3.0 * c2x - x0 - 2.0 * x1;
    final double d2y = 3.0 * c2y - y0 - 2.0 * y1;
    final double err = math.sqrt(
          math.max(d1x * d1x + d1y * d1y, d2x * d2x + d2y * d2y),
        ) /
        4.0;
    if (err <= 1e-4) return 1;
    if (err <= _effectiveTol) return 4;
    return math
        .sqrt(err / _effectiveTol)
        .ceil()
        .clamp(4, options.maxSubdivisionsPerCurve);
  }

  List<(double, double)> _dedupPoints(List<(double, double)> pts) {
    if (pts.length <= 2) return pts;
    final List<(double, double)> out = <(double, double)>[pts.first];
    for (int i = 1; i < pts.length; i++) {
      final (double px, double py) = out.last;
      final (double x, double y) = pts[i];
      if ((x - px).abs() + (y - py).abs() > 1e-4) {
        out.add((x, y));
      }
    }
    if (out.length > 2) {
      final (double fx, double fy) = out.first;
      final (double lx, double ly) = out.last;
      if ((lx - fx).abs() + (ly - fy).abs() <= 1e-4) {
        out.removeLast();
      }
    }
    return out;
  }

  bool _isConvexPolygon(List<(double, double)> pts) {
    final int n = pts.length;
    if (n < 3) return false;
    double sign = 0.0;
    for (int i = 0; i < n; i++) {
      final (double x0, double y0) = pts[i];
      final (double x1, double y1) = pts[(i + 1) % n];
      final (double x2, double y2) = pts[(i + 2) % n];
      final double cross = (x1 - x0) * (y2 - y1) - (y1 - y0) * (x2 - x1);
      if (cross.abs() > 1e-4) {
        if (sign == 0.0) {
          sign = cross;
        } else if (sign * cross < 0.0) {
          return false;
        }
      }
    }
    return sign != 0.0;
  }

  /// Triangulates a multi-contour shape consisting of one outer boundary plus
  /// 1+ strictly-contained non-overlapping inner holes (e.g. letter glyphs
  /// `O`, `P`, `A`, `0`, `6`) by bridging each hole to the outer ring along a
  /// Generalizes AOT ear-clipping to shapes with multiple contours:
  /// partitions non-overlapping contours into disjoint `(outer, holes[])`
  /// components, bridges each component's holes into its outer ring along
  /// mutually visible diagonals, ear-clips each component, and concatenates
  /// their triangle meshes (`H-GPU-3`).
  /// Returns `null` (falling back safely to stencil-cover) if contours overlap,
  /// nest >1 level, or have same winding under `PathFillRule.nonZero`.
  (List<(double, double)>, List<int>)? _earClipContoursWithHoles(
    List<_Contour> contours,
    PathFillRule fillRule,
  ) {
    final int count = contours.length;
    if (count < 2) return null;

    double signedArea(List<(double, double)> p) {
      double a = 0.0;
      for (int i = 0; i < p.length; i++) {
        final (double x0, double y0) = p[i];
        final (double x1, double y1) = p[(i + 1) % p.length];
        a += x0 * y1 - x1 * y0;
      }
      return a * 0.5;
    }

    bool pointInPoly(double px, double py, List<(double, double)> poly) {
      bool inside = false;
      for (int i = 0, j = poly.length - 1; i < poly.length; j = i++) {
        final (double xi, double yi) = poly[i];
        final (double xj, double yj) = poly[j];
        if (((yi > py) != (yj > py)) &&
            (px <
                (xj - xi) * (py - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) +
                    xi)) {
          inside = !inside;
        }
      }
      return inside;
    }

    int totalVerts = 0;
    final List<double> areas = List<double>.filled(count, 0.0);
    final List<(double, double, double, double)> bboxes =
        <(double, double, double, double)>[];
    for (int i = 0; i < count; i++) {
      final List<(double, double)> p = contours[i].points;
      if (p.length < 3 || _polygonHasSelfIntersection(p)) return null;
      totalVerts += p.length;
      if (totalVerts > 640) return null;
      final double a = signedArea(p);
      if (a.abs() < 1e-4) return null;
      areas[i] = a;
      double minX = double.infinity, minY = double.infinity;
      double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
      for (final (double x, double y) in p) {
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
      bboxes.add((minX, minY, maxX, maxY));
    }

    // Verify pairwise non-intersection across all contours (AABB pre-filtered).
    for (int a = 0; a < count; a++) {
      final (double ax0, double ay0, double ax1, double ay1) = bboxes[a];
      final List<(double, double)> ra = contours[a].points;
      for (int b = a + 1; b < count; b++) {
        final (double bx0, double by0, double bx1, double by1) = bboxes[b];
        if (ax1 < bx0 || bx1 < ax0 || ay1 < by0 || by1 < ay0) continue;
        final List<(double, double)> rb = contours[b].points;
        for (int i = 0; i < ra.length; i++) {
          final (double x0, double y0) = ra[i];
          final (double x1, double y1) = ra[(i + 1) % ra.length];
          for (int j = 0; j < rb.length; j++) {
            final (double x2, double y2) = rb[j];
            final (double x3, double y3) = rb[(j + 1) % rb.length];
            if (_segmentsIntersect(x0, y0, x1, y1, x2, y2, x3, y3)) {
              return null;
            }
          }
        }
      }
    }

    // Partition contours into depth-0 outer rings and depth-1 holes.
    final List<int> parentOuter = List<int>.filled(count, -1);
    for (int i = 0; i < count; i++) {
      final (double px, double py) = contours[i].points.first;
      int depth = 0;
      int container = -1;
      for (int j = 0; j < count; j++) {
        if (i == j) continue;
        final (double bx0, double by0, double bx1, double by1) = bboxes[j];
        if (px < bx0 || px > bx1 || py < by0 || py > by1) continue;
        if (pointInPoly(px, py, contours[j].points)) {
          depth++;
          container = j;
          if (depth > 1) return null; // Reject nesting >= 2 levels
        }
      }
      parentOuter[i] = container;
    }

    final Map<int, List<int>> holesByOuter = <int, List<int>>{};
    for (int i = 0; i < count; i++) {
      if (parentOuter[i] < 0) {
        holesByOuter[i] = <int>[];
      }
    }
    for (int i = 0; i < count; i++) {
      final int p = parentOuter[i];
      if (p < 0) continue;
      if (!holesByOuter.containsKey(p)) return null;
      if (fillRule == PathFillRule.nonZero && (areas[i] * areas[p]) > 0.0) {
        // Same winding under nonZero -> overlapping positive island, not a hole.
        return null;
      }
      holesByOuter[p]!.add(i);
    }

    int rightmostIdx(List<(double, double)> p) {
      int best = 0;
      for (int i = 1; i < p.length; i++) {
        if (p[i].$1 > p[best].$1) best = i;
      }
      return best;
    }

    final List<(double, double)> outVerts = <(double, double)>[];
    final List<int> outTris = <int>[];

    for (final MapEntry<int, List<int>> entry in holesByOuter.entries) {
      final int outerIdx = entry.key;
      final List<int> holeIndices = entry.value;
      final List<(double, double)> outerPts = areas[outerIdx] > 0
          ? List<(double, double)>.of(contours[outerIdx].points)
          : contours[outerIdx].points.reversed.toList();

      if (holeIndices.isEmpty) {
        final List<int>? tris = _earClipSimplePolygon(outerPts);
        if (tris == null) return null;
        final int vBase = outVerts.length;
        outVerts.addAll(outerPts);
        for (final int idx in tris) {
          outTris.add(vBase + idx);
        }
        continue;
      }

      final List<List<(double, double)>> holes = <List<(double, double)>>[
        for (final int hi in holeIndices)
          areas[hi] < 0
              ? List<(double, double)>.of(contours[hi].points)
              : contours[hi].points.reversed.toList(),
      ];

      holes.sort(
        (List<(double, double)> a, List<(double, double)> b) =>
            b[rightmostIdx(b)].$1.compareTo(a[rightmostIdx(a)].$1),
      );

      // Bridge each hole into `merged` along a mutually visible vertex diagonal.
      List<(double, double)> merged = List<(double, double)>.of(outerPts);
      for (final List<(double, double)> hole in holes) {
        final int hi = rightmostIdx(hole);
        final (double hx, double hy) = hole[hi];
        int bestOuter = -1;
        double bestDist2 = double.infinity;

        for (int oi = 0; oi < merged.length; oi++) {
          final (double ox, double oy) = merged[oi];
          final double dx = ox - hx;
          final double dy = oy - hy;
          final double d2 = dx * dx + dy * dy;
          if (d2 <= 1e-6 || d2 >= bestDist2) continue;
          bool blocked = false;
          for (int e = 0; e < merged.length; e++) {
            final int eNext = (e + 1) % merged.length;
            if (e == oi || eNext == oi) continue;
            if (_segmentsIntersect(
              hx,
              hy,
              ox,
              oy,
              merged[e].$1,
              merged[e].$2,
              merged[eNext].$1,
              merged[eNext].$2,
            )) {
              blocked = true;
              break;
            }
          }
          if (blocked) continue;
          for (int e = 0; e < hole.length; e++) {
            final int eNext = (e + 1) % hole.length;
            if (e == hi || eNext == hi) continue;
            if (_segmentsIntersect(
              hx,
              hy,
              ox,
              oy,
              hole[e].$1,
              hole[e].$2,
              hole[eNext].$1,
              hole[eNext].$2,
            )) {
              blocked = true;
              break;
            }
          }
          if (blocked) continue;
          final double mx = (hx + ox) * 0.5;
          final double my = (hy + oy) * 0.5;
          if (!pointInPoly(mx, my, merged) || pointInPoly(mx, my, hole)) {
            continue;
          }
          bestDist2 = d2;
          bestOuter = oi;
        }

        if (bestOuter < 0) return null;
        final List<(double, double)> next = <(double, double)>[];
        for (int k = 0; k <= bestOuter; k++) {
          next.add(merged[k]);
        }
        for (int k = 0; k <= hole.length; k++) {
          next.add(hole[(hi + k) % hole.length]);
        }
        for (int k = bestOuter; k < merged.length; k++) {
          next.add(merged[k]);
        }
        merged = next;
      }

      final List<int>? tris =
          _earClipSimplePolygon(merged, skipSelfIntersectionCheck: true);
      if (tris == null) return null;
      final int vBase = outVerts.length;
      outVerts.addAll(merged);
      for (final int idx in tris) {
        outTris.add(vBase + idx);
      }
    }

    return outTris.isNotEmpty ? (outVerts, outTris) : null;
  }

  /// AOT ear-clipping triangulator for simple non-self-intersecting concave
  /// polygons. Returns `3 * (n - 2)` local vertex indices or `null` if the
  /// polygon is self-intersecting, degenerate, or exceeds the vertex cap
  /// (falling back safely to hardware stencil-then-cover).
  List<int>? _earClipSimplePolygon(
    List<(double, double)> pts, {
    bool skipSelfIntersectionCheck = false,
  }) {
    final int n = pts.length;
    if (n < 3 || n > 384) return null;

    // 1. Compute signed area (reject zero-area degeneracies).
    double area2 = 0.0;
    for (int i = 0; i < n; i++) {
      final (double x0, double y0) = pts[i];
      final (double x1, double y1) = pts[(i + 1) % n];
      area2 += x0 * y1 - x1 * y0;
    }
    if (area2.abs() < 1e-4) return null;
    final double orient = area2 > 0.0 ? 1.0 : -1.0;

    // 2. Reject any self-intersecting polygon (stencil-cover handles winding).
    if (!skipSelfIntersectionCheck && _polygonHasSelfIntersection(pts)) {
      return null;
    }

    // 3. Classic ear-clipping on active vertex ring.
    final List<int> ring = List<int>.generate(n, (int i) => i);
    final List<int> tris = <int>[];

    double cross(int ia, int ib, int ic) {
      final (double ax, double ay) = pts[ia];
      final (double bx, double by) = pts[ib];
      final (double cx, double cy) = pts[ic];
      return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
    }

    bool pointInTri(int ip, int ia, int ib, int ic) {
      final (double px, double py) = pts[ip];
      final (double ax, double ay) = pts[ia];
      final (double bx, double by) = pts[ib];
      final (double cx, double cy) = pts[ic];
      final double c0 =
          ((bx - ax) * (py - ay) - (by - ay) * (px - ax)) * orient;
      final double c1 =
          ((cx - bx) * (py - by) - (cy - by) * (px - bx)) * orient;
      final double c2 =
          ((ax - cx) * (py - cy) - (ay - cy) * (px - cx)) * orient;
      return c0 >= -1e-6 && c1 >= -1e-6 && c2 >= -1e-6;
    }

    int guard = n * n;
    while (ring.length > 3 && guard-- > 0) {
      final int m = ring.length;
      bool clipped = false;
      for (int i = 0; i < m; i++) {
        final int prev = ring[(i - 1 + m) % m];
        final int curr = ring[i];
        final int next = ring[(i + 1) % m];
        final double cr = cross(prev, curr, next) * orient;
        if (cr <= 1e-7) continue; // reflex or collinear
        bool containsOther = false;
        final (double px0, double py0) = pts[prev];
        final (double px1, double py1) = pts[curr];
        final (double px2, double py2) = pts[next];
        for (int j = 0; j < m; j++) {
          final int cand = ring[j];
          if (cand == prev || cand == curr || cand == next) continue;
          // Ignore coincident bridge duplicate vertices sharing exact coords with an ear corner
          final (double cx, double cy) = pts[cand];
          if (((cx - px0).abs() < 1e-7 && (cy - py0).abs() < 1e-7) ||
              ((cx - px1).abs() < 1e-7 && (cy - py1).abs() < 1e-7) ||
              ((cx - px2).abs() < 1e-7 && (cy - py2).abs() < 1e-7)) {
            continue;
          }
          if (pointInTri(cand, prev, curr, next)) {
            containsOther = true;
            break;
          }
        }
        if (containsOther) continue;
        tris
          ..add(prev)
          ..add(curr)
          ..add(next);
        ring.removeAt(i);
        clipped = true;
        break;
      }
      if (!clipped) {
        // Fallback: remove nearly collinear vertex if present, else bail out.
        bool removedCollinear = false;
        for (int i = 0; i < m; i++) {
          final int prev = ring[(i - 1 + m) % m];
          final int curr = ring[i];
          final int next = ring[(i + 1) % m];
          if (cross(prev, curr, next).abs() <= 1e-5) {
            ring.removeAt(i);
            removedCollinear = true;
            break;
          }
        }
        if (!removedCollinear) return null;
      }
    }
    if (ring.length == 3) {
      tris
        ..add(ring[0])
        ..add(ring[1])
        ..add(ring[2]);
    }
    return tris.length >= 3 ? tris : null;
  }

  static bool _polygonHasSelfIntersection(List<(double, double)> pts) {
    final int n = pts.length;
    for (int i = 0; i < n; i++) {
      final (double ax, double ay) = pts[i];
      final (double bx, double by) = pts[(i + 1) % n];
      final double aMinX = math.min(ax, bx), aMaxX = math.max(ax, bx);
      final double aMinY = math.min(ay, by), aMaxY = math.max(ay, by);
      for (int j = i + 2; j < n; j++) {
        if (i == 0 && j == n - 1) continue; // adjacent wrap-around edges
        final (double cx, double cy) = pts[j];
        final (double dx, double dy) = pts[(j + 1) % n];
        if (math.max(cx, dx) < aMinX ||
            math.min(cx, dx) > aMaxX ||
            math.max(cy, dy) < aMinY ||
            math.min(cy, dy) > aMaxY) {
          continue;
        }
        if (_segmentsIntersect(ax, ay, bx, by, cx, cy, dx, dy)) return true;
      }
    }
    return false;
  }

  static bool _segmentsIntersect(
    double ax,
    double ay,
    double bx,
    double by,
    double cx,
    double cy,
    double dx,
    double dy,
  ) {
    final double d1 = (dx - cx) * (ay - cy) - (dy - cy) * (ax - cx);
    final double d2 = (dx - cx) * (by - cy) - (dy - cy) * (bx - cx);
    final double d3 = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
    final double d4 = (bx - ax) * (dy - ay) - (by - ay) * (dx - ax);
    if (((d1 > 1e-6 && d2 < -1e-6) || (d1 < -1e-6 && d2 > 1e-6)) &&
        ((d3 > 1e-6 && d4 < -1e-6) || (d3 < -1e-6 && d4 > 1e-6))) {
      return true;
    }
    return false;
  }

  (int indexOff, int indexCnt) _emitDirectTriangulatedFillMesh(
    List<(double, double)> pts,
    List<int> tris,
  ) {
    if (pts.length < 3 || tris.length < 3) return (0, 0);
    final int baseV = fillVerts.length ~/ 2;
    for (final (double x, double y) in pts) {
      fillVerts
        ..add(x)
        ..add(y);
    }
    final int idxOff = fillIndices.length;
    for (final int idx in tris) {
      fillIndices.add(baseV + idx);
    }
    return (idxOff, fillIndices.length - idxOff);
  }

  (int indexOff, int indexCnt) _emitDirectConvexFillMesh(
    List<(double, double)> pts,
  ) {
    if (pts.length < 3) return (0, 0);
    final int baseV = fillVerts.length ~/ 2;
    double cx = 0.0, cy = 0.0;
    for (final (double x, double y) in pts) {
      cx += x;
      cy += y;
    }
    cx /= pts.length;
    cy /= pts.length;
    fillVerts
      ..add(cx)
      ..add(cy);
    for (final (double x, double y) in pts) {
      fillVerts
        ..add(x)
        ..add(y);
    }
    final int idxOff = fillIndices.length;
    final int n = pts.length;
    for (int i = 0; i < n; i++) {
      fillIndices
        ..add(baseV)
        ..add(baseV + 1 + i)
        ..add(baseV + 1 + ((i + 1) % n));
    }
    return (idxOff, n * 3);
  }

  _StencilMeshInfo _emitStencilFillMesh(List<_Contour> contours) {
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    final int fanIdxOff = fillIndices.length;

    for (final _Contour c in contours) {
      final List<(double, double)> pts = c.points;
      if (pts.length < 3) continue;
      final int anchorV = fillVerts.length ~/ 2;
      for (final (double x, double y) in pts) {
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
        fillVerts
          ..add(x)
          ..add(y);
      }
      // Triangle fan from first vertex of contour (exact for any winding!)
      for (int i = 1; i + 1 < pts.length; i++) {
        fillIndices
          ..add(anchorV)
          ..add(anchorV + i)
          ..add(anchorV + i + 1);
      }
    }

    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    if (fanIdxCnt == 0) {
      return const _StencilMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }

    // Pad cover quad by 1.0 unit for AA / MSAA safety
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - 1.0, minY - 1.0, maxX + 1.0, maxY + 1.0);
    return _StencilMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  (int coverOff, int coverCnt) _emitCoverQuad(
    double minX,
    double minY,
    double maxX,
    double maxY,
  ) {
    final int baseV = fillVerts.length ~/ 2;
    fillVerts.addAll(<double>[
      minX,
      minY,
      maxX,
      minY,
      maxX,
      maxY,
      minX,
      maxY,
    ]);
    final int idxOff = fillIndices.length;
    fillIndices.addAll(<int>[
      baseV,
      baseV + 1,
      baseV + 2,
      baseV,
      baseV + 2,
      baseV + 3,
    ]);
    return (idxOff, 6);
  }

  // ---------------------------------------------------------------------------
  // GPU SKELETAL SKINNING BUFFER PACKING (`SkinEval`)
  // ---------------------------------------------------------------------------

  void _resolveSkinTendons() {
    for (final _PendingGpuSkinGroup pg in _pendingSkinGroups) {
      final List<int> tendonBones = pg.skin.tendonBoneNodeIndices;
      for (int t = 0; t < tendonBones.length; t++) {
        final int irBone = tendonBones[t];
        final int gpuBone =
            (irBone == kNoResourceId) ? -1 : (pg.compGpuNodes[irBone] ?? -1);
        skinTendons[(pg.tendonOff + t) * 8 + 3] = _i2f(gpuBone);
      }
    }
  }

  /// Appends a `SkinEval` group into `skinGroups`, `skinTendons`, `skinVertices`,
  /// `skinVertMap`, reserving output vertices in the shared `DynamicVertices`
  /// buffer (`morphVertCount`). Returns the allocated `outBase` vertex offset.
  int _emitSkinGroupRaw({
    required int gpuNodeIdx,
    required IrGeometrySkin? skin,
    required Map<int, int> compGpuNodes,
    required List<double> baseCoords,
    required List<int> packedBoneIdxs,
    required List<int> packedWeights,
  }) {
    final int vertCount = packedBoneIdxs.length;
    if (vertCount == 0) return morphVertCount;
    final int groupIdx = skinGroups.length ~/ 4;
    final int tendonOff = skinTendons.length ~/ 8;
    final int tendonCnt = skin != null ? skin.tendonBoneNodeIndices.length : 0;
    final int outBase = morphVertCount;

    skinGroups
      ..add(gpuNodeIdx & 0xFFFFFFFF)
      ..add(tendonOff)
      ..add(tendonCnt)
      ..add(outBase);

    if (skin != null && tendonCnt > 0) {
      final List<double> mats = skin.tendonInvBindMatrices;
      for (int t = 0; t < tendonCnt; t++) {
        final int bo = t * 6;
        // Row-major 2x3 packed into 2 vec4s:
        // [0] = (a, c, tx, i2f(boneNodeIdx)), [1] = (b, d, ty, 0.0)
        skinTendons
          ..add(mats[bo + 0])
          ..add(mats[bo + 2])
          ..add(mats[bo + 4])
          ..add(_i2f(-1))
          ..add(mats[bo + 1])
          ..add(mats[bo + 3])
          ..add(mats[bo + 5])
          ..add(0.0);
      }
      _pendingSkinGroups.add(
        _PendingGpuSkinGroup(
          tendonOff: tendonOff,
          skin: skin,
          compGpuNodes: compGpuNodes,
        ),
      );
    }

    for (int lv = 0; lv < vertCount; lv++) {
      skinVertices
        ..add(baseCoords[lv * 2])
        ..add(baseCoords[lv * 2 + 1])
        ..add(_u2f(packedBoneIdxs[lv]))
        ..add(_u2f(packedWeights[lv]));
      skinVertMap
        ..add(groupIdx)
        ..add(lv);
    }

    morphVertCount += vertCount;
    skinVertCount += vertCount;
    return outBase;
  }

  /// Blends up to 4 weighted packed `(boneIdxs, boneWeights)` tuples, returning
  /// top-4 bone weights normalized to sum to 255.
  (int packedIdxs, int packedWeights) _blendPackedWeights4(
    int idx0,
    int w0,
    double c0,
    int idx1,
    int w1,
    double c1,
    int idx2,
    int w2,
    double c2,
    int idx3,
    int w3,
    double c3,
  ) {
    if (idx0 == idx1 &&
        idx1 == idx2 &&
        idx2 == idx3 &&
        w0 == w1 &&
        w1 == w2 &&
        w2 == w3) {
      return (idx0, w0);
    }
    final Map<int, double> acc = <int, double>{};
    void addPacked(int pIdx, int pVal, double coeff) {
      if (coeff <= 1e-6 || pVal == 0) return;
      for (int k = 0; k < 4; k++) {
        final int shift = k * 8;
        final int wb = (pVal >>> shift) & 0xFF;
        if (wb == 0) continue;
        final int bi = (pIdx >>> shift) & 0xFF;
        acc[bi] = (acc[bi] ?? 0.0) + coeff * wb;
      }
    }

    addPacked(idx0, w0, c0);
    addPacked(idx1, w1, c1);
    addPacked(idx2, w2, c2);
    addPacked(idx3, w3, c3);
    if (acc.isEmpty) return (0, 0);

    final List<MapEntry<int, double>> entries = acc.entries.toList()
      ..sort(
        (MapEntry<int, double> a, MapEntry<int, double> b) =>
            b.value.compareTo(a.value),
      );
    final int count = math.min(4, entries.length);
    double sum = 0.0;
    for (int i = 0; i < count; i++) {
      sum += entries[i].value;
    }
    if (sum <= 1e-6) return (0, 0);

    final List<int> bIdxs = List<int>.filled(4, 0);
    final List<int> bVals = List<int>.filled(4, 0);
    int intSum = 0;
    for (int i = 0; i < count; i++) {
      bIdxs[i] = entries[i].key & 0xFF;
      final int q = ((entries[i].value / sum) * 255.0).round().clamp(0, 255);
      bVals[i] = q;
      intSum += q;
    }
    if (intSum != 255 && count > 0) {
      bVals[0] = (bVals[0] + (255 - intSum)).clamp(0, 255);
    }
    int outIdx = 0;
    int outVal = 0;
    for (int i = 0; i < count; i++) {
      if (bVals[i] == 0) continue;
      final int shift = i * 8;
      outIdx |= (bIdxs[i] & 0xFF) << shift;
      outVal |= (bVals[i] & 0xFF) << shift;
    }
    return (outIdx, outVal);
  }

  /// Flattens a skinned path into contours carrying `(baseX, baseY)` in
  /// `skin.baseCoords` space, Bernstein-blended per-vertex bone weights, and
  /// rest-pose `(restX, restY)` for exact subdivision density & stroke scaling.
  List<_SkinnedContour> _flattenSkinnedPath(
    IrGeometry geom,
    IrGeometrySkin skin,
  ) {
    final List<int> verbs = geom.verbs;
    final List<double> restCoords = geom.coordinates;
    final List<double> baseCoords = skin.baseCoords;
    final List<int> pIdxs = skin.packedBoneIndices;
    final List<int> pVals = skin.packedWeights;
    final int pointCount = pIdxs.length;
    if (baseCoords.length != pointCount * 2 ||
        restCoords.length != pointCount * 2) {
      return const <_SkinnedContour>[];
    }

    final List<_SkinnedContour> out = <_SkinnedContour>[];
    List<double> curBase = <double>[];
    List<double> curRest = <double>[];
    List<int> curIdxs = <int>[];
    List<int> curVals = <int>[];

    double rcx = 0.0, rcy = 0.0;
    double bcx = 0.0, bcy = 0.0;
    int cIdx = 0, cVal = 0;
    int ptCursor = 0;

    void flush(bool closed) {
      if (curIdxs.length >= 2) {
        out.add(
          _SkinnedContour(
            baseCoords: curBase,
            restCoords: curRest,
            packedIdxs: curIdxs,
            packedVals: curVals,
            closed: closed,
          ),
        );
      }
      curBase = <double>[];
      curRest = <double>[];
      curIdxs = <int>[];
      curVals = <int>[];
    }

    void pushPt(double bx, double by, double rx, double ry, int bi, int bv) {
      curBase
        ..add(bx)
        ..add(by);
      curRest
        ..add(rx)
        ..add(ry);
      curIdxs.add(bi);
      curVals.add(bv);
    }

    for (final int v in verbs) {
      switch (v) {
        case PathVerb.moveTo:
          flush(false);
          if (ptCursor >= pointCount) break;
          final double bx = baseCoords[ptCursor * 2];
          final double by = baseCoords[ptCursor * 2 + 1];
          final double rx = restCoords[ptCursor * 2];
          final double ry = restCoords[ptCursor * 2 + 1];
          final int bi = pIdxs[ptCursor];
          final int bv = pVals[ptCursor];
          ptCursor++;
          pushPt(bx, by, rx, ry, bi, bv);
          bcx = bx;
          bcy = by;
          rcx = rx;
          rcy = ry;
          cIdx = bi;
          cVal = bv;

        case PathVerb.lineTo:
          if (ptCursor >= pointCount) break;
          final double bx = baseCoords[ptCursor * 2];
          final double by = baseCoords[ptCursor * 2 + 1];
          final double rx = restCoords[ptCursor * 2];
          final double ry = restCoords[ptCursor * 2 + 1];
          final int bi = pIdxs[ptCursor];
          final int bv = pVals[ptCursor];
          ptCursor++;
          pushPt(bx, by, rx, ry, bi, bv);
          bcx = bx;
          bcy = by;
          rcx = rx;
          rcy = ry;
          cIdx = bi;
          cVal = bv;

        case PathVerb.quadTo:
          if (ptCursor + 1 >= pointCount) break;
          final double bqx = baseCoords[ptCursor * 2];
          final double bqy = baseCoords[ptCursor * 2 + 1];
          final double rqx = restCoords[ptCursor * 2];
          final double rqy = restCoords[ptCursor * 2 + 1];
          final int qIdx = pIdxs[ptCursor];
          final int qVal = pVals[ptCursor];
          ptCursor++;
          final double bx = baseCoords[ptCursor * 2];
          final double by = baseCoords[ptCursor * 2 + 1];
          final double rx = restCoords[ptCursor * 2];
          final double ry = restCoords[ptCursor * 2 + 1];
          final int eIdx = pIdxs[ptCursor];
          final int eVal = pVals[ptCursor];
          ptCursor++;
          final int steps = _quadSubdivCount(rcx, rcy, rqx, rqy, rx, ry)
              .clamp(1, options.maxSubdivisionsPerCurve);
          for (int k = 1; k <= steps; k++) {
            final double t = k / steps;
            final double mt = 1.0 - t;
            final double w0 = mt * mt;
            final double w1 = 2.0 * mt * t;
            final double w2 = t * t;
            final double px = w0 * bcx + w1 * bqx + w2 * bx;
            final double py = w0 * bcy + w1 * bqy + w2 * by;
            final double prx = w0 * rcx + w1 * rqx + w2 * rx;
            final double pry = w0 * rcy + w1 * rqy + w2 * ry;
            final (int bi, int bv) = k == steps
                ? (eIdx, eVal)
                : _blendPackedWeights4(
                    cIdx,
                    cVal,
                    w0,
                    qIdx,
                    qVal,
                    w1,
                    eIdx,
                    eVal,
                    w2,
                    0,
                    0,
                    0.0,
                  );
            pushPt(px, py, prx, pry, bi, bv);
          }
          bcx = bx;
          bcy = by;
          rcx = rx;
          rcy = ry;
          cIdx = eIdx;
          cVal = eVal;

        case PathVerb.cubicTo:
          if (ptCursor + 2 >= pointCount) break;
          final double b1x = baseCoords[ptCursor * 2];
          final double b1y = baseCoords[ptCursor * 2 + 1];
          final double r1x = restCoords[ptCursor * 2];
          final double r1y = restCoords[ptCursor * 2 + 1];
          final int i1 = pIdxs[ptCursor];
          final int v1 = pVals[ptCursor];
          ptCursor++;
          final double b2x = baseCoords[ptCursor * 2];
          final double b2y = baseCoords[ptCursor * 2 + 1];
          final double r2x = restCoords[ptCursor * 2];
          final double r2y = restCoords[ptCursor * 2 + 1];
          final int i2 = pIdxs[ptCursor];
          final int v2 = pVals[ptCursor];
          ptCursor++;
          final double bx = baseCoords[ptCursor * 2];
          final double by = baseCoords[ptCursor * 2 + 1];
          final double rx = restCoords[ptCursor * 2];
          final double ry = restCoords[ptCursor * 2 + 1];
          final int ie = pIdxs[ptCursor];
          final int ve = pVals[ptCursor];
          ptCursor++;
          final int steps =
              _cubicSubdivCount(rcx, rcy, r1x, r1y, r2x, r2y, rx, ry)
                  .clamp(2, options.maxSubdivisionsPerCurve);
          for (int k = 1; k <= steps; k++) {
            final double t = k / steps;
            final double mt = 1.0 - t;
            final double w0 = mt * mt * mt;
            final double w1 = 3.0 * mt * mt * t;
            final double w2 = 3.0 * mt * t * t;
            final double w3 = t * t * t;
            final double px = w0 * bcx + w1 * b1x + w2 * b2x + w3 * bx;
            final double py = w0 * bcy + w1 * b1y + w2 * b2y + w3 * by;
            final double prx = w0 * rcx + w1 * r1x + w2 * r2x + w3 * rx;
            final double pry = w0 * rcy + w1 * r1y + w2 * r2y + w3 * ry;
            final (int bi, int bv) = k == steps
                ? (ie, ve)
                : _blendPackedWeights4(
                    cIdx,
                    cVal,
                    w0,
                    i1,
                    v1,
                    w1,
                    i2,
                    v2,
                    w2,
                    ie,
                    ve,
                    w3,
                  );
            pushPt(px, py, prx, pry, bi, bv);
          }
          bcx = bx;
          bcy = by;
          rcx = rx;
          rcy = ry;
          cIdx = ie;
          cVal = ve;

        case PathVerb.close:
          flush(true);
      }
    }
    flush(false);
    return out;
  }

  /// Interns a skinned (possibly multi-geometry) fill path into `SkinEval`
  /// buffers and returns stencil-cover fan + generous cover quad indices.
  _MorphMeshInfo _internSkinnedFill({
    required int gpuNodeIdx,
    required List<int> geomIds,
    required Map<int, int> compGpuNodes,
  }) {
    final int fanIdxOff = fillIndices.length;
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

    void trackRestBounds(List<double> restCoords) {
      for (int i = 0; i + 1 < restCoords.length; i += 2) {
        final double x = restCoords[i];
        final double y = restCoords[i + 1];
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
    }

    for (final int gid in geomIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final IrGeometry g = doc.geometries[gid];
      final IrGeometrySkin? skin = _skinByGeomId[gid];
      if (skin != null) {
        final List<_SkinnedContour> contours = _flattenSkinnedPath(g, skin);
        if (contours.isEmpty) continue;
        final List<double> flatBase = <double>[];
        final List<int> flatIdxs = <int>[];
        final List<int> flatVals = <int>[];
        final List<int> contourCounts = <int>[];
        for (final _SkinnedContour c in contours) {
          if (c.packedIdxs.length < 3) continue;
          trackRestBounds(c.restCoords);
          flatBase.addAll(c.baseCoords);
          flatIdxs.addAll(c.packedIdxs);
          flatVals.addAll(c.packedVals);
          contourCounts.add(c.packedIdxs.length);
        }
        if (flatIdxs.isEmpty) continue;
        final int outBase = _emitSkinGroupRaw(
          gpuNodeIdx: gpuNodeIdx,
          skin: skin,
          compGpuNodes: compGpuNodes,
          baseCoords: flatBase,
          packedBoneIdxs: flatIdxs,
          packedWeights: flatVals,
        );
        int cursor = outBase;
        for (final int n in contourCounts) {
          for (int i = 1; i + 1 < n; i++) {
            fillIndices
              ..add(cursor)
              ..add(cursor + i)
              ..add(cursor + i + 1);
          }
          cursor += n;
        }
      } else {
        // Static companion contour in the same compound shape: emit with 0
        // weights so `SkinEval` copies it straight into `DynamicVertices`.
        final List<_Contour> staticContours = _flattenGeometry(g);
        final List<double> flatBase = <double>[];
        final List<int> flatIdxs = <int>[];
        final List<int> flatVals = <int>[];
        final List<int> contourCounts = <int>[];
        for (final _Contour c in staticContours) {
          if (c.points.length < 3) continue;
          for (final (double x, double y) in c.points) {
            if (x < minX) minX = x;
            if (y < minY) minY = y;
            if (x > maxX) maxX = x;
            if (y > maxY) maxY = y;
            flatBase
              ..add(x)
              ..add(y);
            flatIdxs.add(0);
            flatVals.add(0);
          }
          contourCounts.add(c.points.length);
        }
        if (flatIdxs.isEmpty) continue;
        final int outBase = _emitSkinGroupRaw(
          gpuNodeIdx: gpuNodeIdx,
          skin: null,
          compGpuNodes: compGpuNodes,
          baseCoords: flatBase,
          packedBoneIdxs: flatIdxs,
          packedWeights: flatVals,
        );
        int cursor = outBase;
        for (final int n in contourCounts) {
          for (int i = 1; i + 1 < n; i++) {
            fillIndices
              ..add(cursor)
              ..add(cursor + i)
              ..add(cursor + i + 1);
          }
          cursor += n;
        }
      }
    }

    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    if (fanIdxCnt == 0) {
      return const _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }

    // Generous cover quad so skeletal bone motion never clips out of bounds
    final double pad = math.max(
              math.max(maxX - minX, maxY - minY),
              math.max(doc.width, doc.height),
            ) *
            2.0 +
        512.0;
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - pad, minY - pad, maxX + pad, maxY + pad);

    return _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  /// Interns a skinned stroked path by expanding its base spine into ribbon
  /// polygons in base-coord space, assigning each ribbon vertex its spine
  /// point's bone weights, and rendering via GPU `SkinEval` + `StencilCover`.
  _MorphMeshInfo _internSkinnedStrokeAsFill({
    required int gpuNodeIdx,
    required List<int> geomIds,
    required Map<int, int> compGpuNodes,
    required double strokeWidth,
    required CodecStrokeCap cap,
    required CodecStrokeJoin join,
  }) {
    final int fanIdxOff = fillIndices.length;
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    final double hw = strokeWidth * 0.5;
    final bool useConvexRound =
        cap == CodecStrokeCap.round || join == CodecStrokeJoin.round;

    void trackBounds(double x, double y) {
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
    }

    for (final int gid in geomIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final IrGeometry g = doc.geometries[gid];
      final IrGeometrySkin? skin = _skinByGeomId[gid];
      if (skin != null) {
        final List<_SkinnedContour> contours = _flattenSkinnedPath(g, skin);
        final List<double> flatBase = <double>[];
        final List<int> flatIdxs = <int>[];
        final List<int> flatVals = <int>[];
        final List<int> polyCounts = <int>[];

        for (final _SkinnedContour c in contours) {
          final int nRaw = c.packedIdxs.length;
          if (nRaw < 2) continue;
          // Estimate local scale between baseCoords space and rest shape space
          double baseLen = 0.0;
          double restLen = 0.0;
          final List<(double, double)> spine = <(double, double)>[];
          final List<int> spineIdxs = <int>[];
          final List<int> spineVals = <int>[];
          for (int i = 0; i < nRaw; i++) {
            final double bx = c.baseCoords[i * 2];
            final double by = c.baseCoords[i * 2 + 1];
            final double rx = c.restCoords[i * 2];
            final double ry = c.restCoords[i * 2 + 1];
            trackBounds(rx, ry);
            if (i > 0) {
              baseLen += math.sqrt(
                (bx - c.baseCoords[(i - 1) * 2]) *
                        (bx - c.baseCoords[(i - 1) * 2]) +
                    (by - c.baseCoords[(i - 1) * 2 + 1]) *
                        (by - c.baseCoords[(i - 1) * 2 + 1]),
              );
              restLen += math.sqrt(
                (rx - c.restCoords[(i - 1) * 2]) *
                        (rx - c.restCoords[(i - 1) * 2]) +
                    (ry - c.restCoords[(i - 1) * 2 + 1]) *
                        (ry - c.restCoords[(i - 1) * 2 + 1]),
              );
            }
            if (spine.isEmpty ||
                (bx - spine.last.$1) * (bx - spine.last.$1) +
                        (by - spine.last.$2) * (by - spine.last.$2) >
                    1e-8) {
              spine.add((bx, by));
              spineIdxs.add(c.packedIdxs[i]);
              spineVals.add(c.packedVals[i]);
            }
          }
          if (c.closed && spine.length > 2) {
            final double dx = spine.last.$1 - spine.first.$1;
            final double dy = spine.last.$2 - spine.first.$2;
            if (dx * dx + dy * dy <= 1e-8) {
              spine.removeLast();
              spineIdxs.removeLast();
              spineVals.removeLast();
            }
          }
          final int n = spine.length;
          if (n < 2) continue;
          final double scale =
              restLen > 1e-4 ? (baseLen / restLen).clamp(1e-3, 1e3) : 1.0;
          final double baseHw = hw * scale;

          if (useConvexRound) {
            final int segCount = c.closed ? n : n - 1;
            for (int i = 0; i < segCount; i++) {
              final int j = (i + 1) % n;
              final (double x0, double y0) = spine[i];
              final (double x1, double y1) = spine[j];
              final double dx = x1 - x0;
              final double dy = y1 - y0;
              final double len = math.sqrt(dx * dx + dy * dy);
              if (len <= 1e-5) continue;
              final double nx = (-dy / len) * baseHw;
              final double ny = (dx / len) * baseHw;
              flatBase.addAll(<double>[
                x0 - nx,
                y0 - ny,
                x1 - nx,
                y1 - ny,
                x1 + nx,
                y1 + ny,
                x0 + nx,
                y0 + ny,
              ]);
              flatIdxs.addAll(<int>[
                spineIdxs[i],
                spineIdxs[j],
                spineIdxs[j],
                spineIdxs[i],
              ]);
              flatVals.addAll(<int>[
                spineVals[i],
                spineVals[j],
                spineVals[j],
                spineVals[i],
              ]);
              polyCounts.add(4);
            }
            const int diskSegs = 10;
            for (int i = 0; i < n; i++) {
              final (double cx, double cy) = spine[i];
              final int bi = spineIdxs[i];
              final int bv = spineVals[i];
              for (int k = 0; k < diskSegs; k++) {
                final double a = (2.0 * math.pi * k) / diskSegs;
                flatBase
                  ..add(cx + math.cos(a) * baseHw)
                  ..add(cy + math.sin(a) * baseHw);
                flatIdxs.add(bi);
                flatVals.add(bv);
              }
              polyCounts.add(diskSegs);
            }
          } else {
            final List<(double, double)> outline = _buildClosedStrokeOutline(
              spine,
              baseHw,
              closed: c.closed,
              cap: cap,
            );
            if (outline.length >= 3) {
              for (final (double ox, double oy) in outline) {
                int bestIdx = 0;
                double bestD2 = double.infinity;
                for (int si = 0; si < n; si++) {
                  final double dx = ox - spine[si].$1;
                  final double dy = oy - spine[si].$2;
                  final double d2 = dx * dx + dy * dy;
                  if (d2 < bestD2) {
                    bestD2 = d2;
                    bestIdx = si;
                  }
                }
                flatBase
                  ..add(ox)
                  ..add(oy);
                flatIdxs.add(spineIdxs[bestIdx]);
                flatVals.add(spineVals[bestIdx]);
              }
              polyCounts.add(outline.length);
            }
          }
        }

        if (flatIdxs.isEmpty) continue;
        final int outBase = _emitSkinGroupRaw(
          gpuNodeIdx: gpuNodeIdx,
          skin: skin,
          compGpuNodes: compGpuNodes,
          baseCoords: flatBase,
          packedBoneIdxs: flatIdxs,
          packedWeights: flatVals,
        );
        int cursor = outBase;
        for (final int n in polyCounts) {
          for (int i = 1; i + 1 < n; i++) {
            fillIndices
              ..add(cursor)
              ..add(cursor + i)
              ..add(cursor + i + 1);
          }
          cursor += n;
        }
      } else {
        // Static companion stroke in a compound shape
        final List<_Contour> staticContours = _flattenGeometry(g);
        final List<double> flatBase = <double>[];
        final List<int> flatIdxs = <int>[];
        final List<int> flatVals = <int>[];
        final List<int> polyCounts = <int>[];
        for (final _Contour c in staticContours) {
          final List<List<(double, double)>> polys = useConvexRound
              ? _buildConvexRoundStrokePolygons(c.points, hw, closed: c.closed)
              : <List<(double, double)>>[
                  _buildClosedStrokeOutline(
                    c.points,
                    hw,
                    closed: c.closed,
                    cap: cap,
                  ),
                ];
          for (final List<(double, double)> poly in polys) {
            if (poly.length < 3) continue;
            for (final (double x, double y) in poly) {
              trackBounds(x, y);
              flatBase
                ..add(x)
                ..add(y);
              flatIdxs.add(0);
              flatVals.add(0);
            }
            polyCounts.add(poly.length);
          }
        }
        if (flatIdxs.isEmpty) continue;
        final int outBase = _emitSkinGroupRaw(
          gpuNodeIdx: gpuNodeIdx,
          skin: null,
          compGpuNodes: compGpuNodes,
          baseCoords: flatBase,
          packedBoneIdxs: flatIdxs,
          packedWeights: flatVals,
        );
        int cursor = outBase;
        for (final int n in polyCounts) {
          for (int i = 1; i + 1 < n; i++) {
            fillIndices
              ..add(cursor)
              ..add(cursor + i)
              ..add(cursor + i + 1);
          }
          cursor += n;
        }
      }
    }

    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    if (fanIdxCnt == 0) {
      return const _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }

    final double pad = math.max(
              math.max(maxX - minX, maxY - minY),
              math.max(doc.width, doc.height),
            ) *
            2.0 +
        512.0;
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - pad, minY - pad, maxX + pad, maxY + pad);

    return _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  // ---------------------------------------------------------------------------
  // MORPH PATH GPU BUFFER PACKING (`MorphEval`)
  // ---------------------------------------------------------------------------

  _MorphMeshInfo _internMorphFill(
    int geomId,
    int gpuTrackIdx, {
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int timeKey = (timeSlot * 1000).round();
    final (int, int, int, int, int) cacheKey =
        (geomId, 0, 0, timeRemapGpuTrack, timeKey);
    final _MorphMeshInfo? cached = _morphMeshCache[cacheKey];
    if (cached != null) return cached;

    final IrGeometry geom = doc.geometries[geomId];
    if (_multiClipCount > 1 && _clipTrackLookups.isNotEmpty) {
      final Map<int, IrTrack> clipTracks = <int, IrTrack>{};
      for (int ci = 0; ci < _multiClipCount; ci++) {
        final IrTrack? ct = _lookupTrackInClip(
          ci,
          TrackTargetKind.geometry,
          0,
          geomId,
          AnimatedProperty.pathVertices,
        );
        if (ct != null && ct.keyframes.isNotEmpty) {
          clipTracks[ci] = ct;
        }
      }
      if (clipTracks.isNotEmpty) {
        final List<int> subdivs = List<int>.filled(geom.verbs.length, 1);
        int expectedCoords = 0;
        for (final int v in geom.verbs) {
          expectedCoords += PathVerb.coordinateCount(v);
        }
        bool uniformTopology = geom.coordinates.length == expectedCoords;

        void accumulateSubdivs(List<double> coords) {
          int ci = 0;
          double cx = 0.0, cy = 0.0;
          for (int vi = 0; vi < geom.verbs.length; vi++) {
            final int v = geom.verbs[vi];
            switch (v) {
              case PathVerb.moveTo:
              case PathVerb.lineTo:
                cx = coords[ci++];
                cy = coords[ci++];
              case PathVerb.quadTo:
                final double qx = coords[ci++], qy = coords[ci++];
                final double x = coords[ci++], y = coords[ci++];
                subdivs[vi] = math.max(
                  subdivs[vi],
                  _quadSubdivCount(cx, cy, qx, qy, x, y).clamp(1, 20),
                );
                cx = x;
                cy = y;
              case PathVerb.cubicTo:
                final double c1x = coords[ci++], c1y = coords[ci++];
                final double c2x = coords[ci++], c2y = coords[ci++];
                final double x = coords[ci++], y = coords[ci++];
                subdivs[vi] = math.max(
                  subdivs[vi],
                  _cubicSubdivCount(cx, cy, c1x, c1y, c2x, c2y, x, y)
                      .clamp(1, 20),
                );
                cx = x;
                cy = y;
              case PathVerb.close:
                break;
            }
          }
        }

        if (uniformTopology) {
          accumulateSubdivs(geom.coordinates);
          for (final IrTrack ct in clipTracks.values) {
            for (final IrKeyframe kf in ct.keyframes) {
              final List<double>? coords = kf.floatListValue;
              if (coords == null || coords.length != expectedCoords) {
                uniformTopology = false;
                break;
              }
              accumulateSubdivs(coords);
            }
            if (!uniformTopology) break;
          }
        }

        if (uniformTopology) {
          final List<_Contour> restContours = _flattenPathVerbs(
            geom.verbs,
            geom.coordinates,
            fixedSubdivsPerVerb: subdivs,
          );
          int poseVertCount = 0;
          double minX = double.infinity, minY = double.infinity;
          double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
          void updateBounds(List<_Contour> cs) {
            for (final _Contour c in cs) {
              for (final (double x, double y) in c.points) {
                if (x < minX) minX = x;
                if (y < minY) minY = y;
                if (x > maxX) maxX = x;
                if (y > maxY) maxY = y;
              }
            }
          }

          for (final _Contour c in restContours) {
            poseVertCount += c.points.length;
          }
          if (poseVertCount < 3) {
            const _MorphMeshInfo empty = _MorphMeshInfo(
              fanIndexOff: 0,
              fanIndexCnt: 0,
              coverIndexOff: 0,
              coverIndexCnt: 0,
            );
            _morphMeshCache[cacheKey] = empty;
            return empty;
          }
          updateBounds(restContours);

          void writeContoursPose(List<_Contour> cs) {
            int written = 0;
            for (final _Contour c in cs) {
              for (final (double x, double y) in c.points) {
                morphPoses
                  ..add(x)
                  ..add(y);
                written++;
              }
            }
            while (written < poseVertCount) {
              morphPoses
                ..add(0.0)
                ..add(0.0);
              written++;
            }
          }

          final int outVertOffset = morphVertCount;
          final int groupIdx = morphGroups.length ~/ 8;
          final int restPoseBase = morphPoses.length ~/ 2;
          writeContoursPose(restContours);

          final int clipEntryBase = morphClipEntries.length ~/ 2;
          for (int ci = 0; ci < _multiClipCount; ci++) {
            final IrTrack? ct = clipTracks[ci];
            if (ct == null) {
              morphClipEntries
                ..add(0xFFFFFFFF)
                ..add(0);
              continue;
            }
            final int clipPoseBase = morphPoses.length ~/ 2;
            for (final IrKeyframe kf in ct.keyframes) {
              final List<_Contour> cs = _flattenPathVerbs(
                geom.verbs,
                kf.floatListValue!,
                fixedSubdivsPerVerb: subdivs,
              );
              updateBounds(cs);
              writeContoursPose(cs);
            }
            final int clipGpuTrack = _internTrackFromIr(ct);
            morphClipEntries
              ..add(clipGpuTrack)
              ..add(clipPoseBase);
          }

          morphGroups
            ..add(gpuTrackIdx >= 0 ? gpuTrackIdx : 0xFFFFFFFF)
            ..add(poseVertCount)
            ..add(restPoseBase)
            ..add(outVertOffset)
            ..add(timeRemapGpuTrack & 0xFFFFFFFF)
            ..add(_f2u(timeSlot))
            ..add(clipEntryBase)
            ..add(0xFFFFFFFE);

          for (int lv = 0; lv < poseVertCount; lv++) {
            morphVertMap
              ..add(groupIdx)
              ..add(lv);
          }
          morphVertCount += poseVertCount;

          final int fanIdxOff = fillIndices.length;
          int cursor = outVertOffset;
          for (final _Contour c in restContours) {
            final int n = c.points.length;
            if (n >= 3) {
              for (int i = 1; i + 1 < n; i++) {
                fillIndices
                  ..add(cursor)
                  ..add(cursor + i)
                  ..add(cursor + i + 1);
              }
            }
            cursor += n;
          }
          final int fanIdxCnt = fillIndices.length - fanIdxOff;
          final (int coverOff, int coverCnt) =
              _emitCoverQuad(minX - 2.0, minY - 2.0, maxX + 2.0, maxY + 2.0);
          final _MorphMeshInfo info = _MorphMeshInfo(
            fanIndexOff: fanIdxOff,
            fanIndexCnt: fanIdxCnt,
            coverIndexOff: coverOff,
            coverIndexCnt: coverCnt,
          );
          _morphMeshCache[cacheKey] = info;
          return info;
        }
      }
    }

    final int irTrackIdx = _trackLookup.entries
        .firstWhere(
          (MapEntry<(TrackTargetKind, int, int, AnimatedProperty), int> e) =>
              e.key.$1 == TrackTargetKind.geometry &&
              e.key.$3 == geomId &&
              e.key.$4 == AnimatedProperty.pathVertices,
        )
        .value;
    final IrTrack tr = _irTracks[irTrackIdx];

    // Compute fixed subdivision counts per verb across all keyframes
    final List<int> subdivs = List<int>.filled(geom.verbs.length, 1);
    int expectedCoords = 0;
    for (final int v in geom.verbs) {
      expectedCoords += PathVerb.coordinateCount(v);
    }

    bool uniformTopology = true;
    for (final IrKeyframe kf in tr.keyframes) {
      final List<double>? coords = kf.floatListValue;
      if (coords == null || coords.length != expectedCoords) {
        uniformTopology = false;
        break;
      }
      int ci = 0;
      double cx = 0.0, cy = 0.0;
      for (int vi = 0; vi < geom.verbs.length; vi++) {
        final int v = geom.verbs[vi];
        switch (v) {
          case PathVerb.moveTo:
          case PathVerb.lineTo:
            cx = coords[ci++];
            cy = coords[ci++];
          case PathVerb.quadTo:
            final double qx = coords[ci++], qy = coords[ci++];
            final double x = coords[ci++], y = coords[ci++];
            subdivs[vi] = math.max(
              subdivs[vi],
              _quadSubdivCount(cx, cy, qx, qy, x, y).clamp(1, 20),
            );
            cx = x;
            cy = y;
          case PathVerb.cubicTo:
            final double c1x = coords[ci++], c1y = coords[ci++];
            final double c2x = coords[ci++], c2y = coords[ci++];
            final double x = coords[ci++], y = coords[ci++];
            subdivs[vi] = math.max(
              subdivs[vi],
              _cubicSubdivCount(cx, cy, c1x, c1y, c2x, c2y, x, y).clamp(1, 20),
            );
            cx = x;
            cy = y;
          case PathVerb.close:
            break;
        }
      }
    }

    if (!uniformTopology || tr.keyframes.isEmpty) {
      // Variable-topology morph (e.g., SVGA per-frame shape count changes):
      // resample each keyframe pose to a uniform vertex count using hold steps
      // so `MorphEval` switches poses accurately on the GPU!
      final List<List<(double, double)>> posePolys = <List<(double, double)>>[];
      int maxVerts = 0;
      for (final IrKeyframe kf in tr.keyframes) {
        final List<double>? coords = kf.floatListValue;
        final List<_Contour> cs =
            coords != null && coords.length == expectedCoords
                ? _flattenPathVerbs(geom.verbs, coords)
                : _flattenGeometry(geom);
        final List<(double, double)> flat = <(double, double)>[];
        for (final _Contour c in cs) {
          flat.addAll(c.points);
        }
        if (flat.length > maxVerts) maxVerts = flat.length;
        posePolys.add(flat);
      }
      if (maxVerts < 3 || posePolys.isEmpty) {
        final _StencilMeshInfo st =
            _emitStencilFillMesh(_flattenGeometry(geom));
        final _MorphMeshInfo fallback = _MorphMeshInfo(
          fanIndexOff: st.fanIndexOff,
          fanIndexCnt: st.fanIndexCnt,
          coverIndexOff: st.coverIndexOff,
          coverIndexCnt: st.coverIndexCnt,
        );
        _morphMeshCache[cacheKey] = fallback;
        return fallback;
      }
      final _MorphMeshInfo info = _packMorphPoses(
        gpuTrackIdx: gpuTrackIdx,
        poses: posePolys
            .map((List<(double, double)> p) => _resampleClosed(p, maxVerts))
            .toList(),
        timeRemapGpuTrack: timeRemapGpuTrack,
        timeSlot: timeSlot,
      );
      _morphMeshCache[cacheKey] = info;
      return info;
    }

    // Flatten each pose with the exact same subdivision table
    final List<List<_Contour>> posesContours = <List<_Contour>>[];
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (final IrKeyframe kf in tr.keyframes) {
      final List<_Contour> cs = _flattenPathVerbs(
        geom.verbs,
        kf.floatListValue!,
        fixedSubdivsPerVerb: subdivs,
      );
      posesContours.add(cs);
      for (final _Contour c in cs) {
        for (final (double x, double y) in c.points) {
          if (x < minX) minX = x;
          if (y < minY) minY = y;
          if (x > maxX) maxX = x;
          if (y > maxY) maxY = y;
        }
      }
    }

    final List<_Contour> refContours = posesContours.first;
    int poseVertCount = 0;
    for (final _Contour c in refContours) {
      poseVertCount += c.points.length;
    }
    if (poseVertCount < 3) {
      const _MorphMeshInfo empty = _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
      _morphMeshCache[cacheKey] = empty;
      return empty;
    }

    // Reserve output vertices in DynamicVertexBuffer
    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;

    for (final List<_Contour> cs in posesContours) {
      int written = 0;
      for (final _Contour c in cs) {
        for (final (double x, double y) in c.points) {
          morphPoses
            ..add(x)
            ..add(y);
          written++;
        }
      }
      while (written < poseVertCount) {
        morphPoses
          ..add(0.0)
          ..add(0.0);
        written++;
      }
    }

    morphGroups
      ..add(gpuTrackIdx)
      ..add(poseVertCount)
      ..add(poseBase)
      ..add(outVertOffset)
      ..add(timeRemapGpuTrack & 0xFFFFFFFF)
      ..add(_f2u(timeSlot))
      ..add(0)
      ..add(0);

    for (int lv = 0; lv < poseVertCount; lv++) {
      morphVertMap
        ..add(groupIdx)
        ..add(lv);
    }
    morphVertCount += poseVertCount;

    // Build fan indices pointing directly into DynamicVertexBuffer!
    final int fanIdxOff = fillIndices.length;
    int cursor = outVertOffset;
    for (final _Contour c in refContours) {
      final int n = c.points.length;
      if (n >= 3) {
        for (int i = 1; i + 1 < n; i++) {
          fillIndices
            ..add(cursor)
            ..add(cursor + i)
            ..add(cursor + i + 1);
        }
      }
      cursor += n;
    }
    final int fanIdxCnt = fillIndices.length - fanIdxOff;

    // Conservative cover quad covering ALL morph poses (in static fillVerts)
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - 2.0, minY - 2.0, maxX + 2.0, maxY + 2.0);

    final _MorphMeshInfo info = _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
    _morphMeshCache[cacheKey] = info;
    return info;
  }

  /// Expands a morphed stroked path (including dashed morph strokes, `H-GPU-4`)
  /// into closed outline polygons per pose so `MorphEval` evaluates it on GPU
  /// and `StencilCover` renders it.
  _MorphMeshInfo _internMorphStrokeAsFill(
    int geomId,
    int gpuTrackIdx,
    double strokeWidth, {
    int compIdx = 0,
    int? paintId,
    List<double>? dashArray,
    double dashOffset = 0.0,
    CodecStrokeCap cap = CodecStrokeCap.butt,
    bool hasTrim = false,
    int? trimFxId,
    double baseTrimStart = 0.0,
    double baseTrimEnd = 1.0,
    double baseTrimOffset = 0.0,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final bool hasDash = dashArray != null && dashArray.isNotEmpty;
    final int? irStrokeW = paintId != null
        ? _lookupIrTrack(TrackTargetKind.paint, compIdx, paintId,
            AnimatedProperty.strokeWidth)
        : null;
    final int? irTrimS = hasTrim && trimFxId != null
        ? _lookupIrTrack(TrackTargetKind.effect, compIdx, trimFxId,
            AnimatedProperty.trimStart)
        : null;
    final int? irTrimE = hasTrim && trimFxId != null
        ? _lookupIrTrack(
            TrackTargetKind.effect, compIdx, trimFxId, AnimatedProperty.trimEnd)
        : null;
    final int? irTrimO = hasTrim && trimFxId != null
        ? _lookupIrTrack(TrackTargetKind.effect, compIdx, trimFxId,
            AnimatedProperty.trimOffset)
        : null;
    final bool animTrim = irTrimS != null || irTrimE != null || irTrimO != null;
    final int dashHash = hasDash
        ? Object.hashAll(
            <Object>[...dashArray, (dashOffset * 100).round(), cap])
        : 0;
    final int trimHash = hasTrim
        ? Object.hash(
            trimFxId ?? -1,
            (baseTrimStart * 1000).round(),
            (baseTrimEnd * 1000).round(),
            (baseTrimOffset * 1000).round(),
          )
        : 0;
    final int widthKey = (strokeWidth * 100).round() ^
        (dashHash * 31) ^
        (trimHash * 131) ^
        ((irStrokeW ?? -1) * 997);
    final int timeKey = (timeSlot * 1000).round();
    final (int, int, int, int, int) cacheKey =
        (geomId, 1, widthKey, timeRemapGpuTrack, timeKey);
    final _MorphMeshInfo? cached = _morphMeshCache[cacheKey];
    if (cached != null) return cached;

    final IrGeometry geom = doc.geometries[geomId];
    IrTrack? foundTr;
    int foundOwnerClip = 0;
    for (final MapEntry<(TrackTargetKind, int, int, AnimatedProperty), int> e
        in _trackLookup.entries) {
      if (e.key.$1 == TrackTargetKind.geometry &&
          e.key.$3 == geomId &&
          e.key.$4 == AnimatedProperty.pathVertices) {
        foundTr = _irTracks[e.value];
        break;
      }
    }
    if (foundTr == null &&
        _multiClipCount > 1 &&
        _clipTrackLookups.isNotEmpty) {
      for (int ci = 0; ci < _multiClipCount; ci++) {
        final IrTrack? ct = _lookupTrackInClip(
          ci,
          TrackTargetKind.geometry,
          0,
          geomId,
          AnimatedProperty.pathVertices,
        );
        if (ct != null && ct.keyframes.isNotEmpty) {
          foundTr = ct;
          foundOwnerClip = ci;
          break;
        }
      }
    }
    if (foundTr == null) {
      const _MorphMeshInfo empty = _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
      _morphMeshCache[cacheKey] = empty;
      return empty;
    }
    final IrTrack tr = foundTr;
    final double hw = strokeWidth * 0.5;

    // Compute adaptive per-verb curve subdivisions across all morph poses
    final List<int> subdivs = List<int>.filled(geom.verbs.length, 1);
    int expectedCoords = 0;
    for (final int v in geom.verbs) {
      expectedCoords += PathVerb.coordinateCount(v);
    }
    for (final IrKeyframe kf in tr.keyframes) {
      final List<double> coords = kf.floatListValue ?? geom.coordinates;
      if (coords.length != expectedCoords) continue;
      int ci = 0;
      double cx = 0.0, cy = 0.0;
      for (int vi = 0; vi < geom.verbs.length; vi++) {
        switch (geom.verbs[vi]) {
          case PathVerb.moveTo:
          case PathVerb.lineTo:
            cx = coords[ci++];
            cy = coords[ci++];
          case PathVerb.quadTo:
            final double qx = coords[ci++], qy = coords[ci++];
            final double x = coords[ci++], y = coords[ci++];
            subdivs[vi] = math.max(
              subdivs[vi],
              _quadSubdivCount(cx, cy, qx, qy, x, y).clamp(1, 20),
            );
            cx = x;
            cy = y;
          case PathVerb.cubicTo:
            final double c1x = coords[ci++], c1y = coords[ci++];
            final double c2x = coords[ci++], c2y = coords[ci++];
            final double x = coords[ci++], y = coords[ci++];
            subdivs[vi] = math.max(
              subdivs[vi],
              _cubicSubdivCount(cx, cy, c1x, c1y, c2x, c2y, x, y).clamp(1, 20),
            );
            cx = x;
            cy = y;
          case PathVerb.close:
            break;
        }
      }
    }
    final List<List<List<(double, double)>>> poseOutlines =
        <List<List<(double, double)>>>[];
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

    // Extruded stroke outlines depend nonlinearly on curve tangents, caps,
    // animated stroke widths, and cubic morph easing; subdivide multi-frame
    // spans so GPU linear pose blending tracks curved stroke trajectories cleanly.
    final bool hasLongOrCubicSpan = tr.keyframes.length >= 2 &&
        (() {
          for (int i = 0; i + 1 < tr.keyframes.length; i++) {
            final IrKeyframe a = tr.keyframes[i];
            if (a.interpolation == InterpolationMode.hold) continue;
            if (a.interpolation == InterpolationMode.cubicBezier ||
                tr.keyframes[i + 1].frame - a.frame > 3.0) {
              return true;
            }
          }
          return false;
        })();
    final bool needsDenseSampling =
        animTrim || irStrokeW != null || hasLongOrCubicSpan;

    final List<double> sampleFrames;
    final int effectiveGpuTrack;
    if (needsDenseSampling) {
      final Set<double> kfSet = <double>{
        for (final IrKeyframe kf in tr.keyframes) kf.frame,
        if (irStrokeW != null)
          for (final IrKeyframe kf in _irTracks[irStrokeW].keyframes) kf.frame,
        if (irTrimS != null)
          for (final IrKeyframe kf in _irTracks[irTrimS].keyframes) kf.frame,
        if (irTrimE != null)
          for (final IrKeyframe kf in _irTracks[irTrimE].keyframes) kf.frame,
        if (irTrimO != null)
          for (final IrKeyframe kf in _irTracks[irTrimO].keyframes) kf.frame,
      };
      final List<double> sorted = kfSet.toList()..sort();
      final List<double> dense = <double>[];
      for (int i = 0; i < sorted.length; i++) {
        dense.add(sorted[i]);
        if (i + 1 < sorted.length) {
          final double span = sorted[i + 1] - sorted[i];
          if (span > 1.0) {
            final int sub = (span / 2.0).ceil().clamp(2, 14);
            for (int s = 1; s < sub; s++) {
              dense.add(sorted[i] + span * (s / sub));
            }
          }
        }
      }
      sampleFrames = dense;
      effectiveGpuTrack = _emitSyntheticLinearTimingTrack(sampleFrames);
    } else {
      sampleFrames = <double>[
        for (final IrKeyframe kf in tr.keyframes) kf.frame
      ];
      effectiveGpuTrack = gpuTrackIdx >= 0
          ? gpuTrackIdx
          : _emitSyntheticLinearTimingTrack(sampleFrames);
    }

    final int restPoseIdx = foundOwnerClip > 0 ? sampleFrames.length : 0;
    final int totalPoses =
        foundOwnerClip > 0 ? sampleFrames.length + 1 : sampleFrames.length;
    for (int fi = 0; fi < totalPoses; fi++) {
      final bool isRestPose = foundOwnerClip > 0 && fi == sampleFrames.length;
      final double f = isRestPose ? 0.0 : sampleFrames[fi];
      final List<double> coords = isRestPose
          ? geom.coordinates
          : (needsDenseSampling
              ? _evalIrFloatListAt(tr, f, geom.coordinates)
              : (tr.keyframes[fi].floatListValue ?? geom.coordinates));
      final double curHw = irStrokeW != null
          ? math.max(0.0, _evalIrScalarAt(_irTracks[irStrokeW], f)) * 0.5
          : hw;
      final double curTrimS = irTrimS != null
          ? _evalIrScalarAt(_irTracks[irTrimS], f)
          : baseTrimStart;
      final double curTrimE = irTrimE != null
          ? _evalIrScalarAt(_irTracks[irTrimE], f)
          : baseTrimEnd;
      final double curTrimO = irTrimO != null
          ? _evalIrScalarAt(_irTracks[irTrimO], f)
          : baseTrimOffset;
      final List<_Contour> cs = _flattenPathVerbs(
        geom.verbs,
        coords,
        fixedSubdivsPerVerb: subdivs,
      );
      final List<List<(double, double)>> outlines = <List<(double, double)>>[];
      if (curHw > 1e-4) {
        for (final _Contour c in cs) {
          final List<(double, double)> pts = c.points;
          if (pts.length < 2) continue;
          final List<(List<(double, double)> subPts, bool subClosed)> segments =
              hasTrim
                  ? _trimPolyline(
                      pts,
                      c.closed,
                      curTrimS,
                      curTrimE,
                      curTrimO,
                    ).map((List<(double, double)> sp) => (sp, false)).toList()
                  : <(List<(double, double)>, bool)>[(pts, c.closed)];
          for (final (List<(double, double)> segPts, bool segClosed)
              in segments) {
            if (segPts.length < 2) continue;
            if (hasDash) {
              final List<List<(double, double)>> dashes =
                  _dashPolyline(segPts, segClosed, dashArray, dashOffset);
              for (final List<(double, double)> dPts in dashes) {
                if (dPts.length < 2) continue;
                final List<(double, double)> outline =
                    _buildClosedStrokeOutline(
                  dPts,
                  curHw,
                  closed: false,
                  cap: cap,
                );
                if (outline.length < 3) continue;
                for (final (double x, double y) in outline) {
                  if (x < minX) minX = x;
                  if (y < minY) minY = y;
                  if (x > maxX) maxX = x;
                  if (y > maxY) maxY = y;
                }
                outlines.add(outline);
              }
            } else if (cap == CodecStrokeCap.round) {
              // Convex per-segment quads + round join/cap disks with uniform
              // positive winding so sharp thick bends never self-intersect and
              // cancel out in `nonZero` stencil-then-cover!
              final List<List<(double, double)>> prims =
                  _buildConvexRoundStrokePolygons(
                segPts,
                curHw,
                closed: segClosed,
              );
              for (final List<(double, double)> poly in prims) {
                if (poly.length < 3) continue;
                for (final (double x, double y) in poly) {
                  if (x < minX) minX = x;
                  if (y < minY) minY = y;
                  if (x > maxX) maxX = x;
                  if (y > maxY) maxY = y;
                }
                outlines.add(poly);
              }
            } else {
              final List<(double, double)> outline = _buildClosedStrokeOutline(
                segPts,
                curHw,
                closed: segClosed,
                cap: cap,
              );
              if (outline.length < 3) continue;
              for (final (double x, double y) in outline) {
                if (x < minX) minX = x;
                if (y < minY) minY = y;
                if (x > maxX) maxX = x;
                if (y > maxY) maxY = y;
              }
              outlines.add(outline);
            }
          }
        }
      }
      poseOutlines.add(outlines);
    }

    if (poseOutlines.isEmpty ||
        poseOutlines.every((List<List<(double, double)>> o) => o.isEmpty)) {
      const _MorphMeshInfo empty = _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
      _morphMeshCache[cacheKey] = empty;
      return empty;
    }

    // Equalize outline slot count & per-slot vertex counts across all poses
    // (critical when dashed morph poses have varying arc lengths / dash counts).
    int maxSlots = 0;
    for (final List<List<(double, double)>> pose in poseOutlines) {
      if (pose.length > maxSlots) maxSlots = pose.length;
    }
    final List<int> slotVertCounts = List<int>.filled(maxSlots, 3);
    for (final List<List<(double, double)>> pose in poseOutlines) {
      for (int si = 0; si < pose.length; si++) {
        if (pose[si].length > slotVertCounts[si]) {
          slotVertCounts[si] = pose[si].length;
        }
      }
    }
    int poseVertCount = 0;
    for (final int vc in slotVertCounts) {
      poseVertCount += vc;
    }

    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;

    for (final List<List<(double, double)>> outlines in poseOutlines) {
      for (int si = 0; si < maxSlots; si++) {
        final int targetN = slotVertCounts[si];
        if (si < outlines.length && outlines[si].length >= 3) {
          final List<(double, double)> poly = outlines[si].length == targetN
              ? outlines[si]
              : _resamplePolygon(outlines[si], targetN);
          for (final (double x, double y) in poly) {
            morphPoses
              ..add(x)
              ..add(y);
          }
        } else {
          // Degenerate zero-area slot for shorter pose
          for (int k = 0; k < targetN; k++) {
            morphPoses
              ..add(0.0)
              ..add(0.0);
          }
        }
      }
    }

    morphGroups
      ..add(effectiveGpuTrack)
      ..add(poseVertCount)
      ..add(poseBase)
      ..add(outVertOffset)
      ..add(timeRemapGpuTrack & 0xFFFFFFFF)
      ..add(_f2u(timeSlot))
      ..add(restPoseIdx)
      ..add(foundOwnerClip);
    for (int lv = 0; lv < poseVertCount; lv++) {
      morphVertMap
        ..add(groupIdx)
        ..add(lv);
    }
    morphVertCount += poseVertCount;

    final int fanIdxOff = fillIndices.length;
    int cursor = outVertOffset;
    for (final int vc in slotVertCounts) {
      for (int i = 1; i + 1 < vc; i++) {
        fillIndices
          ..add(cursor)
          ..add(cursor + i)
          ..add(cursor + i + 1);
      }
      cursor += vc;
    }
    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - 2.0, minY - 2.0, maxX + 2.0, maxY + 2.0);
    final _MorphMeshInfo info = _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
    _morphMeshCache[cacheKey] = info;
    return info;
  }

  /// Uniformly resamples a closed polygon perimeter to exactly [targetCount]
  /// vertices so morph pose slots match vertex counts cleanly (`H-GPU-4`).
  static List<(double, double)> _resamplePolygon(
    List<(double, double)> poly,
    int targetCount,
  ) {
    if (poly.isEmpty || targetCount <= 0) return const <(double, double)>[];
    if (poly.length == targetCount) return poly;
    final List<double> cum = <double>[0.0];
    for (int i = 0; i < poly.length; i++) {
      final (double x0, double y0) = poly[i];
      final (double x1, double y1) = poly[(i + 1) % poly.length];
      cum.add(
          cum.last + math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)));
    }
    final double total = cum.last;
    if (total <= 1e-6) {
      return List<(double, double)>.filled(targetCount, poly.first);
    }
    final List<(double, double)> out = <(double, double)>[];
    for (int k = 0; k < targetCount; k++) {
      final double d = (k / targetCount) * total;
      int seg = 0;
      while (seg + 1 < poly.length && cum[seg + 1] < d) {
        seg++;
      }
      final double len = cum[seg + 1] - cum[seg];
      final double t =
          len > 1e-6 ? ((d - cum[seg]) / len).clamp(0.0, 1.0) : 0.0;
      final (double x0, double y0) = poly[seg];
      final (double x1, double y1) = poly[(seg + 1) % poly.length];
      out.add((x0 + (x1 - x0) * t, y0 + (y1 - y0) * t));
    }
    return out;
  }

  /// Slices a polyline by normalized trim `[trimStart, trimEnd]` + [trimOffset] into 0..2
  /// visible sub-polylines matching `animation_renderer.dart` / Lottie / Rive.
  static List<List<(double, double)>> _trimPolyline(
    List<(double, double)> pts,
    bool closed,
    double trimStart,
    double trimEnd,
    double trimOffset,
  ) {
    final List<List<(double, double)>> out = <List<(double, double)>>[];
    if (pts.length < 2) return out;
    final double tMin = math.min(trimStart, trimEnd).clamp(0.0, 1.0);
    final double tMax = math.max(trimStart, trimEnd).clamp(0.0, 1.0);
    final double span = tMax - tMin;
    if (span <= 1e-4) return out;
    if (span >= 0.9999) {
      return <List<(double, double)>>[
        closed ? <(double, double)>[...pts, pts.first] : pts,
      ];
    }
    final List<(double, double)> ring =
        closed ? <(double, double)>[...pts, pts.first] : pts;
    final List<double> cum = <double>[0.0];
    for (int i = 1; i < ring.length; i++) {
      final double dx = ring[i].$1 - ring[i - 1].$1;
      final double dy = ring[i].$2 - ring[i - 1].$2;
      cum.add(cum.last + math.sqrt(dx * dx + dy * dy));
    }
    final double totalLen = cum.last;
    if (totalLen <= 1e-4) return out;

    (double, double) pointAt(double dist) {
      final double d = dist.clamp(0.0, totalLen);
      for (int i = 1; i < cum.length; i++) {
        if (d <= cum[i] || i == cum.length - 1) {
          final double segLen = cum[i] - cum[i - 1];
          final double t = segLen > 1e-6 ? ((d - cum[i - 1]) / segLen) : 0.0;
          return (
            ring[i - 1].$1 + (ring[i].$1 - ring[i - 1].$1) * t,
            ring[i - 1].$2 + (ring[i].$2 - ring[i - 1].$2) * t,
          );
        }
      }
      return ring.last;
    }

    void addInterval(double n0, double n1) {
      final double a = (n0.clamp(0.0, 1.0)) * totalLen;
      final double b = (n1.clamp(0.0, 1.0)) * totalLen;
      if (b - a <= 1e-3) return;
      final List<(double, double)> sub = <(double, double)>[pointAt(a)];
      for (int i = 1; i < cum.length - 1; i++) {
        if (cum[i] > a + 1e-4 && cum[i] < b - 1e-4) {
          sub.add(ring[i]);
        }
      }
      sub.add(pointAt(b));
      out.add(sub);
    }

    double ns = tMin + trimOffset;
    double ne = tMax + trimOffset;
    final double shift = ns.floorToDouble();
    ns -= shift;
    ne -= shift;
    if (ne <= 1.00001) {
      addInterval(ns, math.min(ne, 1.0));
    } else {
      addInterval(ns, 1.0);
      addInterval(0.0, ne - 1.0);
    }
    return out;
  }

  /// Evaluates a flat GPU scalar track at [frame] on the CPU during compilation.
  double _evalGpuScalarTrackCpu(
      int gpuTrackIdx, double frame, double fallback) {
    if (gpuTrackIdx < 0 || gpuTrackIdx * 4 + 3 >= trackHeaders.length) {
      return fallback;
    }
    final int base = trackHeaders[gpuTrackIdx * 4];
    final int cnt = trackHeaders[gpuTrackIdx * 4 + 1];
    final int stride = trackHeaders[gpuTrackIdx * 4 + 3];
    if (cnt <= 0 || base + 6 >= kfFloats.length) return fallback;
    if (cnt == 1 || frame <= kfFloats[base]) return kfFloats[base + 6];
    final int last = base + (cnt - 1) * stride;
    if (frame >= kfFloats[last]) return kfFloats[last + 6];
    int lo = 0;
    int hi = cnt - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      if (kfFloats[base + mid * stride] <= frame) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final int k0 = base + lo * stride;
    final int k1 = base + hi * stride;
    final double mode = kfFloats[k0 + 1];
    if (mode < 0.5) return kfFloats[k0 + 6];
    final double t0 = kfFloats[k0];
    final double t1 = kfFloats[k1];
    double u = t1 > t0 ? ((frame - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
    if (mode > 1.5) {
      u = _solveCubicEaseCpu(
        u,
        kfFloats[k0 + 2],
        kfFloats[k0 + 3],
        kfFloats[k0 + 4],
        kfFloats[k0 + 5],
      );
    }
    return kfFloats[k0 + 6] + (kfFloats[k1 + 6] - kfFloats[k0 + 6]) * u;
  }

  /// Composes nested precomp `timeRemap` tracks and `precompStartTime` offsets
  /// into a single flat GPU scalar track (`rootFrame -> innerSubSeconds`).
  int _composePrecompTimeTrack({
    required int outerRemapGpuTrack,
    required double outerTimeOffset,
    required int innerRemapGpuTrack,
    required double innerStartTime,
    required double fps,
  }) {
    final double safeFps = fps > 1e-4 ? fps : 60.0;
    final double f0 = _clip?.inPoint ?? doc.inPoint;
    final double f1 = (_clip?.outPoint ?? doc.outPoint) > f0
        ? (_clip?.outPoint ?? doc.outPoint)
        : f0 + 1.0;

    final Set<double> sampleSet = <double>{f0, f1};
    void addTrackKnots(int trIdx) {
      if (trIdx < 0 || trIdx * 4 + 3 >= trackHeaders.length) return;
      final int base = trackHeaders[trIdx * 4];
      final int cnt = trackHeaders[trIdx * 4 + 1];
      final int stride = trackHeaders[trIdx * 4 + 3];
      for (int i = 0; i < cnt; i++) {
        final double kf = kfFloats[base + i * stride];
        if (kf >= f0 && kf <= f1) sampleSet.add(kf);
      }
    }

    addTrackKnots(outerRemapGpuTrack);
    // Add dense uniform samples so nested piecewise-linear/cubic remaps match closely.
    const int kUniformSteps = 96;
    for (int i = 1; i < kUniformSteps; i++) {
      sampleSet.add(f0 + (f1 - f0) * (i / kUniformSteps));
    }
    final List<double> samples = sampleSet.toList()..sort();

    final int gpuIdx = trackHeaders.length ~/ 4;
    final int kfOffset = kfFloats.length;
    for (final double rootFrame in samples) {
      final double outerFrame = outerRemapGpuTrack >= 0
          ? _evalGpuScalarTrackCpu(outerRemapGpuTrack, rootFrame, 0.0) * safeFps
          : (rootFrame - outerTimeOffset);
      final double innerSeconds = innerRemapGpuTrack >= 0
          ? _evalGpuScalarTrackCpu(innerRemapGpuTrack, outerFrame, 0.0)
          : (outerFrame - innerStartTime) / safeFps;
      kfFloats
        ..add(rootFrame)
        ..add(1.0) // linear
        ..add(0.0)
        ..add(0.0)
        ..add(1.0)
        ..add(1.0)
        ..add(innerSeconds);
    }
    trackHeaders
      ..add(kfOffset)
      ..add(samples.length)
      ..add(0) // scalar
      ..add(7);
    return gpuIdx;
  }

  /// Slices a polyline by arc-length using [dashArray] and [dashOffset] into
  /// visible dash sub-polylines (`H-GPU-4`).
  static List<List<(double, double)>> _dashPolyline(
    List<(double, double)> pts,
    bool closed,
    List<double> dashArray,
    double dashOffset,
  ) {
    final List<List<(double, double)>> out = <List<(double, double)>>[];
    if (pts.length < 2 || dashArray.isEmpty) return out;
    final List<double> pattern = dashArray.length.isOdd
        ? <double>[...dashArray, ...dashArray]
        : dashArray;
    double period = 0.0;
    for (final double v in pattern) {
      period += math.max(0.5, v);
    }
    if (period <= 1e-4) return out;

    // Build closed ring points if needed
    final List<(double, double)> ring =
        closed ? <(double, double)>[...pts, pts.first] : pts;
    final List<double> cum = <double>[0.0];
    for (int i = 1; i < ring.length; i++) {
      final double dx = ring[i].$1 - ring[i - 1].$1;
      final double dy = ring[i].$2 - ring[i - 1].$2;
      cum.add(cum.last + math.sqrt(dx * dx + dy * dy));
    }
    final double totalLen = cum.last;
    if (totalLen <= 1e-4) return out;

    (double, double) pointAt(double dist) {
      final double d = dist.clamp(0.0, totalLen);
      for (int i = 1; i < cum.length; i++) {
        if (d <= cum[i] || i == cum.length - 1) {
          final double segLen = cum[i] - cum[i - 1];
          final double t = segLen > 1e-6 ? ((d - cum[i - 1]) / segLen) : 0.0;
          return (
            ring[i - 1].$1 + (ring[i].$1 - ring[i - 1].$1) * t,
            ring[i - 1].$2 + (ring[i].$2 - ring[i - 1].$2) * t,
          );
        }
      }
      return ring.last;
    }

    double offset = dashOffset % period;
    if (offset < 0.0) offset += period;
    double cur = -offset;
    int pi = 0;
    bool draw = true;
    int guard = 0;
    while (cur < totalLen && guard++ < 256) {
      final double seg = math.max(0.5, pattern[pi % pattern.length]);
      final double next = cur + seg;
      if (draw && next > 0.0) {
        final double a = math.max(0.0, cur);
        final double b = math.min(totalLen, next);
        if (b - a > 1e-3) {
          final List<(double, double)> sub = <(double, double)>[pointAt(a)];
          for (int i = 1; i < cum.length - 1; i++) {
            if (cum[i] > a + 1e-4 && cum[i] < b - 1e-4) {
              sub.add(ring[i]);
            }
          }
          sub.add(pointAt(b));
          out.add(sub);
        }
      }
      cur = next;
      draw = !draw;
      pi++;
    }
    return out;
  }

  /// Expands a round-capped stroke polyline into convex per-segment quads and
  /// round disks (uniform CCW winding) so sharp bends never self-intersect or
  /// cancel out under `nonZero` stencil-then-cover rendering.
  List<List<(double, double)>> _buildConvexRoundStrokePolygons(
    List<(double, double)> rawPts,
    double hw, {
    required bool closed,
  }) {
    if (rawPts.length < 2 || hw <= 1e-4) {
      return const <List<(double, double)>>[];
    }
    final List<(double, double)> pts = <(double, double)>[rawPts.first];
    for (int i = 1; i < rawPts.length; i++) {
      final (double px, double py) = pts.last;
      final (double x, double y) = rawPts[i];
      if ((x - px) * (x - px) + (y - py) * (y - py) > 1e-8) {
        pts.add((x, y));
      }
    }
    if (closed && pts.length > 2) {
      final (double fx, double fy) = pts.first;
      final (double lx, double ly) = pts.last;
      if ((lx - fx) * (lx - fx) + (ly - fy) * (ly - fy) <= 1e-8) {
        pts.removeLast();
      }
    }
    final int n = pts.length;
    if (n < 2) return const <List<(double, double)>>[];

    final List<List<(double, double)>> polys = <List<(double, double)>>[];
    final int segCount = closed ? n : n - 1;
    for (int i = 0; i < segCount; i++) {
      final (double x0, double y0) = pts[i];
      final (double x1, double y1) = pts[(i + 1) % n];
      final double dx = x1 - x0;
      final double dy = y1 - y0;
      final double len = math.sqrt(dx * dx + dy * dy);
      if (len <= 1e-5) continue;
      final double nx = (-dy / len) * hw;
      final double ny = (dx / len) * hw;
      polys.add(<(double, double)>[
        (x0 - nx, y0 - ny),
        (x1 - nx, y1 - ny),
        (x1 + nx, y1 + ny),
        (x0 + nx, y0 + ny),
      ]);
    }
    // Round disks at every vertex (caps + joins) with fixed 10-gon topology.
    const int diskSegs = 10;
    for (int i = 0; i < n; i++) {
      final (double cx, double cy) = pts[i];
      final List<(double, double)> disk = List<(double, double)>.generate(
        diskSegs,
        (int k) {
          final double a = (2.0 * math.pi * k) / diskSegs;
          return (cx + math.cos(a) * hw, cy + math.sin(a) * hw);
        },
        growable: false,
      );
      polys.add(disk);
    }
    return polys;
  }

  /// Builds a clean closed stroke outline ribbon (outer + reversed inner loop)
  /// with proper miter clamping for closed or open contours.
  List<(double, double)> _buildClosedStrokeOutline(
    List<(double, double)> rawPts,
    double hw, {
    required bool closed,
    CodecStrokeCap cap = CodecStrokeCap.butt,
  }) {
    if (rawPts.length < 2) return const <(double, double)>[];
    // Deduplicate consecutive near-identical vertices (common at zero-tangent
    // cubic endpoints and closed-path seam repeats) so normals and round caps
    // never fall back to a bogus default (0, 1) normal.
    final List<(double, double)> pts = <(double, double)>[rawPts.first];
    for (int i = 1; i < rawPts.length; i++) {
      final (double px, double py) = pts.last;
      final (double x, double y) = rawPts[i];
      if ((x - px) * (x - px) + (y - py) * (y - py) > 1e-8) {
        pts.add((x, y));
      }
    }
    if (closed && pts.length > 2) {
      final (double fx, double fy) = pts.first;
      final (double lx, double ly) = pts.last;
      if ((lx - fx) * (lx - fx) + (ly - fy) * (ly - fy) <= 1e-8) {
        pts.removeLast();
      }
    }
    final int n = pts.length;
    if (n < 2) return const <(double, double)>[];
    final List<(double, double)> left = <(double, double)>[];
    final List<(double, double)> right = <(double, double)>[];
    double startNx = 0.0, startNy = 1.0;
    double endNx = 0.0, endNy = 1.0;
    for (int i = 0; i < n; i++) {
      final (double x, double y) = pts[i];
      final (double, double)? prev =
          i > 0 ? pts[i - 1] : (closed ? pts[n - 1] : null);
      final (double, double)? next =
          i + 1 < n ? pts[i + 1] : (closed ? pts[0] : null);

      double n0x = 0.0, n0y = 0.0;
      double n1x = 0.0, n1y = 0.0;
      bool has0 = false, has1 = false;
      if (prev != null) {
        final double dx = x - prev.$1;
        final double dy = y - prev.$2;
        final double len = math.sqrt(dx * dx + dy * dy);
        if (len > 1e-5) {
          n0x = -dy / len;
          n0y = dx / len;
          has0 = true;
        }
      }
      if (next != null) {
        final double dx = next.$1 - x;
        final double dy = next.$2 - y;
        final double len = math.sqrt(dx * dx + dy * dy);
        if (len > 1e-5) {
          n1x = -dy / len;
          n1y = dx / len;
          has1 = true;
        }
      }
      double ox = 0.0, oy = 1.0;
      if (has0 && has1) {
        final double mx = n0x + n1x;
        final double my = n0y + n1y;
        final double mLen = math.sqrt(mx * mx + my * my);
        if (mLen > 1e-4) {
          final double ux = mx / mLen;
          final double uy = my / mLen;
          // For round/bevel joins, clamp miter extension tightly to ~1.1x hw
          // so acute bends on morphing strokes never shoot out miter spikes.
          final double minDenom = cap == CodecStrokeCap.round ? 0.85 : 0.45;
          final double denom = (ux * n0x + uy * n0y).clamp(minDenom, 1.0);
          ox = ux / denom;
          oy = uy / denom;
        } else {
          ox = n1x;
          oy = n1y;
        }
      } else if (has1) {
        ox = n1x;
        oy = n1y;
      } else if (has0) {
        ox = n0x;
        oy = n0y;
      }
      if (i == 0) {
        startNx = ox;
        startNy = oy;
      }
      if (i == n - 1) {
        endNx = ox;
        endNy = oy;
      }
      left.add((x + ox * hw, y + oy * hw));
      right.add((x - ox * hw, y - oy * hw));
    }
    if (closed) {
      // Repeat start seam point so inner+outer ring closes seamlessly!
      left.add(left.first);
      right.add(right.first);
      return <(double, double)>[...left, ...right.reversed];
    }
    if (cap == CodecStrokeCap.round) {
      const int capSegs = 6;
      final List<(double, double)> endCap = <(double, double)>[];
      final (double ex, double ey) = pts.last;
      final double endAng = math.atan2(endNy, endNx);
      for (int k = 1; k < capSegs; k++) {
        final double a = endAng - math.pi * (k / capSegs);
        endCap.add((ex + math.cos(a) * hw, ey + math.sin(a) * hw));
      }
      final List<(double, double)> startCap = <(double, double)>[];
      final (double sx, double sy) = pts.first;
      final double startAng = math.atan2(-startNy, -startNx);
      for (int k = 1; k < capSegs; k++) {
        final double a = startAng - math.pi * (k / capSegs);
        startCap.add((sx + math.cos(a) * hw, sy + math.sin(a) * hw));
      }
      return <(double, double)>[
        ...left,
        ...endCap,
        ...right.reversed,
        ...startCap
      ];
    }
    if (cap == CodecStrokeCap.square) {
      // Tangent at end = (endNy, -endNx), tangent at start = (startNy, -startNx)
      final double etx = endNy, ety = -endNx;
      final double stx = startNy, sty = -startNx;
      left[0] = (left[0].$1 - stx * hw, left[0].$2 - sty * hw);
      right[0] = (right[0].$1 - stx * hw, right[0].$2 - sty * hw);
      left[left.length - 1] =
          (left.last.$1 + etx * hw, left.last.$2 + ety * hw);
      right[right.length - 1] =
          (right.last.$1 + etx * hw, right.last.$2 + ety * hw);
    }
    return <(double, double)>[...left, ...right.reversed];
  }

  List<(double, double)> _resampleClosed(
    List<(double, double)> pts,
    int targetCount,
  ) {
    if (pts.isEmpty) {
      return List<(double, double)>.filled(targetCount, (0.0, 0.0));
    }
    if (pts.length == targetCount) return pts;
    return List<(double, double)>.generate(targetCount, (int i) {
      final double f = (i / targetCount) * pts.length;
      final int i0 = f.floor() % pts.length;
      final int i1 = (i0 + 1) % pts.length;
      final double u = f - f.floor();
      return (
        pts[i0].$1 + (pts[i1].$1 - pts[i0].$1) * u,
        pts[i0].$2 + (pts[i1].$2 - pts[i0].$2) * u,
      );
    });
  }

  _MorphMeshInfo _packMorphPoses({
    required int gpuTrackIdx,
    required List<List<(double, double)>> poses,
    List<(double, double)>? restPose,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    if (poses.isEmpty || poses.first.length < 3) {
      return const _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }
    final int poseVertCount = poses.first.length;
    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

    for (final List<(double, double)> poly in poses) {
      for (int i = 0; i < poseVertCount; i++) {
        final (double x, double y) = i < poly.length ? poly[i] : poly.last;
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
        morphPoses
          ..add(x)
          ..add(y);
      }
    }
    int restPoseIdx = 0;
    if (restPose != null && restPose.length >= 3) {
      restPoseIdx = poses.length;
      for (int i = 0; i < poseVertCount; i++) {
        final (double x, double y) =
            i < restPose.length ? restPose[i] : restPose.last;
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
        morphPoses
          ..add(x)
          ..add(y);
      }
    }

    morphGroups
      ..add(gpuTrackIdx)
      ..add(poseVertCount)
      ..add(poseBase)
      ..add(outVertOffset)
      ..add(timeRemapGpuTrack & 0xFFFFFFFF)
      ..add(_f2u(timeSlot))
      ..add(restPoseIdx)
      ..add(0);
    for (int lv = 0; lv < poseVertCount; lv++) {
      morphVertMap
        ..add(groupIdx)
        ..add(lv);
    }
    morphVertCount += poseVertCount;

    final int fanIdxOff = fillIndices.length;
    for (int i = 1; i + 1 < poseVertCount; i++) {
      fillIndices
        ..add(outVertOffset)
        ..add(outVertOffset + i)
        ..add(outVertOffset + i + 1);
    }
    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - 2.0, minY - 2.0, maxX + 2.0, maxY + 2.0);
    return _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  // ---------------------------------------------------------------------------
  // ANIMATED PARAMETRIC SHAPES -> GPU MORPH EVAL
  // ---------------------------------------------------------------------------

  static const List<AnimatedProperty> _parametricProps = <AnimatedProperty>[
    AnimatedProperty.position,
    AnimatedProperty.positionX,
    AnimatedProperty.positionY,
    AnimatedProperty.sizeX,
    AnimatedProperty.sizeY,
    AnimatedProperty.cornerRadius,
    AnimatedProperty.outerRadius,
    AnimatedProperty.innerRadius,
    AnimatedProperty.starPoints,
    AnimatedProperty.starRotation,
  ];

  bool _hasAnimatedParametricTracks(int compIdx, int geomId, int? roundFxId) {
    if (geomId < 0 || geomId >= doc.geometries.length) return false;
    final GeometryKind k = doc.geometries[geomId].kind;
    if (roundFxId != null &&
        _hasAnyClipTrack(TrackTargetKind.effect, compIdx, roundFxId,
            AnimatedProperty.roundRadius)) {
      return k == GeometryKind.rect ||
          k == GeometryKind.polystar ||
          k == GeometryKind.staticPath;
    }
    if (k != GeometryKind.rect &&
        k != GeometryKind.ellipse &&
        k != GeometryKind.polystar) {
      return false;
    }
    for (final AnimatedProperty prop in _parametricProps) {
      if (_hasAnyClipTrack(TrackTargetKind.geometry, compIdx, geomId, prop)) {
        return true;
      }
    }
    return false;
  }

  List<double> _sampleParametricFrames(
    int compIdx,
    int geomId,
    int? roundFxId, {
    int? clipIdx,
  }) {
    final Set<double> keyFrames = <double>{};
    bool hasCubic = false;
    for (final AnimatedProperty prop in _parametricProps) {
      final IrTrack? tr = clipIdx != null
          ? _lookupTrackInClip(
              clipIdx, TrackTargetKind.geometry, compIdx, geomId, prop)
          : (() {
              final int? idx = _lookupIrTrack(
                  TrackTargetKind.geometry, compIdx, geomId, prop);
              return idx != null ? _irTracks[idx] : null;
            })();
      if (tr == null) continue;
      for (final IrKeyframe kf in tr.keyframes) {
        keyFrames.add(kf.frame);
        if (kf.interpolation == InterpolationMode.cubicBezier) hasCubic = true;
      }
    }
    if (roundFxId != null) {
      final IrTrack? tr = clipIdx != null
          ? _lookupTrackInClip(clipIdx, TrackTargetKind.effect, compIdx,
              roundFxId, AnimatedProperty.roundRadius)
          : (() {
              final int? idx = _lookupIrTrack(TrackTargetKind.effect, compIdx,
                  roundFxId, AnimatedProperty.roundRadius);
              return idx != null ? _irTracks[idx] : null;
            })();
      if (tr != null) {
        for (final IrKeyframe kf in tr.keyframes) {
          keyFrames.add(kf.frame);
          if (kf.interpolation == InterpolationMode.cubicBezier) {
            hasCubic = true;
          }
        }
      }
    }
    final List<double> sorted = keyFrames.toList()..sort();
    if (sorted.length < 2) return sorted;
    // Subdivide spans for smooth cubic easing & nonlinear cornerRadius/polystar curves
    final int sub = hasCubic ? 8 : 6;
    final List<double> samples = <double>[];
    for (int i = 0; i < sorted.length - 1; i++) {
      final double t0 = sorted[i];
      final double t1 = sorted[i + 1];
      for (int s = 0; s < sub; s++) {
        samples.add(t0 + (t1 - t0) * (s / sub));
      }
    }
    samples.add(sorted.last);
    return samples;
  }

  double _evalIrScalarAt(IrTrack tr, double frame) {
    final List<IrKeyframe> kfs = tr.keyframes;
    if (kfs.isEmpty) return 0.0;
    if (kfs.length == 1 || frame <= kfs.first.frame) {
      return kfs.first.scalarValue;
    }
    if (frame >= kfs.last.frame) return kfs.last.scalarValue;
    for (int i = 0; i < kfs.length - 1; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (frame >= a.frame && frame <= b.frame) {
        if (a.interpolation == InterpolationMode.hold) return a.scalarValue;
        final double span = b.frame - a.frame;
        double u =
            span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
        if (a.interpolation == InterpolationMode.cubicBezier) {
          u = _solveCubicEaseCpu(
              u, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
        }
        return a.scalarValue + (b.scalarValue - a.scalarValue) * u;
      }
    }
    return kfs.last.scalarValue;
  }

  (double, double) _evalIrVec2At(IrTrack tr, double frame) {
    final List<IrKeyframe> kfs = tr.keyframes;
    if (kfs.isEmpty) return (0.0, 0.0);
    if (kfs.length == 1 || frame <= kfs.first.frame) {
      return (kfs.first.vec2X, kfs.first.vec2Y);
    }
    if (frame >= kfs.last.frame) return (kfs.last.vec2X, kfs.last.vec2Y);
    for (int i = 0; i < kfs.length - 1; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (frame >= a.frame && frame <= b.frame) {
        if (a.interpolation == InterpolationMode.hold) {
          return (a.vec2X, a.vec2Y);
        }
        final double span = b.frame - a.frame;
        double u =
            span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
        if (a.interpolation == InterpolationMode.cubicBezier) {
          u = _solveCubicEaseCpu(
              u, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
        }
        return (
          a.vec2X + (b.vec2X - a.vec2X) * u,
          a.vec2Y + (b.vec2Y - a.vec2Y) * u,
        );
      }
    }
    return (kfs.last.vec2X, kfs.last.vec2Y);
  }

  double _solveCubicEaseCpu(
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
    bool converged = false;
    for (int i = 0; i < 6; i++) {
      final double xt = ((ax * t + bx) * t + cx) * t - x;
      if (xt.abs() < 1e-5) {
        converged = true;
        break;
      }
      final double dxt = (3.0 * ax * t + 2.0 * bx) * t + cx;
      if (dxt.abs() < 1e-6) break;
      t = (t - xt / dxt).clamp(0.0, 1.0);
    }
    if (!converged) {
      double lo = 0.0, hi = 1.0;
      for (int i = 0; i < 16; i++) {
        t = 0.5 * (lo + hi);
        final double xt = ((ax * t + bx) * t + cx) * t;
        if (xt < x) {
          lo = t;
        } else {
          hi = t;
        }
      }
      t = 0.5 * (lo + hi);
    }
    final double mt = 1.0 - t;
    return 3.0 * mt * mt * t * y1 + 3.0 * mt * t * t * y2 + t * t * t;
  }

  List<(double, double)> _evalParametricFixedContour(
    IrGeometry g,
    int compIdx,
    int geomId,
    int? roundFxId,
    double baseRoundRadius,
    double frame, {
    bool applyTracks = true,
    int? clipIdx,
  }) {
    final List<double> p = List<double>.of(g.params);
    double rRad = baseRoundRadius;

    if (applyTracks) {
      for (final AnimatedProperty prop in _parametricProps) {
        final IrTrack? tr = clipIdx != null
            ? _lookupTrackInClip(
                clipIdx, TrackTargetKind.geometry, compIdx, geomId, prop)
            : (() {
                final int? idx = _lookupIrTrack(
                    TrackTargetKind.geometry, compIdx, geomId, prop);
                return idx != null ? _irTracks[idx] : null;
              })();
        if (tr == null) continue;
        if (prop == AnimatedProperty.position && p.length >= 2) {
          final (double px, double py) = _evalIrVec2At(tr, frame);
          p[0] = px;
          p[1] = py;
        } else {
          final double v = _evalIrScalarAt(tr, frame);
          if (g.kind == GeometryKind.rect && p.length >= 6) {
            if (prop == AnimatedProperty.positionX) p[0] = v;
            if (prop == AnimatedProperty.positionY) p[1] = v;
            if (prop == AnimatedProperty.sizeX) p[2] = v;
            if (prop == AnimatedProperty.sizeY) p[3] = v;
            if (prop == AnimatedProperty.cornerRadius) {
              p[4] = v;
              p[5] = v;
            }
          } else if (g.kind == GeometryKind.ellipse && p.length >= 4) {
            if (prop == AnimatedProperty.positionX) p[0] = v;
            if (prop == AnimatedProperty.positionY) p[1] = v;
            if (prop == AnimatedProperty.sizeX) p[2] = v;
            if (prop == AnimatedProperty.sizeY) p[3] = v;
          } else if (g.kind == GeometryKind.polystar && p.length >= 6) {
            if (prop == AnimatedProperty.starPoints) p[1] = v;
            if (prop == AnimatedProperty.outerRadius) p[4] = v;
            if (prop == AnimatedProperty.innerRadius) p[5] = v;
            if (prop == AnimatedProperty.starRotation && p.length > 8) p[8] = v;
          }
        }
      }
      if (roundFxId != null) {
        final IrTrack? tr = clipIdx != null
            ? _lookupTrackInClip(clipIdx, TrackTargetKind.effect, compIdx,
                roundFxId, AnimatedProperty.roundRadius)
            : (() {
                final int? idx = _lookupIrTrack(TrackTargetKind.effect, compIdx,
                    roundFxId, AnimatedProperty.roundRadius);
                return idx != null ? _irTracks[idx] : null;
              })();
        if (tr != null) {
          rRad = _evalIrScalarAt(tr, frame);
        }
      }
    }

    if (g.kind == GeometryKind.rect && p.length >= 4) {
      // Fixed 36-vertex rounded rect contour (9 pts per corner arc -> identical topology for all radii!)
      final double x = p[0], y = p[1], w = p[2], h = p[3];
      final double rx =
          math.max(p.length > 4 ? p[4] : 0.0, rRad).clamp(0.0, w.abs() * 0.5);
      final double ry =
          math.max(p.length > 5 ? p[5] : rx, rRad).clamp(0.0, h.abs() * 0.5);
      const int segs = 12;
      final List<(double, double)> pts = <(double, double)>[];
      void addArc(double cx, double cy, double a0, double a1) {
        for (int i = 0; i <= segs; i++) {
          final double ang = a0 + (a1 - a0) * (i / segs);
          pts.add((cx + math.cos(ang) * rx, cy + math.sin(ang) * ry));
        }
      }

      addArc(x + w - rx, y + ry, -math.pi * 0.5, 0.0);
      addArc(x + w - rx, y + h - ry, 0.0, math.pi * 0.5);
      addArc(x + rx, y + h - ry, math.pi * 0.5, math.pi);
      addArc(x + rx, y + ry, math.pi, math.pi * 1.5);
      return pts;
    }

    if (g.kind == GeometryKind.ellipse && p.length >= 4) {
      const int segs = 64;
      final double cx = p[0], cy = p[1], rx = p[2].abs(), ry = p[3].abs();
      return List<(double, double)>.generate(segs, (int i) {
        final double ang = -math.pi * 0.5 + (2.0 * math.pi * i) / segs;
        return (cx + math.cos(ang) * rx, cy + math.sin(ang) * ry);
      });
    }

    if (g.kind == GeometryKind.staticPath) {
      final List<_Contour> cs = _flattenGeometry(g, roundRadius: rRad);
      return cs.isNotEmpty ? cs.first.points : const <(double, double)>[];
    }

    // Polystar: exact count (or resampled to fixed count if starPoints animates)
    final List<_Contour> cs = rRad > 0.05
        ? _roundContours(_flattenPolystar(p), rRad)
        : _flattenPolystar(p);
    return cs.isNotEmpty ? cs.first.points : const <(double, double)>[];
  }

  int _emitSyntheticLinearTimingTrack(List<double> frames) {
    final int gpuIdx = trackHeaders.length ~/ 4;
    final int kfOffset = kfFloats.length;
    for (final double f in frames) {
      kfFloats
        ..add(f)
        ..add(1.0) // linear
        ..add(0.0)
        ..add(0.0)
        ..add(1.0)
        ..add(1.0);
    }
    trackHeaders
      ..add(kfOffset)
      ..add(frames.length)
      ..add(6) // morph timing-only header
      ..add(6);
    return gpuIdx;
  }

  _MorphMeshInfo _internAnimatedParametricFill({
    required int compIdx,
    required int geomId,
    required int? roundFxId,
    required double baseRoundRadius,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int timeKey = (timeSlot * 1000).round();
    final (int, int, int, int, int) cacheKey =
        (geomId, 2, roundFxId ?? -1, timeRemapGpuTrack, timeKey);
    final _MorphMeshInfo? cached = _morphMeshCache[cacheKey];
    if (cached != null) return cached;

    final IrGeometry g = doc.geometries[geomId];
    if (_multiClipCount > 1 && _clipTrackLookups.isNotEmpty) {
      final List<(double, double)> rawRest = _evalParametricFixedContour(
        g,
        compIdx,
        geomId,
        roundFxId,
        baseRoundRadius,
        0.0,
        applyTracks: false,
      );
      int maxV = rawRest.length;
      final Map<int, (List<double> frames, List<List<(double, double)>> poses)>
          perClip = <int, (List<double>, List<List<(double, double)>>)>{};
      for (int ci = 0; ci < _multiClipCount; ci++) {
        final List<double> cFrames = _sampleParametricFrames(
          compIdx,
          geomId,
          roundFxId,
          clipIdx: ci,
        );
        if (cFrames.isEmpty) continue;
        final List<List<(double, double)>> cPoses = cFrames
            .map(
              (double f) => _evalParametricFixedContour(
                g,
                compIdx,
                geomId,
                roundFxId,
                baseRoundRadius,
                f,
                clipIdx: ci,
              ),
            )
            .toList();
        for (final List<(double, double)> poly in cPoses) {
          if (poly.length > maxV) maxV = poly.length;
        }
        perClip[ci] = (cFrames, cPoses);
      }
      if (maxV >= 3 && perClip.isNotEmpty) {
        final List<(double, double)> restResampled =
            rawRest.length == maxV ? rawRest : _resampleClosed(rawRest, maxV);
        final int outVertOffset = morphVertCount;
        final int groupIdx = morphGroups.length ~/ 8;
        final int restPoseBase = morphPoses.length ~/ 2;
        double minX = double.infinity, minY = double.infinity;
        double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

        void writePoly(List<(double, double)> poly) {
          final List<(double, double)> r =
              poly.length == maxV ? poly : _resampleClosed(poly, maxV);
          for (int i = 0; i < maxV; i++) {
            final (double x, double y) = i < r.length ? r[i] : r.last;
            if (x < minX) minX = x;
            if (y < minY) minY = y;
            if (x > maxX) maxX = x;
            if (y > maxY) maxY = y;
            morphPoses
              ..add(x)
              ..add(y);
          }
        }

        writePoly(restResampled);
        final int clipEntryBase = morphClipEntries.length ~/ 2;
        for (int ci = 0; ci < _multiClipCount; ci++) {
          final (
            List<double> cFrames,
            List<List<(double, double)>> cPoses
          )? entry = perClip[ci];
          if (entry == null) {
            morphClipEntries
              ..add(0xFFFFFFFF)
              ..add(0);
            continue;
          }
          final int clipPoseBase = morphPoses.length ~/ 2;
          for (final List<(double, double)> poly in entry.$2) {
            writePoly(poly);
          }
          final int clipTr = _emitSyntheticLinearTimingTrack(entry.$1);
          morphClipEntries
            ..add(clipTr)
            ..add(clipPoseBase);
        }

        morphGroups
          ..add(0xFFFFFFFF)
          ..add(maxV)
          ..add(restPoseBase)
          ..add(outVertOffset)
          ..add(timeRemapGpuTrack & 0xFFFFFFFF)
          ..add(_f2u(timeSlot))
          ..add(clipEntryBase)
          ..add(0xFFFFFFFE);
        for (int lv = 0; lv < maxV; lv++) {
          morphVertMap
            ..add(groupIdx)
            ..add(lv);
        }
        morphVertCount += maxV;

        final int fanIdxOff = fillIndices.length;
        for (int i = 1; i + 1 < maxV; i++) {
          fillIndices
            ..add(outVertOffset)
            ..add(outVertOffset + i)
            ..add(outVertOffset + i + 1);
        }
        final int fanIdxCnt = fillIndices.length - fanIdxOff;
        final (int coverOff, int coverCnt) =
            _emitCoverQuad(minX - 2.0, minY - 2.0, maxX + 2.0, maxY + 2.0);
        final _MorphMeshInfo info = _MorphMeshInfo(
          fanIndexOff: fanIdxOff,
          fanIndexCnt: fanIdxCnt,
          coverIndexOff: coverOff,
          coverIndexCnt: coverCnt,
        );
        _morphMeshCache[cacheKey] = info;
        return info;
      }
    }

    final List<double> frames =
        _sampleParametricFrames(compIdx, geomId, roundFxId);
    final List<List<(double, double)>> rawPoses = frames
        .map((double f) => _evalParametricFixedContour(
            g, compIdx, geomId, roundFxId, baseRoundRadius, f))
        .toList();
    int maxV = 0;
    for (final List<(double, double)> poly in rawPoses) {
      if (poly.length > maxV) maxV = poly.length;
    }
    final List<List<(double, double)>> poses = rawPoses
        .map((List<(double, double)> p) =>
            p.length == maxV ? p : _resampleClosed(p, maxV))
        .toList();
    List<(double, double)>? restPose;
    if (_multiClipCount > 1 && maxV >= 3) {
      final List<(double, double)> rawRest = _evalParametricFixedContour(
        g,
        compIdx,
        geomId,
        roundFxId,
        baseRoundRadius,
        0.0,
        applyTracks: false,
      );
      if (rawRest.length >= 3) {
        restPose =
            rawRest.length == maxV ? rawRest : _resampleClosed(rawRest, maxV);
      }
    }
    final int gpuTrack = _emitSyntheticLinearTimingTrack(frames);
    final _MorphMeshInfo info = _packMorphPoses(
      gpuTrackIdx: gpuTrack,
      poses: poses,
      restPose: restPose,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
    );
    _morphMeshCache[cacheKey] = info;
    return info;
  }

  _MorphMeshInfo _internMultiMorphFill({
    required int compIdx,
    required List<int> geomIds,
    required double roundRadius,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final List<double> frames = _sampleMultiMorphFrames(compIdx, geomIds);
    if (frames.isEmpty) {
      return const _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }

    final Map<int, List<int>> subdivsByGeom = _computeMultiMorphSubdivs(
      compIdx,
      geomIds,
    );
    final List<List<_Contour>> posesContours = <List<_Contour>>[];
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

    for (final double f in frames) {
      final List<_Contour> frameContours = <_Contour>[];
      for (final int gid in geomIds) {
        if (gid < 0 || gid >= doc.geometries.length) continue;
        final IrGeometry g = doc.geometries[gid];
        final int? irIdx = _lookupIrTrack(
          TrackTargetKind.geometry,
          compIdx,
          gid,
          AnimatedProperty.pathVertices,
        );
        final List<_Contour> cs;
        if (irIdx != null) {
          final List<double> coords =
              _evalIrFloatListAt(_irTracks[irIdx], f, g.coordinates);
          cs = _flattenPathVerbs(
            g.verbs,
            coords,
            fixedSubdivsPerVerb: subdivsByGeom[gid],
          );
        } else {
          cs = _flattenGeometry(g, roundRadius: roundRadius);
        }
        for (final _Contour c in cs) {
          if (c.points.length < 3) continue;
          frameContours.add(c);
          for (final (double x, double y) in c.points) {
            if (x < minX) minX = x;
            if (y < minY) minY = y;
            if (x > maxX) maxX = x;
            if (y > maxY) maxY = y;
          }
        }
      }
      posesContours.add(frameContours);
    }

    if (posesContours.isEmpty || posesContours.first.isEmpty) {
      return const _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }

    final List<_Contour> refContours = posesContours.first;
    int poseVertCount = 0;
    for (final _Contour c in refContours) {
      poseVertCount += c.points.length;
    }
    final int gpuTrack = _emitSyntheticLinearTimingTrack(frames);
    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;

    for (final List<_Contour> cs in posesContours) {
      int written = 0;
      for (int ci = 0; ci < refContours.length; ci++) {
        final int targetLen = refContours[ci].points.length;
        final List<(double, double)> src =
            ci < cs.length ? cs[ci].points : refContours[ci].points;
        final List<(double, double)> pts =
            src.length == targetLen ? src : _resampleClosed(src, targetLen);
        for (final (double x, double y) in pts) {
          morphPoses
            ..add(x)
            ..add(y);
          written++;
        }
      }
      while (written < poseVertCount) {
        morphPoses
          ..add(0.0)
          ..add(0.0);
        written++;
      }
    }

    morphGroups
      ..add(gpuTrack)
      ..add(poseVertCount)
      ..add(poseBase)
      ..add(outVertOffset)
      ..add(timeRemapGpuTrack & 0xFFFFFFFF)
      ..add(_f2u(timeSlot))
      ..add(0)
      ..add(0);
    for (int lv = 0; lv < poseVertCount; lv++) {
      morphVertMap
        ..add(groupIdx)
        ..add(lv);
    }
    morphVertCount += poseVertCount;

    final int fanIdxOff = fillIndices.length;
    int cursor = outVertOffset;
    for (final _Contour c in refContours) {
      final int n = c.points.length;
      for (int i = 1; i + 1 < n; i++) {
        fillIndices
          ..add(cursor)
          ..add(cursor + i)
          ..add(cursor + i + 1);
      }
      cursor += n;
    }
    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - 2.0, minY - 2.0, maxX + 2.0, maxY + 2.0);
    return _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  _MorphMeshInfo _internMultiMorphStrokeAsFill({
    required int compIdx,
    required List<int> geomIds,
    int? paintId,
    required double roundRadius,
    required double strokeWidth,
    List<double>? dashArray,
    double dashOffset = 0.0,
    CodecStrokeCap cap = CodecStrokeCap.butt,
    bool hasTrim = false,
    double baseTrimStart = 0.0,
    double baseTrimEnd = 1.0,
    double baseTrimOffset = 0.0,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final bool hasDash = dashArray != null && dashArray.isNotEmpty;
    final int? irStrokeW = paintId != null
        ? _lookupIrTrack(TrackTargetKind.paint, compIdx, paintId,
            AnimatedProperty.strokeWidth)
        : null;
    final List<double> frames = _sampleMultiMorphFrames(
      compIdx,
      geomIds,
      extraTrackIdx: irStrokeW,
    );
    if (frames.isEmpty) {
      return const _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }
    final Map<int, List<int>> subdivsByGeom = _computeMultiMorphSubdivs(
      compIdx,
      geomIds,
    );
    final double hw = strokeWidth * 0.5;
    final List<List<List<(double, double)>>> poseOutlines =
        <List<List<(double, double)>>>[];
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

    for (final double f in frames) {
      final double curHw = irStrokeW != null
          ? math.max(0.0, _evalIrScalarAt(_irTracks[irStrokeW], f)) * 0.5
          : hw;
      final List<List<(double, double)>> outlines = <List<(double, double)>>[];
      for (final int gid in geomIds) {
        if (gid < 0 || gid >= doc.geometries.length) continue;
        final IrGeometry g = doc.geometries[gid];
        final int? irIdx = _lookupIrTrack(
          TrackTargetKind.geometry,
          compIdx,
          gid,
          AnimatedProperty.pathVertices,
        );
        final List<_Contour> cs = irIdx != null
            ? _flattenPathVerbs(
                g.verbs,
                _evalIrFloatListAt(_irTracks[irIdx], f, g.coordinates),
                fixedSubdivsPerVerb: subdivsByGeom[gid],
              )
            : _flattenGeometry(g, roundRadius: roundRadius);
        for (final _Contour c in cs) {
          if (c.points.length < 2 || curHw <= 1e-4) continue;
          final List<(List<(double, double)> subPts, bool subClosed)> segments =
              hasTrim
                  ? _trimPolyline(
                      c.points,
                      c.closed,
                      baseTrimStart,
                      baseTrimEnd,
                      baseTrimOffset,
                    ).map((List<(double, double)> sp) => (sp, false)).toList()
                  : <(List<(double, double)>, bool)>[(c.points, c.closed)];
          for (final (List<(double, double)> segPts, bool segClosed)
              in segments) {
            if (segPts.length < 2) continue;
            if (hasDash) {
              final List<List<(double, double)>> dashes =
                  _dashPolyline(segPts, segClosed, dashArray, dashOffset);
              for (final List<(double, double)> dPts in dashes) {
                if (dPts.length < 2) continue;
                final List<(double, double)> outline =
                    _buildClosedStrokeOutline(
                  dPts,
                  curHw,
                  closed: false,
                  cap: cap,
                );
                if (outline.length < 3) continue;
                for (final (double x, double y) in outline) {
                  if (x < minX) minX = x;
                  if (y < minY) minY = y;
                  if (x > maxX) maxX = x;
                  if (y > maxY) maxY = y;
                }
                outlines.add(outline);
              }
            } else if (cap == CodecStrokeCap.round) {
              // Convex per-segment quads + round join/cap disks with uniform
              // positive winding so sharp thick bends never self-intersect and
              // cancel out in `nonZero` stencil-then-cover!
              final List<List<(double, double)>> prims =
                  _buildConvexRoundStrokePolygons(
                segPts,
                curHw,
                closed: segClosed,
              );
              for (final List<(double, double)> poly in prims) {
                if (poly.length < 3) continue;
                for (final (double x, double y) in poly) {
                  if (x < minX) minX = x;
                  if (y < minY) minY = y;
                  if (x > maxX) maxX = x;
                  if (y > maxY) maxY = y;
                }
                outlines.add(poly);
              }
            } else {
              final List<(double, double)> outline = _buildClosedStrokeOutline(
                segPts,
                curHw,
                closed: segClosed,
                cap: cap,
              );
              if (outline.length < 3) continue;
              for (final (double x, double y) in outline) {
                if (x < minX) minX = x;
                if (y < minY) minY = y;
                if (x > maxX) maxX = x;
                if (y > maxY) maxY = y;
              }
              outlines.add(outline);
            }
          }
        }
      }
      poseOutlines.add(outlines);
    }
    if (poseOutlines.isEmpty || poseOutlines.first.isEmpty) {
      return const _MorphMeshInfo(
        fanIndexOff: 0,
        fanIndexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }
    final List<List<(double, double)>> refOutlines = poseOutlines.first;
    int poseVertCount = 0;
    for (final List<(double, double)> o in refOutlines) {
      poseVertCount += o.length;
    }
    final int gpuTrack = _emitSyntheticLinearTimingTrack(frames);
    final int outVertOffset = morphVertCount;
    final int groupIdx = morphGroups.length ~/ 8;
    final int poseBase = morphPoses.length ~/ 2;
    for (final List<List<(double, double)>> outlines in poseOutlines) {
      int written = 0;
      for (int oi = 0; oi < refOutlines.length; oi++) {
        final int targetLen = refOutlines[oi].length;
        final List<(double, double)> src =
            oi < outlines.length ? outlines[oi] : refOutlines[oi];
        final List<(double, double)> pts =
            src.length == targetLen ? src : _resampleClosed(src, targetLen);
        for (final (double x, double y) in pts) {
          morphPoses
            ..add(x)
            ..add(y);
          written++;
        }
      }
      while (written < poseVertCount) {
        morphPoses
          ..add(0.0)
          ..add(0.0);
        written++;
      }
    }
    morphGroups
      ..add(gpuTrack)
      ..add(poseVertCount)
      ..add(poseBase)
      ..add(outVertOffset)
      ..add(timeRemapGpuTrack & 0xFFFFFFFF)
      ..add(_f2u(timeSlot))
      ..add(0)
      ..add(0);
    for (int lv = 0; lv < poseVertCount; lv++) {
      morphVertMap
        ..add(groupIdx)
        ..add(lv);
    }
    morphVertCount += poseVertCount;

    final int fanIdxOff = fillIndices.length;
    int cursor = outVertOffset;
    for (final List<(double, double)> o in refOutlines) {
      for (int i = 1; i + 1 < o.length; i++) {
        fillIndices
          ..add(cursor)
          ..add(cursor + i)
          ..add(cursor + i + 1);
      }
      cursor += o.length;
    }
    final int fanIdxCnt = fillIndices.length - fanIdxOff;
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - 2.0, minY - 2.0, maxX + 2.0, maxY + 2.0);
    return _MorphMeshInfo(
      fanIndexOff: fanIdxOff,
      fanIndexCnt: fanIdxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  List<double> _sampleMultiMorphFrames(
    int compIdx,
    List<int> geomIds, {
    int? extraTrackIdx,
  }) {
    final Set<double> keyFrames = <double>{};
    bool hasCubic = false;
    for (final int gid in geomIds) {
      final int? idx = _lookupIrTrack(
        TrackTargetKind.geometry,
        compIdx,
        gid,
        AnimatedProperty.pathVertices,
      );
      if (idx == null) continue;
      for (final IrKeyframe kf in _irTracks[idx].keyframes) {
        keyFrames.add(kf.frame);
        if (kf.interpolation == InterpolationMode.cubicBezier) hasCubic = true;
      }
    }
    if (extraTrackIdx != null) {
      for (final IrKeyframe kf in _irTracks[extraTrackIdx].keyframes) {
        keyFrames.add(kf.frame);
        if (kf.interpolation == InterpolationMode.cubicBezier) hasCubic = true;
      }
    }
    final List<double> sorted = keyFrames.toList()..sort();
    if (sorted.length < 2) return sorted;
    final List<double> samples = <double>[];
    for (int i = 0; i < sorted.length - 1; i++) {
      final double t0 = sorted[i];
      final double t1 = sorted[i + 1];
      final double span = t1 - t0;
      final int sub = (span / 3.0).ceil().clamp(hasCubic ? 6 : 2, 16);
      for (int s = 0; s < sub; s++) {
        samples.add(t0 + span * (s / sub));
      }
    }
    samples.add(sorted.last);
    return samples;
  }

  Map<int, List<int>> _computeMultiMorphSubdivs(
    int compIdx,
    List<int> geomIds,
  ) {
    final Map<int, List<int>> out = <int, List<int>>{};
    for (final int gid in geomIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final int? idx = _lookupIrTrack(
        TrackTargetKind.geometry,
        compIdx,
        gid,
        AnimatedProperty.pathVertices,
      );
      if (idx == null) continue;
      final IrGeometry g = doc.geometries[gid];
      final List<int> subdivs = List<int>.filled(g.verbs.length, 1);
      int expected = 0;
      for (final int v in g.verbs) {
        expected += PathVerb.coordinateCount(v);
      }
      for (final IrKeyframe kf in _irTracks[idx].keyframes) {
        final List<double>? coords = kf.floatListValue;
        if (coords == null || coords.length != expected) continue;
        int ci = 0;
        double cx = 0.0, cy = 0.0;
        for (int vi = 0; vi < g.verbs.length; vi++) {
          switch (g.verbs[vi]) {
            case PathVerb.moveTo:
            case PathVerb.lineTo:
              cx = coords[ci++];
              cy = coords[ci++];
            case PathVerb.quadTo:
              final double qx = coords[ci++], qy = coords[ci++];
              final double x = coords[ci++], y = coords[ci++];
              subdivs[vi] = math.max(
                subdivs[vi],
                _quadSubdivCount(cx, cy, qx, qy, x, y).clamp(1, 20),
              );
              cx = x;
              cy = y;
            case PathVerb.cubicTo:
              final double c1x = coords[ci++], c1y = coords[ci++];
              final double c2x = coords[ci++], c2y = coords[ci++];
              final double x = coords[ci++], y = coords[ci++];
              subdivs[vi] = math.max(
                subdivs[vi],
                _cubicSubdivCount(cx, cy, c1x, c1y, c2x, c2y, x, y)
                    .clamp(1, 20),
              );
              cx = x;
              cy = y;
            case PathVerb.close:
              break;
          }
        }
      }
      out[gid] = subdivs;
    }
    return out;
  }

  List<double> _evalIrFloatListAt(
    IrTrack tr,
    double frame,
    List<double> fallback,
  ) {
    final List<IrKeyframe> kfs = tr.keyframes;
    if (kfs.isEmpty) return fallback;
    if (kfs.length == 1 || frame <= kfs.first.frame) {
      return kfs.first.floatListValue ?? fallback;
    }
    if (frame >= kfs.last.frame) {
      return kfs.last.floatListValue ?? fallback;
    }
    for (int i = 0; i < kfs.length - 1; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (frame >= a.frame && frame <= b.frame) {
        final List<double> va = a.floatListValue ?? fallback;
        final List<double> vb = b.floatListValue ?? fallback;
        if (a.interpolation == InterpolationMode.hold ||
            va.length != vb.length) {
          return va;
        }
        final double span = b.frame - a.frame;
        double u =
            span > 1e-6 ? ((frame - a.frame) / span).clamp(0.0, 1.0) : 0.0;
        if (a.interpolation == InterpolationMode.cubicBezier) {
          u = _solveCubicEaseCpu(
              u, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
        }
        return List<double>.generate(
          va.length,
          (int j) => va[j] + (vb[j] - va[j]) * u,
        );
      }
    }
    return kfs.last.floatListValue ?? fallback;
  }

  _MorphMeshInfo _internAnimatedParametricStrokeAsFill({
    required int compIdx,
    required int geomId,
    required int paintId,
    required int? roundFxId,
    required double baseRoundRadius,
    int? trimFxId,
    double baseTrimStart = 0.0,
    double baseTrimEnd = 1.0,
    double baseTrimOffset = 0.0,
    required double strokeWidth,
    CodecStrokeCap cap = CodecStrokeCap.butt,
    int timeRemapGpuTrack = -1,
    double timeSlot = 0.0,
  }) {
    final int? trSw = _lookupIrTrack(
      TrackTargetKind.paint,
      compIdx,
      paintId,
      AnimatedProperty.strokeWidth,
    );
    final int widthKey =
        trSw != null ? -(paintId + 1) : (strokeWidth * 100).round();
    final int timeKey = (timeSlot * 1000).round();
    final int trimKey = trimFxId ?? -1;
    final (int, int, int, int, int) cacheKey = (
      geomId,
      3 + (trimKey + 1) * 1000 + cap.index * 100,
      widthKey,
      timeRemapGpuTrack,
      timeKey,
    );
    final _MorphMeshInfo? cached = _morphMeshCache[cacheKey];
    if (cached != null) return cached;

    final IrGeometry g = doc.geometries[geomId];
    final Set<double> kfSet = <double>{
      ..._sampleParametricFrames(compIdx, geomId, roundFxId),
    };
    if (trSw != null) {
      final List<IrKeyframe> swKfs = _irTracks[trSw].keyframes;
      for (int i = 0; i < swKfs.length; i++) {
        kfSet.add(swKfs[i].frame);
        if (i + 1 < swKfs.length) {
          final double t0 = swKfs[i].frame;
          final double t1 = swKfs[i + 1].frame;
          for (int s = 1; s < 6; s++) {
            kfSet.add(t0 + (t1 - t0) * (s / 6));
          }
        }
      }
    }
    int? trTs;
    int? trTe;
    int? trTo;
    if (trimFxId != null) {
      trTs = _lookupIrTrack(TrackTargetKind.effect, compIdx, trimFxId,
          AnimatedProperty.trimStart);
      trTe = _lookupIrTrack(
          TrackTargetKind.effect, compIdx, trimFxId, AnimatedProperty.trimEnd);
      trTo = _lookupIrTrack(TrackTargetKind.effect, compIdx, trimFxId,
          AnimatedProperty.trimOffset);
      for (final int? tid in <int?>[trTs, trTe, trTo]) {
        if (tid == null) continue;
        final List<IrKeyframe> kfs = _irTracks[tid].keyframes;
        for (int i = 0; i < kfs.length; i++) {
          kfSet.add(kfs[i].frame);
          if (i + 1 < kfs.length) {
            final double t0 = kfs[i].frame;
            final double t1 = kfs[i + 1].frame;
            for (int s = 1; s < 6; s++) {
              kfSet.add(t0 + (t1 - t0) * (s / 6));
            }
          }
        }
      }
    }
    final List<double> frames = kfSet.toList()..sort();
    final List<List<(double, double)>> rawOutlines = frames.map((double f) {
      final double sw = trSw != null
          ? _evalIrScalarAt(_irTracks[trSw], f).clamp(0.0, 1e6)
          : strokeWidth;
      final double hw = sw * 0.5;
      final List<(double, double)> c = _evalParametricFixedContour(
          g, compIdx, geomId, roundFxId, baseRoundRadius, f);
      if (hw <= 1e-4) {
        return <(double, double)>[c.first, c.first, c.first];
      }
      if (trimFxId == null) {
        return _buildClosedStrokeOutline(c, hw, closed: true);
      }
      final double ts =
          trTs != null ? _evalIrScalarAt(_irTracks[trTs], f) : baseTrimStart;
      final double te =
          trTe != null ? _evalIrScalarAt(_irTracks[trTe], f) : baseTrimEnd;
      final double to =
          trTo != null ? _evalIrScalarAt(_irTracks[trTo], f) : baseTrimOffset;
      final double tMin = math.min(ts, te);
      final double tMax = math.max(ts, te);
      final double span = tMax - tMin;
      if (span <= 1e-4) {
        return <(double, double)>[c.first, c.first, c.first];
      }
      if (span >= 0.9999) {
        return _buildClosedStrokeOutline(c, hw, closed: true);
      }
      final List<(double, double)> sliced =
          _sliceTrimmedClosedContour(c, tMin + to, tMax + to);
      return _buildClosedStrokeOutline(sliced, hw, closed: false, cap: cap);
    }).toList();
    int maxV = 0;
    for (final List<(double, double)> o in rawOutlines) {
      if (o.length > maxV) maxV = o.length;
    }
    final List<List<(double, double)>> poses = rawOutlines
        .map((List<(double, double)> p) =>
            p.length == maxV ? p : _resampleClosed(p, maxV))
        .toList();
    final int gpuTrack = _emitSyntheticLinearTimingTrack(frames);
    final _MorphMeshInfo info = _packMorphPoses(
      gpuTrackIdx: gpuTrack,
      poses: poses,
      timeRemapGpuTrack: timeRemapGpuTrack,
      timeSlot: timeSlot,
    );
    _morphMeshCache[cacheKey] = info;
    return info;
  }

  /// Extracts an arc-length-parameterized open polyline slice `[startFrac, endFrac]`
  /// (with cyclic wrap-around) from closed contour [pts].
  List<(double, double)> _sliceTrimmedClosedContour(
    List<(double, double)> pts,
    double startFrac,
    double endFrac,
  ) {
    final int n = pts.length;
    if (n < 2) return pts;
    final List<double> cum = <double>[0.0];
    double total = 0.0;
    for (int i = 0; i < n; i++) {
      final (double x0, double y0) = pts[i];
      final (double x1, double y1) = pts[(i + 1) % n];
      final double dx = x1 - x0;
      final double dy = y1 - y0;
      total += math.sqrt(dx * dx + dy * dy);
      cum.add(total);
    }
    if (total < 1e-6) return pts;

    (double, double) sampleAt(double frac) {
      double f = frac % 1.0;
      if (f < 0.0) f += 1.0;
      final double target = f * total;
      int lo = 0;
      int hi = n;
      while (lo + 1 < hi) {
        final int mid = (lo + hi) >> 1;
        if (cum[mid] <= target) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      final double segLen = cum[lo + 1] - cum[lo];
      final double u =
          segLen > 1e-6 ? ((target - cum[lo]) / segLen).clamp(0.0, 1.0) : 0.0;
      final (double x0, double y0) = pts[lo % n];
      final (double x1, double y1) = pts[(lo + 1) % n];
      return (x0 + (x1 - x0) * u, y0 + (y1 - y0) * u);
    }

    const int steps = 40;
    return List<(double, double)>.generate(
      steps + 1,
      (int i) => sampleAt(startFrac + (endFrac - startFrac) * (i / steps)),
    );
  }

  // ---------------------------------------------------------------------------
  // STROKE RIBBON TESSELLATION (MITER / ROUND / BEVEL JOINS + CAPS + ARC LEN)
  // ---------------------------------------------------------------------------

  _StrokeMeshInfo _emitStrokeMesh(
    List<_Contour> contours, {
    required double baseWidth,
    required CodecStrokeCap cap,
    required CodecStrokeJoin join,
    required double miterLimit,
    required bool trimSequential,
  }) {
    final int idxOff = strokeIndices.length;
    final (double minX, double minY, double maxX, double maxY) =
        _tessellateStrokeInto(
      contours: contours,
      halfWidth: baseWidth * 0.5,
      cap: cap,
      join: join,
      miterLimit: miterLimit,
      trimSequential: trimSequential,
      outVerts: strokeVerts,
      outIndices: strokeIndices,
    );
    final int idxCnt = strokeIndices.length - idxOff;
    if (idxCnt == 0) {
      return const _StrokeMeshInfo(
        indexOff: 0,
        indexCnt: 0,
        coverIndexOff: 0,
        coverIndexCnt: 0,
      );
    }
    final double pad = baseWidth * math.max(miterLimit, 1.5) + 2.0;
    final (int coverOff, int coverCnt) =
        _emitCoverQuad(minX - pad, minY - pad, maxX + pad, maxY + pad);
    return _StrokeMeshInfo(
      indexOff: idxOff,
      indexCnt: idxCnt,
      coverIndexOff: coverOff,
      coverIndexCnt: coverCnt,
    );
  }

  (double minX, double minY, double maxX, double maxY) _tessellateStrokeInto({
    required List<_Contour> contours,
    required double halfWidth,
    required CodecStrokeCap cap,
    required CodecStrokeJoin join,
    required double miterLimit,
    required bool trimSequential,
    required List<double> outVerts,
    required List<int> outIndices,
  }) {
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

    // Precompute total arc length across all contours for sequential TrimPath
    double totalAllLen = 0.0;
    final List<double> contourLens = <double>[];
    for (final _Contour c in contours) {
      double clen = 0.0;
      final List<(double, double)> pts = c.points;
      final int segCount = c.closed ? pts.length : pts.length - 1;
      for (int i = 0; i < segCount; i++) {
        final (double x0, double y0) = pts[i];
        final (double x1, double y1) = pts[(i + 1) % pts.length];
        final double dx = x1 - x0;
        final double dy = y1 - y0;
        clen += math.sqrt(dx * dx + dy * dy);
      }
      contourLens.add(clen);
      totalAllLen += clen;
    }

    int addVert(
      double bx,
      double by,
      double ox,
      double oy,
      double normArc,
      double rawArc,
      double normDenom,
      double isClosed,
    ) {
      final int idx = outVerts.length ~/ 8;
      outVerts
        ..add(bx)
        ..add(by)
        ..add(ox)
        ..add(oy)
        ..add(normArc)
        ..add(rawArc)
        ..add(normDenom)
        ..add(isClosed);
      final double px = bx + ox;
      final double py = by + oy;
      if (px < minX) minX = px;
      if (py < minY) minY = py;
      if (px > maxX) maxX = px;
      if (py > maxY) maxY = py;
      return idx;
    }

    void addCapFan(
      double px,
      double py,
      double nx,
      double ny,
      double tx,
      double ty,
      double normArc,
      double rawArc,
      double normDenom,
      double isClosed,
      CodecStrokeCap ctype, {
      required bool isStart,
    }) {
      if (ctype == CodecStrokeCap.butt) return;
      final double arcSign = isStart ? -1.0 : 1.0;
      double outNorm(double ox, double oy) {
        final double proj = math.max(0.0, ox * tx + oy * ty);
        return normArc + arcSign * (proj / normDenom);
      }

      double outRaw(double ox, double oy) {
        final double proj = math.max(0.0, ox * tx + oy * ty);
        return rawArc + arcSign * proj;
      }

      if (ctype == CodecStrokeCap.square) {
        final double o0x = nx * halfWidth, o0y = ny * halfWidth;
        final double o1x = -nx * halfWidth, o1y = -ny * halfWidth;
        final double o2x = (-nx + tx) * halfWidth, o2y = (-ny + ty) * halfWidth;
        final double o3x = (nx + tx) * halfWidth, o3y = (ny + ty) * halfWidth;
        final int v0 = addVert(px, py, o0x, o0y, outNorm(o0x, o0y),
            outRaw(o0x, o0y), normDenom, isClosed);
        final int v1 = addVert(px, py, o1x, o1y, outNorm(o1x, o1y),
            outRaw(o1x, o1y), normDenom, isClosed);
        final int v2 = addVert(px, py, o2x, o2y, outNorm(o2x, o2y),
            outRaw(o2x, o2y), normDenom, isClosed);
        final int v3 = addVert(px, py, o3x, o3y, outNorm(o3x, o3y),
            outRaw(o3x, o3y), normDenom, isClosed);
        outIndices.addAll(<int>[v0, v1, v2, v0, v2, v3]);
        return;
      }
      // Round cap: semicircular fan directly from `v0 (+n)` to `v1 (-n)` with
      // NO midpoint vertex on the `(v0, v1)` chord so the cap shares the exact
      // bit-identical edge with the adjacent segment quad (zero T-junction
      // cracks under MSAA + stencil stroke guard!), while projecting outward
      // arc length onto `normArc`/`rawArc` for exact dynamic trim/dash caps (`H-GPU-5`).
      const int segs = 12;
      final double startAng = math.atan2(ny, nx);
      final double cross = nx * ty - ny * tx;
      final double sweep = cross >= 0.0 ? math.pi : -math.pi;
      final int v0 = addVert(
        px,
        py,
        nx * halfWidth,
        ny * halfWidth,
        normArc,
        rawArc,
        normDenom,
        isClosed,
      );
      final int vEnd = addVert(
        px,
        py,
        -nx * halfWidth,
        -ny * halfWidth,
        normArc,
        rawArc,
        normDenom,
        isClosed,
      );
      int prev = -1;
      for (int s = 1; s < segs; s++) {
        final double ang = startAng + sweep * (s / segs);
        final double ox = math.cos(ang) * halfWidth;
        final double oy = math.sin(ang) * halfWidth;
        final int cur = addVert(
          px,
          py,
          ox,
          oy,
          outNorm(ox, oy),
          outRaw(ox, oy),
          normDenom,
          isClosed,
        );
        if (prev >= 0) {
          outIndices.addAll(<int>[v0, prev, cur]);
        }
        prev = cur;
      }
      if (prev >= 0) {
        outIndices.addAll(<int>[v0, prev, vEnd]);
      }
    }

    void addJoin(
      double px,
      double py,
      double n0x,
      double n0y,
      double n1x,
      double n1y,
      double normArc,
      double rawArc,
      double normDenom,
      double isClosed,
    ) {
      final double cross = n0x * n1y - n0y * n1x;
      if (cross.abs() < 1e-4 && (n0x * n1x + n0y * n1y) > 0.0) return;
      // Outer side normal pair
      final double s = cross > 0.0 ? -1.0 : 1.0;
      final double ax = n0x * s, ay = n0y * s;
      final double bx = n1x * s, by = n1y * s;

      final int vc =
          addVert(px, py, 0.0, 0.0, normArc, rawArc, normDenom, isClosed);
      final int va = addVert(px, py, ax * halfWidth, ay * halfWidth, normArc,
          rawArc, normDenom, isClosed);
      final int vb = addVert(px, py, bx * halfWidth, by * halfWidth, normArc,
          rawArc, normDenom, isClosed);

      if (join == CodecStrokeJoin.bevel) {
        outIndices.addAll(<int>[vc, va, vb]);
        return;
      }
      if (join == CodecStrokeJoin.miter) {
        final double mx = ax + bx;
        final double my = ay + by;
        final double mLenSq = mx * mx + my * my;
        if (mLenSq > 1e-6) {
          final double dot =
              ax * (mx / math.sqrt(mLenSq)) + ay * (my / math.sqrt(mLenSq));
          if (dot > 1e-4 && (1.0 / dot) <= miterLimit) {
            final double scale = halfWidth / (dot * math.sqrt(mLenSq));
            final int vm = addVert(px, py, mx * scale, my * scale, normArc,
                rawArc, normDenom, isClosed);
            outIndices.addAll(<int>[vc, va, vm, vc, vm, vb]);
            return;
          }
        }
        outIndices.addAll(<int>[vc, va, vb]);
        return;
      }
      // Round join
      final double a0 = math.atan2(ay, ax);
      double da = math.atan2(by, bx) - a0;
      if (da > math.pi) da -= 2.0 * math.pi;
      if (da < -math.pi) da += 2.0 * math.pi;
      final int segs =
          math.max(2, (da.abs() / (math.pi / 6.0)).ceil().clamp(2, 8));
      int prev = va;
      for (int k = 1; k <= segs; k++) {
        final double ang = a0 + da * (k / segs);
        final int cur = addVert(
          px,
          py,
          math.cos(ang) * halfWidth,
          math.sin(ang) * halfWidth,
          normArc,
          rawArc,
          normDenom,
          isClosed,
        );
        outIndices.addAll(<int>[vc, prev, cur]);
        prev = cur;
      }
    }

    double globalArcStart = 0.0;
    for (int ci = 0; ci < contours.length; ci++) {
      final _Contour c = contours[ci];
      final List<(double, double)> pts = c.points;
      final double cLen = contourLens[ci];
      if (pts.length < 2 || cLen <= 1e-6) {
        globalArcStart += cLen;
        continue;
      }

      final int segCount = c.closed ? pts.length : pts.length - 1;
      final List<(double nx, double ny, double tx, double ty, double len)>
          segs = <(double, double, double, double, double)>[];
      for (int i = 0; i < segCount; i++) {
        final (double x0, double y0) = pts[i];
        final (double x1, double y1) = pts[(i + 1) % pts.length];
        final double dx = x1 - x0;
        final double dy = y1 - y0;
        final double len = math.sqrt(dx * dx + dy * dy);
        if (len > 1e-6) {
          final double tx = dx / len;
          final double ty = dy / len;
          segs.add((-ty, tx, tx, ty, len));
        } else {
          segs.add((0.0, 1.0, 1.0, 0.0, 0.0));
        }
      }

      final double normDenom =
          trimSequential ? math.max(totalAllLen, 1e-6) : math.max(cLen, 1e-6);
      final double closedFlag = (!trimSequential && c.closed) ? 1.0 : 0.0;
      double localArc = 0.0;

      // Start cap (for open contours)
      if (!c.closed && segs.first.$5 > 1e-6) {
        final double nArc = trimSequential ? globalArcStart / normDenom : 0.0;
        addCapFan(
          pts.first.$1,
          pts.first.$2,
          segs.first.$1,
          segs.first.$2,
          -segs.first.$3,
          -segs.first.$4,
          nArc,
          0.0,
          normDenom,
          closedFlag,
          cap,
          isStart: true,
        );
      }

      for (int i = 0; i < segCount; i++) {
        final (double nx, double ny, double tx, double ty, double len) =
            segs[i];
        if (len <= 1e-6) continue;
        final (double x0, double y0) = pts[i];
        final (double x1, double y1) = pts[(i + 1) % pts.length];
        final double raw0 = localArc;
        final double raw1 = localArc + len;
        final double norm0 = trimSequential
            ? (globalArcStart + raw0) / normDenom
            : raw0 / normDenom;
        final double norm1 = trimSequential
            ? (globalArcStart + raw1) / normDenom
            : raw1 / normDenom;

        final int v0 = addVert(x0, y0, nx * halfWidth, ny * halfWidth, norm0,
            raw0, normDenom, closedFlag);
        final int v1 = addVert(x0, y0, -nx * halfWidth, -ny * halfWidth, norm0,
            raw0, normDenom, closedFlag);
        final int v2 = addVert(x1, y1, -nx * halfWidth, -ny * halfWidth, norm1,
            raw1, normDenom, closedFlag);
        final int v3 = addVert(x1, y1, nx * halfWidth, ny * halfWidth, norm1,
            raw1, normDenom, closedFlag);
        outIndices.addAll(<int>[v0, v1, v2, v0, v2, v3]);

        // Join to next segment
        if (i + 1 < segCount || c.closed) {
          final int nextIdx = (i + 1) % segCount;
          if (segs[nextIdx].$5 > 1e-6) {
            addJoin(
              x1,
              y1,
              nx,
              ny,
              segs[nextIdx].$1,
              segs[nextIdx].$2,
              norm1,
              raw1,
              normDenom,
              closedFlag,
            );
          }
        }
        localArc = raw1;
      }

      // End cap (for open contours)
      if (!c.closed && segs.last.$5 > 1e-6) {
        final double nArc =
            trimSequential ? (globalArcStart + localArc) / normDenom : 1.0;
        addCapFan(
          pts.last.$1,
          pts.last.$2,
          segs.last.$1,
          segs.last.$2,
          segs.last.$3,
          segs.last.$4,
          nArc,
          localArc,
          normDenom,
          closedFlag,
          cap,
          isStart: false,
        );
      }

      globalArcStart += cLen;
    }

    return (minX, minY, maxX, maxY);
  }
}

final class _Contour {
  const _Contour(this.points, {required this.closed});
  final List<(double, double)> points;
  final bool closed;
}

final class _StencilMeshInfo {
  const _StencilMeshInfo({
    required this.fanIndexOff,
    required this.fanIndexCnt,
    required this.coverIndexOff,
    required this.coverIndexCnt,
  });
  final int fanIndexOff;
  final int fanIndexCnt;
  final int coverIndexOff;
  final int coverIndexCnt;
}

final class _MorphMeshInfo {
  const _MorphMeshInfo({
    required this.fanIndexOff,
    required this.fanIndexCnt,
    required this.coverIndexOff,
    required this.coverIndexCnt,
  });
  final int fanIndexOff;
  final int fanIndexCnt;
  final int coverIndexOff;
  final int coverIndexCnt;
}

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
