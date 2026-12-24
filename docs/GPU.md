# Flutter GPU Lowering & Runtime (`docs/GPU.md`)

## 1. Overview

The Flutter GPU backend (`FlutterGpuBackend` in `vector_animations_compiler`) lowers an optimized `IrDocument` ahead-of-time into a compact, GPU-ready `.vgpu` binary (`VgpuCodec` in `vector_animations_codec`). The opt-in `vector_animations_gpu` runtime (`package:flutter_gpu`) consumes this binary.

Canvas-based VANIM rendering builds Flutter `ui.Path` objects and records `Canvas` commands on the UI thread. By contrast, the Flutter GPU target moves curve tessellation to **compile time**. It runs per-frame animation evaluation, vertex morphing, skeletal skinning, and instanced transforms on **GPU compute shaders** driving hardware **4× MSAA** rasterization.

```mermaid
flowchart LR
  IR["Optimized IrDocument"] --> GPU_BE["FlutterGpuBackend"]
  GPU_BE -->|"AOT flatten, ear-clip / fan, stroke ribbons, gradient LUT, SSBO packs"| VGPU[".vgpu Binary (VgpuCodec)"]
  VGPU -->|"Upload once on load"| UPLOAD["FlutterGpuAnimation (Static DeviceBuffers + LUT & Image Textures)"]

  subgraph Frame["Per-Frame GPU Execution (FlutterGpuRenderer)"]
    direction TB
    C1["Compute 1: NodeEval (node_eval.comp)"]
    C2["Compute 2: InstanceEval (instance_eval.comp)"]
    C3["Compute 3: MorphEval (morph_eval.comp)"]
    C4["Compute 4: SkinEval (skin_eval.comp)"]
    RP["4x MSAA RenderPass (Command Tape Replay)"]
    C1 --> C2 --> C3 --> C4 --> RP
  end

  UPLOAD --> Frame
```

---

## 2. Compile-Time Lowering (`FlutterGpuBackend`)

`FlutterGpuBackend` (`vector_animations_compiler/lib/src/backend/flutter_gpu_backend.dart`) compiles an `IrDocument` in a deterministic multi-stage lowering pipeline controlled by `FlutterGpuOptions`:

| Option | Default | Purpose |
| :--- | :---: | :--- |
| `flattenTolerance` | `0.12` | Max chord error (design units) when adaptively flattening quadratic and cubic Béziers. |
| `maxSubdivisionsPerCurve` | `24` | Hard cap on subdivisions per Bézier segment. |
| `clipIndex` | `0` | Default timeline clip when single-clip lowering is active. |
| `compress` | `true` | Zlib-compress the `.vgpu` body (`kVgpuFlagCompressed`). |
| `enableStaticBatching` | `true` | Merge consecutive fully static solid shapes into one `drawStaticBatch` draw call. |
| `enableEarClipping` | `true` | Triangulate simple non-self-intersecting concave polygons AOT into direct draws instead of 2-pass stencil-then-cover. |
| `enableStateMachine` | `null` (auto) | Pack all clips and `stateMachineBytes` for GPU state machines (`kVgpuFlagHasStateMachine`). Auto-enables for compact interactive scenes (`totalRootNodes <= 64`). |

### 2.1 Track & Multi-Clip Interning
- `FlutterGpuBackend` lowers every animated IR track into two flat GPU compute SSBO arrays:
  - **`TrackHeaders`** (`uvec4(kfOffset, kfCount, valueType, strideFloats)` per track).
  - **`KeyframeFloats`** (packed timestamps, values, interpolation mode, cubic Bézier easing handles, and optional spatial tangents).
- The backend pre-samples motion paths (`motionPathGeometryId`) into a flat `MotionSamples` SSBO (`vec4(x, y, angle, 0.0)`) for $O(1)$ tangent and auto-orient lookups in `NodeEval`.
- When multi-clip StateMachine support is active (`kVgpuFlagHasStateMachine`), the backend lays out tracks in a uniform `(clipIdx * clipTrackStride + slot)` grid. `NodeEval`, `InstanceEval`, and `MorphEval` then blend up to **8 active weighted clips** (`FrameParams.clip0..clip7`) directly on the GPU.

### 2.2 Scene Graph Flattening & Dead-Node Pruning
- `FlutterGpuBackend` traverses compositions in pre-order (inlining `precomp` compositions and composing their `timeRemap` and start-time offsets). It writes flat `NodeStatics` records (`10 vec4` = 40 floats per node) storing parent indices, rest TRS/skew/affine transforms, frame lifespans, and track slot indices.
- Drawable shapes, strokes, images, and repeaters allocate `DrawDefs` records (`9 vec4` per draw instance, with slot 0 holding the root viewport). Repeaters also allocate `RepeaterDefs` (`4 vec4` per repeater) so they execute via **hardware instancing** (`instanceCount = copies`).
- After command emission, `_pruneDeadNodes()` compacts unreferenced nodes while preserving parent chains and bone/skin node indices.

### 2.3 AOT Geometry Lowering (Fills, Strokes, Morphs, Skins, Images)
1. **Adaptive Curve Flattening**: The backend adaptively subdivides quadratic and cubic Bézier curves within `flattenTolerance` (capped by `maxSubdivisionsPerCurve`). It tessellates parametric primitives (`rect`, `ellipse`, `polystar`) directly. Animated parametric shapes emit morph poses or instanced scale transforms.
2. **Fill Triangulation Strategy (3 Tiers)**:
   - **Static Batch Coalescing (`VgpuCmdOp.drawStaticBatch`)**: Merges consecutive fully static, world-transform-static solid shapes that share one blend mode and clip mask. The backend bakes their world-transformed triangles into a single `StaticFillPipeline` draw call.
   - **Direct Convex / Ear-Clipped Fill (`VgpuCmdOp.drawFillDirect`)**: Triangulates convex polygons and simple non-self-intersecting concave polygons (when `enableEarClipping` is true) AOT into a single-pass `FillPipeline` draw.
   - **Hardware Stencil-Then-Cover (`VgpuCmdOp.drawFillStencilCover`)**: Handles complex, multi-subpath, self-intersecting, and morphed/skinned concave paths. The backend emits an origin-anchored triangle fan (`StencilPipeline`) that writes winding count or parity into the stencil buffer for `nonZero` or `evenOdd` fill rules. It follows with a tight bounding cover quad (`FillPipeline`) that tests and clears stencil bits.
3. **Pre-Tessellated Stroke Ribbons (`VgpuCmdOp.drawStroke`)**:
   - The backend expands centerlines AOT into triangle ribbons. Each vertex encodes perpendicular offset, normalized arc length `v_arc.x` (`[0, 1]`), raw arc length `v_arc.y`, total subpath length, and an open/closed flag.
   - Dynamic stroke width expansion runs in `stroke.vert`. Meanwhile, `stroke.frag` evaluates **animated `trimStart`/`trimEnd`/`trimOffset`**, **animated dashes (`dashOffset`, `dashPeriod`, `dashOn`)**, and **smooth `fwidth`-antialiased round/square caps** analytically per fragment without CPU re-tessellation.
   - Overlapping semi-transparent strokes optionally enable a stencil guard to prevent double-alpha seams at joins.
4. **GPU Vertex Morphs (`MorphEval`)**:
   - The backend flattens animated `morphPath` and deformable `uvMesh` keyframes to a shared topology. It packs them into `MorphGroups` (`2 uvec4`/group), `MorphVertMap` (`uvec2(groupIdx, localVertIdx)`), `MorphPoses` (`vec2[]`), and (for multi-clip assets) `MorphClips` (`uvec2(trackIdx, poseBaseVec2Offset)`).
   - `morph_eval.comp` interpolates vertices directly into `DynamicVertices` (`VertexBuffer` slot 0).
5. **GPU 2D Skeletal Skinning (`SkinEval`)**:
   - The backend packs Rive `IrGeometrySkin` bindings into `SkinGroups`, `SkinTendons` (inverse bind 2D affine matrices + `boneNodeIdx`), `SkinVertices` (base `(x, y)` + packed 4-bone indices and weights), and `SkinVertMap` (`kVgpuFlagHasSkins`).
   - `skin_eval.comp` composes live bone world matrices from `NodeLocals` and writes skinned 2D LBS positions directly into `DynamicVertices`.
6. **Gradients & Embedded Rasters**:
   - The backend bakes every linear, radial (with focal point), and sweep gradient into a shared **256×N RGBA8 gradient LUT texture** (`grad_lut`). Animated `gradientStops` bake keyframe rows and interpolate smoothly between adjacent LUT rows in `fill.frag` and `stroke.frag`, honoring `clamp`, `repeated`, `mirror`, and `decal` tile modes.
   - The `.vgpu` image table stores embedded raster images (`png`, `jpeg`, `webp`, `rgba8888`). The renderer draws them via `ImagePipeline` (static quads / static UV meshes) or `ImageMorphPipeline` (dynamic `DynamicVertices` + static UV buffer).

### 2.4 Clipping, Offscreen Targets, Mattes & Post-Effects
- **Vector Clips (`pushClip` / `popClip`)**: `StencilPipeline` renders clips into reserved high stencil bits (`0x80` and `0x40`). Up to 2 nested vector clip masks compose with stencil-then-cover fills, which use the lower 6 stencil bits.
- **Offscreen Subtrees (`beginOffscreen` / `compositeOffscreen`)**: The renderer draws offscreen subtrees into RGBA textures and composites them back through `BlitPipeline` (`blit.frag`). Offscreen targets handle group opacity, track mattes (`alpha`, `alphaInverted`, `luma`, `lumaInverted`), two-pass 33-tap separable Gaussian blur, and drop shadow. They also handle two-color luminance tint, solid fill overlay, color matrix, and top-level **programmable W3C blend modes** (`overlay` through `luminosity`).

---

## 3. Runtime Execution (`vector_animations_gpu`)

### 3.1 Shared Shader Bundle & Pipeline Cache
All `.vgpu` assets share a single pre-compiled shader bundle (`packages/vector_animations_gpu/assets/vector_gpu.shaderbundle`, rebuilt across Metal/Vulkan/GLES/GL via `vector_animations_gpu/tool/build_shader_bundle.dart`). `FlutterGpuPipelineCache` loads it once:

- **4 Compute Pipelines**:
  1. `nodeEvalPipeline` (`node_eval.comp`) — evaluates per-node animation tracks and local 2D affine transforms into `NodeLocals`.
  2. `instanceEvalPipeline` (`instance_eval.comp`) — walks parent chains to compose world transforms, and evaluates repeater instances and animated paints/gradients/trim/dash into `InstanceOut` (96 bytes/instance, bound directly as `VertexStepMode.instance`).
  3. `morphEvalPipeline` (`morph_eval.comp`) — evaluates morphed path and UV mesh vertices into `DynamicVertices`.
  4. `skinEvalPipeline` (`skin_eval.comp`) — evaluates 4-bone 2D affine LBS skinning into `DynamicVertices`.
- **7 Render Pipelines**:
  `StaticFillPipeline`, `FillPipeline`, `StencilPipeline`, `StrokePipeline`, `ImagePipeline`, `ImageMorphPipeline`, and `BlitPipeline`.

### 3.2 Per-Frame Dispatch & CPU Compute Fallback
1. `FlutterGpuAnimation.fromBytes(bytes)` decodes `.vgpu` and uploads static vertex/index/SSBO buffers and gradient/image textures once. When header flags enable `kVgpuFlagHasStateMachine`, it also instantiates `StateMachineRunner`.
2. Each frame, `FlutterGpuRenderer.renderFrame(...)`:
   - Uploads the 10-`vec4` `FrameParams` uniform block (viewport transform, frame/counts, and up to 8 active clip weights).
   - Dispatches `NodeEval` → `InstanceEval` → `MorphEval` → `SkinEval` in a single compute pass (or runs a deterministic **CPU host-buffer compute fallback** producing identical pixels when `supportsCompute` is false).
   - Replays the flat 48-byte-stride `VgpuData.commands` tape inside a 4× MSAA `RenderPass` (chunking top-level offscreen subtrees automatically when a scene exceeds 24 offscreens).
   - Presents the resolved color texture to Flutter's `Canvas` via `canvas.drawImageRect`.

---

## 4. Usage & Feature Gates

### Build-Time Asset Transformer Usage
```yaml
dependencies:
  vector_animations_gpu: ^0.1.0

dev_dependencies:
  vector_animations_compiler: ^0.1.0

flutter:
  assets:
    - path: assets/animations/
      transformers:
        - package: vector_animations_compiler
          args: ['--output-format=flutter_gpu']
```

```dart
FlutterGpuAnimationWidget.asset(
  'assets/animations/hero.json',
  autoplay: true,
  loop: true,
  fit: BoxFit.contain,
)
```

> Platform manifests must enable Flutter GPU (`FLTEnableFlutterGPU = true` on macOS/iOS, `io.flutter.embedding.android.EnableFlutterGPU = true` on Android, or `--enable-flutter-gpu` in `flutter test`).

### `BackendSelector` Disqualification Gates
`BackendSelector` automatically routes an animation away from `.vgpu` (falling back to VANIM) when it requires:
- `NodeKind.text` (OS font shaping / glyph layout)
- Interactive pointer hit-test listeners
- Rive ViewModels, `DataBindings`, `ArtboardLists`, VM transition conditions, or VM listener actions
- Live nested StateMachines, `FollowPath`, or live runtime constraints (IK/Distance/Joystick)
- Nested, clipped, or non-W3C advanced blend modes
- `TargetPlatformCapability.skiaOrWeb` (Web / Skia without Flutter GPU compute)
