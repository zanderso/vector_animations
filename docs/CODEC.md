# VANIM & VGPU Binary Codecs (`docs/CODEC.md`)

## 1. Design Philosophy

`vector_animations_codec` defines two compact binary formats for animated vector graphics in Flutter:
- **VANIM (`.vanim`, `0x56414E4D`)**: Unified Canvas/Impeller runtime binary capturing the full union of features from **Animated SVG (SMIL & CSS)**, **SVGA 1.x/2.0**, **Lottie / dotLottie / `.tgs`**, and **Rive v7+**.
- **VGPU (`.vgpu`, `0x56475055`)**: Ahead-of-time pre-tessellated GPU-compute + 4× MSAA binary format consumed by the opt-in `vector_animations_gpu` package (see [GPU.md](GPU.md) for the full lowering and runtime architecture, and [GLSL.md](GLSL.md) for standalone `.frag` shaders).

Core design principles:
1. **Zero text parsing at runtime**: No XML, JSON, CSS, or SVG path strings are parsed on the UI thread.
2. **Cache-friendly flat tables**: All resources (strings, images, geometries, shaders, paints, text configs, effects, fonts, skins, ViewModels, nodes, tracks, state machines, live flex layouts) are indexed by compact integer IDs for $O(1)$ array lookup.
3. **Pre-order scene graph**: Nodes within each composition are laid out in pre-order draw order, enabling single-pass sequential traversal and bitmask-packed serialization.
4. **Adaptive Size vs. Speed encoding**: Header bit flags toggle IEEE 754 `fp16` coordinate/keyframe quantization (with automatic `float32` overflow fallback above `65504`), 2D coordinate delta encoding, temporal float-list delta encoding, zlib compression, raw image / compressed font trailers, and static-subtree `ui.Picture` caching hints.
5. **First-class interactivity & Web portability**: State machines (`blend1D`, `blendDirect` additive/VM mix, `click` listeners, `StateMachineFireEvent`), ViewModels, DataBindings, converters, `ArtboardList`, live runtime Flexbox layout & dynamic text reflow, live IK/Scale/Transform/Distance/FollowPath constraints, and conditional `dart:io` vs pure-Dart zlib decoding for Flutter Web.

---

## 2. Format Comparison & Feature Coverage

| Feature | Animated SVG (SMIL/CSS) | SVGA 1.x/2.0 | Lottie / dotLottie | Rive v7+ | VANIM Codec |
| :--- | :---: | :---: | :---: | :---: | :---: |
| Static cubic/quad/line paths & fill rules | Yes | Yes | Yes | Yes | `GeometryKind.staticPath` |
| Parametric shapes (rect, ellipse, star/poly) | Yes | Yes | Yes | Yes | `rect`, `ellipse`, `polystar` |
| Animated path morphing / vertex keys | Yes (`d`) | — | Yes (`sh`, modifiers) | Yes (vertices) | `GeometryKind.morphPath` + `pathVertices` |
| Deformable textured triangle meshes | — | — | — | Yes (Mesh) | `GeometryKind.uvMesh` |
| 2D TRS + skew + explicit affine matrices | Yes | Yes (`Transform`) | Yes (`ks`) | Yes | `TransformData` (TRS + `affineMatrix`) |
| Gradients (linear, radial w/ focal, sweep) | Yes | — | Yes (`gf`/`gs`) | Yes | `ShaderData` |
| Dashed strokes & animated dash offset/length | Yes | Yes | Yes (`d`) | Yes (`Dash`) | `PaintData.dashArray` / `dashOffset` |
| Trim paths (simultaneous & sequential) | Via dash | — | Yes (`tm`) | Yes (`TrimPath`) | `EffectKind.trimPath` |
| Round corners & Repeaters | — | — | Yes (`rd`, `rp`) | — | `roundCorners`, `repeater` |
| Track mattes (Alpha & Luminance) | `<mask>` | `matteKey` | Yes (`tt`/`td`/Matte3) | `ClippingShape` | `MatteMode` + `luminance_matte.frag` |
| Boolean vector masks (add/sub/intersect/diff) | `<clipPath>` | `clipPath` | Yes | `ClippingShape` | `MaskData` |
| Layer effects (blur, shadow, colorMatrix, tint, fillOverlay) | `<filter>` / CSS `filter:` | — | Yes (`ef`, `sy`) | Feather | `EffectKind` + `tint_effect.frag` |
| Embedded raster sprites | `<image>` | Yes (`images`) | Yes (`assets`, ZIP) | Embedded/OOB | `ImageAssetData` (+ raw trailer) |
| Styled text runs & embedded TTF/OTF fonts | `<text>`/`<tspan>`/`@font-face` | — | Yes (`t`, `f/*.ttf`) | Yes (`Text`, `FontAsset`) | `TextConfigData` + `SectionTag.{fonts, textRuns}` |
| Nested compositions / precomps / artboards | `<use>` / nested `<svg>` | — | Yes (precomps) | Yes (artboards) | `CompositionData` + `NodeKind.precomp` |
| Spatial Bézier & motion paths w/ auto-orient | Yes (`<animateMotion>`) | — | Yes (`ti`/`to`) | `FollowPath` | `spatialOut`/`spatialIn` + `motionPath` + `SectionTag.followPaths` |
| Skeletal bones & weighted 2D LBS skinning | — | — | — | Yes | `NodeKind.bone` + `SectionTag.skins` |
| Solo nodes (exclusive child switching) | — | — | — | Yes | `NodeKind.solo` |
| Dynamic Flexbox layout & runtime text reflow | — | — | — | Yes (`LayoutComponent`) | `SectionTag.liveFlexLayouts` (`LiveFlexNodeData`) |
| Interactive State Machines, ViewModels & Live Constraints | — | — | dotLottie v2 `s/` | Yes | `SectionTag.{stateMachines, viewModels, nestedStateMachines, liveConstraints}` |

---

## 3. VANIM Binary Layout

All multi-byte fixed-width integers and IEEE 754 floats are **little-endian**. Variable-length unsigned integers (`varuint`) use **LEB128** (bounded to `< 64` bits and non-negative); signed variable-length integers (`varint`) use **ZigZag + LEB128**.

### 3.1 Outer Header (12 bytes + optional 4-byte `compressedPayloadLength`, always uncompressed)

| Offset | Size | Type | Field | Description |
| :---: | :---: | :--- | :--- | :--- |
| `0x00` | 4 | `uint32` | `magic` | `0x56414E4D` (`"VANM"`, little-endian) |
| `0x04` | 1 | `uint8` | `version` | Format version (`1`) |
| `0x05` | 2 | `uint16` | `flags` | Bitmask of `CodecFlags` |
| `0x07` | 1 | `uint8` | `reserved` | Must be `0` |
| `0x08` | 4 | `uint32` | `uncompressedSize` | Uncompressed payload byte length (capped to prevent OOM) |
| `0x0C` *(conditional)* | 4 | `uint32` | `compressedPayloadLength` | Present ONLY when `rawImageTrailer` or `compressedFontTrailer` is set in `flags`; gives the exact byte length of the main payload preceding the trailing binary blob section. |

#### Header Flags (`CodecFlags`)
- `bit 0 (0x0001)` `compressed`: Main payload is zlib-deflated (level 9). Disabled in speed mode for zero-decompression cold load.
- `bit 1 (0x0002)` `fp16Paths`: Static path coordinates and parametric floats are quantized to IEEE 754 `binary16` (auto-falls back to `float32` if any value exceeds `65504`).
- `bit 2 (0x0004)` `fp16Keyframes`: Keyframe numeric values and easing handles use IEEE 754 `binary16` (auto-falls back on overflow).
- `bit 3 (0x0008)` `deltaPaths`: Static path coordinates are stored as 2D deltas `(dx, dy)` relative to the preceding coordinate pair.
- `bit 4 (0x0010)` `staticSubtreeHints`: Compiler has marked static subtrees (`NodeData.isStaticSubtree`) for runtime `ui.Picture` caching.
- `bit 5 (0x0020)` `hasStateMachines`: Payload contains a state machine section.
- `bit 6 (0x0040)` `fastEasingHints`: Runtime may cache bounded 65-entry cubic-Bézier LUTs for tracks.
- `bit 7 (0x0080)` `deltaFloatLists`: `AnimatedProperty.pathVertices` `floatList` keyframes use quantized temporal delta zigzag-varint encoding relative to rest/previous frames.
- `bit 8 (0x0100)` `rawImageTrailer`: Pre-compressed raster image blobs (`png`, `jpeg`, `webp`) are stored uncompressed in the binary trailer after the main payload for zero-copy `sublistView` decoding.
- `bit 9 (0x0200)` `compressedFontTrailer`: Embedded `ttf`/`otf` font blobs are stored individually zlib-compressed in the binary trailer so synchronous decode skips font inflation and async `fromBytes()` inflates each font family at most once.

### 3.2 Payload Preamble

Immediately after header (or after zlib inflation):
- `width` (`float32`), `height` (`float32`)
- `fps` (`float32`), `inPoint` (`float32`), `outPoint` (`float32`)
- `defaultCompositionIndex` (`varuint`), `defaultAnimationIndex` (`varuint`)

### 3.3 Tagged Sections

Sections appear sequentially, each beginning with a 1-byte `SectionTag`, terminated by `0xFF` (`endOfStream`). Empty sections are omitted entirely. All enum fields are bounds-validated on decode (`FormatException` on out-of-range ordinals).

| Tag | Name | Contents |
| :---: | :--- | :--- |
| `0x01` | `strings` | `count: varuint`, followed by `count` length-prefixed UTF-8 strings. |
| `0x02` | `images` | `count: varuint`, each: `format(u8)`, `w(varuint)`, `h(varuint)`, `nameId(u16)`, inline bytes or trailer offset/length when `rawImageTrailer` is set. |
| `0x03` | `geometries` | `count: varuint`, each: `kind(u8)` (`staticPath`, `rect`, `ellipse`, `polystar`, `morphPath`, `uvMesh`), `fillRule(u8)`, verbs/coords/params/indices. |
| `0x04` | `shaders` | `count: varuint`, gradients (`linear`/`radial` with focal & `focalRadius`/`sweep`, optional 6-float `transform`) or `customGlsl` (`nameId` + uniform float list). |
| `0x05` | `paints` | `count: varuint`, fill/stroke style, ARGB32 color, opacity, blend mode, optional shader ID, stroke caps/joins/miter/dash. |
| `0x06` | `textConfigs` | `count: varuint`, text string ID, font family ID, size, weight, italic, spacing, line height, alignment, boxWidth/Height, verticalAlign, fill/stroke paint IDs, overflow. |
| `0x07` | `effects` | `count: varuint`, `EffectKind(u8)`, `params(floatList)`, `intParams(u32[])`. |
| `0x08` | `compositions` | `count: varuint`, each composition has dimensions and a pre-order `NodeData` array with 16-bit presence bitmasks (including optional `precompAnimationIndex`). |
| `0x09` | `animations` | `count: varuint`, named timeline clips (`fps`, `inPoint`, `outPoint`, `loopMode`, `speed`, sorted `TrackData` list across all 10 `TrackTargetKind` values, optional timeline `events`). |
| `0x0A` | `stateMachines` | `count: varuint`, interactive state machines (`inputs`, `layers` with `entry`/`exit`/`any`/`animation`/`blend1D`/`blendDirect` states [supporting `blendVmPath`, `blendAdditive`, `mixVmPath`, enter/exit events], `transitions`, `listeners` including `click`). |
| `0x0B` | `floatListPool` | Deduplicated shared `floatList` keyframe blob pool referenced by `KeyframeData` entries. |
| `0x0C` | `skins` | Runtime 2D affine Linear Blend Skinning bindings (`SkinBindingData`: `geometryId`, `shapeNodeId`, `skinMatrix`, bone `tendons`, packed 4-bone `vertexWeights` & cubic handle weights). |
| `0x0D` | `compositionFlags` | Optional per-composition flags (`bit 0 = clipToBounds`). Omitted when all compositions clip to bounds. |
| `0x0E` | `fonts` | Optional embedded TrueType/OpenType font assets (`familyNameId`, ascent ratio, inline or `compressedFontTrailer` blob). |
| `0x0F` | `textRuns` | Optional per-`textConfig` multi-run styled `TextRunData` & `baselineMode` extension table (including per-run stroke paints & extra fill layers). |
| `0x10` | `viewModels` | Optional ViewModel definitions (`defaultInstanceId`, `list` property kind), instances (`listItemInstanceIndices`), `DataBindData` (full target kinds & chained `converterChain`), `ArtboardListData`, `VmTransitionConditionData` (including `A op B`, `stringCompare`, `colorCompare`), and `VmListenerActionData`. |
| `0x11` | `nestedStateMachines` | Optional live nested StateMachine bindings on precomp nodes. |
| `0x12` | `followPaths` | Optional live runtime `FollowPathConstraintData` bindings. |
| `0x13` | `liveConstraints` | Optional live runtime constraints (`ik` 1/2/N-bone, `distance`, `joystickHandle`, `rotation`, `translation`, `scale`, `transform`, `inverseLocal`, with optional `clampFlags` & `min/max` bounds). |
| `0x14` | `liveFlexLayouts` | Optional live runtime Flexbox layout tree (`LiveFlexNodeData`) ordered topologically (parent before child) in authored Yoga sibling order: `compositionIndex`, `nodeIndex`, `parentFlexIndex`, `rectGeometryIndex`, direction/wrap/align/justify/scale/units/padding/margin/gap/flexGrow/flexShrink, plus optional `textNodeIndex` (for dynamic runtime text reflow) and optional absolute edge insets (`posEdgeUnits`, `posLeft`, `posRight`, `posTop`, `posBottom`). Omitted when unused. |
| `0xFF` | `endOfStream` | Stream terminator. |

### 3.4 Node Bitmask Compression

Every `NodeData` writes `(kind: u8, parentIndex: varint, fieldMask: u16)` and only emits non-default optional fields. Similarly, `TransformData` writes an 8-bit component mask so identity or translation-only nodes occupy just a few bytes.

---

## 4. Flutter GPU Binary Format (`.vgpu`)

`VgpuCodec` (`vgpu_format.dart`) encodes and decodes `.vgpu` streams for `vector_animations_gpu` (detailed lowering & runtime pipeline in [GPU.md](GPU.md)):

| Offset | Size | Type | Field | Description |
| :---: | :---: | :--- | :--- | :--- |
| `0x00` | 4 | `uint32` (big-endian) | `magic` | `0x56475055` (`"VGPU"`) |
| `0x04` | 1 | `uint8` | `version` | Format version (`1`) |
| `0x05` | 1 | `uint8` | `flags` | `bit 0`: zlib-compressed; `bit 1`: multi-clip StateMachine metadata; `bit 2`: GPU `SkinEval` buffers; `bit 3`: multi-clip morph table; `bit 4`: unclipped root artboard |
| `0x06` | 2 | `uint16` | `reserved` | Must be `0` |
| `0x08` | 4 | `uint32` (big-endian) | `uncompressedBodyBytes` | Uncompressed payload size (capped at `256 MiB`) |

The body stores:
1. Header metrics (`width`, `height`, `fps`, `inPoint`, `outPoint`, buffer counts & 16-byte-aligned SSBO lengths).
2. Pre-tessellated static/dynamic vertex & index buffers, stroke ribbons, and UV mesh buffers.
3. GPU compute SSBO payloads (`trackHeaders`, `keyframeFloats`, `motionSamples`, `nodeStatics`, `drawDefs`, `repeaterDefs`, `morphGroups`/`morphVertMap`/`morphPoses`, optional `skinGroups`/`skinTendons`/`skinVertices`/`skinVertMap`).
4. A 256×N packed RGBA gradient LUT texture, embedded raster images, and a fixed-stride (`12 × int32 = 48 B`) command tape (`VgpuCmdOp`: `1=drawStaticBatch`, `2=drawFillDirect`, `3=drawFillStencilCover`, `4=drawStroke`, `5=drawImage`, `6=pushClip`, `7=popClip`, `8=beginOffscreen`, `9=compositeOffscreen`).
5. Optional trailing StateMachine VANIM metadata bytes (`kVgpuFlagHasStateMachine`) and multi-clip morph descriptors (`kVgpuFlagHasMultiClipMorphs`).

---

## 5. Custom GLSL Shader Integration (VANIM)

Two visual features are executed via bundled Impeller GLSL fragment shaders in `vector_animations/shaders/` (evaluated in 1:1 HiDPI local bounds with automatic `ColorFilter.matrix` / direct-draw fallback when `toImageSync` is unavailable):
1. **Luminance & Inverted Luminance Track Mattes** (`MatteMode.luma`, `MatteMode.lumaInverted`): Executes `shaders/luminance_matte.frag` computing alpha-modulated ITU-R BT.709 luminance $L = (0.2126 R + 0.7152 G + 0.0722 B) \cdot A_{\text{matte}}$.
2. **After Effects / Lottie Tint Effect** (`EffectKind.tint`): Executes `shaders/tint_effect.frag` mapping luminance between `uBlackColor` (with alpha) and `uWhiteColor` (with alpha) blended by `uAmount`.

Additional custom shader asset references (`ShaderKind.customGlsl`) can be resolved via the optional `customShaderResolver` callback hook on `CompiledAnimation`.
