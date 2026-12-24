// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Optimization goal profiles, configuration knobs, and pass telemetry.
library;

/// High-level optimization trade-off chosen by the user.
enum OptimizationGoal {
  /// Disable all optimization passes (useful for debugging and A/B baselines).
  none,

  /// Prioritize minimum binary asset size (enables aggressive keyframe & path
  /// simplification, fp16 quantization, 2D delta encoding, and zlib stream
  /// compression).
  size,

  /// Prioritize maximum runtime framerate and minimum decode/CPU overhead
  /// (disables zlib decompression overhead, uses float32 alignment, marks
  /// static subtrees for `ui.Picture` caching, and enables fast easing hints).
  speed,

  /// Balanced trade-off combining all lossless IR optimizations with moderate
  /// keyframe simplification, static caching hints, and zlib compression.
  balanced,
}

/// Target format for embedded raster image optimization.
enum EmbeddedImageFormat {
  /// Automatically evaluate suitable compressed formats (optimized PNG, JPEG
  /// for opaque images only, and WebP when `cwebp` or `magick` is installed)
  /// and keep the strictly smallest output.
  auto,

  /// Preserve original embedded PNG/JPEG/WebP/RGBA8888 bytes untouched.
  original,

  /// Re-encode embedded PNG/JPEG/RGBA8888 assets to WebP (only replacing when
  /// strictly smaller than the original payload).
  webp,

  /// Re-encode embedded raster assets to optimized PNG (only replacing when
  /// strictly smaller than the original payload).
  png,

  /// Re-encode opaque embedded raster assets to JPEG (preserving translucent
  /// images untouched and only replacing when strictly smaller).
  jpeg,
}

/// Target format for embedded audio asset optimization.
enum EmbeddedAudioFormat {
  /// Automatically compress lossless or uncompressed audio (`wav`, `flac`) to
  /// MP3 while leaving already-lossy streams (`mp3`, `ogg`, `m4a`) untouched,
  /// replacing payloads only when strictly smaller.
  auto,

  /// Preserve original embedded audio bytes untouched.
  original,

  /// Re-encode embedded audio assets to MP3 at
  /// [OptimizationConfig.embeddedAudioBitrateKbps] (including bitrate-capped
  /// re-encoding of existing MP3 streams, replacing payloads only when strictly
  /// smaller than the original).
  mp3,

  /// Re-encode embedded audio assets to Ogg Vorbis via `ffmpeg` at
  /// [OptimizationConfig.embeddedAudioBitrateKbps] (including bitrate-capped
  /// re-encoding of existing Ogg streams, replacing payloads only when strictly
  /// smaller than the original).
  ogg,

  /// Re-encode embedded audio assets to Ogg Opus (`libopus`) via `ffmpeg` at
  /// [OptimizationConfig.embeddedAudioBitrateKbps] (stored in an Ogg container,
  /// replacing payloads only when strictly smaller than the original).
  opus,
}

/// Fine-grained compiler optimization configuration.
final class OptimizationConfig {
  /// Creates a custom [OptimizationConfig].
  const OptimizationConfig({
    required this.goal,
    this.enableDeadCodeElimination = true,
    this.enableConstantFolding = true,
    this.enableTransformFlattening = true,
    this.enableGroupCollapsing = true,
    this.enableOpacityPeephole = true,
    this.enableKeyframeReduction = true,
    this.enablePathSimplification = true,
    this.enableResourceDeduplication = true,
    this.enableStaticSubtreeAnalysis = true,
    this.enableStaticParametricBaking = false,
    this.enableStaticSiblingCoalescing = false,
    this.enableTrackSorting = true,
    this.keyframeEpsilon = 1e-3,
    this.vertexKeyframeEpsilon = 0.05,
    this.pathSimplifyTolerance = 0.0,
    this.useCompression = false,
    this.useFp16Paths = false,
    this.useFp16Keyframes = false,
    this.useDeltaPaths = false,
    this.useDeltaFloatLists = false,
    this.useFastEasingHints = false,
    this.pruneUnusedArtboards = false,
    this.embeddedImageFormat = EmbeddedImageFormat.original,
    this.embeddedImageQuality = 85,
    this.maxEmbeddedImageDimension,
    this.maxEmbeddedImageScale,
    this.embeddedAudioFormat = EmbeddedAudioFormat.original,
    this.embeddedAudioBitrateKbps = 128,
    this.enableFontSubsetting = false,
    this.fontSubsetCharset,
  });

  /// Preset configuration for [OptimizationGoal.none].
  factory OptimizationConfig.none() => const OptimizationConfig(
        goal: OptimizationGoal.none,
        enableDeadCodeElimination: false,
        enableConstantFolding: false,
        enableTransformFlattening: false,
        enableGroupCollapsing: false,
        enableOpacityPeephole: false,
        enableKeyframeReduction: false,
        enablePathSimplification: false,
        enableResourceDeduplication: false,
        enableStaticSubtreeAnalysis: false,
        enableStaticParametricBaking: false,
        enableTrackSorting: false,
        vertexKeyframeEpsilon: 0.0,
        embeddedImageFormat: EmbeddedImageFormat.original,
        embeddedAudioFormat: EmbeddedAudioFormat.original,
        enableFontSubsetting: false,
      );

  /// Preset configuration prioritizing smallest binary size.
  factory OptimizationConfig.size() => const OptimizationConfig(
        goal: OptimizationGoal.size,
        enableStaticParametricBaking: false, // Parametric shapes are smaller
        keyframeEpsilon: 0.02,
        vertexKeyframeEpsilon: 0.50,
        pathSimplifyTolerance: 0.35,
        useCompression: true,
        useFp16Paths: true,
        useFp16Keyframes: true,
        useDeltaPaths: true,
        useDeltaFloatLists: true,
        useFastEasingHints: false,
        pruneUnusedArtboards: true,
        embeddedImageFormat: EmbeddedImageFormat.auto,
        embeddedImageQuality: 80,
        embeddedAudioFormat: EmbeddedAudioFormat.auto,
        embeddedAudioBitrateKbps: 96,
        enableFontSubsetting: true,
      );

  /// Preset configuration prioritizing fastest decode and highest FPS.
  factory OptimizationConfig.speed() => const OptimizationConfig(
        goal: OptimizationGoal.speed,
        enableStaticParametricBaking: false,
        keyframeEpsilon: 1e-3,
        vertexKeyframeEpsilon: 0.05,
        pathSimplifyTolerance: 0.05,
        useCompression: false, // Zero decompression latency on cold load
        useFp16Paths: false, // Direct float32 reads without fp16 conversion
        useFp16Keyframes: false,
        useDeltaPaths: false,
        useDeltaFloatLists: false,
        useFastEasingHints: true,
        embeddedImageFormat: EmbeddedImageFormat.auto,
        embeddedImageQuality: 85,
        embeddedAudioFormat: EmbeddedAudioFormat.auto,
        embeddedAudioBitrateKbps: 128,
        enableFontSubsetting: true,
      );

  /// Preset configuration balancing binary size and runtime performance.
  factory OptimizationConfig.balanced() => const OptimizationConfig(
        goal: OptimizationGoal.balanced,
        enableStaticParametricBaking: false,
        keyframeEpsilon: 0.005,
        vertexKeyframeEpsilon: 0.20,
        pathSimplifyTolerance: 0.1,
        useCompression: true,
        useFp16Paths: false,
        useFp16Keyframes: false,
        useDeltaPaths: true,
        useDeltaFloatLists: true,
        useFastEasingHints: true,
        embeddedImageFormat: EmbeddedImageFormat.auto,
        embeddedImageQuality: 85,
        embeddedAudioFormat: EmbeddedAudioFormat.auto,
        embeddedAudioBitrateKbps: 128,
        enableFontSubsetting: true,
      );

  /// Resolves a preset from [goal].
  factory OptimizationConfig.forGoal(OptimizationGoal goal) => switch (goal) {
        OptimizationGoal.none => OptimizationConfig.none(),
        OptimizationGoal.size => OptimizationConfig.size(),
        OptimizationGoal.speed => OptimizationConfig.speed(),
        OptimizationGoal.balanced => OptimizationConfig.balanced(),
      };

  /// Optimization goal profile.
  final OptimizationGoal goal;

  /// Remove invisible nodes, dead layers, and unreferenced resources.
  final bool enableDeadCodeElimination;

  /// Fold constant animation tracks into static properties.
  final bool enableConstantFolding;

  /// Bake static transforms directly into static path geometry.
  final bool enableTransformFlattening;

  /// Collapse redundant identity container groups.
  final bool enableGroupCollapsing;

  /// Push static group opacity into leaf paints to avoid `Canvas.saveLayer`.
  final bool enableOpacityPeephole;

  /// Simplify collinear/redundant keyframes using error-bounded RDP.
  final bool enableKeyframeReduction;

  /// Remove redundant/degenerate path segments and micro-collinear vertices.
  final bool enablePathSimplification;

  /// Deduplicate identical static geometries and paints into shared table entries.
  final bool enableResourceDeduplication;

  /// Tag non-animated subtrees for runtime `ui.Picture` caching.
  final bool enableStaticSubtreeAnalysis;

  /// Pre-tessellate static parametric shapes into static paths (speed mode).
  final bool enableStaticParametricBaking;

  /// Coalesce consecutive disjoint static sibling shapes sharing an identical
  /// paint into a single compound path (VANIM-specific optimization that cuts
  /// `Canvas.drawPath` calls; disabled for GLSL/Flutter GPU where per-shape
  /// culling and convexity/ear-clipping are preferred).
  final bool enableStaticSiblingCoalescing;

  /// Sort tracks by target node pre-order index for cache-coherent evaluation.
  final bool enableTrackSorting;

  /// Returns a copy of this configuration with selected fields overridden.
  OptimizationConfig copyWith({
    OptimizationGoal? goal,
    bool? enableDeadCodeElimination,
    bool? enableConstantFolding,
    bool? enableTransformFlattening,
    bool? enableGroupCollapsing,
    bool? enableOpacityPeephole,
    bool? enableKeyframeReduction,
    bool? enablePathSimplification,
    bool? enableResourceDeduplication,
    bool? enableStaticSubtreeAnalysis,
    bool? enableStaticParametricBaking,
    bool? enableStaticSiblingCoalescing,
    bool? enableTrackSorting,
    double? keyframeEpsilon,
    double? vertexKeyframeEpsilon,
    double? pathSimplifyTolerance,
    bool? useCompression,
    bool? useFp16Paths,
    bool? useFp16Keyframes,
    bool? useDeltaPaths,
    bool? useDeltaFloatLists,
    bool? useFastEasingHints,
    bool? pruneUnusedArtboards,
    EmbeddedImageFormat? embeddedImageFormat,
    int? embeddedImageQuality,
    int? maxEmbeddedImageDimension,
    double? maxEmbeddedImageScale,
    EmbeddedAudioFormat? embeddedAudioFormat,
    int? embeddedAudioBitrateKbps,
    bool? enableFontSubsetting,
    String? fontSubsetCharset,
  }) =>
      OptimizationConfig(
        goal: goal ?? this.goal,
        enableDeadCodeElimination:
            enableDeadCodeElimination ?? this.enableDeadCodeElimination,
        enableConstantFolding:
            enableConstantFolding ?? this.enableConstantFolding,
        enableTransformFlattening:
            enableTransformFlattening ?? this.enableTransformFlattening,
        enableGroupCollapsing:
            enableGroupCollapsing ?? this.enableGroupCollapsing,
        enableOpacityPeephole:
            enableOpacityPeephole ?? this.enableOpacityPeephole,
        enableKeyframeReduction:
            enableKeyframeReduction ?? this.enableKeyframeReduction,
        enablePathSimplification:
            enablePathSimplification ?? this.enablePathSimplification,
        enableResourceDeduplication:
            enableResourceDeduplication ?? this.enableResourceDeduplication,
        enableStaticSubtreeAnalysis:
            enableStaticSubtreeAnalysis ?? this.enableStaticSubtreeAnalysis,
        enableStaticParametricBaking:
            enableStaticParametricBaking ?? this.enableStaticParametricBaking,
        enableStaticSiblingCoalescing:
            enableStaticSiblingCoalescing ?? this.enableStaticSiblingCoalescing,
        enableTrackSorting: enableTrackSorting ?? this.enableTrackSorting,
        keyframeEpsilon: keyframeEpsilon ?? this.keyframeEpsilon,
        vertexKeyframeEpsilon:
            vertexKeyframeEpsilon ?? this.vertexKeyframeEpsilon,
        pathSimplifyTolerance:
            pathSimplifyTolerance ?? this.pathSimplifyTolerance,
        useCompression: useCompression ?? this.useCompression,
        useFp16Paths: useFp16Paths ?? this.useFp16Paths,
        useFp16Keyframes: useFp16Keyframes ?? this.useFp16Keyframes,
        useDeltaPaths: useDeltaPaths ?? this.useDeltaPaths,
        useDeltaFloatLists: useDeltaFloatLists ?? this.useDeltaFloatLists,
        useFastEasingHints: useFastEasingHints ?? this.useFastEasingHints,
        pruneUnusedArtboards: pruneUnusedArtboards ?? this.pruneUnusedArtboards,
        embeddedImageFormat: embeddedImageFormat ?? this.embeddedImageFormat,
        embeddedImageQuality: embeddedImageQuality ?? this.embeddedImageQuality,
        maxEmbeddedImageDimension:
            maxEmbeddedImageDimension ?? this.maxEmbeddedImageDimension,
        maxEmbeddedImageScale:
            maxEmbeddedImageScale ?? this.maxEmbeddedImageScale,
        embeddedAudioFormat: embeddedAudioFormat ?? this.embeddedAudioFormat,
        embeddedAudioBitrateKbps:
            embeddedAudioBitrateKbps ?? this.embeddedAudioBitrateKbps,
        enableFontSubsetting: enableFontSubsetting ?? this.enableFontSubsetting,
        fontSubsetCharset: fontSubsetCharset ?? this.fontSubsetCharset,
      );

  /// Error tolerance for keyframe reduction.
  final double keyframeEpsilon;

  /// Dedicated sub-pixel error tolerance (in artboard coordinates) for
  /// `AnimatedProperty.pathVertices` (`floatList`) keyframe reduction.
  final double vertexKeyframeEpsilon;

  /// Collinearity / RDP geometric tolerance for path simplification.
  final double pathSimplifyTolerance;

  /// Whether to zlib-compress the VANIM payload.
  final bool useCompression;

  /// Whether to quantize static path coordinates to IEEE 754 `fp16`.
  final bool useFp16Paths;

  /// Whether to quantize keyframe values to IEEE 754 `fp16`.
  final bool useFp16Keyframes;

  /// Whether to 2D delta-encode static path coordinates.
  final bool useDeltaPaths;

  /// Whether to quantized temporal-delta-encode `pathVertices` `floatList`
  /// keyframes (`CodecFlags.deltaFloatLists`).
  final bool useDeltaFloatLists;

  /// Whether to emit fast-easing runtime hint flags.
  final bool useFastEasingHints;

  /// Whether to prune secondary artboards not reachable from the selected
  /// root artboard (transitively through nested artboards / precomps), along
  /// with any unreferenced embedded images they exclusively owned.
  final bool pruneUnusedArtboards;

  /// Optional target format for embedded raster image optimization.
  final EmbeddedImageFormat embeddedImageFormat;

  /// Quality (`0..100`, where `100` uses lossless WebP) for lossy image
  /// re-encoding (JPEG and WebP).
  final int embeddedImageQuality;

  /// Optional hard cap (in pixels) on the longest side of embedded raster
  /// images. Images exceeding this dimension are downscaled proportionally
  /// while preserving logical layout dimensions on referencing nodes.
  final int? maxEmbeddedImageDimension;

  /// Optional maximum pixel density scale factor relative to each image's
  /// maximum rendered bounds across compositions (e.g. `2.0` for 2× DPR).
  final double? maxEmbeddedImageScale;

  /// Optional target format for embedded audio re-encoding.
  final EmbeddedAudioFormat embeddedAudioFormat;

  /// Target bitrate in kilobits per second for lossy audio re-encoding
  /// (snapped to the nearest supported MPEG-1 bitrate for pure-Dart MP3).
  final int embeddedAudioBitrateKbps;

  /// Whether to subset embedded TrueType/OpenType fonts to statically
  /// referenced Unicode code points via `hb-subset` (falling back to
  /// `pyftsubset`).
  final bool enableFontSubsetting;

  /// Optional explicit charset for subsetting dynamically bound fonts:
  /// `'ascii'` (`U+0020..U+007E`), `'latin1'` (`U+0020..U+007E` +
  /// `U+00A0..U+00FF`), or an explicit string of Unicode characters.
  final String? fontSubsetCharset;
}

/// Statistics collected during an optimization run.
final class OptimizationReport {
  /// Creates an [OptimizationReport].
  OptimizationReport({
    required this.goal,
    required this.nodesBefore,
    required this.nodesAfter,
    required this.tracksBefore,
    required this.tracksAfter,
    required this.keyframesBefore,
    required this.keyframesAfter,
    required this.geometriesBefore,
    required this.geometriesAfter,
    required this.paintsBefore,
    required this.paintsAfter,
    required this.pathVerbsBefore,
    required this.pathVerbsAfter,
    required this.staticSubtreesTagged,
    required this.saveLayersEliminated,
    required this.transformsFlattened,
    required this.passesRun,
  });

  /// Optimization goal that was executed.
  final OptimizationGoal goal;

  /// Node count before optimization.
  final int nodesBefore;

  /// Node count after optimization.
  final int nodesAfter;

  /// Track count before optimization.
  final int tracksBefore;

  /// Track count after optimization.
  final int tracksAfter;

  /// Total keyframe count before optimization.
  final int keyframesBefore;

  /// Total keyframe count after optimization.
  final int keyframesAfter;

  /// Geometry table entries before optimization.
  final int geometriesBefore;

  /// Geometry table entries after optimization.
  final int geometriesAfter;

  /// Paint table entries before optimization.
  final int paintsBefore;

  /// Paint table entries after optimization.
  final int paintsAfter;

  /// Total path verbs across all geometries before optimization.
  final int pathVerbsBefore;

  /// Total path verbs across all geometries after optimization.
  final int pathVerbsAfter;

  /// Number of subtrees tagged `isStaticSubtree = true`.
  final int staticSubtreesTagged;

  /// Number of `saveLayer` opacity groups pushed down into leaf paints.
  final int saveLayersEliminated;

  /// Number of static transforms baked directly into path coordinates.
  final int transformsFlattened;

  /// Ordered list of pass names executed.
  final List<String> passesRun;

  @override
  String toString() => 'OptimizationReport(goal=${goal.name}, '
      'nodes=$nodesBefore->$nodesAfter, '
      'tracks=$tracksBefore->$tracksAfter, '
      'keyframes=$keyframesBefore->$keyframesAfter, '
      'geoms=$geometriesBefore->$geometriesAfter, '
      'paints=$paintsBefore->$paintsAfter, '
      'verbs=$pathVerbsBefore->$pathVerbsAfter, '
      'staticSubtrees=$staticSubtreesTagged, '
      'saveLayersEliminated=$saveLayersEliminated, '
      'transformsFlattened=$transformsFlattened)';
}
