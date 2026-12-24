# GLSL Fragment Shader Lowering & Runtime (`docs/GLSL.md`)

## 1. Overview

The GLSL backend (`GlslShaderBackend` in `vector_animations_compiler`) compiles an optimized `IrDocument` directly into a self-contained **Flutter Impeller GLSL 460 fragment shader** (`.frag`) using `#version 460 core` and `#include <flutter/runtime_effect.glsl>`.

At build time, Flutter's `impellerc` compiles the `.frag` file (declared under `flutter: shaders:` in `pubspec.yaml`) into a native Impeller shader archive (Metal/Vulkan/GLES). At runtime, `vector_animations_glsl` renders the **entire animation in a single `canvas.drawRect(...)` draw call** with only 4 float uniforms (`uSize.xy`, `uFrame`, `uDpr`). This yields near-zero UI-thread CPU overhead (`~2 µs/frame`) for self-contained vector UI icons, loaders, and decorative loops.

```mermaid
flowchart LR
  IR["Optimized IrDocument"] --> GLSL_BE["GlslShaderBackend"]
  GLSL_BE -->|"Flatten paths, pack const LUTs, build 8x8 tile grid"| FRAG["Standalone GLSL 460 (.frag)"]
  FRAG -->|"flutter: shaders: (impellerc AOT)"| IPLR["Impeller RuntimeEffect Shader"]
  IPLR -->|"uSize, uFrame, uDpr (1 drawRect)"| RT["VectorAnimationShader (vector_animations_glsl)"]
```

---

## 2. Shader Uniform & Coordinate Contract

Every generated `.frag` shader exposes the exact same 4-float uniform interface:

```glsl
#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;   // Target logical rect size (width, height)
uniform float uFrame; // Current animation frame in [inPoint, outPoint]
uniform float uDpr;   // Physical-to-logical pixel ratio for exact AA pitch
out vec4 fragColor;   // Premultiplied RGBA output
```

- The shader maps `FlutterFragCoord().xy` into design-space coordinates `(0..width, 0..height)` using aspect-preserving `uSize`. `uDpr` scales the analytic signed-distance antialiasing width so edges stay crisp at 1×, 2×, and 3× DPR.
- The shader accumulates all color outputs and layer composites in premultiplied RGBA (`srcOver`, `multiply`, `screen`, `overlay`, `darken`, `lighten`, `colorDodge`, `colorBurn`, `hardLight`, `softLight`, `difference`, `exclusion`, `hue`, `saturation`, `color`, `luminosity`, `plus`).

---

## 3. Compile-Time Lowering (`GlslShaderBackend`)

`GlslShaderOptions` configures `GlslShaderBackend` (`vector_animations_compiler/lib/src/backend/glsl_shader_backend.dart`):

| Option | Default | Purpose |
| :--- | :---: | :--- |
| `flattenTolerance` | `0.25` | Max chord error (design units) when flattening Bézier curves into polyline segments. |
| `maxSubdivisionsPerCurve` | `20` | Hard cap on subdivisions per Bézier segment. |
| `maxTotalSegments` | `4000` | Soft budget for total flattened segments before emitting a complexity warning. |
| `clipIndex` | `0` | Animation clip index to emit (defaults to clip 0). |
| `enableTileGrid` | `true` | Emit a compile-time spatial tile grid for scenes with `>= 8` drawable passes. |
| `tileGridDim` | `8` | Tile grid dimension per axis (`8×8 = 64` tiles). |

### 3.1 Six Impeller-Focused GPU Optimizations

1. **Global `const` Segment & Path Tables + Single-Site Hoisted Evaluators**
   - The backend packs all flattened polylines into flat `const` arrays: `SEGS` (`vec4(x0, y0, x1, y1)`), `SEG_LENS` (cumulative arc lengths for trim/dash), `PATH_BBOX` (per-path AABB for early reject), and `PATH_META`.
   - Inlining separate path-walking loops at every shape site causes `spirv-opt` loop duplication and 20×–80× larger IPLR binaries. Instead, the shader emits a **single hoisted dynamic evaluator per path kind** after the item dispatcher. Supported kinds include fill, compound fill, stroke, round/square cap stroke, miter join stroke, trim stroke, dash stroke, and morph path.
2. **Analytic SDF Fast Paths**
   - Parametric primitives (`GeometryKind.rect` with corner radius, `GeometryKind.ellipse`, `GeometryKind.polystar`) evaluate exact closed-form 2D signed distance functions (`sdRoundRect`, `sdEllipse`, `sdPolystar`) directly in local space with zero polyline segments.
3. **Preamble-Hoisted `const` Keyframe Tables & $O(\log N)$ Binary Search**
   - The backend packs unique scalar, `vec2` (including spatial Bézier position tangents), color, gradient-stop, and affine-matrix tracks into `const` keyframe tables. The shader evaluates them **once in uniform control flow at the top of `main()`**.
   - On Apple Silicon Metal (AGX) and modern Vulkan drivers, this enables **fragment-preamble hoisting**. The GPU then runs animation track math once per draw call instead of once per pixel.
   - The backend pre-samples motion paths (`motionPathGeometryId`) into a `const` `MOTION_SAMP` table for $O(1)$ lookup with optional auto-orient.
4. **Packed `const` Morph Vertex Tables (`MORPH_V`, `KF_MORPH`)**
   - Animated `morphPath` tracks pack fixed-topology keyframes into flat `const` vertex tables. The shader evaluates them via binary search and one shared vertex loop, avoiding per-thread stack array copies.
5. **Compile-Time 8×8 Spatial Tile Grid Culling (`TILE_RANGE`, `TILE_ITEMS`)**
   - For scenes with `>= 8` drawable passes, `GlslShaderBackend` computes conservative animated world-space AABBs across the full timeline for every drawable item. It then bins item indices into an `8×8` (`64`-tile) screen-space grid.
   - Each fragment computes its tile index once and iterates only over the items overlapping its tile, skipping unrelated shapes across the rest of the canvas.
   - Even-odd winding uses native integer bitwise ops (`(wn & 1) != 0`), avoiding float `mod()` overhead.
6. **Compile-Time Static Transform Inversion & Dynamic Repeater Loops**
   - The compiler multiplies and inverts static ancestor transform chains at compile time into 2D affine multiply-adds plus a constant AA scale factor. This eliminates per-pixel `mat3` construction, `invAffine()`, and `sqrt()`.
   - Repeaters emit a compact GLSL `for` loop rather than unrolling repeated geometry.

### 3.2 Strokes, Gradients, Masks & Precomps
- **Strokes**: The shader evaluates strokes via minimum point-to-segment distance against `0.5 * strokeWidth`. It supports `butt`/`round`/`square` caps, `round`/`bevel`/`miter` joins, `trimStart`/`trimEnd`/`trimOffset` (via `SEG_LENS`), and animated dash patterns (`dashArray`/`dashOffset`).
- **Gradients**: Linear and radial (with focal point) gradients evaluate in local shape space with stop interpolation and `clamp`/`repeated`/`mirror`/`decal` tile modes.
- **Vector Masks**: Per-layer boolean vector masks (`add`, `subtract`, `intersect`, `difference`) modulate layer coverage before compositing.
- **Precompositions**: The backend inlines simple non-time-remapped precomps into the flat pass list during lowering.

---

## 4. Runtime Integration (`vector_animations_glsl`)

`package:vector_animations_glsl` provides:
- **`VectorAnimationShader.asset(...)` / `VectorAnimationShader.program(...)`**: Stateful widget managing asynchronous `ui.FragmentProgram.fromAsset(...)` loading (with load-generation guards against stale swaps), `placeholderBuilder`, `errorBuilder`, and either an internal `Ticker` or synchronization with an external `VectorAnimationController`.
- **`VectorAnimationShaderPainter`**: `CustomPainter` that lazily allocates and reuses a single `ui.FragmentShader` instance across `paint()` calls. It applies `BoxFit`, `Alignment`, and `designSize` transforms (scaling `uDpr` proportionally to layout scale) and deterministically releases the native shader handle on `dispose()`.

---

## 5. Compilation, Usage & Feature Gates

### Why `.frag` Shaders Use `flutter: shaders:` (Not Asset Transformers)
Flutter's `flutter: shaders:` build step invokes `impellerc` directly on `.frag` files and does not support `transformers:`. Compile `.frag` shaders via the CLI:

```sh
dart run vector_animations_compiler -i assets/spinner.svg -o shaders/spinner.frag --output-format=glsl
```

Declare the compiled shader in `pubspec.yaml`:

```yaml
dependencies:
  vector_animations_glsl: ^0.1.0

flutter:
  shaders:
    - shaders/spinner.frag
```

Render it with `VectorAnimationShader`:

```dart
VectorAnimationShader.asset(
  'shaders/spinner.frag',
  outPoint: 60.0,
  duration: const Duration(seconds: 1),
  designSize: const Size(128, 128),
  fit: BoxFit.contain,
)
```

### `BackendSelector` Disqualification Gates
A standalone GLSL fragment shader executes in a single pass with no external textures, CPU font shaper, or state machine runtime. Therefore, `BackendSelector` automatically disqualifies `OutputFormat.glslShader` when an animation uses:
- Interactive StateMachines, pointer listeners, ViewModels, `DataBindings`, or `ArtboardLists`
- `NodeKind.text` or embedded raster images (`doc.images`)
- Skeletal skinning (`doc.skins`), `NodeKind.bone`, `NodeKind.solo`, or deformable `uvMesh`
- Track mattes (`MatteMode != none`) or offscreen post-effects (`gaussianBlur`, `dropShadow`, `tint`, `colorMatrix`, `fillOverlay`)
- Dynamic precomp `timeRemap`, animated `roundCorners`, animated `repeater.copies`, or sweep gradients
- High pixel/segment complexity where fragment overdraw exceeds VANIM or Flutter GPU cost under `SelectionContext`
