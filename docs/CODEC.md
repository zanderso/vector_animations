# VANIM & VGPU Binary Codecs (`docs/CODEC.md`)

## 1. Design Philosophy

`vector_animations_codec` defines two compact binary formats for animated vector graphics in Flutter:
- **VANIM (`.vanim`, `0x56414E4D`)**: Unified Canvas and Impeller runtime binary. It captures the full feature union of **Animated SVG (SMIL & CSS)**, **SVGA 1.x/2.0**, **Lottie / dotLottie / `.tgs`**, and **Rive v7+**.
- **VGPU (`.vgpu`, `0x56475055`)**: Ahead-of-time pre-tessellated GPU-compute and 4× MSAA binary format for the opt-in `vector_animations_gpu` package. See [GPU.md](GPU.md) for GPU lowering and runtime details, and see [GLSL.md](GLSL.md) for standalone `.frag` shaders.

Core design principles:
1. **Zero text parsing at runtime**: The runtime parses no XML, JSON, CSS, or SVG path strings on the UI thread.
2. **Cache-friendly flat tables**: Compact integer IDs index all resource tables for $O(1)$ array lookup. Tables hold strings, images, geometries, shaders, paints, text configs, effects, fonts, skins, ViewModels, nodes, tracks, state machines, live flex layouts, and audio.
3. **Pre-order scene graph**: Each composition stores nodes in pre-order draw order. This layout enables single-pass sequential traversal and bitmask-packed serialization.
4. **Adaptive Size vs. Speed encoding**: Header bit flags toggle IEEE 754 `fp16` coordinate and keyframe quantization with automatic `float32` fallback above `65504`. Flags also control 2D path deltas, temporal float-list deltas, zlib compression, raw image/audio and compressed font trailers, and static-subtree `ui.Picture` caching hints.
5. **First-class interactivity & Web portability**: The format supports state machines (`blend1D`, `blendDirect` additive/VM mix, `click` listeners, `StateMachineFireEvent`), ViewModels, DataBindings, converters, and `ArtboardList`. It also supports live runtime Flexbox layout, dynamic text reflow, live IK/Scale/Transform/Distance/FollowPath constraints, and conditional `dart:io` or pure-Dart zlib decoding for Flutter Web.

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
| Embedded / external audio & playback cues | — | Yes (`AudioEntity`) | Yes (`assets`, audio layers) | Yes (`AudioAsset`, events) | `SectionTag.{audioAssets, audioCues}` (+ raw trailer) |

---

## 3. VANIM Binary Layout

All multi-byte fixed-width integers and IEEE 754 floats use **little-endian** byte order. Variable-length unsigned integers (`varuint`) use **LEB128** (bounded to `< 64` bits and non-negative). Signed variable-length integers (`varint`) use **ZigZag + LEB128**.

### 3.1 Outer Header (12 bytes + optional 4-byte `compressedPayloadLength`, always uncompressed)

| Offset | Size | Type | Field | Description |
| :---: | :---: | :--- | :--- | :--- |
| `0x00` | 4 | `uint32` | `magic` | `0x56414E4D` (`"VANM"`, little-endian) |
| `0x04` | 1 | `uint8` | `version` | Format version (`1`) |
| `0x05` | 2 | `uint16` | `flags` | Bitmask of `CodecFlags` |
| `0x07` | 1 | `uint8` | `reserved` | Must be `0` |
| `0x08` | 4 | `uint32` | `uncompressedSize` | Uncompressed payload byte length (capped to prevent OOM) |
| `0x0C` *(conditional)* | 4 | `uint32` | `compressedPayloadLength` | Present only when `flags` enables `rawImageTrailer`, `compressedFontTrailer`, or `rawAudioTrailer`. Gives the exact byte length of the main payload before the trailing binary blob section. |

#### Header Flags (`CodecFlags`)
- `bit 0 (0x0001)` `compressed`: Zlib-deflates the main payload at level 9. Speed mode disables this flag for zero-decompression cold load.
- `bit 1 (0x0002)` `fp16Paths`: Quantizes static path coordinates and parametric floats to IEEE 754 `binary16`. The encoder falls back to `float32` if any value exceeds `65504`.
- `bit 2 (0x0004)` `fp16Keyframes`: Quantizes keyframe numeric values and easing handles to IEEE 754 `binary16`. The encoder falls back to `float32` on overflow.
- `bit 3 (0x0008)` `deltaPaths`: Stores static path coordinates as 2D deltas `(dx, dy)` relative to the preceding coordinate pair.
- `bit 4 (0x0010)` `staticSubtreeHints`: Indicates that the compiler marks static subtrees (`NodeData.isStaticSubtree`) for runtime `ui.Picture` caching.
- `bit 5 (0x0020)` `hasStateMachines`: Indicates that the payload contains a state machine section.
- `bit 6 (0x0040)` `fastEasingHints`: Allows the runtime to cache bounded 65-entry cubic-Bézier LUTs for tracks.
- `bit 7 (0x0080)` `deltaFloatLists`: Encodes `AnimatedProperty.pathVertices` `floatList` keyframes as quantized temporal delta zigzag-varints relative to rest or previous frames.
- `bit 8 (0x0100)` `rawImageTrailer`: Stores pre-compressed raster image blobs (`png`, `jpeg`, `webp`) uncompressed in the binary trailer after the main payload for zero-copy `sublistView` decoding.
- `bit 9 (0x0200)` `compressedFontTrailer`: Stores embedded `ttf`/`otf` font blobs individually zlib-compressed in the binary trailer. Synchronous decode skips font inflation, and async `fromBytes()` inflates each font family at most once.
- `bit 10 (0x0400)` `rawAudioTrailer`: Stores embedded `mp3`/`ogg`/`flac`/`m4a` blobs or individually zlib-compressed `wav` blobs in the raw binary trailer. This avoids double compression and cold-load inflation.

### 3.2 Payload Preamble

Immediately after the header (or after zlib inflation):
- `width` (`float32`), `height` (`float32`)
- `fps` (`float32`), `inPoint` (`float32`), `outPoint` (`float32`)
- `defaultCompositionIndex` (`varuint`), `defaultAnimationIndex` (`varuint`)

### 3.3 Tagged Sections

Sections appear sequentially. Each section starts with a 1-byte `SectionTag`, and `0xFF` (`endOfStream`) ends the stream. The encoder omits empty sections. The decoder checks all enum bounds and throws `FormatException` on out-of-range ordinals.

| Tag | Name | Contents |
| :---: | :--- | :--- |
| `0x01` | `strings` | `count: varuint`, followed by `count` length-prefixed UTF-8 strings. |
| `0x02` | `images` | `count: varuint`, each with `format(u8)`, `w(varuint)`, `h(varuint)`, `nameId(u16)`. Stores inline bytes or a trailer length slice when `flags` enables `rawImageTrailer`. |
| `0x03` | `geometries` | `count: varuint`, each with `kind(u8)` (`staticPath`, `rect`, `ellipse`, `polystar`, `morphPath`, `uvMesh`), `fillRule(u8)`, and verbs/coords/params/indices. |
| `0x04` | `shaders` | `count: varuint`. Holds gradients (`linear`/`radial` with focal and `focalRadius`/`sweep`, optional 6-float `transform`) or `customGlsl` (`nameId` + uniform float list). |
| `0x05` | `paints` | `count: varuint`. Holds fill/stroke style, ARGB32 color, opacity, blend mode, optional shader ID, and stroke caps/joins/miter/dash. |
| `0x06` | `textConfigs` | `count: varuint`. Holds text string ID, font family ID, size, weight, italic, spacing, line height, alignment, boxWidth/Height, verticalAlign, fill/stroke paint IDs, and overflow. |
| `0x07` | `effects` | `count: varuint`, `EffectKind(u8)`, `params(floatList)`, `intParams(u32[])`. |
| `0x08` | `compositions` | `count: varuint`. Each composition holds dimensions and a pre-order `NodeData` array with 16-bit presence bitmasks (including optional `precompAnimationIndex`). |
| `0x09` | `animations` | `count: varuint`. Holds named timeline clips (`fps`, `inPoint`, `outPoint`, `loopMode`, `speed`, sorted `TrackData` list across all 10 `TrackTargetKind` values, optional timeline `events`). |
| `0x0A` | `stateMachines` | `count: varuint`. Holds interactive state machines (`inputs`, `layers` with `entry`/`exit`/`any`/`animation`/`blend1D`/`blendDirect` states supporting `blendVmPath`, `blendAdditive`, `mixVmPath`, enter/exit events, `transitions`, and `listeners` including `click`). |
| `0x0B` | `floatListPool` | Deduplicated shared `floatList` keyframe blob pool that `KeyframeData` entries reference. |
| `0x0C` | `skins` | Runtime 2D affine Linear Blend Skinning bindings (`SkinBindingData`: `geometryId`, `shapeNodeId`, `skinMatrix`, bone `tendons`, packed 4-bone `vertexWeights` and cubic handle weights). |
| `0x0D` | `compositionFlags` | Optional per-composition flags (`bit 0 = clipToBounds`). The encoder omits this section when all compositions clip to bounds. |
| `0x0E` | `fonts` | Optional embedded TrueType/OpenType font assets (`familyNameId`, ascent ratio, inline or `compressedFontTrailer` blob). |
| `0x0F` | `textRuns` | Optional per-`textConfig` multi-run styled `TextRunData` and `baselineMode` extension table (including per-run stroke paints and extra fill layers). |
| `0x10` | `viewModels` | Optional ViewModel definitions (`defaultInstanceId`, `list` property kind), instances (`listItemInstanceIndices`), `DataBindData` (full target kinds and chained `converterChain`), `ArtboardListData`, `VmTransitionConditionData` (`A op B`, `stringCompare`, `colorCompare`), and `VmListenerActionData`. |
| `0x11` | `nestedStateMachines` | Optional live nested StateMachine bindings on precomp nodes. |
| `0x12` | `followPaths` | Optional live runtime `FollowPathConstraintData` bindings. |
| `0x13` | `liveConstraints` | Optional live runtime constraints (`ik` 1/2/N-bone, `distance`, `joystickHandle`, `rotation`, `translation`, `scale`, `transform`, `inverseLocal`, with optional `clampFlags` and `min/max` bounds). |
| `0x14` | `liveFlexLayouts` | Optional live runtime Flexbox layout tree (`LiveFlexNodeData`) in topological parent-before-child Yoga sibling order. Stores `compositionIndex`, `nodeIndex`, `parentFlexIndex`, `rectGeometryIndex`, direction/wrap/align/justify/scale/units/padding/margin/gap/flexGrow/flexShrink, optional `textNodeIndex` for dynamic text reflow, and optional absolute edge insets (`posEdgeUnits`, `posLeft`, `posRight`, `posTop`, `posBottom`). |
| `0x15` | `audioAssets` | Optional embedded or external audio assets (`format(u8)`, `nameId(u16)`, `durationMs(varuint)`, `assetFlags(u8)`, inline bytes or `rawAudioTrailer` length slice). The encoder omits this section when no audio assets exist. |
| `0x16` | `audioCues` | Optional timed and event-bound audio playback cues (`assetId(u16)`, `kindFlags(u8)`, `compositionIndex`, optional `animationIndex`/`eventNameId`, `startFrame`, optional `endFrame`/`clipOffsetMs`/`volume`). The encoder omits this section when no audio cues exist. |
| `0xFF` | `endOfStream` | Stream end marker. |

### 3.4 Node Bitmask Compression

Every `NodeData` writes `(kind: u8, parentIndex: varint, fieldMask: u16)` and emits only non-default optional fields. Similarly, `TransformData` writes an 8-bit component mask so identity or translation-only nodes occupy only a few bytes.

---

## 4. Flutter GPU Binary Format (`.vgpu`)

`VgpuCodec` (`vgpu_format.dart`) encodes and decodes `.vgpu` streams for `vector_animations_gpu`. See [GPU.md](GPU.md) for the full lowering and runtime pipeline.

| Offset | Size | Type | Field | Description |
| :---: | :---: | :--- | :--- | :--- |
| `0x00` | 4 | `uint32` (big-endian) | `magic` | `0x56475055` (`"VGPU"`) |
| `0x04` | 1 | `uint8` | `version` | Format version (`1`) |
| `0x05` | 1 | `uint8` | `flags` | `bit 0`: zlib-compressed. `bit 1`: multi-clip StateMachine metadata. `bit 2`: GPU `SkinEval` buffers. `bit 3`: multi-clip morph table. `bit 4`: unclipped root artboard. |
| `0x06` | 2 | `uint16` | `reserved` | Must be `0` |
| `0x08` | 4 | `uint32` (big-endian) | `uncompressedBodyBytes` | Uncompressed payload size (capped at `256 MiB`) |

The body stores:
1. Header metrics (`width`, `height`, `fps`, `inPoint`, `outPoint`, buffer counts, and 16-byte-aligned SSBO lengths).
2. Pre-tessellated static and dynamic vertex and index buffers, stroke ribbons, and UV mesh buffers.
3. GPU compute SSBO payloads (`trackHeaders`, `keyframeFloats`, `motionSamples`, `nodeStatics`, `drawDefs`, `repeaterDefs`, `morphGroups`/`morphVertMap`/`morphPoses`, optional `skinGroups`/`skinTendons`/`skinVertices`/`skinVertMap`).
4. A 256×N packed RGBA gradient LUT texture, embedded raster images, and a fixed-stride (`12 × int32 = 48 B`) command tape (`VgpuCmdOp`: `1=drawStaticBatch`, `2=drawFillDirect`, `3=drawFillStencilCover`, `4=drawStroke`, `5=drawImage`, `6=pushClip`, `7=popClip`, `8=beginOffscreen`, `9=compositeOffscreen`).
5. Optional trailing StateMachine VANIM metadata bytes (`kVgpuFlagHasStateMachine`) and multi-clip morph descriptors (`kVgpuFlagHasMultiClipMorphs`).

---

## 5. Custom GLSL Shader Integration (VANIM)

`vector_animations` runs two visual features through bundled Impeller GLSL fragment shaders in `vector_animations/shaders/`. Both shaders evaluate in 1:1 HiDPI local bounds and fall back to `ColorFilter.matrix` or direct drawing when `toImageSync` is unavailable:
1. **Luminance & Inverted Luminance Track Mattes** (`MatteMode.luma`, `MatteMode.lumaInverted`): Runs `shaders/luminance_matte.frag` to compute alpha-modulated ITU-R BT.709 luminance $L = (0.2126 R + 0.7152 G + 0.0722 B) \cdot A_{\text{matte}}$.
2. **After Effects / Lottie Tint Effect** (`EffectKind.tint`): Runs `shaders/tint_effect.frag` to map luminance between `uBlackColor` (with alpha) and `uWhiteColor` (with alpha) blended by `uAmount`.

You can resolve additional custom shader asset references (`ShaderKind.customGlsl`) through the optional `customShaderResolver` callback hook on `CompiledAnimation`.
