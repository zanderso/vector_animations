# Intermediate Representation (`docs/IR.md`)

## 1. Overview

`vector_animations_compiler` lowers all supported animation formats into a unified, mutable, graph-structured Intermediate Representation (`IrDocument`). Supported inputs include **Animated SVG (SMIL & CSS)**, **SVGA 1.x/2.0**, **Lottie / dotLottie / `.tgs`**, and **Rive (`.riv` v7+)**.

The compiler optimizes the IR, selects a backend, and emits the target output. Compilation runs either as a standalone CLI or automatically at build time as a Flutter asset transformer (`pubspec.yaml` `transformers:`).

```mermaid
flowchart LR
  SVG["Animated SVG (SMIL & CSS)"] --> FE1["SvgAnimationFrontend"]
  SVGA["SVGA 1.x / 2.0 (.svga)"] --> FE2["SvgaFrontend"]
  Lottie["Lottie / dotLottie / TGS"] --> FE3["LottieFrontend"]
  Rive["Rive (.riv v7+)"] --> FE4["RiveFrontend"]

  FE1 --> IR["IrDocument (Common IR)"]
  FE2 --> IR
  FE3 --> IR
  FE4 --> IR

  IR --> OPT["IrOptimizer (Size / Balanced / Speed / None)"]
  OPT --> SEL["BackendSelector (--output-format=auto)"]
  SEL --> EMIT["CodecEmitter (.vanim)"]
  SEL --> GPU["FlutterGpuBackend (.vgpu)"]
  SEL --> GLSL["GlslShaderBackend (.frag)"]
```

Separating format frontends from optimization passes, automatic backend selection (`BackendSelector`), and target backends provides three major architectural benefits:
1. **Single optimization pipeline**: Every optimization pass applies uniformly to all input formats. Passes include stable keyframe sorting, constant folding, keyframe reduction, `saveLayer` opacity peephole, transform flattening, and group collapsing. They also include path simplification, DCE, resource deduplication, static sibling coalescing, and static subtree tagging (see [OPTIMIZATIONS.md](OPTIMIZATIONS.md)).
2. **Full fidelity across advanced features**: The IR natively models Rive ViewModels, DataBindings, converter chains, skeletal skinning, `uvMesh`, nested state machines, and `ArtboardList`. It also models live runtime Flexbox layout and dynamic text reflow (`IrLiveFlexNode`), live constraints (`ik`, `distance`, `joystickHandle`, `rotation`, `translation`, `scale`, `transform`, `inverseLocal`), `FollowPath`, Lottie modifiers/effects/styles/slots/dotLottie v2 state machines, and SVG SMIL/CSS animations.
3. **Inspectability**: `IrDocument.dump()` prints a structured textual IR summary via `--dump-ir` in the CLI. The dump lists resources, fonts, skins, ViewModels, DataBindings, constraints, and live Flexbox nodes. It also lists compositions, clips, state machines, and nested state machines. Call `IrDocument.validateReferences()` to check referential integrity after optimization.

---

## 2. Structural Hierarchy

### 2.1 `IrDocument` (`ir.dart` & `view_model_ir.dart`)
The root container holds:
- Global canvas dimensions (`width`, `height`), default playback rate (`fps`), default frame span (`inPoint`, `outPoint`), `defaultCompositionIndex`, `defaultAnimationIndex`, and `sourceFormat`.
- Shared flat resource pools:
  - `images` (`List<IrImageAsset>`)
  - `fonts` (`List<IrFontAsset>`)
  - `geometries` (`List<IrGeometry>`)
  - `shaders` (`List<IrShader>`)
  - `paints` (`List<IrPaint>`)
  - `textConfigs` (`List<IrTextConfig>` with multi-run `IrTextRun`)
  - `effects` (`List<IrEffect>`)
  - `skins` (`List<IrGeometrySkin>`)
- Scene compositions: `compositions` (`List<IrComposition>` with `clipToBounds`). These support root artboards, Lottie precomps, multi-animation dotLottie bundles, and Rive multi-artboard files.
- Timeline clips: `animations` (`List<IrAnimation>` with `speed`, `loopMode`, `tracks`, and timeline `events`).
- Interactive state machines, ViewModels, constraints & dynamic layout (`ir.dart`, `view_model_ir.dart`):
  - `stateMachines` (`List<IrStateMachine>`)
  - `nestedStateMachines` (`List<IrNestedStateMachine>`)
  - `viewModelEnums`, `viewModels` (`List<IrViewModelDef>`), `viewModelInstances` (`List<IrViewModelInstance>`), `compositionViewModelIds`
  - `dataBindings` (`List<IrDataBind>` with ordered `IrDataConverterStep` chains)
  - `artboardLists` (`List<IrArtboardList>`)
  - `vmTransitionConditions` (`List<IrVmTransitionCondition>`), `vmListenerActions` (`List<IrVmListenerAction>`)
  - `followPaths` (`List<IrFollowPath>`), `liveConstraints` (`List<IrLiveConstraint>`)
  - `liveFlexNodes` (`List<IrLiveFlexNode>`): Topological parent-before-child Flexbox layout descriptors for dynamic, wrapping, and text-reflowing Rive `LayoutComponent` subtrees. Each descriptor holds optional `rectGeometryIndex` and `textNodeIndex`, padding/margin/gap/wrap/align/justify/sizing rules, and absolute edge insets (`posEdgeUnits`, `posLeft`, `posRight`, `posTop`, `posBottom`).
- Backend encoding flags (`codecFlags`) that the optimizer populates.

### 2.2 Scene Graph (`IrComposition` & `IrNode`)
`IrComposition` stores nodes in a flat pre-order array (`comp.nodes`). Each `IrNode` references its parent via `parentId` (`-1` for top-level). Supported `NodeKind` variants:
- `group`: Transform, opacity, blend mode, clip/masks, mattes, layer effects, and optional `ArtboardList` host.
- `shape`: References one or more `geometryIds`, ordered `paintIds`, optional `effectIds` (trim paths, round corners, repeaters, blurs, shadows, tint, colorMatrix, fillOverlay), and optional skeletal skin binding.
- `image`: References `imageId` with logical `imageWidth` and `imageHeight` (plus optional deformable `uvMesh` geometry).
- `text`: References `textConfigId` (single-run or multi-run styled `IrTextRun`s with `overflow` and `baselineMode`).
- `precomp`: Instances another `IrComposition` with `precompStartTime`, optional `precompAnimationIndex`, `timeRemap`, or live `IrNestedStateMachine`.
- `nullNode`: Transform-only parenting anchor.
- `bone`: Skeletal rigging joint with `boneLength`.
- `solo`: Exclusive-child switcher showing `soloActiveChild`.

### 2.3 Geometry (`IrGeometry`)
- `staticPath`: Verb stream (`moveTo`, `lineTo`, `quadTo`, `cubicTo`, `close`), flat `coordinates` list, and `fillRule`.
- `morphPath`: Fixed topology (`verbs`) whose `coordinates` an `AnimatedProperty.pathVertices` track interpolates per frame.
- `uvMesh`: Deformable textured triangle mesh (`coordinates`, `uvCoordinates`, `indices`) driven by `IrGeometrySkin` or vertex morph tracks.
- Parametric primitives: `rect`, `ellipse`, `polystar`.

### 2.4 Animation Tracks (`IrAnimation` → `IrTrack` → `IrKeyframe`)
An `IrTrack` uniformly represents every animated property across all ten `TrackTargetKind` targets (`node`, `paint`, `shader`, `geometry`, `effect`, `nestedInput`, `viewModelProperty`, `textRun`, `liveConstraint`, `liveFlex`). Each track holds chronologically sorted `IrKeyframe` entries with value types (`scalar`, `vec2`, `color`, `boolVal`, `intVal`, `stringValue`, `floatList`), easing (`hold`/`linear`/`cubicBezier`), and optional spatial tangents and `motionPathGeometryId`.

### 2.5 Interactive State Machines & ViewModels
State machines define typed `inputs` (`boolean`, `number`, `trigger`) and parallel `layers` (`entry`, `exit`, `any`, `animation`, `blend1D`, `blendDirect` with `blendAdditive`, `blendVmPath`, `mixVmPath`). They also define `transitions` (exit times, cubic/elastic easing, input and ViewModel conditions), `listeners` (`pointerEnter`/`Exit`/`Down`/`Up`/`Move`/`click`, `alignTarget`, `fireEvent`), and `IrViewModelDef` + `IrDataBind` converter chains.

---

## 3. Backends & Automatic Backend Selection

| Target | Class | Spec | Strengths & Gate Summary |
| :--- | :--- | :--- | :--- |
| **VANIM (`.vanim`)** | `CodecEmitter` | [CODEC.md](CODEC.md) | Full 100% IR feature coverage across mobile, desktop, and Web. Delivers the smallest asset sizes (`OptimizationGoal.size`) with zero shader compilation stalls. |
| **Flutter GPU (`.vgpu`)** | `FlutterGpuBackend` | [GPU.md](GPU.md) | Runs GPU compute, 4× MSAA rasterization, and GPU `SkinEval` skeletal skinning. `BackendSelector` disqualifies it on text, pointer listeners, ViewModels/DataBinds/ArtboardLists, nested SMs, FollowPath/LiveConstraints, and nested/clipped/non-W3C advanced blends. |
| **GLSL Shader (`.frag`)** | `GlslShaderBackend` | [GLSL.md](GLSL.md) | Renders pure vector UI loops in a single `drawRect` call (`~2 µs` CPU). `BackendSelector` disqualifies it on rasters, text, skins/`uvMesh`, `solo`/`bone`, ViewModels/SMs, track mattes, post effects, time-remap, animated round/repeater, and sweep gradients. |

`BackendSelector` runs in three stages:
1. Deterministic hard-disqualification and fidelity gates (VANIM is always eligible).
2. Single-pass $O(N)$ static `IrMetrics` extraction.
3. Analytical CPU/GPU frame time, cold-start, and bundle-size cost model parameterized by `SelectionContext` (`deviceTier`, `renderedWidth`, `renderedHeight`, `devicePixelRatio`, `concurrentInstances`, `isAppUsingFlutterGpu`, `priority`, `platform`).

---

## 4. Frontend Lowering Summary

| Source Format | Key Lowering Decisions |
| :--- | :--- |
| **Animated SVG (SMIL & CSS)** | Resolves `viewBox`/`preserveAspectRatio`, nested `<svg>`, `<defs>`, `<use>` (with cycle detection), `<pattern>`, `<marker>`, and CSS cascade (`var()`, `@keyframes`, `steps()`, pseudo-classes, `@media`). Lowers gradients (`gradientTransform`, `href`, `fr`), filters (`feGaussianBlur`, `feDropShadow`, `feColorMatrix`, CSS `filter:`), and `<text>`/`<tspan>`/`@font-face`. Handles SMIL `d` harmonization, `discrete`, `additive`/`accumulate`, `skewY`, `<animateMotion>`, `<set>`, `by`/`to`, and `repeatDur`/`end`/`indefinite`/`fill="remove"`. |
| **SVGA 1.x / 2.0** | Inflates RFC 1950 zlib streams and parses hardened Protobuf wire tags. Handles proto3 zero-omission `Transform`/`RGBAColor`, `AudioEntity` lowering, true image dimension probing, and `layout.x/y/w/h`. Supports dynamic placeholders, hybrid bitmap+shape sprites, varying `clipPath`, animated shapes/dashes, and per-sprite cuts. |
| **Lottie / dotLottie / `.tgs`** | Extracts JSON/ZIP/gzip safely and lowers shapes, polystars, CCW flags, repeaters, and modifiers (`mm`/`op`/`zz`/`pb`/`tw`). Handles split dimensions, per-axis easing, `rz`, non-mutating slots, masks, `Matte3`, layer effects (`ef`), and styles (`sy`). Supports animated text, `f/*.ttf` fonts, `markers` sub-clips, dotLottie v1 playback flags, v2 `initial.theme` (Color/Gradient/Image/Text rules), multi-animation bundling, and v2 `s/` state machines. |
| **Rive (`.riv` v7+)** | Parses `"RIVE"` header, ToC backing types, artboards, vector/mesh shapes, skeletal skins, and embedded/system-font text (`_TtfMetrics` full Unicode `cmap`, multi-fill, overflow). Lowers static and live runtime Flexbox layout with dynamic text reflow (`IrLiveFlexNode`), strokes, feathers, dashes, and TRS `TransformConstraint`. Supports live IK/Scale/Distance/FollowPath constraints, `StateMachineFireEvent` bubbling, `NestedRemapAnimation`, `BlendState1DViewModel`/`BlendStateDirect`, and full ViewModel/DataBind/Converter/List/`ArtboardList` graphs. |
