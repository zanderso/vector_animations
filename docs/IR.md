# Intermediate Representation (`docs/IR.md`)

## 1. Overview

The `vector_animations_compiler` package lowers all supported animation formats—**Animated SVG (SMIL & CSS)**, **SVGA 1.x/2.0**, **Lottie / dotLottie / `.tgs`**, and **Rive (`.riv` v7+)**—into a unified, mutable, graph-structured Intermediate Representation (`IrDocument`) before optimization, backend selection, and target emission. Compilation runs either as a standalone CLI or automatically at build time as a Flutter asset transformer (`pubspec.yaml` `transformers:`).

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

Separating format frontends from optimization passes, automatic backend selection (`BackendSelector`), and target backends gives three major architectural benefits:
1. **Single optimization pipeline**: Every optimization pass (stable keyframe sorting, constant folding, keyframe reduction, `saveLayer` opacity peephole, transform flattening, group collapsing, path simplification, DCE, resource deduplication, static sibling coalescing, static subtree tagging) benefits all input formats uniformly (see [OPTIMIZATIONS.md](OPTIMIZATIONS.md)).
2. **Full fidelity across advanced features**: Rive ViewModels, DataBindings, converter chains, skeletal skinning, `uvMesh`, nested state machines, `ArtboardList`, live runtime Flexbox layout & dynamic text reflow (`IrLiveFlexNode`), live constraints (`ik`, `distance`, `joystickHandle`, `rotation`, `translation`, `scale`, `transform`, `inverseLocal`), `FollowPath`, Lottie modifiers/effects/styles/slots/dotLottie v2 state machines, and SVG SMIL/CSS animations are all first-class IR citizens.
3. **Inspectability**: `IrDocument.dump()` prints a structured textual IR summary (`--dump-ir` in the CLI) covering resources, fonts, skins, ViewModels, DataBindings, constraints, live Flexbox nodes, nested state machines, compositions, clips, and state machines, and `IrDocument.validateReferences()` verifies referential integrity after optimization.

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
- Scene compositions: `compositions` (`List<IrComposition>` with `clipToBounds`), supporting root artboards, Lottie precomps, multi-animation dotLottie bundles, and Rive multi-artboard files.
- Timeline clips: `animations` (`List<IrAnimation>` with `speed`, `loopMode`, `tracks`, and timeline `events`).
- Interactive state machines, ViewModels, constraints & dynamic layout (`ir.dart`, `view_model_ir.dart`):
  - `stateMachines` (`List<IrStateMachine>`)
  - `nestedStateMachines` (`List<IrNestedStateMachine>`)
  - `viewModelEnums`, `viewModels` (`List<IrViewModelDef>`), `viewModelInstances` (`List<IrViewModelInstance>`), `compositionViewModelIds`
  - `dataBindings` (`List<IrDataBind>` with ordered `IrDataConverterStep` chains)
  - `artboardLists` (`List<IrArtboardList>`)
  - `vmTransitionConditions` (`List<IrVmTransitionCondition>`), `vmListenerActions` (`List<IrVmListenerAction>`)
  - `followPaths` (`List<IrFollowPath>`), `liveConstraints` (`List<IrLiveConstraint>`)
  - `liveFlexNodes` (`List<IrLiveFlexNode>`): topological parent-before-child Flexbox layout descriptors for dynamic/wrapping/text-reflowing Rive `LayoutComponent` subtrees, including optional `rectGeometryIndex`, `textNodeIndex`, padding/margin/gap/wrap/align/justify/sizing rules, and absolute edge insets (`posEdgeUnits`, `posLeft`, `posRight`, `posTop`, `posBottom`).
- Backend encoding flags (`codecFlags`) populated by the optimizer.

### 2.2 Scene Graph (`IrComposition` & `IrNode`)
Nodes are stored in a flat pre-order array (`comp.nodes`) where each `IrNode` references its parent via `parentId` (`-1` for top-level). Supported `NodeKind` variants:
- `group`: Transform, opacity, blend mode, clip/masks, mattes, layer effects, and optional `ArtboardList` host.
- `shape`: References one or more `geometryIds`, ordered `paintIds`, optional `effectIds` (trim paths, round corners, repeaters, blurs, shadows, tint, colorMatrix, fillOverlay), and optional skeletal skin binding.
- `image`: References `imageId` with logical `imageWidth` and `imageHeight` (plus optional deformable `uvMesh` geometry).
- `text`: References `textConfigId` (single-run or multi-run styled `IrTextRun`s with `overflow` & `baselineMode`).
- `precomp`: Instances another `IrComposition` with `precompStartTime`, optional `precompAnimationIndex`, `timeRemap`, or live `IrNestedStateMachine`.
- `nullNode`: Transform-only parenting anchor.
- `bone`: Skeletal rigging joint with `boneLength`.
- `solo`: Exclusive-child switcher displaying `soloActiveChild`.

### 2.3 Geometry (`IrGeometry`)
- `staticPath`: Verb stream (`moveTo`, `lineTo`, `quadTo`, `cubicTo`, `close`) + flat `coordinates` list + `fillRule`.
- `morphPath`: Fixed topology (`verbs`) whose `coordinates` are interpolated per-frame by an `AnimatedProperty.pathVertices` track.
- `uvMesh`: Deformable textured triangle mesh (`coordinates`, `uvCoordinates`, `indices`) driven by `IrGeometrySkin` or vertex morph tracks.
- Parametric primitives: `rect`, `ellipse`, `polystar`.

### 2.4 Animation Tracks (`IrAnimation` → `IrTrack` → `IrKeyframe`)
Every animated property across all ten `TrackTargetKind` targets (`node`, `paint`, `shader`, `geometry`, `effect`, `nestedInput`, `viewModelProperty`, `textRun`, `liveConstraint`, `liveFlex`) is uniformly represented as an `IrTrack` containing chronologically sorted `IrKeyframe` entries (`scalar`, `vec2`, `color`, `boolVal`, `intVal`, `stringValue`, `floatList`; `hold`/`linear`/`cubicBezier`; optional spatial tangents & `motionPathGeometryId`).

### 2.5 Interactive State Machines & ViewModels
- Typed `inputs` (`boolean`, `number`, `trigger`), parallel `layers` (`entry`, `exit`, `any`, `animation`, `blend1D`, `blendDirect` with `blendAdditive`, `blendVmPath`, `mixVmPath`), `transitions` (exit times, cubic/elastic easing, input & ViewModel conditions), `listeners` (`pointerEnter`/`Exit`/`Down`/`Up`/`Move`/`click`, `alignTarget`, `fireEvent`), and `IrViewModelDef` + `IrDataBind` converter chains.

---

## 3. Backends & Automatic Backend Selection

| Target | Class | Spec | Strengths & Gate Summary |
| :--- | :--- | :--- | :--- |
| **VANIM (`.vanim`)** | `CodecEmitter` | [CODEC.md](CODEC.md) | Full 100% IR feature coverage across mobile, desktop, and Web; smallest asset sizes (`OptimizationGoal.size`); zero shader compilation stalls. |
| **Flutter GPU (`.vgpu`)** | `FlutterGpuBackend` | [GPU.md](GPU.md) | GPU compute + 4× MSAA rasterization + GPU `SkinEval` skeletal skinning; gated out by `BackendSelector` on text, pointer listeners, ViewModels/DataBinds/ArtboardLists, nested SMs, FollowPath/LiveConstraints, and nested/clipped/non-W3C advanced blends. |
| **GLSL Shader (`.frag`)** | `GlslShaderBackend` | [GLSL.md](GLSL.md) | Single `drawRect` draw call (`~2 µs` CPU) for pure vector UI loops; gated out by `BackendSelector` on rasters, text, skins/`uvMesh`, `solo`/`bone`, ViewModels/SMs, track mattes, post effects, time-remap, animated round/repeater, and sweep gradients. |

`BackendSelector` runs in three stages:
1. Deterministic hard-disqualification & fidelity gates (VANIM is always eligible).
2. Single-pass $O(N)$ static `IrMetrics` extraction.
3. Analytical CPU/GPU frame time, cold-start, and bundle-size cost model parameterized by `SelectionContext` (`deviceTier`, `renderedWidth`, `renderedHeight`, `devicePixelRatio`, `concurrentInstances`, `isAppUsingFlutterGpu`, `priority`, `platform`).

---

## 4. Frontend Lowering Summary

| Source Format | Key Lowering Decisions |
| :--- | :--- |
| **Animated SVG (SMIL & CSS)** | Resolves `viewBox`/`preserveAspectRatio`, nested `<svg>`, `<defs>`, `<use>` (with cycle detection), `<pattern>`, `<marker>`, CSS cascade (`var()`, `@keyframes`, `steps()`, pseudo-classes, `@media`), gradients (`gradientTransform`, `href`, `fr`), filters (`feGaussianBlur`, `feDropShadow`, `feColorMatrix`, CSS `filter:`), `<text>`/`<tspan>`/`@font-face`, and SMIL (`d` harmonization, `discrete`, `additive`/`accumulate`, `skewY`, `<animateMotion>`, `<set>`, `by`/`to`, `repeatDur`/`end`/`indefinite`/`fill="remove"`). |
| **SVGA 1.x / 2.0** | Inflates RFC 1950 zlib streams and parses hardened Protobuf wire tags (handling proto3 zero-omission `Transform`/`RGBAColor`, `AudioEntity` filtering, true image dimension probing, `layout.x/y/w/h`, dynamic placeholders, hybrid bitmap+shape sprites, varying `clipPath`, animated shapes/dashes, per-sprite cuts). |
| **Lottie / dotLottie / `.tgs`** | Extracts JSON/ZIP/gzip safely, lowers shapes/polystar/CCW/repeaters/modifiers (`mm`/`op`/`zz`/`pb`/`tw`), split dimensions, per-axis easing, `rz`, slots (non-mutating), masks & `Matte3`, layer effects (`ef`) & styles (`sy`), animated text & `f/*.ttf` fonts, `markers` sub-clips, dotLottie v1 playback flags, v2 `initial.theme` (Color/Gradient/Image/Text rules), multi-animation bundling, and v2 `s/` state machines. |
| **Rive (`.riv` v7+)** | Parses `"RIVE"` header, ToC backing types, artboards, vector/mesh shapes, skeletal skins, embedded & system-font text (`_TtfMetrics` full Unicode `cmap`, multi-fill, overflow), static and live runtime Flexbox layout with dynamic text reflow (`IrLiveFlexNode`), strokes/feathers/dashes, TRS `TransformConstraint`, live IK/Scale/Distance/FollowPath constraints, `StateMachineFireEvent` & bubbling, `NestedRemapAnimation`, `BlendState1DViewModel`/`BlendStateDirect`, and full ViewModel/DataBind/Converter/List/`ArtboardList` graphs. |
