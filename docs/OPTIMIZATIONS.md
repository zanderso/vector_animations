# Optimization Passes (`docs/OPTIMIZATIONS.md`)

## 1. Research Background & Motivation

Rendering raw animated vector assets (XML SVGs, JSON Lottie trees, dense per-frame SVGA streams, or unoptimized scene graphs) at 60–120 FPS in Flutter incurs four primary performance bottlenecks documented across Flutter's `vector_graphics_compiler`, Skia/Impeller graphics pipelines, and vector animation research:

1. **Runtime Parsing & Allocation Overhead**: Parsing JSON/XML/path strings on the UI thread stalls frame budgets during asset cold-start.
2. **Expensive Offscreen Render Targets (`Canvas.saveLayer`)**: Every group with `opacity < 1.0`, non-trivial blend mode, or unnecessary container triggers GPU offscreen render-target allocation and resolve passes.
3. **Redundant Per-Frame Tessellation & Matrix Evaluation**: Re-constructing static paths (`Path`), re-evaluating parametric primitives, and multiplying static transforms every frame wastes CPU and GPU tessellation bandwidth.
4. **Dense Keyframe & Coordinate Redundancy**: Exports from After Effects, SVGA converters, and design tools emit redundant intermediate keyframes, collinear path vertices, degenerate cubic curves, duplicate styles, and unreferenced hidden layers.

`vector_animations_compiler` addresses all four bottlenecks via a multi-pass optimization pipeline with user-selectable goals (`OptimizationGoal.size`, `OptimizationGoal.speed`, `OptimizationGoal.balanced`, and `OptimizationGoal.none`), selectable via either the CLI (`--optimize=...`) or Flutter's build-time asset transformer (`args: ['--optimize=size']`).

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
| 12g. WebP Image Re-Encoding (`embeddedImageFormat`) | Opt-in (`--image-format=webp`) | Opt-in (`--image-format=webp`) | Opt-in (`--image-format=webp`) |

---

## 3. Detailed Pass Descriptions

### Pass 0: Stable Keyframe Sorting (`_runKeyframeSorting`)
Runs an explicit stable merge sort on every track's keyframes by timestamp *before* Passes 1–2 so out-of-order inputs simplify accurately and equal-timestamp step pairs preserve author ordering.

### Pass 1: Constant Folding (`ConstantFoldingPass`)
Inspects every `IrTrack` in single-timeline animations. If all keyframes hold identical values (including `stringValue` and scaled magnitude-aware epsilon) with no spatial tangents, the track is folded directly into the target node/paint/effect's static field and deleted. This eliminates runtime track evaluation and enables downstream static subtree caching.

### Pass 2: Keyframe Reduction (`KeyframeReductionPass`)
Applies two stages to every track:
1. **Duplicate Triple & Tail Pruning**: Removes interior keyframes where `prev ≈ curr ≈ next` across hold/flat spans, and trims redundant trailing duplicate keyframes while preserving cubic overshoot curves and original endpoint timing.
2. **Error-Bounded Ramer-Douglas-Peucker (RDP)**: Recursively simplifies linear scalar, `vec2`, and `floatList` tracks (using `keyframeEpsilon` for transforms/scalars and `vertexKeyframeEpsilon` for `morphPath` vertex coordinate lists, with tighter sensitivity for `opacity` and `gradientStops`). Particularly effective on frame-baked formats like SVGA (often eliminating 70–95% of keyframes).

### Pass 3: Opacity Peephole / `saveLayer` Elimination (`OpacityPeepholePass`)
Inspired by `vector_graphics_compiler`, this pass eliminates expensive GPU `Canvas.saveLayer` calls:
- If a static group has `opacity < 1.0`, no blend mode/effects/mattes/masks/`ArtboardList` host, and a single un-animated child, its opacity is multiplied directly into the child.
- If a leaf `shape` node has static `opacity < 1.0`, no `nodeOpacity` DataBind, and a single un-animated paint (counting references from `IrTextConfig` and `IrTextRun` as well as nodes), the node opacity is folded into the paint's alpha (cloning shared paints if needed) and node opacity resets to `1.0`.

### Pass 4: Static Parametric Baking (`StaticParametricBakingPass`)
Available as an opt-in pass (`enableStaticParametricBaking`, disabled by default across all presets because Flutter Canvas already draws native `RRect`/`Oval` primitives quickly and parametric descriptors stay compact). When enabled, converts non-animated parametric primitives (`rect`, `ellipse`, `polystar`, skipping `layoutWidth` DataBind and `liveFlexNodes.rectGeometryIndex` targets as well as non-positive rects) into explicit `staticPath` commands at compile time.

### Pass 5: Transform Flattening (`TransformFlatteningPass`)
For static leaf shape nodes whose geometries are unshared `staticPath`s (and without local-space gradient shaders, masks, effects, `motionPathGeometryId`, `liveFlexNodes`, or non-uniform stroke scaling), multiplies the node's 2D affine matrix directly into the path coordinates and resets the node transform to identity—saving `Canvas.save()`, `Canvas.transform()`, and `Canvas.restore()` on every frame.

### Pass 6: Group Collapsing (`GroupCollapsingPass`)
Finds static `NodeKind.group` containers with identity transform, opacity `1.0`, `srcOver` blend mode, no masks/mattes/effects/listeners/`liveConstraints`/`liveFlexNodes`/`ArtboardLists`, and full frame coverage (`<= minInPoint` and `>= outPoint`). Re-parents all children directly to the group's parent and compacts node IDs across tracks, listeners, constraints, live flex nodes, skins, and ViewModel DataBinds.

### Pass 7: Path Simplification (`PathSimplificationPass`)
Processes every un-animated `staticPath` (excluding `motionPathGeometryId` paths):
- Drops duplicate consecutive `moveTo` commands and microscopic zero-length `lineTo` segments (preserving round/square-cap dot subpaths).
- Collapses collinear consecutive `lineTo` chains using true point-to-segment distance without chained drift.
- Demotes degenerate straight `cubicTo` and `quadTo` curves (whose control points lie within `pathSimplifyTolerance` of the chord) into `lineTo`, saving 4 floats per cubic and reducing GPU curve tessellation cost.

### Pass 8: Dead Code & Unused Resource Elimination (`DeadCodeEliminationPass`)
Removes statically invisible (`visible == false`) or zero-opacity (`opacity <= 1e-4`) nodes and their unreferenced subtrees (preserving matte sources, `NodeKind.solo` children, `NodeKind.bone` skeletons, `liveConstraints`, `liveFlexNodes`, listeners, DataBind targets, and animated nodes), then performs reference-graph tree-shaking over `geometries`, `paints`, `shaders`, `effects`, and orphaned `textConfigs`, remapping all IDs densely.

### Pass 9: Resource Deduplication (`ResourceDeduplicationPass`)
Content-hashes un-animated `IrPaint` and `IrGeometry` entries (excluding `paintColor`/`layoutWidth` DataBind and `liveFlexNodes.rectGeometryIndex` targets) and interns duplicates to shared table indices, cutting both binary size and runtime `ui.Path`/`ui.Paint` allocations.

### Pass 9b: Static Sibling Coalescing (`StaticSiblingCoalescingPass`)
Opt-in VANIM-specific pass (`enableStaticSiblingCoalescing`) that merges consecutive static sibling leaf shapes sharing identical paint lists, frame lifespans (`inFrame`/`outFrame`), blend modes, and non-`solo` parent into a single compound `IrNode` (guarding against `uvMesh`, `skins`, `followPaths`, `liveFlexNodes`, and `DataBind` targets) to cut `Canvas.drawPath` calls. Kept disabled for GLSL and Flutter GPU backends where per-shape bounds and ear-clipping are preferred.

### Pass 10: Static Subtree Analysis (`StaticSubtreeAnalysisPass`)
Performs a bottom-up dataflow analysis across each composition's scene graph (checking tracks across *all* clips in `doc.animations`, not just the first clip, as well as live flex / constraint / ViewModel targets). Any maximal `group` or `shape` subtree with zero dynamic properties, zero animated descendant paints/shaders/geometries/effects, and full active frame coverage is tagged `isStaticSubtree = true`. At runtime, `vector_animations` records each tagged subtree once into a `ui.Picture` and replays it via `canvas.drawPicture()` in $O(1)$ per frame.

### Pass 11: Track Timeline Sorting (`TrackTimelineSortingPass`)
Sorts tracks by `(targetKind, compositionIndex, targetId, property)` for sequential memory access and $O(1)$ cursor-cached playback evaluation.

### Pass 12: Encoding, Compression & Asset Configuration (`EncodingConfigurationPass`)
Sets VANIM header flags and post-IR asset transforms according to the optimization configuration:
- **Size mode**: `compressed | fp16Paths | fp16Keyframes | deltaPaths | deltaFloatLists` + `pruneUnusedArtboards: true`. `VectorAnimationsCodec.encode` automatically falls back to `float32` if any path or keyframe coordinate exceeds safe IEEE 754 half-precision range (`>= 65504`).
- **Speed mode**: `staticSubtreeHints | fastEasingHints` (uncompressed `float32` for instant zero-inflate decode; `fastEasingHints` instructs `AnimationEvaluator` to maintain a bounded 256-entry 65-sample cubic-Bézier LUT cache for $O(1)$ easing lookups).
- **Balanced mode**: `compressed | deltaPaths | deltaFloatLists | staticSubtreeHints | fastEasingHints`.
- **WebP re-encoding (`--image-format=webp`)**: Opt-in lossless/lossy re-encoding of embedded PNG/JPEG rasters via `cwebp` (or ImageMagick `magick`) for VANIM and Flutter GPU outputs, replacing payloads only when strictly smaller and emitting an explicit compiler warning when neither external binary is installed on `PATH`.

> Note: On very small vector files (<1 KB compressed), `balanced` mode can occasionally beat `size` mode by a few bytes because `fp16` bit-patterns carry slightly higher zlib entropy than exact `float32` constants.
