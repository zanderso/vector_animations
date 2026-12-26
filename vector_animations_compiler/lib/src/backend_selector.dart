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
    this.skinVerts = 0,
    this.hasCustomGlslShader = false,
    this.hasRadialFocalRadius = false,
    this.hasOverlongAnimatedDash = false,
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

  /// Total vertex count across skeletal skin bindings (`doc.skins`).
  final int skinVerts;

  /// Whether any shader uses `ShaderKind.customGlsl` (unsupported in standalone
  /// GLSL and Flutter GPU).
  final bool hasCustomGlslShader;

  /// Whether any `ShaderKind.radialGradient` declares a non-zero focal radius
  /// (`focalRadius.abs() > 1e-4`), unsupported in standalone GLSL and Flutter
  /// GPU (point-focal offsets with `focalRadius == 0` are supported by both).
  final bool hasRadialFocalRadius;

  /// Whether any animated `dashArray` track has a keyframe exceeding 8
  /// normalized entries (4 `[dash, gap]` pairs), which is truncated in
  /// standalone GLSL.
  final bool hasOverlongAnimatedDash;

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

    final List<(bool, OutputFormat, String)> rules =
        <(bool, OutputFormat, String)>[
      (
        m.hasStateMachines,
        OutputFormat.glslShader,
        'Interactive StateMachine not supported in standalone GLSL shader',
      ),
      (
        m.hasPointerListeners && !m.hasStateMachines,
        OutputFormat.glslShader,
        'Pointer hit-test listeners are unsupported in standalone GLSL shader',
      ),
      (
        m.hasPointerListeners,
        OutputFormat.flutterGpu,
        'Pointer hit-test listeners require VANIM runtime',
      ),
      (
        m.hasText,
        OutputFormat.glslShader,
        'NodeKind.text requires OS font shaping (VANIM only)',
      ),
      (
        m.hasText,
        OutputFormat.flutterGpu,
        'NodeKind.text requires OS font shaping (VANIM only)',
      ),
      (
        m.hasImages,
        OutputFormat.glslShader,
        'Embedded raster images are unsupported in standalone GLSL shader',
      ),
      (
        m.hasTrackMattes,
        OutputFormat.glslShader,
        'Track mattes require offscreen render targets (unsupported in single-pass GLSL)',
      ),
      (
        m.hasPostEffects,
        OutputFormat.glslShader,
        'Post-processing effects (blur/shadow/tint/colorMatrix) unsupported in single-pass GLSL',
      ),
      (
        m.hasUnsupportedGpuBlends,
        OutputFormat.flutterGpu,
        'Nested, clipped, or non-W3C advanced blend modes are unsupported by Flutter GPU',
      ),
      (
        m.hasTimeRemap,
        OutputFormat.glslShader,
        'Dynamic precomp timeRemap unsupported in standalone GLSL shader',
      ),
      (
        m.hasAnimatedRoundOrRepeater,
        OutputFormat.glslShader,
        'Animated roundCorners or repeater.copies unsupported in static GLSL unrolling',
      ),
      (
        m.hasSkins,
        OutputFormat.glslShader,
        'Skeletal skinning (doc.skins) is unsupported in standalone GLSL shader',
      ),
      (
        m.hasUvMesh,
        OutputFormat.glslShader,
        'Deformable UV meshes (GeometryKind.uvMesh) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasSolo,
        OutputFormat.glslShader,
        'Exclusive-child switching (NodeKind.solo) is unsupported in standalone GLSL shader',
      ),
      (
        m.hasBones,
        OutputFormat.glslShader,
        'Skeletal bone nodes (NodeKind.bone) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasViewModels,
        OutputFormat.glslShader,
        'ViewModels (doc.viewModels) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasViewModels,
        OutputFormat.flutterGpu,
        'ViewModels (doc.viewModels) require VANIM runtime',
      ),
      (
        m.hasDataBindings,
        OutputFormat.glslShader,
        'Live data bindings (doc.dataBindings) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasDataBindings,
        OutputFormat.flutterGpu,
        'Live data bindings (doc.dataBindings) require VANIM runtime',
      ),
      (
        m.hasArtboardLists,
        OutputFormat.glslShader,
        'Dynamic artboard lists (doc.artboardLists) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasArtboardLists,
        OutputFormat.flutterGpu,
        'Dynamic artboard lists (doc.artboardLists) require VANIM runtime',
      ),
      (
        m.hasVmTransitionConditions,
        OutputFormat.glslShader,
        'ViewModel transition conditions are unsupported in standalone GLSL shader',
      ),
      (
        m.hasVmTransitionConditions,
        OutputFormat.flutterGpu,
        'ViewModel transition conditions require VANIM runtime',
      ),
      (
        m.hasVmListenerActions,
        OutputFormat.glslShader,
        'ViewModel listener actions are unsupported in standalone GLSL shader',
      ),
      (
        m.hasVmListenerActions,
        OutputFormat.flutterGpu,
        'ViewModel listener actions require VANIM runtime',
      ),
      (
        m.hasNestedStateMachines,
        OutputFormat.glslShader,
        'Nested state machines (doc.nestedStateMachines) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasNestedStateMachines,
        OutputFormat.flutterGpu,
        'Nested state machines (doc.nestedStateMachines) require VANIM runtime',
      ),
      (
        m.hasFollowPaths,
        OutputFormat.glslShader,
        'Live FollowPath constraints (doc.followPaths) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasFollowPaths,
        OutputFormat.flutterGpu,
        'Live FollowPath constraints (doc.followPaths) require VANIM runtime',
      ),
      (
        m.hasLiveConstraints,
        OutputFormat.glslShader,
        'Live constraints (doc.liveConstraints) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasLiveConstraints,
        OutputFormat.flutterGpu,
        'Live constraints (doc.liveConstraints) require VANIM runtime',
      ),
      (
        m.hasCustomGlslShader,
        OutputFormat.glslShader,
        'Custom GLSL shaders (ShaderKind.customGlsl) are unsupported in standalone GLSL shader',
      ),
      (
        m.hasCustomGlslShader,
        OutputFormat.flutterGpu,
        'Custom GLSL shaders (ShaderKind.customGlsl) are unsupported in Flutter GPU',
      ),
      (
        m.hasRadialFocalRadius,
        OutputFormat.glslShader,
        'Radial gradient focalRadius > 0 is unsupported in standalone GLSL shader',
      ),
      (
        m.hasRadialFocalRadius,
        OutputFormat.flutterGpu,
        'Radial gradient focalRadius > 0 is unsupported in Flutter GPU',
      ),
      (
        m.hasOverlongAnimatedDash,
        OutputFormat.glslShader,
        'Animated dashArray (> 8 normalized entries) is unsupported in standalone GLSL shader',
      ),
      (
        m.shapeCount > 96 || m.estimatedSegments > 1500 || m.morphVerts > 512,
        OutputFormat.glslShader,
        'Complexity exceeds practical GLSL shader budget '
            '(shapes=${m.shapeCount}, segs=${m.estimatedSegments}, morphVerts=${m.morphVerts})',
      ),
      (
        context.platform == TargetPlatformCapability.skiaOrWeb,
        OutputFormat.flutterGpu,
        'Target platform lacks Impeller Flutter GPU compute support',
      ),
    ];
    for (final (bool hit, OutputFormat fmt, String reason) in rules) {
      if (hit) disq[fmt]!.add(reason);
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
    final _TrackMetrics tracks = _scanAnimationTracks(doc.animations);
    final ({int morphCount, int morphVerts, bool hasUvMesh}) geomScan =
        _scanDocumentGeometries(doc.geometries);
    final ({bool hasCustomGlsl, bool hasRadialFocalRadius}) shaderScan =
        _scanDocumentShaders(doc.shaders);
    final ({int skinVerts, Set<int> skinnedGeomIds}) skinScan =
        _collectSkinMetrics(doc.skins);

    final bool paintHasAdvancedBlend =
        doc.paints.any((IrPaint p) => !_kBasicGpuBlends.contains(p.blendMode));
    final _CompositionScan scan =
        _scanCompositions(doc, tracks, skinScan.skinnedGeomIds);
    final bool hasAdvancedBlends =
        paintHasAdvancedBlend || scan.hasAdvancedBlends;
    final bool hasUnsupportedGpuBlends = hasAdvancedBlends &&
        doc.compositions.isNotEmpty &&
        _hasUnsupportedGpuBlends(
          doc,
          scan.trees,
          tracks.animatedOpacityNodes,
        );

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
      nodeCount: scan.nodeCount,
      shapeCount: scan.shapeCount,
      analyticShapeCount: scan.analyticShapeCount,
      estimatedSegments: scan.estimatedSegments,
      morphCount: geomScan.morphCount,
      morphVerts: geomScan.morphVerts,
      trackCount: tracks.trackCount,
      keyframeCount: tracks.keyframeCount,
      estimatedVgpuCmds: math.max(1, scan.estimatedVgpuCmds),
      estimatedVgpuStencils: scan.estimatedVgpuStencils,
      estimatedSaveLayers: scan.estimatedSaveLayers,
      staticShapeCount: scan.staticShapeCount,
      imageCount: doc.images.length,
      imageBytes: imageBytes,
      clipMaskCount: scan.clipMaskCount,
      hasStateMachines: doc.stateMachines.isNotEmpty,
      hasPointerListeners: hasPointerListeners,
      hasText: scan.hasText,
      hasImages: doc.images.isNotEmpty || scan.hasImages,
      hasTrackMattes: scan.hasTrackMattes,
      hasPostEffects: scan.hasPostEffects,
      hasAdvancedBlends: hasAdvancedBlends,
      hasTimeRemap: tracks.hasTimeRemap,
      hasAnimatedRoundOrRepeater: tracks.hasAnimatedRoundOrRepeater,
      hasUnsupportedGpuBlends: hasUnsupportedGpuBlends,
      hasSkins: doc.skins.isNotEmpty,
      hasUvMesh: geomScan.hasUvMesh || scan.hasUvMesh,
      hasSolo: scan.hasSolo,
      hasBones: scan.hasBones,
      hasViewModels: doc.viewModels.isNotEmpty,
      hasDataBindings: doc.dataBindings.isNotEmpty,
      hasArtboardLists: doc.artboardLists.isNotEmpty,
      hasVmTransitionConditions: doc.vmTransitionConditions.isNotEmpty,
      hasVmListenerActions: doc.vmListenerActions.isNotEmpty,
      hasNestedStateMachines: doc.nestedStateMachines.isNotEmpty,
      hasFollowPaths: doc.followPaths.isNotEmpty,
      hasLiveConstraints:
          doc.liveConstraints.isNotEmpty || doc.liveFlexNodes.isNotEmpty,
      skinVerts: skinScan.skinVerts,
      hasCustomGlslShader: shaderScan.hasCustomGlsl,
      hasRadialFocalRadius: shaderScan.hasRadialFocalRadius,
      hasOverlongAnimatedDash: tracks.hasOverlongAnimatedDash,
    );
  }

  /// Stage 3: Empirical per-frame CPU/GPU, cold-start, and bundle-size cost model
  /// calibrated from Apple M1 Max (Impeller Metal) and Android `mokey`
  /// (Helio G85 / Mali-G52 Vulkan) release benchmarks (`PERFORMANCE.md`,
  /// `TASK_3.md`–`TASK_5.md`, `APPLES_TO_APPLES*.md`), incorporating Waves 1–4
  /// runtime and codec upgrades (GLSL zero-rebuild painter & cached
  /// `FragmentProgram`, VGPU native `SkinEval` / `fp16` `morphPoses` /
  /// `rawImageTrailer` / goal-aware `flattenTolerance` / `_GpuAnimationPool`,
  /// and VANIM cached analysis tables & zero-alloc eval/render hot paths).
  BackendCostEstimate _estimateCost(
    OutputFormat fmt,
    IrMetrics m,
    SelectionContext ctx,
  ) {
    final int k = math.max(1, ctx.concurrentInstances);
    final _BackendTierTable tier = switch (ctx.deviceTier) {
      DeviceTier.desktopMetal => _kDesktopTier,
      DeviceTier.mixed => _kMixedTier,
      DeviceTier.mobileMidLow => _kMobileTier,
    };
    final double balancedColdWeight = switch (ctx.deviceTier) {
      DeviceTier.desktopMetal => 0.15,
      DeviceTier.mixed => 0.40,
      DeviceTier.mobileMidLow => 0.80,
    };

    // Priority weights (lower totalScore wins; coldMs normalized by /200ms)
    final (double wFrame, double wCold, double wSize) = switch (ctx.priority) {
      SelectionPriority.maxFps => (1.0, 0.01, 0.01),
      SelectionPriority.minColdStart => (0.30, 8.0, 0.15),
      SelectionPriority.minBundleSize => (0.30, 0.20, 2.5),
      SelectionPriority.balanced => (1.0, balancedColdWeight, 0.05),
    };

    final _RawBackendCost raw = switch (fmt) {
      OutputFormat.vanim => _estimateVanimCost(m, tier.vanim, k),
      OutputFormat.glslShader => _estimateGlslCost(m, tier.glsl, ctx, k),
      OutputFormat.flutterGpu => _estimateVgpuCost(m, tier.vgpu, ctx, k),
    };

    final double frameUs =
        math.max(raw.cpuUs, raw.gpuUs) + 0.35 * math.min(raw.cpuUs, raw.gpuUs);
    final double score = wFrame * (frameUs / 100.0) +
        wCold * (raw.coldMs / 200.0) +
        wSize * (raw.estBytes / 4096.0) +
        raw.extraPenalty;
    return BackendCostEstimate(
      coldStartMs: raw.coldMs,
      cpuUsPerFrame: raw.cpuUs,
      gpuUsPerFrame: raw.gpuUs,
      estimatedBytes: raw.estBytes,
      totalScore: score,
    );
  }
}

final class _RawBackendCost {
  const _RawBackendCost({
    required this.cpuUs,
    required this.gpuUs,
    required this.coldMs,
    required this.estBytes,
    this.extraPenalty = 0.0,
  });

  final double cpuUs;
  final double gpuUs;
  final double coldMs;
  final int estBytes;
  final double extraPenalty;
}

_RawBackendCost _estimateVanimCost(
  IrMetrics m,
  _VanimTierCoeffs c,
  int k,
) {
  final int dynNodes = math.max(
    1,
    (m.nodeCount * (1.0 - m.staticSubtreeRatio * 0.85)).round(),
  );
  final int staticPics = m.staticShapeCount >= 2 ? 1 : 0;
  final double cpuUs = k *
      (c.cpuBase +
          c.eval * m.trackCount +
          c.node * dynNodes +
          c.morph * m.morphVerts +
          c.skin * m.skinVerts +
          c.pic * staticPics);
  final double dynFrac = 1.0 - m.staticSubtreeRatio;
  final double gpuUs = c.gpuBase +
      k *
          (c.draw * math.max(1, m.shapeCount - m.staticShapeCount) +
              c.segTess * m.estimatedSegments * dynFrac +
              c.layer * m.estimatedSaveLayers +
              (m.staticShapeCount > 0 ? c.staticGpu : 0.0));
  final double coldMs =
      c.coldBase + m.nodeCount * c.coldNode + m.imageBytes / c.coldImgDiv;
  final int estBytes = 320 +
      m.nodeCount * 24 +
      m.keyframeCount * 9 +
      m.estimatedSegments * 5 +
      m.skinVerts * 6 +
      m.imageBytes;
  return _RawBackendCost(
    cpuUs: cpuUs,
    gpuUs: gpuUs,
    coldMs: coldMs,
    estBytes: estBytes,
  );
}

_RawBackendCost _estimateGlslCost(
  IrMetrics m,
  _GlslTierCoeffs c,
  SelectionContext ctx,
  int k,
) {
  final double pxScale = ctx.renderedPixels / (512.0 * 512.0);
  // Wave 1 zero-rebuild VectorAnimationShader + cached Paint: O(1) CPU/instance.
  final double cpuUs = k * c.cpu;
  // GlslShaderBackend emits an 8x8 tile grid once passes >= 8 or segments > 64.
  final double tileCull =
      (m.estimatedSegments > 64 || m.shapeCount >= 8) ? 3.2 : 1.0;
  final double gpuUs = k *
      math.max(0.25, pxScale) *
      (c.analytic * m.analyticShapeCount +
          c.seg * (m.estimatedSegments / tileCull) +
          c.gpuBase);
  // Paid once per unique shader (Wave 4 FragmentProgram cache amortizes across K).
  final double coldMs =
      c.coldBase + m.estimatedSegments * c.coldSeg + m.shapeCount * c.coldShape;
  final int baseBytes = 8500 +
      m.shapeCount * 950 +
      m.estimatedSegments * 280 +
      m.keyframeCount * 65;
  final int estBytes = (baseBytes * c.sizeScale).round();
  return _RawBackendCost(
    cpuUs: cpuUs,
    gpuUs: gpuUs,
    coldMs: coldMs,
    estBytes: estBytes,
  );
}

_RawBackendCost _estimateVgpuCost(
  IrMetrics m,
  _VgpuTierCoeffs c,
  SelectionContext ctx,
  int k,
) {
  final double cpuUs = k * (c.pass + c.ffi * m.estimatedVgpuCmds);
  final double imgGpu = m.hasImages ? c.imgGpu : 0.0;
  // Penalize VGPU slightly for raster images (no mipmaps yet; L-ENG-3).
  final double extraPenalty = m.hasImages ? c.mipPenalty : 0.0;
  final double gpuUs = c.gpuBase +
      k *
          (c.cmdGpu * m.estimatedVgpuCmds +
              c.stencilGpu * m.estimatedVgpuStencils +
              c.trackGpu * m.trackCount +
              c.skinGpu * m.skinVerts +
              imgGpu);
  // Shared FlutterGpuPipelineCache + Wave 1 _GpuAnimationPool / parallel decode
  // amortize compute PSO compilation when the app already uses Flutter GPU.
  final double coldMs = ctx.isAppUsingFlutterGpu
      ? (c.warmColdBase +
          m.estimatedSegments * c.warmColdSeg +
          m.morphVerts * 0.002 +
          m.imageBytes / 300000.0)
      : c.coldMs;
  // Wave 2 fp16 morphPoses (2x smaller), native SkinEval (14 B/vert),
  // rawImageTrailer + zlib level 9, and goal-aware flattenTolerance (0.30 in
  // size mode -> ~35% smaller geometry/morph buffers per TASK_3 Exp 3).
  final double geomScale =
      ctx.priority == SelectionPriority.minBundleSize ? 0.65 : 1.0;
  final int geomBytes =
      ((m.estimatedSegments * 22 + m.morphVerts * 24 + m.skinVerts * 14) *
              geomScale)
          .round();
  final int estBytes = 1200 +
      m.nodeCount * 120 +
      m.keyframeCount * 18 +
      geomBytes +
      m.imageBytes;
  return _RawBackendCost(
    cpuUs: cpuUs,
    gpuUs: gpuUs,
    coldMs: coldMs,
    estBytes: estBytes,
    extraPenalty: extraPenalty,
  );
}

final class _VanimTierCoeffs {
  /// Calibrated VANIM CPU/GPU/cold-start coefficients:
  /// - [cpuBase]: fixed per-instance eval/record overhead (post-Wave-1 zero-alloc).
  /// - [eval]: per-track `AnimationEvaluator` CPU cost (µs/track).
  /// - [node]: per dynamic node traversal/record CPU cost (µs/node).
  /// - [morph]: per morph vertex `ui.Path` rebuild CPU cost (µs/vert).
  /// - [skin]: per skinned vertex CPU LBS cost (µs/vert).
  /// - [pic]: cached static-subtree `ui.Picture` replay cost (µs).
  /// - [draw]: per dynamic shape Impeller draw cost (µs/shape).
  /// - [layer]: per non-foldable `Canvas.saveLayer` raster pass (µs/layer).
  /// - [segTess]: per dynamic segment Impeller tessellation cost (µs/seg).
  /// - [gpuBase]: fixed Impeller render-pass floor (µs).
  /// - [staticGpu]: cached static-subtree GPU composite cost (µs).
  /// - [coldBase]/[coldNode]/[coldImgDiv]: parallel decode & load latency (ms).
  const _VanimTierCoeffs(
    this.cpuBase,
    this.eval,
    this.node,
    this.morph,
    this.skin,
    this.pic,
    this.draw,
    this.layer,
    this.segTess,
    this.gpuBase,
    this.staticGpu,
    this.coldBase,
    this.coldNode,
    this.coldImgDiv,
  );

  final double cpuBase,
      eval,
      node,
      morph,
      skin,
      pic,
      draw,
      layer,
      segTess,
      gpuBase,
      staticGpu,
      coldBase,
      coldNode,
      coldImgDiv;
}

final class _GlslTierCoeffs {
  /// Calibrated GLSL Impeller 460 coefficients:
  /// - [cpu]: per-instance UI-thread `CustomPainter` + 4-float uniform + `drawRect`
  ///   cost (µs; post-Wave-1 zero-rebuild painter: 2.1–2.3 µs M1 Max, 13–33 µs mokey).
  /// - [analytic]: per analytic SDF primitive (`rect`/`ellipse`/`polystar`) GPU cost at 512².
  /// - [seg]: per tile-culled polyline segment GPU fragment cost at 512².
  /// - [gpuBase]: fixed fragment-shader draw floor at 512² (µs).
  /// - [coldBase]/[coldSeg]/[coldShape]: first-frame `FragmentProgram` + Metal/Vulkan
  ///   PSO compile cost (ms; ~1.2 ms M1 Max vs 55+ ms Mali Vulkan `PipelineVK::Create`).
  /// - [sizeScale]: compiled IPLR bundle multiplier (`1.0` Metal-only, `1.75` mixed,
  ///   `2.5` Android SPIR-V+GLES per `PERFORMANCE.md`).
  const _GlslTierCoeffs(
    this.cpu,
    this.analytic,
    this.seg,
    this.gpuBase,
    this.coldBase,
    this.coldSeg,
    this.coldShape,
    this.sizeScale,
  );

  final double cpu,
      analytic,
      seg,
      gpuBase,
      coldBase,
      coldSeg,
      coldShape,
      sizeScale;
}

final class _VgpuTierCoeffs {
  /// Calibrated Flutter GPU (`.vgpu`) coefficients:
  /// - [pass]: fixed per-instance `CommandBuffer` + `computePass` + acquire/submit CPU (µs).
  /// - [ffi]: per draw-command Dart↔C++ FFI encode cost (µs/cmd; post-T4-Iter2
  ///   pre-baked `BufferView`/`StencilConfig`: ~1.6 µs M1 Max, ~28 µs mokey).
  /// - [gpuBase]: fixed compute + 4× MSAA resolve + blit GPU floor (µs).
  /// - [cmdGpu]: per draw-command 4× MSAA raster cost (µs/cmd).
  /// - [stencilGpu]: extra cost per 2-pass stencil-cover fill (µs/stencil).
  /// - [trackGpu]: per track GPU compute cost (`node_eval`/`instance_eval`, µs/track).
  /// - [skinGpu]: per skinned vertex GPU compute cost (`skin_eval.comp`, µs/vert).
  /// - [imgGpu]: per-frame raster image texture sampling cost (µs).
  /// - [coldMs]: unshared first-time `FlutterGpuPipelineCache` compute PSO compile (ms).
  /// - [warmColdBase]/[warmColdSeg]: amortized per-asset decode/upload when
  ///   `isAppUsingFlutterGpu` is true (ms; Wave 1 parallel decode + `_GpuAnimationPool`).
  /// - [mipPenalty]: raster aliasing penalty while mipmaps remain unimplemented (`L-ENG-3`).
  const _VgpuTierCoeffs(
    this.pass,
    this.ffi,
    this.gpuBase,
    this.cmdGpu,
    this.stencilGpu,
    this.trackGpu,
    this.skinGpu,
    this.imgGpu,
    this.coldMs,
    this.warmColdBase,
    this.warmColdSeg,
    this.mipPenalty,
  );

  final double pass,
      ffi,
      gpuBase,
      cmdGpu,
      stencilGpu,
      trackGpu,
      skinGpu,
      imgGpu,
      coldMs,
      warmColdBase,
      warmColdSeg,
      mipPenalty;
}

final class _BackendTierTable {
  const _BackendTierTable(this.vanim, this.glsl, this.vgpu);

  final _VanimTierCoeffs vanim;
  final _GlslTierCoeffs glsl;
  final _VgpuTierCoeffs vgpu;
}

// Empirically calibrated tier anchor tables (Waves 1–4):
// - Desktop Metal: Apple M1 Max (`PERFORMANCE.md` §2–§3, `APPLES_TO_APPLES_M1.md`).
// - Mobile Mid/Low: MediaTek Helio G85 / ARM Mali-G52 MC2 Vulkan (`PERFORMANCE.md` §7,
//   `TASK_3.md`, `TASK_4.md`, `APPLES_TO_APPLES.md`).
// - Mixed: weighted fleet blend (`t = 0.42` desktop→mobile) computed via
//   `_lerpTierTable`, keeping every coefficient strictly monotonic across tiers.
const _BackendTierTable _kDesktopTier = _BackendTierTable(
  _VanimTierCoeffs(
    10.0,
    0.45,
    0.35,
    0.14,
    0.18,
    10.0,
    8.5,
    28.0,
    0.32,
    115.0,
    30.0,
    0.20,
    0.003,
    400000.0,
  ),
  _GlslTierCoeffs(3.5, 7.0, 11.5, 48.0, 1.2, 0.02, 0.05, 1.0),
  _VgpuTierCoeffs(
    68.0,
    1.6,
    115.0,
    1.2,
    5.5,
    0.25,
    0.02,
    50.0,
    30.0,
    0.4,
    0.004,
    8.0,
  ),
);

const _BackendTierTable _kMobileTier = _BackendTierTable(
  _VanimTierCoeffs(
    48.0,
    2.40,
    2.10,
    0.75,
    0.95,
    55.0,
    26.0,
    145.0,
    1.50,
    360.0,
    210.0,
    0.80,
    0.012,
    150000.0,
  ),
  _GlslTierCoeffs(18.0, 32.0, 30.0, 140.0, 55.0, 4.50, 6.00, 2.5),
  _VgpuTierCoeffs(
    780.0,
    28.0,
    1100.0,
    24.0,
    50.0,
    1.80,
    0.16,
    320.0,
    1230.0,
    2.0,
    0.015,
    18.0,
  ),
);

double _lerp(double a, double b, double t) => a + (b - a) * t;

_BackendTierTable _lerpTierTable(
  _BackendTierTable a,
  _BackendTierTable b,
  double t,
) {
  final _VanimTierCoeffs va = a.vanim;
  final _VanimTierCoeffs vb = b.vanim;
  final _GlslTierCoeffs ga = a.glsl;
  final _GlslTierCoeffs gb = b.glsl;
  final _VgpuTierCoeffs pa = a.vgpu;
  final _VgpuTierCoeffs pb = b.vgpu;
  return _BackendTierTable(
    _VanimTierCoeffs(
      _lerp(va.cpuBase, vb.cpuBase, t),
      _lerp(va.eval, vb.eval, t),
      _lerp(va.node, vb.node, t),
      _lerp(va.morph, vb.morph, t),
      _lerp(va.skin, vb.skin, t),
      _lerp(va.pic, vb.pic, t),
      _lerp(va.draw, vb.draw, t),
      _lerp(va.layer, vb.layer, t),
      _lerp(va.segTess, vb.segTess, t),
      _lerp(va.gpuBase, vb.gpuBase, t),
      _lerp(va.staticGpu, vb.staticGpu, t),
      _lerp(va.coldBase, vb.coldBase, t),
      _lerp(va.coldNode, vb.coldNode, t),
      _lerp(va.coldImgDiv, vb.coldImgDiv, t),
    ),
    _GlslTierCoeffs(
      _lerp(ga.cpu, gb.cpu, t),
      _lerp(ga.analytic, gb.analytic, t),
      _lerp(ga.seg, gb.seg, t),
      _lerp(ga.gpuBase, gb.gpuBase, t),
      _lerp(ga.coldBase, gb.coldBase, t),
      _lerp(ga.coldSeg, gb.coldSeg, t),
      _lerp(ga.coldShape, gb.coldShape, t),
      _lerp(ga.sizeScale, gb.sizeScale, t),
    ),
    _VgpuTierCoeffs(
      _lerp(pa.pass, pb.pass, t),
      _lerp(pa.ffi, pb.ffi, t),
      _lerp(pa.gpuBase, pb.gpuBase, t),
      _lerp(pa.cmdGpu, pb.cmdGpu, t),
      _lerp(pa.stencilGpu, pb.stencilGpu, t),
      _lerp(pa.trackGpu, pb.trackGpu, t),
      _lerp(pa.skinGpu, pb.skinGpu, t),
      _lerp(pa.imgGpu, pb.imgGpu, t),
      _lerp(pa.coldMs, pb.coldMs, t),
      _lerp(pa.warmColdBase, pb.warmColdBase, t),
      _lerp(pa.warmColdSeg, pb.warmColdSeg, t),
      _lerp(pa.mipPenalty, pb.mipPenalty, t),
    ),
  );
}

final _BackendTierTable _kMixedTier =
    _lerpTierTable(_kDesktopTier, _kMobileTier, 0.42);

final class _TrackMetrics {
  const _TrackMetrics({
    required this.animatedNodes,
    required this.animatedOpacityNodes,
    required this.animatedPaints,
    required this.animatedGeoms,
    required this.animatedEffects,
    required this.hasTimeRemap,
    required this.hasAnimatedRoundOrRepeater,
    required this.hasOverlongAnimatedDash,
    required this.trackCount,
    required this.keyframeCount,
  });

  final Set<(int, int)> animatedNodes;
  final Set<(int, int)> animatedOpacityNodes;
  final Set<int> animatedPaints;
  final Set<int> animatedGeoms;
  final Set<int> animatedEffects;
  final bool hasTimeRemap;
  final bool hasAnimatedRoundOrRepeater;
  final bool hasOverlongAnimatedDash;
  final int trackCount;
  final int keyframeCount;
}

final class _CompositionTrees {
  const _CompositionTrees(this.childrenByComp, this.rootsByComp);

  final List<Map<int, List<IrNode>>> childrenByComp;
  final List<List<IrNode>> rootsByComp;
}

final class _CompositionScan {
  const _CompositionScan({
    required this.trees,
    required this.nodeCount,
    required this.shapeCount,
    required this.analyticShapeCount,
    required this.estimatedSegments,
    required this.staticShapeCount,
    required this.clipMaskCount,
    required this.estimatedSaveLayers,
    required this.estimatedVgpuStencils,
    required this.estimatedVgpuCmds,
    required this.hasText,
    required this.hasImages,
    required this.hasTrackMattes,
    required this.hasPostEffects,
    required this.hasAdvancedBlends,
    required this.hasUvMesh,
    required this.hasSolo,
    required this.hasBones,
  });

  final _CompositionTrees trees;
  final int nodeCount;
  final int shapeCount;
  final int analyticShapeCount;
  final int estimatedSegments;
  final int staticShapeCount;
  final int clipMaskCount;
  final int estimatedSaveLayers;
  final int estimatedVgpuStencils;
  final int estimatedVgpuCmds;
  final bool hasText;
  final bool hasImages;
  final bool hasTrackMattes;
  final bool hasPostEffects;
  final bool hasAdvancedBlends;
  final bool hasUvMesh;
  final bool hasSolo;
  final bool hasBones;
}

final class _ShapeGeomStats {
  const _ShapeGeomStats({
    required this.hasMorph,
    required this.analyticCount,
    required this.uvFlag,
    required this.verbs,
    required this.segments,
  });

  final bool hasMorph;
  final int analyticCount;
  final int uvFlag;
  final int verbs;
  final int segments;
}

({int morphCount, int morphVerts, bool hasUvMesh}) _scanDocumentGeometries(
  List<IrGeometry> geometries,
) {
  int morphCount = 0;
  int morphVerts = 0;
  bool hasUvMesh = false;
  for (final IrGeometry g in geometries) {
    if (g.kind == GeometryKind.morphPath) {
      morphCount++;
      morphVerts += g.coordinates.length ~/ 2;
    } else if (g.kind == GeometryKind.uvMesh) {
      hasUvMesh = true;
    }
  }
  return (morphCount: morphCount, morphVerts: morphVerts, hasUvMesh: hasUvMesh);
}

({bool hasCustomGlsl, bool hasRadialFocalRadius}) _scanDocumentShaders(
  List<IrShader> shaders,
) {
  bool hasCustomGlsl = false;
  bool hasRadialFocalRadius = false;
  for (final IrShader sh in shaders) {
    if (sh.kind == ShaderKind.customGlsl) {
      hasCustomGlsl = true;
    } else if (sh.kind == ShaderKind.radialGradient &&
        sh.focalRadius.abs() > 1e-4) {
      hasRadialFocalRadius = true;
    }
  }
  return (
    hasCustomGlsl: hasCustomGlsl,
    hasRadialFocalRadius: hasRadialFocalRadius,
  );
}

({int skinVerts, Set<int> skinnedGeomIds}) _collectSkinMetrics(
  List<IrGeometrySkin> skins,
) {
  int skinVerts = 0;
  final Set<int> skinnedGeomIds = <int>{};
  for (final IrGeometrySkin s in skins) {
    skinVerts += s.packedBoneIndices.length;
    skinnedGeomIds.add(s.geometryId);
  }
  return (skinVerts: skinVerts, skinnedGeomIds: skinnedGeomIds);
}

int _normalizedDashEntryCount(List<double> raw) {
  if (raw.isEmpty) return 0;
  double sum = 0.0;
  for (final double v in raw) {
    if (v.isFinite && v > 0.0) sum += v;
  }
  if (sum <= 1e-4) return 0;
  return raw.length.isOdd ? raw.length * 2 : raw.length;
}

bool _hasOverlongDashKeyframe(IrTrack tr) => tr.keyframes.any(
      (IrKeyframe k) =>
          _normalizedDashEntryCount(k.floatListValue ?? const <double>[]) > 8,
    );

typedef _TrackTargetSets = ({
  Set<(int, int)> animatedNodes,
  Set<(int, int)> animatedOpacityNodes,
  Set<int> animatedPaints,
  Set<int> animatedGeoms,
  Set<int> animatedEffects,
});

void _recordTrackTarget(IrTrack tr, _TrackTargetSets targets) {
  switch (tr.targetKind) {
    case TrackTargetKind.node:
      final (int, int) key = (tr.compositionIndex, tr.targetId);
      targets.animatedNodes.add(key);
      if (tr.property == AnimatedProperty.opacity) {
        targets.animatedOpacityNodes.add(key);
      }
    case TrackTargetKind.paint:
      targets.animatedPaints.add(tr.targetId);
    case TrackTargetKind.geometry:
      targets.animatedGeoms.add(tr.targetId);
    case TrackTargetKind.effect:
      targets.animatedEffects.add(tr.targetId);
    case TrackTargetKind.shader:
    case TrackTargetKind.nestedInput:
    case TrackTargetKind.viewModelProperty:
    case TrackTargetKind.textRun:
    case TrackTargetKind.liveConstraint:
    case TrackTargetKind.liveFlex:
      break;
  }
}

_TrackMetrics _scanAnimationTracks(List<IrAnimation> animations) {
  final Set<(int, int)> animatedNodes = <(int, int)>{};
  final Set<(int, int)> animatedOpacityNodes = <(int, int)>{};
  final Set<int> animatedPaints = <int>{};
  final Set<int> animatedGeoms = <int>{};
  final Set<int> animatedEffects = <int>{};
  final _TrackTargetSets targets = (
    animatedNodes: animatedNodes,
    animatedOpacityNodes: animatedOpacityNodes,
    animatedPaints: animatedPaints,
    animatedGeoms: animatedGeoms,
    animatedEffects: animatedEffects,
  );
  bool hasTimeRemap = false;
  bool hasAnimatedRoundOrRepeater = false;
  bool hasOverlongAnimatedDash = false;
  int trackCount = 0;
  int keyframeCount = 0;

  for (final IrAnimation clip in animations) {
    for (final IrTrack tr in clip.tracks) {
      trackCount++;
      keyframeCount += tr.keyframes.length;
      if (tr.property == AnimatedProperty.timeRemap) {
        hasTimeRemap = true;
      } else if ((tr.property == AnimatedProperty.roundRadius ||
              tr.property == AnimatedProperty.repeaterCopies) &&
          tr.keyframes.length > 1) {
        hasAnimatedRoundOrRepeater = true;
      } else if (tr.property == AnimatedProperty.dashArray &&
          _hasOverlongDashKeyframe(tr)) {
        hasOverlongAnimatedDash = true;
      }
      _recordTrackTarget(tr, targets);
    }
  }
  return _TrackMetrics(
    animatedNodes: animatedNodes,
    animatedOpacityNodes: animatedOpacityNodes,
    animatedPaints: animatedPaints,
    animatedGeoms: animatedGeoms,
    animatedEffects: animatedEffects,
    hasTimeRemap: hasTimeRemap,
    hasAnimatedRoundOrRepeater: hasAnimatedRoundOrRepeater,
    hasOverlongAnimatedDash: hasOverlongAnimatedDash,
    trackCount: trackCount,
    keyframeCount: keyframeCount,
  );
}

({Map<int, List<IrNode>> childMap, List<IrNode> roots}) _buildCompositionTree(
  IrComposition comp,
) {
  final Set<int> compNodeIds = <int>{for (final IrNode n in comp.nodes) n.id};
  final Map<int, List<IrNode>> childMap = <int, List<IrNode>>{};
  final List<IrNode> roots = <IrNode>[];
  for (final IrNode n in comp.nodes) {
    if (n.parentId >= 0 && compNodeIds.contains(n.parentId)) {
      (childMap[n.parentId] ??= <IrNode>[]).add(n);
    } else {
      roots.add(n);
    }
  }
  return (childMap: childMap, roots: roots);
}

({bool hasTrim, int postEffectCount}) _inspectNodeEffects(
  IrNode node,
  List<IrEffect> effects,
) {
  bool hasTrim = false;
  int postEffectCount = 0;
  for (final int fxId in node.effectIds) {
    if (fxId < 0 || fxId >= effects.length) continue;
    final EffectKind k = effects[fxId].kind;
    if (k == EffectKind.trimPath) hasTrim = true;
    if (BackendSelector._isPostEffectKind(k)) postEffectCount++;
  }
  return (hasTrim: hasTrim, postEffectCount: postEffectCount);
}

const Map<int, int> _kVerbSegmentCounts = <int, int>{
  PathVerb.lineTo: 1,
  PathVerb.quadTo: 4,
  PathVerb.cubicTo: 6,
};

_ShapeGeomStats _measureShapeGeometries(
  IrNode node,
  List<IrGeometry> geometries,
  bool nodeHasTrim,
) {
  bool hasMorph = false;
  bool allAnalytic = node.geometryIds.isNotEmpty && !nodeHasTrim;
  bool hasUvMesh = false;
  int verbs = 0;
  int segments = 0;
  for (final int gid in node.geometryIds) {
    if (gid < 0 || gid >= geometries.length) continue;
    final IrGeometry g = geometries[gid];
    switch (g.kind) {
      case GeometryKind.morphPath:
        hasMorph = true;
        allAnalytic = false;
        segments += math.max(8, g.verbs.length * 4);
      case GeometryKind.uvMesh:
        allAnalytic = false;
        hasUvMesh = true;
      case GeometryKind.staticPath:
        allAnalytic = false;
        verbs += g.verbs.length;
        for (final int v in g.verbs) {
          segments += _kVerbSegmentCounts[v] ?? 0;
        }
      case GeometryKind.rect:
      case GeometryKind.ellipse:
      case GeometryKind.polystar:
        break;
    }
  }
  return _ShapeGeomStats(
    hasMorph: hasMorph,
    analyticCount: allAnalytic ? 1 : 0,
    uvFlag: hasUvMesh ? _kFlagUvMesh : 0,
    verbs: verbs,
    segments: segments,
  );
}

const int _kFlagText = 1 << 0;
const int _kFlagImages = 1 << 1;
const int _kFlagTrackMattes = 1 << 2;
const int _kFlagPostEffects = 1 << 3;
const int _kFlagAdvancedBlends = 1 << 4;
const int _kFlagSolo = 1 << 5;
const int _kFlagBones = 1 << 6;
const int _kFlagUvMesh = 1 << 7;

final class _ShapeNodeDelta {
  const _ShapeNodeDelta({
    required this.analyticCount,
    required this.flags,
    required this.segments,
    required this.batchRuns,
    required this.inStaticRun,
    required this.stencils,
    required this.cmds,
  });

  final int analyticCount;
  final int flags;
  final int segments;
  final int batchRuns;
  final bool inStaticRun;
  final int stencils;
  final int cmds;
}

bool _canStaticBatchPaint(
  IrPaint p, {
  required bool nodeStatic,
  required bool nodeHasTrim,
  required bool hasDeform,
}) =>
    nodeStatic &&
    !nodeHasTrim &&
    !hasDeform &&
    p.shaderId == null &&
    (p.dashArray?.isEmpty ?? true) &&
    p.blendMode == CodecBlendMode.srcOver;

bool _needsVgpuStencil(
  IrPaint p,
  _ShapeGeomStats geomStats,
  bool isSkinned,
) =>
    geomStats.hasMorph ||
    (p.style == CodecPaintStyle.fill && (isSkinned || geomStats.verbs > 64));

_ShapeNodeDelta _measureShapeNode(
  IrNode n,
  IrDocument doc,
  ({bool nodeStatic, bool nodeHasTrim, bool isSkinned, bool inStaticRun}) ctx,
) {
  final _ShapeGeomStats geomStats =
      _measureShapeGeometries(n, doc.geometries, ctx.nodeHasTrim);
  final bool hasDeform = geomStats.hasMorph || ctx.isSkinned;

  int batchRuns = 0;
  int stencils = 0;
  int cmds = 0;
  bool curStaticRun = ctx.inStaticRun;
  for (final int pid in n.paintIds) {
    if (pid < 0 || pid >= doc.paints.length) continue;
    final IrPaint p = doc.paints[pid];
    if (_canStaticBatchPaint(
      p,
      nodeStatic: ctx.nodeStatic,
      nodeHasTrim: ctx.nodeHasTrim,
      hasDeform: hasDeform,
    )) {
      if (!curStaticRun) {
        batchRuns++;
        curStaticRun = true;
      }
      continue;
    }
    curStaticRun = false;
    cmds += 1;
    if (_needsVgpuStencil(p, geomStats, ctx.isSkinned)) {
      stencils++;
      cmds++;
    }
  }
  return _ShapeNodeDelta(
    analyticCount: geomStats.analyticCount,
    flags: geomStats.uvFlag,
    segments: geomStats.segments,
    batchRuns: batchRuns,
    inStaticRun: curStaticRun,
    stencils: stencils,
    cmds: cmds,
  );
}

final class _NodeNonShapeDelta {
  const _NodeNonShapeDelta({
    required this.hasTrim,
    required this.nodeStatic,
    required this.staticCount,
    required this.flags,
    required this.clipMasks,
    required this.saveLayers,
    required this.vgpuCmds,
    required this.breaksStaticRun,
  });

  final bool hasTrim;
  final bool nodeStatic;
  final int staticCount;
  final int flags;
  final int clipMasks;
  final int saveLayers;
  final int vgpuCmds;
  final bool breaksStaticRun;
}

_NodeNonShapeDelta _measureNodeMetadata(
  IrNode n,
  IrDocument doc,
  ({bool nodeAnimated, int childCount, _TrackMetrics tracks}) ctx,
) {
  int flags = BackendSelector._kBasicGpuBlends.contains(n.blendMode)
      ? 0
      : _kFlagAdvancedBlends;
  int saveLayers = 0;
  int vgpuCmds = 0;
  bool breaksStaticRun = false;

  switch (n.kind) {
    case NodeKind.text:
      flags |= _kFlagText;
    case NodeKind.solo:
      flags |= _kFlagSolo;
    case NodeKind.bone:
      flags |= _kFlagBones;
    case NodeKind.image:
      flags |= _kFlagImages;
      breaksStaticRun = true;
      vgpuCmds++;
    case NodeKind.group:
      if (ctx.childCount > 1 && (n.opacity < 0.999 || ctx.nodeAnimated)) {
        saveLayers++;
      }
    case NodeKind.shape:
    case NodeKind.nullNode:
    case NodeKind.precomp:
      break;
  }

  if (n.matteMode != MatteMode.none) {
    flags |= _kFlagTrackMattes;
    saveLayers += 2;
    vgpuCmds += 3;
    breaksStaticRun = true;
  }
  if (n.masks.isNotEmpty) {
    vgpuCmds += n.masks.length * 2;
    breaksStaticRun = true;
  }

  final (:bool hasTrim, :int postEffectCount) =
      _inspectNodeEffects(n, doc.effects);
  if (postEffectCount > 0) {
    flags |= _kFlagPostEffects;
    saveLayers += postEffectCount;
    vgpuCmds += postEffectCount * 2;
    breaksStaticRun = true;
  }

  final bool unAnimated = !ctx.nodeAnimated &&
      n.masks.isEmpty &&
      n.matteMode == MatteMode.none &&
      !n.geometryIds.any(ctx.tracks.animatedGeoms.contains) &&
      !n.paintIds.any(ctx.tracks.animatedPaints.contains) &&
      !n.effectIds.any(ctx.tracks.animatedEffects.contains);
  final bool nodeStatic = n.isStaticSubtree || unAnimated;

  return _NodeNonShapeDelta(
    hasTrim: hasTrim,
    nodeStatic: nodeStatic,
    staticCount: nodeStatic ? 1 : 0,
    flags: flags,
    clipMasks: n.masks.length,
    saveLayers: saveLayers,
    vgpuCmds: vgpuCmds,
    breaksStaticRun: breaksStaticRun,
  );
}

_CompositionScan _scanCompositions(
  IrDocument doc,
  _TrackMetrics tracks,
  Set<int> skinnedGeomIds,
) {
  int nodeCount = 0;
  int shapeCount = 0;
  int analyticShapeCount = 0;
  int estimatedSegments = 0;
  int staticShapeCount = 0;
  int clipMaskCount = 0;
  int estimatedSaveLayers = 0;
  int estimatedVgpuStencils = 0;
  int estimatedVgpuCmds = 0;
  int staticBatchRuns = 0;
  int flags = 0;
  bool inStaticRun = false;

  final List<Map<int, List<IrNode>>> childrenByComp =
      <Map<int, List<IrNode>>>[];
  final List<List<IrNode>> rootsByComp = <List<IrNode>>[];

  for (int compIdx = 0; compIdx < doc.compositions.length; compIdx++) {
    final IrComposition comp = doc.compositions[compIdx];
    nodeCount += comp.nodes.length;
    final (:Map<int, List<IrNode>> childMap, :List<IrNode> roots) =
        _buildCompositionTree(comp);
    childrenByComp.add(childMap);
    rootsByComp.add(roots);

    for (final IrNode n in comp.nodes) {
      final _NodeNonShapeDelta meta = _measureNodeMetadata(
        n,
        doc,
        (
          nodeAnimated: tracks.animatedNodes.contains((compIdx, n.id)),
          childCount: childMap[n.id]?.length ?? 0,
          tracks: tracks,
        ),
      );
      flags |= meta.flags;
      clipMaskCount += meta.clipMasks;
      estimatedSaveLayers += meta.saveLayers;
      estimatedVgpuCmds += meta.vgpuCmds;
      if (meta.breaksStaticRun) inStaticRun = false;
      if (n.kind != NodeKind.shape) continue;

      shapeCount++;
      final bool isSkinned = skinnedGeomIds.isNotEmpty &&
          n.geometryIds.any(skinnedGeomIds.contains);
      final _ShapeNodeDelta shape = _measureShapeNode(
        n,
        doc,
        (
          nodeStatic: meta.nodeStatic && !isSkinned,
          nodeHasTrim: meta.hasTrim,
          isSkinned: isSkinned,
          inStaticRun: inStaticRun,
        ),
      );
      staticShapeCount += isSkinned ? 0 : meta.staticCount;
      analyticShapeCount += shape.analyticCount;
      flags |= shape.flags;
      estimatedSegments += shape.segments;
      staticBatchRuns += shape.batchRuns;
      inStaticRun = shape.inStaticRun;
      estimatedVgpuStencils += shape.stencils;
      estimatedVgpuCmds += shape.cmds;
    }
  }

  return _CompositionScan(
    trees: _CompositionTrees(childrenByComp, rootsByComp),
    nodeCount: nodeCount,
    shapeCount: shapeCount,
    analyticShapeCount: analyticShapeCount,
    estimatedSegments: estimatedSegments,
    staticShapeCount: staticShapeCount,
    clipMaskCount: clipMaskCount,
    estimatedSaveLayers: estimatedSaveLayers,
    estimatedVgpuStencils: estimatedVgpuStencils,
    estimatedVgpuCmds: estimatedVgpuCmds + staticBatchRuns,
    hasText: (flags & _kFlagText) != 0,
    hasImages: (flags & _kFlagImages) != 0,
    hasTrackMattes: (flags & _kFlagTrackMattes) != 0,
    hasPostEffects: (flags & _kFlagPostEffects) != 0,
    hasAdvancedBlends: (flags & _kFlagAdvancedBlends) != 0,
    hasUvMesh: (flags & _kFlagUvMesh) != 0,
    hasSolo: (flags & _kFlagSolo) != 0,
    hasBones: (flags & _kFlagBones) != 0,
  );
}

bool _nodeHasUnsupportedBlend(
  IrNode node,
  List<IrPaint> paints,
  ({bool canTopLevelBase, bool isGroupOpacityLayer}) ctx,
) {
  final bool nodeBlendOk =
      BackendSelector._kBasicGpuBlends.contains(node.blendMode) ||
          (ctx.canTopLevelBase &&
              BackendSelector._isProgrammableW3cBlend(node.blendMode) &&
              (node.kind == NodeKind.shape || ctx.isGroupOpacityLayer));
  if (!nodeBlendOk) return true;
  if (node.kind != NodeKind.shape) return false;

  final CodecBlendMode? nodeOverride =
      node.blendMode != CodecBlendMode.srcOver ? node.blendMode : null;
  for (final int pid in node.paintIds) {
    if (pid < 0 || pid >= paints.length) continue;
    final CodecBlendMode effBlend = nodeOverride ?? paints[pid].blendMode;
    final bool paintBlendOk =
        BackendSelector._kBasicGpuBlends.contains(effBlend) ||
            (ctx.canTopLevelBase &&
                BackendSelector._isProgrammableW3cBlend(effBlend));
    if (!paintBlendOk) return true;
  }
  return false;
}

typedef _BlendWalkState = ({
  Set<int> visitedComps,
  Set<int> activeComps,
  Set<(int, int)> activeNodes,
  Set<(int, int)> animatedOpacityNodes,
});

bool _anyUnsupportedBlendIn(
  IrDocument doc,
  _CompositionTrees trees,
  ({int compIdx, List<IrNode> nodes, bool inOffscreen, bool inClip}) batch,
  _BlendWalkState walk,
) {
  for (final IrNode node in batch.nodes) {
    if (_checkBlendSubtree(
      doc,
      trees,
      (
        compIdx: batch.compIdx,
        node: node,
        inOffscreen: batch.inOffscreen,
        inClip: batch.inClip,
      ),
      walk,
    )) {
      return true;
    }
  }
  return false;
}

bool _checkBlendSubtree(
  IrDocument doc,
  _CompositionTrees trees,
  ({int compIdx, IrNode node, bool inOffscreen, bool inClip}) ctx,
  _BlendWalkState walk,
) {
  final (int, int) nodeKey = (ctx.compIdx, ctx.node.id);
  if (!walk.activeNodes.add(nodeKey)) return false;

  try {
    final bool nodeHasPostFx =
        _inspectNodeEffects(ctx.node, doc.effects).postEffectCount > 0;
    final bool nodeHasMatte = ctx.node.matteMode != MatteMode.none;
    final List<IrNode> kids =
        trees.childrenByComp[ctx.compIdx][ctx.node.id] ?? const <IrNode>[];
    final bool hasGroupOpacity =
        ctx.node.opacity < 0.999 || walk.animatedOpacityNodes.contains(nodeKey);
    final bool isGroupOpacityLayer = ctx.node.kind == NodeKind.group &&
        kids.length > 1 &&
        hasGroupOpacity &&
        !nodeHasMatte &&
        !nodeHasPostFx;
    final bool nodeIsClipped = ctx.inClip || ctx.node.masks.isNotEmpty;
    final bool canTopLevelBase =
        !(ctx.inOffscreen || nodeIsClipped || nodeHasMatte || nodeHasPostFx);

    if (_nodeHasUnsupportedBlend(
      ctx.node,
      doc.paints,
      (
        canTopLevelBase: canTopLevelBase,
        isGroupOpacityLayer: isGroupOpacityLayer,
      ),
    )) {
      return true;
    }

    final bool childInOffscreen = ctx.inOffscreen ||
        nodeHasMatte ||
        nodeHasPostFx ||
        isGroupOpacityLayer ||
        BackendSelector._isProgrammableW3cBlend(ctx.node.blendMode);

    final int? targetCompIdx =
        ctx.node.kind == NodeKind.precomp ? ctx.node.precompIndex : null;
    if (targetCompIdx != null &&
        targetCompIdx >= 0 &&
        targetCompIdx < doc.compositions.length &&
        walk.activeComps.add(targetCompIdx)) {
      walk.visitedComps.add(targetCompIdx);
      final bool precompClip =
          nodeIsClipped || doc.compositions[targetCompIdx].clipToBounds;
      final bool precompHit = _anyUnsupportedBlendIn(
        doc,
        trees,
        (
          compIdx: targetCompIdx,
          nodes: trees.rootsByComp[targetCompIdx],
          inOffscreen: childInOffscreen,
          inClip: precompClip,
        ),
        walk,
      );
      walk.activeComps.remove(targetCompIdx);
      if (precompHit) return true;
    }

    return _anyUnsupportedBlendIn(
      doc,
      trees,
      (
        compIdx: ctx.compIdx,
        nodes: kids,
        inOffscreen: childInOffscreen,
        inClip: nodeIsClipped,
      ),
      walk,
    );
  } finally {
    walk.activeNodes.remove(nodeKey);
  }
}

bool _hasUnsupportedGpuBlends(
  IrDocument doc,
  _CompositionTrees trees,
  Set<(int, int)> animatedOpacityNodes,
) {
  final Set<int> visitedComps = <int>{};
  final int defaultCompIdx =
      doc.defaultCompositionIndex.clamp(0, doc.compositions.length - 1);
  final List<int> rootOrder = <int>[
    defaultCompIdx,
    for (int ci = 0; ci < doc.compositions.length; ci++)
      if (ci != defaultCompIdx) ci,
  ];
  for (final int compIdx in rootOrder) {
    if (!visitedComps.add(compIdx)) continue;
    final _BlendWalkState walk = (
      visitedComps: visitedComps,
      activeComps: <int>{compIdx},
      activeNodes: <(int, int)>{},
      animatedOpacityNodes: animatedOpacityNodes,
    );
    if (_anyUnsupportedBlendIn(
      doc,
      trees,
      (
        compIdx: compIdx,
        nodes: trees.rootsByComp[compIdx],
        inOffscreen: false,
        inClip: false,
      ),
      walk,
    )) {
      return true;
    }
  }
  return false;
}
