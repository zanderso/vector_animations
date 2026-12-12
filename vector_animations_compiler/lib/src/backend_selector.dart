// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Static IR analyzer and analytical cost model for automatic backend selection
/// (`--target=auto`, `H-AUTO-1`, implementing the `TASK_5.md` architecture).
///
/// Runs in three stages:
/// 1. Deterministic hard-disqualification & fidelity gates (VANIM is always eligible).
/// 2. Lightweight `O(N)` static IR feature extraction (`IrMetrics`).
/// 3. Empirical per-frame CPU/GPU, cold-start, and asset-size cost model parameterized
///    by [SelectionContext].
library;

import 'dart:math' as math;

import 'package:vector_animations_codec/vector_animations_codec.dart';

import 'compiler.dart';
import 'ir/ir.dart';

/// Target hardware performance tier for backend cost scoring.
enum DeviceTier {
  /// High-bandwidth desktop/laptop GPU (e.g. Apple Silicon Metal, discrete GPU).
  desktopMetal,

  /// Mid-to-low-end mobile GPU (e.g. MediaTek Helio G85 / Mali-G52 Vulkan).
  mobileMidLow,

  /// Mixed fleet optimizing for balanced mobile + desktop behavior.
  mixed,
}

/// Primary optimization priority when breaking ties between eligible backends.
enum SelectionPriority {
  /// Balanced steady-state FPS, cold start, and bundle size.
  balanced,

  /// Maximize steady-state frame rate (CPU + GPU frame time).
  maxFps,

  /// Minimize cold-start shader/PSO compilation latency.
  minColdStart,

  /// Minimize compiled asset byte size.
  minBundleSize,
}

/// Runtime rendering capability of the deployment target.
enum TargetPlatformCapability {
  /// Native Flutter 3.51+ Impeller Metal/Vulkan supporting Flutter GPU.
  impellerNative,

  /// Web or Skia backend without Flutter GPU compute support.
  skiaOrWeb,
}

/// Deployment context supplied by the caller to guide automatic backend choice.
final class SelectionContext {
  /// Creates a [SelectionContext] with balanced mobile/desktop defaults.
  const SelectionContext({
    this.deviceTier = DeviceTier.mixed,
    this.renderedWidth = 300.0,
    this.renderedHeight = 300.0,
    this.devicePixelRatio = 2.0,
    this.concurrentInstances = 1,
    this.isAppUsingFlutterGpu = false,
    this.priority = SelectionPriority.balanced,
    this.platform = TargetPlatformCapability.impellerNative,
  });

  /// Target hardware tier.
  final DeviceTier deviceTier;

  /// Expected rendered logical width on screen.
  final double renderedWidth;

  /// Expected rendered logical height on screen.
  final double renderedHeight;

  /// Expected device pixel ratio.
  final double devicePixelRatio;

  /// Number of simultaneous instances visible on screen (`K`).
  final int concurrentInstances;

  /// Whether the host app already pays the shared `FlutterGpuPipelineCache`
  /// cold compute PSO compile cost across other `.vgpu` assets.
  final bool isAppUsingFlutterGpu;

  /// Selection priority profile.
  final SelectionPriority priority;

  /// Runtime GPU capability of the deployment target.
  final TargetPlatformCapability platform;

  /// Total physical pixel area (`W * H * dpr^2`).
  double get renderedPixels =>
      renderedWidth * renderedHeight * devicePixelRatio * devicePixelRatio;
}

/// Static metrics extracted from an [IrDocument] in a single `O(N)` pass.
final class IrMetrics {
  /// Creates an [IrMetrics] snapshot.
  const IrMetrics({
    required this.nodeCount,
    required this.shapeCount,
    required this.analyticShapeCount,
    required this.estimatedSegments,
    required this.morphCount,
    required this.morphVerts,
    required this.trackCount,
    required this.keyframeCount,
    required this.estimatedVgpuCmds,
    required this.estimatedVgpuStencils,
    required this.estimatedSaveLayers,
    required this.staticShapeCount,
    required this.imageCount,
    required this.imageBytes,
    required this.clipMaskCount,
    required this.hasStateMachines,
    required this.hasPointerListeners,
    required this.hasText,
    required this.hasImages,
    required this.hasTrackMattes,
    required this.hasPostEffects,
    required this.hasAdvancedBlends,
    required this.hasTimeRemap,
    required this.hasAnimatedRoundOrRepeater,
    this.hasUnsupportedGpuBlends = false,
    this.hasSkins = false,
    this.hasUvMesh = false,
    this.hasSolo = false,
    this.hasBones = false,
    this.hasViewModels = false,
    this.hasDataBindings = false,
    this.hasArtboardLists = false,
    this.hasVmTransitionConditions = false,
    this.hasVmListenerActions = false,
    this.hasNestedStateMachines = false,
    this.hasFollowPaths = false,
    this.hasLiveConstraints = false,
  });

  /// Total scene-graph nodes across compositions.
  final int nodeCount;

  /// Total drawable shape leaves.
  final int shapeCount;

  /// Count of shapes representable by analytic GLSL SDFs (`rect`/`ellipse`/`polystar`).
  final int analyticShapeCount;

  /// Estimated flattened polyline segments across non-analytic paths.
  final int estimatedSegments;

  /// Count of `GeometryKind.morphPath` geometries.
  final int morphCount;

  /// Total vertex coordinate count across morph paths.
  final int morphVerts;

  /// Total animation tracks across all clips.
  final int trackCount;

  /// Total keyframes across all clips.
  final int keyframeCount;

  /// Predicted `.vgpu` draw command count (`sb + dir + 2*stn + str + offscreen`).
  final int estimatedVgpuCmds;

  /// Predicted `.vgpu` 2-pass stencil-cover fill count.
  final int estimatedVgpuStencils;

  /// Predicted VANIM offscreen `Canvas.saveLayer` count.
  final int estimatedSaveLayers;

  /// Number of shapes inside static subtrees.
  final int staticShapeCount;

  /// Number of embedded raster image assets.
  final int imageCount;

  /// Total embedded raster image payload bytes.
  final int imageBytes;

  /// Number of vector clip masks (`IrMask`).
  final int clipMaskCount;

  /// Whether the document contains interactive state machines.
  final bool hasStateMachines;

  /// Whether any state machine declares pointer hit-test listeners.
  final bool hasPointerListeners;

  /// Whether any node uses OS-font `NodeKind.text`.
  final bool hasText;

  /// Whether the document uses embedded raster images (`NodeKind.image`).
  final bool hasImages;

  /// Whether any node uses track mattes (`matteMode != MatteMode.none`).
  final bool hasTrackMattes;

  /// Whether any node uses post-processing layer effects (`gaussianBlur`, `dropShadow`, `tint`, `colorMatrix`, `fillOverlay`).
  final bool hasPostEffects;

  /// Whether any node/paint uses blend modes beyond `{srcOver, multiply, screen, plus}`.
  final bool hasAdvancedBlends;

  /// Whether any track animates `AnimatedProperty.timeRemap`.
  final bool hasTimeRemap;

  /// Whether any track animates `roundCorners` radius or `repeater` copies.
  final bool hasAnimatedRoundOrRepeater;

  /// Whether any node/paint uses an advanced blend mode unsupported by Flutter
  /// GPU (nested inside an offscreen layer, clipped by a mask/precomp, paired
  /// with a matte/post-effect, applied to an opaque group/image, or a non-W3C
  /// Porter-Duff mode outside `{srcOver, multiply, screen, plus}`).
  final bool hasUnsupportedGpuBlends;

  /// Whether the document contains 2D skeletal skin bindings (`doc.skins`).
  final bool hasSkins;

  /// Whether any geometry uses deformable UV meshes (`GeometryKind.uvMesh`).
  final bool hasUvMesh;

  /// Whether any node uses exclusive-child switching (`NodeKind.solo`).
  final bool hasSolo;

  /// Whether any node is a skeletal bone (`NodeKind.bone`).
  final bool hasBones;

  /// Whether the document defines ViewModel schemas (`doc.viewModels`).
  final bool hasViewModels;

  /// Whether the document declares live data bindings (`doc.dataBindings`).
  final bool hasDataBindings;

  /// Whether the document declares dynamic artboard lists (`doc.artboardLists`).
  final bool hasArtboardLists;

  /// Whether the document declares ViewModel transition conditions
  /// (`doc.vmTransitionConditions`).
  final bool hasVmTransitionConditions;

  /// Whether the document declares ViewModel listener actions
  /// (`doc.vmListenerActions`).
  final bool hasVmListenerActions;

  /// Whether the document declares live nested state machines
  /// (`doc.nestedStateMachines`).
  final bool hasNestedStateMachines;

  /// Whether the document declares live FollowPath constraints
  /// (`doc.followPaths`).
  final bool hasFollowPaths;

  /// Whether the document declares live IK/Distance/Joystick/Transform
  /// constraints (`doc.liveConstraints`).
  final bool hasLiveConstraints;

  /// Fraction of shapes that are analytic primitives (`[0, 1]`).
  double get analyticShapeRatio =>
      shapeCount > 0 ? analyticShapeCount / shapeCount : 0.0;

  /// Fraction of shapes inside static subtrees (`[0, 1]`).
  double get staticSubtreeRatio =>
      shapeCount > 0 ? staticShapeCount / shapeCount : 0.0;
}

/// Analytical cost estimate for one candidate backend.
final class BackendCostEstimate {
  /// Creates a [BackendCostEstimate].
  const BackendCostEstimate({
    required this.coldStartMs,
    required this.cpuUsPerFrame,
    required this.gpuUsPerFrame,
    required this.estimatedBytes,
    required this.totalScore,
  });

  /// Estimated cold-start pipeline/decode latency in milliseconds.
  final double coldStartMs;

  /// Estimated per-frame UI-thread CPU cost in microseconds.
  final double cpuUsPerFrame;

  /// Estimated per-frame raster/GPU cost in microseconds.
  final double gpuUsPerFrame;

  /// Estimated compiled asset size in bytes.
  final int estimatedBytes;

  /// Weighted scalar cost score (lower is better).
  final double totalScore;
}

/// Result produced by [BackendSelector.select].
final class BackendSelectionResult {
  /// Creates a [BackendSelectionResult].
  const BackendSelectionResult({
    required this.selected,
    required this.metrics,
    required this.eligible,
    required this.disqualifiedReasons,
    required this.estimates,
    required this.rationale,
  });

  /// Recommended compilation target (`vanim`, `glslShader`, or `flutterGpu`).
  final OutputFormat selected;

  /// Extracted static IR metrics.
  final IrMetrics metrics;

  /// Subset of backends passing all Stage 1 fidelity gates (always includes `vanim`).
  final Set<OutputFormat> eligible;

  /// Map of disqualified backends to their exact Stage 1 reasons.
  final Map<OutputFormat, List<String>> disqualifiedReasons;

  /// Analytical cost estimates for all eligible backends.
  final Map<OutputFormat, BackendCostEstimate> estimates;

  /// Human-readable summary explaining why [selected] won.
  final String rationale;
}

/// Static IR analyzer that automatically selects the optimal backend
/// (`VANIM`, `GLSL`, or `Flutter GPU`) for any [IrDocument] and [SelectionContext].
final class BackendSelector {
  /// Creates a [BackendSelector].
  const BackendSelector();

  static const Set<CodecBlendMode> _kBasicGpuBlends = <CodecBlendMode>{
    CodecBlendMode.srcOver,
    CodecBlendMode.multiply,
    CodecBlendMode.screen,
    CodecBlendMode.plus,
  };

  static bool _isProgrammableW3cBlend(CodecBlendMode mode) =>
      mode.index >= CodecBlendMode.overlay.index &&
      mode.index <= CodecBlendMode.luminosity.index;

  static bool _isPostEffectKind(EffectKind kind) =>
      kind == EffectKind.gaussianBlur ||
      kind == EffectKind.dropShadow ||
      kind == EffectKind.tint ||
      kind == EffectKind.colorMatrix ||
      kind == EffectKind.fillOverlay;

  /// Runs Stage 1 (hard gates), Stage 2 (`IrMetrics`), and Stage 3 (cost model)
  /// to select the best [OutputFormat] for [doc] under [context].
  BackendSelectionResult select(
    IrDocument doc, {
    SelectionContext context = const SelectionContext(),
  }) {
    final IrMetrics m = extractMetrics(doc);

    // Stage 1: Deterministic Hard-Disqualification & Fidelity Gates
    final Map<OutputFormat, List<String>> disq = <OutputFormat, List<String>>{
      OutputFormat.glslShader: <String>[],
      OutputFormat.flutterGpu: <String>[],
    };

    if (m.hasStateMachines) {
      disq[OutputFormat.glslShader]!.add(
        'Interactive StateMachine not supported in standalone GLSL shader',
      );
    }
    if (m.hasPointerListeners) {
      if (!m.hasStateMachines) {
        disq[OutputFormat.glslShader]!.add(
          'Pointer hit-test listeners are unsupported in standalone GLSL shader',
        );
      }
      disq[OutputFormat.flutterGpu]!.add(
        'Pointer hit-test listeners require VANIM runtime',
      );
    }
    if (m.hasText) {
      disq[OutputFormat.glslShader]!.add(
        'NodeKind.text requires OS font shaping (VANIM only)',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'NodeKind.text requires OS font shaping (VANIM only)',
      );
    }
    if (m.hasImages) {
      disq[OutputFormat.glslShader]!.add(
        'Embedded raster images are unsupported in standalone GLSL shader',
      );
    }
    if (m.hasTrackMattes) {
      disq[OutputFormat.glslShader]!.add(
        'Track mattes require offscreen render targets (unsupported in single-pass GLSL)',
      );
    }
    if (m.hasPostEffects) {
      disq[OutputFormat.glslShader]!.add(
        'Post-processing effects (blur/shadow/tint/colorMatrix) unsupported in single-pass GLSL',
      );
    }
    if (m.hasUnsupportedGpuBlends) {
      disq[OutputFormat.flutterGpu]!.add(
        'Nested, clipped, or non-W3C advanced blend modes are unsupported by Flutter GPU',
      );
    }
    if (m.hasTimeRemap) {
      disq[OutputFormat.glslShader]!.add(
        'Dynamic precomp timeRemap unsupported in standalone GLSL shader',
      );
    }
    if (m.hasAnimatedRoundOrRepeater) {
      disq[OutputFormat.glslShader]!.add(
        'Animated roundCorners or repeater.copies unsupported in static GLSL unrolling',
      );
    }
    if (m.hasSkins) {
      disq[OutputFormat.glslShader]!.add(
        'Skeletal skinning (doc.skins) is unsupported in standalone GLSL shader',
      );
    }
    if (m.hasUvMesh) {
      disq[OutputFormat.glslShader]!.add(
        'Deformable UV meshes (GeometryKind.uvMesh) are unsupported in standalone GLSL shader',
      );
    }
    if (m.hasSolo) {
      disq[OutputFormat.glslShader]!.add(
        'Exclusive-child switching (NodeKind.solo) is unsupported in standalone GLSL shader',
      );
    }
    if (m.hasBones) {
      disq[OutputFormat.glslShader]!.add(
        'Skeletal bone nodes (NodeKind.bone) are unsupported in standalone GLSL shader',
      );
    }
    if (m.hasViewModels) {
      disq[OutputFormat.glslShader]!.add(
        'ViewModels (doc.viewModels) are unsupported in standalone GLSL shader',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'ViewModels (doc.viewModels) require VANIM runtime',
      );
    }
    if (m.hasDataBindings) {
      disq[OutputFormat.glslShader]!.add(
        'Live data bindings (doc.dataBindings) are unsupported in standalone GLSL shader',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'Live data bindings (doc.dataBindings) require VANIM runtime',
      );
    }
    if (m.hasArtboardLists) {
      disq[OutputFormat.glslShader]!.add(
        'Dynamic artboard lists (doc.artboardLists) are unsupported in standalone GLSL shader',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'Dynamic artboard lists (doc.artboardLists) require VANIM runtime',
      );
    }
    if (m.hasVmTransitionConditions) {
      disq[OutputFormat.glslShader]!.add(
        'ViewModel transition conditions are unsupported in standalone GLSL shader',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'ViewModel transition conditions require VANIM runtime',
      );
    }
    if (m.hasVmListenerActions) {
      disq[OutputFormat.glslShader]!.add(
        'ViewModel listener actions are unsupported in standalone GLSL shader',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'ViewModel listener actions require VANIM runtime',
      );
    }
    if (m.hasNestedStateMachines) {
      disq[OutputFormat.glslShader]!.add(
        'Nested state machines (doc.nestedStateMachines) are unsupported in standalone GLSL shader',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'Nested state machines (doc.nestedStateMachines) require VANIM runtime',
      );
    }
    if (m.hasFollowPaths) {
      disq[OutputFormat.glslShader]!.add(
        'Live FollowPath constraints (doc.followPaths) are unsupported in standalone GLSL shader',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'Live FollowPath constraints (doc.followPaths) require VANIM runtime',
      );
    }
    if (m.hasLiveConstraints) {
      disq[OutputFormat.glslShader]!.add(
        'Live constraints (doc.liveConstraints) are unsupported in standalone GLSL shader',
      );
      disq[OutputFormat.flutterGpu]!.add(
        'Live constraints (doc.liveConstraints) require VANIM runtime',
      );
    }
    if (m.shapeCount > 96 || m.estimatedSegments > 1500 || m.morphVerts > 512) {
      disq[OutputFormat.glslShader]!.add(
        'Complexity exceeds practical GLSL shader budget '
        '(shapes=${m.shapeCount}, segs=${m.estimatedSegments}, morphVerts=${m.morphVerts})',
      );
    }
    if (context.platform == TargetPlatformCapability.skiaOrWeb) {
      disq[OutputFormat.flutterGpu]!.add(
        'Target platform lacks Impeller Flutter GPU compute support',
      );
    }

    // Remove empty entries
    disq.removeWhere((OutputFormat _, List<String> reasons) => reasons.isEmpty);

    final Set<OutputFormat> eligible = <OutputFormat>{
      OutputFormat.vanim,
      if (!disq.containsKey(OutputFormat.glslShader)) OutputFormat.glslShader,
      if (!disq.containsKey(OutputFormat.flutterGpu)) OutputFormat.flutterGpu,
    };

    // Stage 3: Analytical Cost Model & Scoring
    final Map<OutputFormat, BackendCostEstimate> estimates =
        <OutputFormat, BackendCostEstimate>{};
    for (final OutputFormat fmt in eligible) {
      estimates[fmt] = _estimateCost(fmt, m, context);
    }

    OutputFormat best = OutputFormat.vanim;
    double bestScore = estimates[OutputFormat.vanim]!.totalScore;
    for (final MapEntry<OutputFormat, BackendCostEstimate> e
        in estimates.entries) {
      if (e.value.totalScore < bestScore) {
        bestScore = e.value.totalScore;
        best = e.key;
      }
    }

    final BackendCostEstimate win = estimates[best]!;
    final String rationale =
        'Selected ${best.name} (score=${win.totalScore.toStringAsFixed(1)}, '
        'cpu=${win.cpuUsPerFrame.toStringAsFixed(0)}us, '
        'gpu=${win.gpuUsPerFrame.toStringAsFixed(0)}us, '
        'cold=${win.coldStartMs.toStringAsFixed(0)}ms, '
        'size~${(win.estimatedBytes / 1024).toStringAsFixed(1)}KB; '
        'eligible=${eligible.map((OutputFormat f) => f.name).join(",")})';

    return BackendSelectionResult(
      selected: best,
      metrics: m,
      eligible: eligible,
      disqualifiedReasons: disq,
      estimates: estimates,
      rationale: rationale,
    );
  }

  /// Stage 2: Extracts static [IrMetrics] from [doc] in `O(N)` time.
  IrMetrics extractMetrics(IrDocument doc) {
    final Set<(int, int)> animatedNodes = <(int, int)>{};
    final Set<(int, int)> animatedOpacityNodes = <(int, int)>{};
    final Set<int> animatedPaints = <int>{};
    final Set<int> animatedGeoms = <int>{};
    final Set<int> animatedEffects = <int>{};
    bool hasTimeRemap = false;
    bool hasAnimatedRoundOrRepeater = false;
    int trackCount = 0;
    int keyframeCount = 0;

    for (final IrAnimation clip in doc.animations) {
      for (final IrTrack tr in clip.tracks) {
        trackCount++;
        keyframeCount += tr.keyframes.length;
        if (tr.property == AnimatedProperty.timeRemap) hasTimeRemap = true;
        if (tr.property == AnimatedProperty.roundRadius ||
            tr.property == AnimatedProperty.repeaterCopies) {
          hasAnimatedRoundOrRepeater = true;
        }
        switch (tr.targetKind) {
          case TrackTargetKind.node:
            final (int, int) key = (tr.compositionIndex, tr.targetId);
            animatedNodes.add(key);
            if (tr.property == AnimatedProperty.opacity) {
              animatedOpacityNodes.add(key);
            }
          case TrackTargetKind.paint:
            animatedPaints.add(tr.targetId);
          case TrackTargetKind.geometry:
            animatedGeoms.add(tr.targetId);
          case TrackTargetKind.effect:
            animatedEffects.add(tr.targetId);
          case TrackTargetKind.shader:
          case TrackTargetKind.nestedInput:
          case TrackTargetKind.viewModelProperty:
          case TrackTargetKind.textRun:
          case TrackTargetKind.liveConstraint:
          case TrackTargetKind.liveFlex:
            break;
        }
      }
    }

    int nodeCount = 0;
    int shapeCount = 0;
    int analyticShapeCount = 0;
    int estimatedSegments = 0;
    int morphCount = 0;
    int morphVerts = 0;
    int staticShapeCount = 0;
    int clipMaskCount = 0;
    int estimatedSaveLayers = 0;
    int estimatedVgpuStencils = 0;
    int estimatedVgpuCmds = 0;

    bool hasText = false;
    bool hasImages = doc.images.isNotEmpty;
    bool hasTrackMattes = false;
    bool hasPostEffects = false;
    bool hasAdvancedBlends = false;
    bool hasUnsupportedGpuBlends = false;
    bool hasUvMesh = false;
    bool hasSolo = false;
    bool hasBones = false;

    for (final IrPaint p in doc.paints) {
      if (!_kBasicGpuBlends.contains(p.blendMode)) {
        hasAdvancedBlends = true;
      }
    }

    for (final IrGeometry g in doc.geometries) {
      if (g.kind == GeometryKind.morphPath) {
        morphCount++;
        morphVerts += g.coordinates.length ~/ 2;
      } else if (g.kind == GeometryKind.uvMesh) {
        hasUvMesh = true;
      }
    }

    int staticBatchRuns = 0;
    bool inStaticRun = false;

    final List<Map<int, List<IrNode>>> childrenByComp =
        <Map<int, List<IrNode>>>[];
    final List<List<IrNode>> rootsByComp = <List<IrNode>>[];

    for (int compIdx = 0; compIdx < doc.compositions.length; compIdx++) {
      final IrComposition comp = doc.compositions[compIdx];
      nodeCount += comp.nodes.length;
      final Set<int> compNodeIds = <int>{
        for (final IrNode n in comp.nodes) n.id,
      };
      final Map<int, List<IrNode>> childMap = <int, List<IrNode>>{};
      final List<IrNode> roots = <IrNode>[];
      for (final IrNode n in comp.nodes) {
        if (n.parentId >= 0 && compNodeIds.contains(n.parentId)) {
          (childMap[n.parentId] ??= <IrNode>[]).add(n);
        } else {
          roots.add(n);
        }
      }
      childrenByComp.add(childMap);
      rootsByComp.add(roots);

      for (final IrNode n in comp.nodes) {
        if (!_kBasicGpuBlends.contains(n.blendMode)) {
          hasAdvancedBlends = true;
        }
        if (n.kind == NodeKind.text) hasText = true;
        if (n.kind == NodeKind.solo) hasSolo = true;
        if (n.kind == NodeKind.bone) hasBones = true;
        if (n.kind == NodeKind.image) {
          hasImages = true;
          inStaticRun = false;
          estimatedVgpuCmds++;
        }
        if (n.matteMode != MatteMode.none) {
          hasTrackMattes = true;
          estimatedSaveLayers += 2;
          estimatedVgpuCmds += 3;
          inStaticRun = false;
        }
        if (n.masks.isNotEmpty) {
          clipMaskCount += n.masks.length;
          estimatedVgpuCmds += n.masks.length * 2;
          inStaticRun = false;
        }
        bool nodeHasTrim = false;
        for (final int fxId in n.effectIds) {
          if (fxId < 0 || fxId >= doc.effects.length) continue;
          final EffectKind k = doc.effects[fxId].kind;
          if (k == EffectKind.trimPath) nodeHasTrim = true;
          if (_isPostEffectKind(k)) {
            hasPostEffects = true;
            estimatedSaveLayers++;
            estimatedVgpuCmds += 2;
            inStaticRun = false;
          }
        }
        final bool nodeAnimated = animatedNodes.contains((compIdx, n.id));
        if (n.kind == NodeKind.group &&
            (childMap[n.id]?.length ?? 0) > 1 &&
            (n.opacity < 0.999 || nodeAnimated)) {
          estimatedSaveLayers++;
        }

        if (n.kind == NodeKind.shape) {
          shapeCount++;
          final bool nodeStatic = n.isStaticSubtree ||
              (!nodeAnimated &&
                  n.masks.isEmpty &&
                  n.matteMode == MatteMode.none &&
                  !n.geometryIds.any(animatedGeoms.contains) &&
                  !n.paintIds.any(animatedPaints.contains) &&
                  !n.effectIds.any(animatedEffects.contains));
          if (nodeStatic) staticShapeCount++;

          bool shapeHasMorph = false;
          bool shapeAllAnalytic = n.geometryIds.isNotEmpty && !nodeHasTrim;
          int shapeVerbs = 0;
          for (final int gid in n.geometryIds) {
            if (gid < 0 || gid >= doc.geometries.length) continue;
            final IrGeometry g = doc.geometries[gid];
            if (g.kind == GeometryKind.morphPath) {
              shapeHasMorph = true;
              shapeAllAnalytic = false;
              estimatedSegments += math.max(8, g.verbs.length * 4);
            } else if (g.kind == GeometryKind.uvMesh) {
              shapeAllAnalytic = false;
              hasUvMesh = true;
            } else if (g.kind == GeometryKind.staticPath) {
              shapeAllAnalytic = false;
              shapeVerbs += g.verbs.length;
              for (final int v in g.verbs) {
                if (v == PathVerb.lineTo) {
                  estimatedSegments += 1;
                } else if (v == PathVerb.quadTo) {
                  estimatedSegments += 4;
                } else if (v == PathVerb.cubicTo) {
                  estimatedSegments += 6;
                }
              }
            }
          }
          if (shapeAllAnalytic) analyticShapeCount++;

          for (final int pid in n.paintIds) {
            if (pid < 0 || pid >= doc.paints.length) continue;
            final IrPaint p = doc.paints[pid];
            final bool canStaticBatch = nodeStatic &&
                p.shaderId == null &&
                !nodeHasTrim &&
                (p.dashArray == null || p.dashArray!.isEmpty) &&
                !shapeHasMorph &&
                p.blendMode == CodecBlendMode.srcOver;
            if (canStaticBatch) {
              if (!inStaticRun) {
                staticBatchRuns++;
                inStaticRun = true;
              }
            } else {
              inStaticRun = false;
              if (shapeHasMorph ||
                  (p.style == CodecPaintStyle.fill && shapeVerbs > 64)) {
                estimatedVgpuStencils++;
                estimatedVgpuCmds += 2;
              } else {
                estimatedVgpuCmds += 1;
              }
            }
          }
        }
      }
    }
    estimatedVgpuCmds += staticBatchRuns;

    // Tree-walk compositions to distinguish top-level unclipped W3C
    // programmable blends (supported by Flutter GPU blit.frag) from nested,
    // clipped, matte/effect-combined, or non-W3C advanced blends.
    if (hasAdvancedBlends && doc.compositions.isNotEmpty) {
      final Set<int> visitedComps = <int>{};

      void checkBlendSubtree(
        int compIdx,
        IrNode node, {
        required bool inOffscreen,
        required bool inClip,
        required Set<int> activeComps,
        required Set<(int, int)> activeNodes,
      }) {
        final (int, int) nodeKey = (compIdx, node.id);
        if (!activeNodes.add(nodeKey)) return;

        bool nodeHasPostFx = false;
        for (final int fxId in node.effectIds) {
          if (fxId >= 0 &&
              fxId < doc.effects.length &&
              _isPostEffectKind(doc.effects[fxId].kind)) {
            nodeHasPostFx = true;
            break;
          }
        }
        final bool nodeHasMatte = node.matteMode != MatteMode.none;
        final List<IrNode> kids =
            childrenByComp[compIdx][node.id] ?? const <IrNode>[];
        final bool nodeIsGroupOpacityLayer = node.kind == NodeKind.group &&
            kids.length > 1 &&
            (node.opacity < 0.999 || animatedOpacityNodes.contains(nodeKey)) &&
            !nodeHasMatte &&
            !nodeHasPostFx;
        final bool nodeIsClipped = inClip || node.masks.isNotEmpty;

        if (!_kBasicGpuBlends.contains(node.blendMode)) {
          final bool canTopLevelProg =
              _isProgrammableW3cBlend(node.blendMode) &&
                  !inOffscreen &&
                  !nodeIsClipped &&
                  !nodeHasMatte &&
                  !nodeHasPostFx &&
                  (node.kind == NodeKind.shape || nodeIsGroupOpacityLayer);
          if (!canTopLevelProg) {
            hasUnsupportedGpuBlends = true;
          }
        }

        if (node.kind == NodeKind.shape) {
          for (final int pid in node.paintIds) {
            if (pid < 0 || pid >= doc.paints.length) continue;
            final IrPaint p = doc.paints[pid];
            final CodecBlendMode effBlend =
                node.blendMode != CodecBlendMode.srcOver
                    ? node.blendMode
                    : p.blendMode;
            if (!_kBasicGpuBlends.contains(effBlend)) {
              final bool canTopLevelProg = _isProgrammableW3cBlend(effBlend) &&
                  !inOffscreen &&
                  !nodeIsClipped &&
                  !nodeHasMatte &&
                  !nodeHasPostFx;
              if (!canTopLevelProg) {
                hasUnsupportedGpuBlends = true;
              }
            }
          }
        }

        final bool childInOffscreen = inOffscreen ||
            nodeHasMatte ||
            nodeHasPostFx ||
            nodeIsGroupOpacityLayer ||
            _isProgrammableW3cBlend(node.blendMode);
        final bool childInClip = nodeIsClipped;

        if (node.kind == NodeKind.precomp && node.precompIndex != null) {
          final int targetCompIdx = node.precompIndex!;
          if (targetCompIdx >= 0 &&
              targetCompIdx < doc.compositions.length &&
              activeComps.add(targetCompIdx)) {
            visitedComps.add(targetCompIdx);
            final bool precompClip =
                childInClip || doc.compositions[targetCompIdx].clipToBounds;
            for (final IrNode root in rootsByComp[targetCompIdx]) {
              checkBlendSubtree(
                targetCompIdx,
                root,
                inOffscreen: childInOffscreen,
                inClip: precompClip,
                activeComps: activeComps,
                activeNodes: activeNodes,
              );
            }
            activeComps.remove(targetCompIdx);
          }
        }

        for (final IrNode kid in kids) {
          checkBlendSubtree(
            compIdx,
            kid,
            inOffscreen: childInOffscreen,
            inClip: childInClip,
            activeComps: activeComps,
            activeNodes: activeNodes,
          );
        }

        activeNodes.remove(nodeKey);
      }

      final int defaultCompIdx =
          doc.defaultCompositionIndex.clamp(0, doc.compositions.length - 1);
      final List<int> rootOrder = <int>[
        defaultCompIdx,
        for (int ci = 0; ci < doc.compositions.length; ci++)
          if (ci != defaultCompIdx) ci,
      ];
      for (final int compIdx in rootOrder) {
        if (visitedComps.contains(compIdx)) continue;
        visitedComps.add(compIdx);
        final Set<int> activeComps = <int>{compIdx};
        final Set<(int, int)> activeNodes = <(int, int)>{};
        for (final IrNode root in rootsByComp[compIdx]) {
          checkBlendSubtree(
            compIdx,
            root,
            inOffscreen: false,
            inClip: false,
            activeComps: activeComps,
            activeNodes: activeNodes,
          );
        }
      }
    }

    int imageBytes = 0;
    for (final IrImageAsset img in doc.images) {
      imageBytes += img.bytes.length;
    }

    final bool hasPointerListeners = doc.stateMachines.any(
          (IrStateMachine sm) => sm.listeners.isNotEmpty,
        ) ||
        doc.vmListenerActions.any(
          (IrVmListenerAction a) =>
              a.triggerKind == VmActionTriggerKind.pointer,
        );

    return IrMetrics(
      nodeCount: nodeCount,
      shapeCount: shapeCount,
      analyticShapeCount: analyticShapeCount,
      estimatedSegments: estimatedSegments,
      morphCount: morphCount,
      morphVerts: morphVerts,
      trackCount: trackCount,
      keyframeCount: keyframeCount,
      estimatedVgpuCmds: math.max(1, estimatedVgpuCmds),
      estimatedVgpuStencils: estimatedVgpuStencils,
      estimatedSaveLayers: estimatedSaveLayers,
      staticShapeCount: staticShapeCount,
      imageCount: doc.images.length,
      imageBytes: imageBytes,
      clipMaskCount: clipMaskCount,
      hasStateMachines: doc.stateMachines.isNotEmpty,
      hasPointerListeners: hasPointerListeners,
      hasText: hasText,
      hasImages: hasImages,
      hasTrackMattes: hasTrackMattes,
      hasPostEffects: hasPostEffects,
      hasAdvancedBlends: hasAdvancedBlends,
      hasTimeRemap: hasTimeRemap,
      hasAnimatedRoundOrRepeater: hasAnimatedRoundOrRepeater,
      hasUnsupportedGpuBlends: hasUnsupportedGpuBlends,
      hasSkins: doc.skins.isNotEmpty,
      hasUvMesh: hasUvMesh,
      hasSolo: hasSolo,
      hasBones: hasBones,
      hasViewModels: doc.viewModels.isNotEmpty,
      hasDataBindings: doc.dataBindings.isNotEmpty,
      hasArtboardLists: doc.artboardLists.isNotEmpty,
      hasVmTransitionConditions: doc.vmTransitionConditions.isNotEmpty,
      hasVmListenerActions: doc.vmListenerActions.isNotEmpty,
      hasNestedStateMachines: doc.nestedStateMachines.isNotEmpty,
      hasFollowPaths: doc.followPaths.isNotEmpty,
      hasLiveConstraints:
          doc.liveConstraints.isNotEmpty || doc.liveFlexNodes.isNotEmpty,
    );
  }

  /// Stage 3: Empirical per-frame CPU/GPU, cold-start, and bundle-size cost model
  /// calibrated from macOS (Impeller Metal) and Android `mokey` (Mali-G52 Vulkan)
  /// benchmarks in `TASK_3.md`–`TASK_5.md`.
  BackendCostEstimate _estimateCost(
    OutputFormat fmt,
    IrMetrics m,
    SelectionContext ctx,
  ) {
    final int k = math.max(1, ctx.concurrentInstances);
    final bool isDesktop = ctx.deviceTier == DeviceTier.desktopMetal;
    final bool isMobile = ctx.deviceTier == DeviceTier.mobileMidLow;
    final double pxScale = ctx.renderedPixels / (512.0 * 512.0);

    // Priority weights (lower totalScore wins; coldMs normalized by /200ms)
    final (double wFrame, double wCold, double wSize) = switch (ctx.priority) {
      SelectionPriority.maxFps => (1.0, 0.01, 0.01),
      SelectionPriority.minColdStart => (0.30, 8.0, 0.15),
      SelectionPriority.minBundleSize => (0.30, 0.2, 2.5),
      SelectionPriority.balanced => (1.0, isMobile ? 0.80 : 0.15, 0.05),
    };

    switch (fmt) {
      case OutputFormat.vanim:
        final int dynNodes = math.max(
            1, (m.nodeCount * (1.0 - m.staticSubtreeRatio * 0.85)).round());
        final int staticPics = m.staticShapeCount >= 2 ? 1 : 0;
        final double cEval = isDesktop ? 0.55 : 3.2;
        final double cNode = isDesktop ? 0.45 : 2.8;
        final double cMorph = isDesktop ? 0.15 : 0.9;
        final double cPic = isDesktop ? 15.0 : 90.0;
        final double cpuUs = k *
            ((isDesktop ? 28.0 : 95.0) +
                cEval * m.trackCount +
                cNode * dynNodes +
                cMorph * m.morphVerts +
                cPic * staticPics);
        final double cDraw = isDesktop ? 8.0 : 28.0;
        final double cLayer = isDesktop ? 25.0 : 148.0;
        final double dynFrac = 1.0 - m.staticSubtreeRatio;
        final double cSegTess = isDesktop ? 0.30 : 1.4;
        final double gpuUs = (isDesktop ? 130.0 : 380.0) +
            k *
                (cDraw * math.max(1, m.shapeCount - m.staticShapeCount) +
                    cSegTess * m.estimatedSegments * dynFrac +
                    cLayer * m.estimatedSaveLayers +
                    (m.staticShapeCount > 0
                        ? (isDesktop ? 40.0 : 250.0)
                        : 0.0));
        final double coldMs =
            1.0 + m.nodeCount * 0.01 + m.imageBytes / 200000.0;
        final int estBytes = 512 +
            m.nodeCount * 28 +
            m.keyframeCount * 10 +
            m.estimatedSegments * 6 +
            m.imageBytes;
        final double frameUs =
            math.max(cpuUs, gpuUs) + 0.35 * math.min(cpuUs, gpuUs);
        final double score = wFrame * (frameUs / 100.0) +
            wCold * (coldMs / 200.0) +
            wSize * (estBytes / 4096.0);
        return BackendCostEstimate(
          coldStartMs: coldMs,
          cpuUsPerFrame: cpuUs,
          gpuUsPerFrame: gpuUs,
          estimatedBytes: estBytes,
          totalScore: score,
        );

      case OutputFormat.glslShader:
        final double cpuUs = k * (isDesktop ? 18.0 : 40.0);
        final double cAnalytic = isDesktop ? 8.0 : 38.0;
        final double cSeg = isDesktop ? 4.8 : 28.0;
        final double tileCull = m.estimatedSegments > 64 ? 4.5 : 1.0;
        final double gpuUs = k *
            math.max(0.25, pxScale) *
            (cAnalytic * m.analyticShapeCount +
                cSeg * (m.estimatedSegments / tileCull) +
                (isDesktop ? 55.0 : 160.0));
        // Mobile Mali Vulkan PSO compilation scales nonlinearly with segment loops
        final double coldMs = isDesktop
            ? (15.0 + m.estimatedSegments * 0.15)
            : (60.0 + m.estimatedSegments * 6.5 + m.shapeCount * 8.0);
        final int estBytes = 6000 +
            m.shapeCount * 420 +
            m.estimatedSegments * 48 +
            m.keyframeCount * 36;
        final double frameUs =
            math.max(cpuUs, gpuUs) + 0.35 * math.min(cpuUs, gpuUs);
        final double score = wFrame * (frameUs / 100.0) +
            wCold * (coldMs / 200.0) +
            wSize * (estBytes / 4096.0);
        return BackendCostEstimate(
          coldStartMs: coldMs,
          cpuUsPerFrame: cpuUs,
          gpuUsPerFrame: gpuUs,
          estimatedBytes: estBytes,
          totalScore: score,
        );

      case OutputFormat.flutterGpu:
        final double cPass = isDesktop ? 120.0 : 650.0;
        final double cFfi = isDesktop ? 5.5 : 54.0;
        final double cpuUs = k * (cPass + cFfi * m.estimatedVgpuCmds);
        final double gpuUs = (isDesktop ? 140.0 : 900.0) +
            k *
                ((isDesktop ? 4.5 : 42.0) * m.estimatedVgpuCmds +
                    (isDesktop ? 6.0 : 65.0) * m.estimatedVgpuStencils +
                    (isDesktop ? 0.4 : 2.5) * m.trackCount +
                    (m.hasImages ? (isDesktop ? 80.0 : 450.0) : 0.0));
        // Shared one-time Compute PSO compilation amortized to ~5ms if app already uses VGPU
        final double coldMs = ctx.isAppUsingFlutterGpu
            ? (3.0 + m.estimatedSegments * 0.02)
            : (isDesktop ? 35.0 : 1230.0);
        final int estBytes = 1500 +
            m.nodeCount * 160 +
            m.estimatedSegments * 32 +
            m.keyframeCount * 24 +
            m.imageBytes;
        // Penalize VGPU slightly for high-res raster images (no mipmaps yet)
        final double mipPenalty = m.hasImages ? (isDesktop ? 8.0 : 18.0) : 0.0;
        final double frameUs =
            math.max(cpuUs, gpuUs) + 0.35 * math.min(cpuUs, gpuUs);
        final double score = wFrame * (frameUs / 100.0) +
            wCold * (coldMs / 200.0) +
            wSize * (estBytes / 4096.0) +
            mipPenalty;
        return BackendCostEstimate(
          coldStartMs: coldMs,
          cpuUsPerFrame: cpuUs,
          gpuUsPerFrame: gpuUs,
          estimatedBytes: estBytes,
          totalScore: score,
        );
    }
  }
}
