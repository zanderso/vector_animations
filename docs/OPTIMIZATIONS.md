# Optimization Passes (`docs/OPTIMIZATIONS.md`)

## 1. Research Background & Motivation

Rendering raw animated vector assets at 60–120 FPS in Flutter incurs four primary performance bottlenecks. These bottlenecks appear in XML SVGs, JSON Lottie trees, dense per-frame SVGA streams, and unoptimized scene graphs. Flutter's `vector_graphics_compiler`, Skia/Impeller pipelines, and vector animation research document these four issues:

1. **Runtime Parsing & Allocation Overhead**: Parsing JSON, XML, or path strings on the UI thread stalls frame budgets during asset cold-start.
2. **Expensive Offscreen Render Targets (`Canvas.saveLayer`)**: Every group with `opacity < 1.0`, non-trivial blend mode, or unnecessary container triggers GPU offscreen render-target allocation and resolve passes.
3. **Redundant Per-Frame Tessellation & Matrix Evaluation**: Re-constructing static paths (`Path`), re-evaluating parametric primitives, and multiplying static transforms every frame wastes CPU and GPU tessellation bandwidth.
4. **Dense Keyframe & Coordinate Redundancy**: Exports from After Effects, SVGA converters, and design tools emit redundant intermediate keyframes and collinear path vertices. They also emit degenerate cubic curves, duplicate styles, and unreferenced hidden layers.

`vector_animations_compiler` addresses all four bottlenecks through a multi-pass optimization pipeline. Users choose an optimization goal (`OptimizationGoal.size`, `OptimizationGoal.speed`, `OptimizationGoal.balanced`, or `OptimizationGoal.none`) via the CLI (`--optimize=...`) or Flutter's build-time asset transformer (`args: ['--optimize=size']`).

---

## 2. Size vs. Speed Trade-off Matrix

| Pass / Encoding Feature | `OptimizationGoal.size` | `OptimizationGoal.speed` | `OptimizationGoal.balanced` |
| :--- | :---: | :---: | :---: |
| 0. Stable Keyframe Sorting | Enabled | Enabled | Enabled |
| 1. Constant Folding | Enabled | Enabled | Enabled |
| 2. Keyframe Reduction (RDP) | Aggressive (`ε = 0.02`, `vε = 0.50`) | Tight (`ε = 0.001`, `vε = 0.05`) | Moderate (`ε = 0.005`, `vε = 0.20`) |
| 3. Opacity Peephole (`saveLayer` elim.) | Enabled | Enabled | Enabled |
| 4. Static Parametric Baking | Disabled (opt-in) | Disabled by default (opt-in) | Disabled (opt-in) |
| 5. Transform Flattening | Enabled | Enabled | Enabled |
| 6. Group Collapsing | Enabled | Enabled | Enabled |
| 7. Path Simplification | Aggressive (`tol = 0.35px`) | Conservative (`tol = 0.05px`) | Moderate (`tol = 0.10px`) |
| 8. Dead Code & Tree Shaking | Enabled | Enabled | Enabled |
| 9. Resource Deduplication | Enabled | Enabled | Enabled |
| 9b. Static Sibling Coalescing | Opt-in (`enableStaticSiblingCoalescing`) | Opt-in (`enableStaticSiblingCoalescing`) | Opt-in (`enableStaticSiblingCoalescing`) |
| 10. Static Subtree Analysis (`ui.Picture`) | Enabled | Enabled | Enabled |
| 11. Track Timeline Sorting | Enabled | Enabled | Enabled |
| 12a. Zlib Payload Compression | **Enabled** (level 9) | **Disabled** (zero inflate latency) | Enabled |
| 12b. IEEE 754 `fp16` Paths & Keyframes | **Enabled** (auto float32 fallback on overflow) | **Disabled** (native `float32`) | Disabled |
| 12c. 2D Coordinate Delta Encoding (`deltaPaths`) | **Enabled** | **Disabled** | Enabled |
| 12d. Float-List Delta Encoding (`deltaFloatLists`) | **Enabled** | **Disabled** | Enabled |
| 12e. Fast Cubic Easing Hints (`fastEasingHints`) | Disabled | **Enabled** | Enabled |
| 12f. Unused Artboard Pruning (`pruneUnusedArtboards`) | **Enabled** | Disabled | Disabled |
| 12g. Image Optimization (`embeddedImageFormat`) | **Auto** (`q = 80`) | **Auto** (`q = 85`) | **Auto** (`q = 85`) |
| 12h. Audio Optimization (`embeddedAudioFormat`) | **Auto** (`96 kbps`) | **Auto** (`128 kbps`) | **Auto** (`128 kbps`) |
| 12i. Font Subsetting (`enableFontSubsetting`) | **Enabled** | **Enabled** | **Enabled** |

---

## 3. Detailed Pass Descriptions

### Pass 0: Stable Keyframe Sorting (`_runKeyframeSorting`)
This pass runs an explicit stable merge sort on every track's keyframes by timestamp *before* Passes 1–2. Out-of-order inputs then simplify accurately, and equal-timestamp step pairs preserve author ordering.

### Pass 1: Constant Folding (`ConstantFoldingPass`)
This pass inspects every `IrTrack` in single-timeline animations. It finds tracks with no spatial tangents whose keyframes hold identical values (including `stringValue` within a magnitude-aware epsilon). It folds each matching track into the target node, paint, or effect's static field and removes the track. This eliminates runtime track evaluation and enables downstream static subtree caching.

### Pass 2: Keyframe Reduction (`KeyframeReductionPass`)
This pass applies two stages to every track:
1. **Duplicate Triple & Tail Pruning**: Removes interior keyframes where `prev ≈ curr ≈ next` across hold or flat spans. It also trims redundant trailing duplicate keyframes while preserving cubic overshoot curves and original endpoint timing.
2. **Error-Bounded Ramer-Douglas-Peucker (RDP)**: Recursively simplifies linear scalar, `vec2`, and `floatList` tracks. It uses `keyframeEpsilon` for transforms and scalars, `vertexKeyframeEpsilon` for `morphPath` vertex coordinate lists, and tighter sensitivity for `opacity` and `gradientStops`. This pass often eliminates 70–95% of keyframes on frame-baked formats like SVGA.

### Pass 3: Opacity Peephole / `saveLayer` Elimination (`OpacityPeepholePass`)
Inspired by `vector_graphics_compiler`, this pass eliminates expensive GPU `Canvas.saveLayer` calls:
- When a static group has `opacity < 1.0`, no blend mode/effects/mattes/masks/`ArtboardList` host, and a single un-animated child, the pass multiplies its opacity directly into the child.
- Consider a leaf `shape` node with static `opacity < 1.0`, no `nodeOpacity` DataBind, and a single un-animated paint (counting references from `IrTextConfig`, `IrTextRun`, and nodes). The pass folds node opacity into the paint's alpha (cloning shared paints if needed) and resets node opacity to `1.0`.

### Pass 4: Static Parametric Baking (`StaticParametricBakingPass`)
This opt-in pass (`enableStaticParametricBaking`) stays disabled by default across all presets. Flutter Canvas already draws native `RRect` and `Oval` primitives quickly, and parametric descriptors stay compact. When enabled, the pass converts non-animated parametric primitives (`rect`, `ellipse`, `polystar`) into explicit `staticPath` commands at compile time. It skips `layoutWidth` DataBind targets, `liveFlexNodes.rectGeometryIndex` targets, and non-positive rects.

### Pass 5: Transform Flattening (`TransformFlatteningPass`)
This pass targets static leaf shape nodes whose `staticPath` geometries belong to a single node. It skips nodes with local-space gradient shaders, masks, effects, `motionPathGeometryId`, `liveFlexNodes`, or non-uniform stroke scaling. The pass multiplies the node's 2D affine matrix directly into the path coordinates and resets the node transform to identity. This saves `Canvas.save()`, `Canvas.transform()`, and `Canvas.restore()` on every frame.

### Pass 6: Group Collapsing (`GroupCollapsingPass`)
This pass finds static `NodeKind.group` containers with identity transform, opacity `1.0`, `srcOver` blend mode, full frame coverage (`<= minInPoint` and `>= outPoint`), and no masks, mattes, effects, listeners, `liveConstraints`, `liveFlexNodes`, or `ArtboardLists`. It re-parents all children directly to the group's parent. It then compacts node IDs across tracks, listeners, constraints, live flex nodes, skins, and ViewModel DataBinds.

### Pass 7: Path Simplification (`PathSimplificationPass`)
This pass processes every un-animated `staticPath` (excluding `motionPathGeometryId` paths):
- Drops duplicate consecutive `moveTo` commands and microscopic zero-length `lineTo` segments (preserving round/square-cap dot subpaths).
- Collapses collinear consecutive `lineTo` chains using true point-to-segment distance without chained drift.
- Demotes degenerate straight `cubicTo` and `quadTo` curves (whose control points lie within `pathSimplifyTolerance` of the chord) into `lineTo`. This saves 4 floats per cubic and reduces GPU curve tessellation cost.

### Pass 8: Dead Code & Unused Resource Elimination (`DeadCodeEliminationPass`)
This pass removes statically invisible (`visible == false`) or zero-opacity (`opacity <= 1e-4`) nodes and their unreferenced subtrees. It preserves matte sources, `NodeKind.solo` children, `NodeKind.bone` skeletons, `liveConstraints`, `liveFlexNodes`, listeners, DataBind targets, and animated nodes. It then tree-shakes the reference graph over `geometries`, `paints`, `shaders`, `effects`, and orphaned `textConfigs`, remapping all IDs densely.

### Pass 9: Resource Deduplication (`ResourceDeduplicationPass`)
This pass content-hashes un-animated `IrPaint` and `IrGeometry` entries (excluding `paintColor`/`layoutWidth` DataBind and `liveFlexNodes.rectGeometryIndex` targets). It interns duplicates to shared table indices, cutting binary size and runtime `ui.Path`/`ui.Paint` allocations.

### Pass 9b: Static Sibling Coalescing (`StaticSiblingCoalescingPass`)
This opt-in VANIM-specific pass (`enableStaticSiblingCoalescing`) merges consecutive static sibling leaf shapes into a single compound `IrNode` to cut `Canvas.drawPath` calls. Eligible siblings share identical paint lists, frame lifespans (`inFrame`/`outFrame`), blend modes, and a non-`solo` parent. The pass skips `uvMesh`, `skins`, `followPaths`, `liveFlexNodes`, and `DataBind` targets. The compiler keeps this pass disabled for GLSL and Flutter GPU backends, where those backends prefer per-shape bounds and ear-clipping.

### Pass 10: Static Subtree Analysis (`StaticSubtreeAnalysisPass`)
This pass runs a bottom-up dataflow analysis across each composition's scene graph. It checks tracks across *all* clips in `doc.animations` (not only the first clip) plus live flex, constraint, and ViewModel targets. The pass tags each maximal `group` or `shape` subtree with `isStaticSubtree = true` when it has zero dynamic properties, zero animated descendant paints/shaders/geometries/effects, and full active frame coverage. At runtime, `vector_animations` records each tagged subtree once into a `ui.Picture` and replays it via `canvas.drawPicture()` in $O(1)$ per frame.

### Pass 11: Track Timeline Sorting (`TrackTimelineSortingPass`)
This pass sorts tracks by `(targetKind, compositionIndex, targetId, property)` for sequential memory access and $O(1)$ cursor-cached playback evaluation.

### Pass 12: Encoding, Compression & Media Optimization (`EncodingConfigurationPass` & `MediaOptimizer`)
This pass sets VANIM header flags and runs post-IR media optimization from the optimization configuration (all disabled in `OptimizationGoal.none`):
- **Size mode**: Sets `compressed | fp16Paths | fp16Keyframes | deltaPaths | deltaFloatLists` and `pruneUnusedArtboards: true`. `VectorAnimationsCodec.encode` falls back to `float32` if any path or keyframe coordinate exceeds safe IEEE 754 half-precision range (`>= 65504`). Enables automatic image (`q = 80`), audio (`96 kbps`), and font optimization.
- **Speed mode**: Sets `staticSubtreeHints | fastEasingHints` with uncompressed `float32` for instant zero-inflate decode. `fastEasingHints` instructs `AnimationEvaluator` to maintain a bounded 256-entry 65-sample cubic-Bézier LUT cache for $O(1)$ easing lookups. Enables automatic image (`q = 85`), audio (`128 kbps`), and font optimization for faster asset loading.
- **Balanced mode**: Sets `compressed | deltaPaths | deltaFloatLists | staticSubtreeHints | fastEasingHints` with automatic image (`q = 85`), audio (`128 kbps`), and font optimization.
- **Image optimization (`--image-format=auto|original|webp|png|jpeg`, `--image-quality`)**: Decodes PNG, JPEG, and raw `rgba8888` sprites with `package:image` to inspect real pixel transparency. Strips unused alpha channels on opaque RGBA images, evaluates JPEG only on opaque images, and tries WebP via `cwebp` or `magick` when installed. Replaces an image payload only when a candidate is strictly smaller.
- **Audio optimization (`--audio-format=auto|original|mp3|ogg`, `--audio-bitrate`)**: Re-encodes uncompressed `wav` clips to MP3 in pure Dart using `package:wav` and `package:glint_audio_pure`. Falls back to `ffmpeg` for `flac`, non-MPEG-1 WAV sample rates, and Ogg Vorbis. Keeps already-lossy streams (`mp3`, `ogg`, `m4a`) untouched in `auto` mode and replaces payloads only when strictly smaller. Converting `wav` to `mp3` also stores audio raw in `CodecFlags.rawAudioTrailer` with zero runtime zlib decompression.
- **Font subsetting (`--[no-]subset-fonts`)**: Collects statically referenced Unicode code points from `IrTextConfig`, `IrTextRun`, `AnimatedProperty.textValue` keyframes, and ellipsis (`U+2026`) when `overflow == 3`. Subsets TTF and OTF assets with `hb-subset` (falling back to `pyftsubset`) and skips any font family targeted by a dynamic ViewModel `DataBindTargetKind.textRun` binding. Keeps original fonts when no subsetter binary exists on `PATH` or when output is not smaller.

> Note: On very small vector files (<1 KB compressed), `balanced` mode can occasionally beat `size` mode by a few bytes. This happens because `fp16` bit-patterns carry slightly higher zlib entropy than exact `float32` constants.
