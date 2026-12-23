// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Binary format constants, flags, opcodes, and enumerations for the VANIM
/// animated vector graphics binary format.
library;

/// Magic number identifying a VANIM binary stream (`"VANM"` in ASCII).
const int kVanimMagicNumber = 0x56414E4D;

/// Current binary format version.
const int kVanimVersion = 1;

/// Sentinel index representing an absent optional resource reference.
const int kNoResourceId = 0xFFFF;

/// Maximum number of entries in any single resource table.
const int kMaxResourceId = 0xFFFE;

/// Bit flags stored in the VANIM file header.
abstract final class CodecFlags {
  /// No optional encoding features enabled.
  static const int none = 0;

  /// Payload following the 12-byte header is zlib-compressed.
  static const int compressed = 1 << 0;

  /// Static path coordinates are quantized to IEEE 754 half-precision floats.
  static const int fp16Paths = 1 << 1;

  /// Keyframe scalar/vector values are quantized to half-precision floats.
  static const int fp16Keyframes = 1 << 2;

  /// Path coordinates are delta-encoded relative to the previous point.
  static const int deltaPaths = 1 << 3;

  /// Static subtrees are tagged for runtime `ui.Picture` caching.
  static const int staticSubtreeHints = 1 << 4;

  /// The file includes one or more interactive state machines.
  static const int hasStateMachines = 1 << 5;

  /// Keyframe easing curves include precomputed lookup hints for fast playback.
  static const int fastEasingHints = 1 << 6;

  /// `AnimatedProperty.pathVertices` floatList keyframes use quantized
  /// temporal delta zigzag-varint encoding relative to rest/previous frames.
  static const int deltaFloatLists = 1 << 7;

  /// Pre-compressed raster image blobs (`png`, `jpeg`, `webp`) are stored
  /// uncompressed in a raw trailer following the zlib payload so they are
  /// neither double-compressed nor zlib-decompressed on cold load.
  static const int rawImageTrailer = 1 << 8;

  /// Embedded font blobs (`ttf`/`otf`) are stored individually zlib-compressed
  /// in the binary trailer alongside precomputed typographic ascent ratios so
  /// cold `decode()` / `fromBytesSync()` performs zero font decompression and
  /// `fromBytes()` inflates each unique font family at most once.
  static const int compressedFontTrailer = 1 << 9;

  /// Embedded audio blobs (`mp3`, `ogg`, `flac`, `m4a`, or individually
  /// zlib-compressed `wav`) are stored in the raw binary trailer following the
  /// payload so they are neither double-compressed nor inflated on cold load.
  static const int rawAudioTrailer = 1 << 10;
}

/// Top-level section tags within the VANIM payload stream.
abstract final class SectionTag {
  /// UTF-8 string table.
  static const int strings = 0x01;

  /// Embedded raster images table.
  static const int images = 0x02;

  /// Vector paths, parametric shapes, and morphable paths table.
  static const int geometries = 0x03;

  /// Gradients and custom shader definitions table.
  static const int shaders = 0x04;

  /// Fill and stroke paint definitions table.
  static const int paints = 0x05;

  /// Text configuration table.
  static const int textConfigs = 0x06;

  /// Layer and shape effects table.
  static const int effects = 0x07;

  /// Compositions / artboards and their flat scene-graph node arrays.
  static const int compositions = 0x08;

  /// Named timeline animations and keyframe tracks.
  static const int animations = 0x09;

  /// Interactive state machines, inputs, layers, states, and transitions.
  static const int stateMachines = 0x0A;

  /// Deduplicated shared `floatList` keyframe blob pool.
  static const int floatListPool = 0x0B;

  /// Runtime 2D skeletal Linear Blend Skinning bindings per geometry.
  static const int skins = 0x0C;

  /// Optional per-composition flags (e.g., bit 0 = `clipToBounds`).
  /// Omitted when all compositions use default flags (`clipToBounds == true`).
  static const int compositionFlags = 0x0D;

  /// Optional embedded TrueType/OpenType font assets table.
  /// Omitted when the asset embeds no custom fonts.
  static const int fonts = 0x0E;

  /// Optional per-textConfig styled runs & baseline mode extension table.
  /// Omitted when all textConfigs use default single-run Lottie baseline mode.
  static const int textRuns = 0x0F;

  /// Optional ViewModels, DataBindings, ArtboardLists, VM transition
  /// conditions, and VM listener/event actions table.
  /// Omitted when the asset uses no ViewModels (zero size overhead).
  static const int viewModels = 0x10;

  /// Optional live NestedStateMachine bindings on precomp nodes.
  /// Omitted when the asset uses no live nested state machines.
  static const int nestedStateMachines = 0x11;

  /// Optional live runtime FollowPathConstraint bindings.
  /// Omitted when the asset uses no live runtime follow-path constraints.
  static const int followPaths = 0x12;

  /// Optional live runtime IK, Distance, and JoystickHandle constraints
  /// (driven by pointer `ListenerAlignTarget`). Omitted when unused.
  static const int liveConstraints = 0x13;

  /// Optional live runtime Flexbox layout tree (`LiveFlexNodeData`) for
  /// multi-layer or dynamic wrapping `LayoutComponent` subtrees. Omitted when
  /// unused.
  static const int liveFlexLayouts = 0x14;

  /// Optional embedded or external audio assets table. Omitted when the asset
  /// contains no audio.
  static const int audioAssets = 0x15;

  /// Optional timed and event-bound audio playback cues table. Omitted when
  /// the asset contains no audio cues.
  static const int audioCues = 0x16;

  /// End-of-stream marker.
  static const int endOfStream = 0xFF;
}

/// Path command verbs matching Flutter's `dart:ui` `Path` operations.
abstract final class PathVerb {
  /// Moves the current point to `(x, y)` (2 floats).
  static const int moveTo = 0;

  /// Adds a straight line segment to `(x, y)` (2 floats).
  static const int lineTo = 1;

  /// Adds a quadratic Bézier curve `(cx, cy, x, y)` (4 floats).
  static const int quadTo = 2;

  /// Adds a cubic Bézier curve `(c1x, c1y, c2x, c2y, x, y)` (6 floats).
  static const int cubicTo = 3;

  /// Closes the current subpath (0 floats).
  static const int close = 4;

  /// Returns the number of scalar coordinate values consumed by [verb].
  static int coordinateCount(int verb) => switch (verb) {
        moveTo || lineTo => 2,
        quadTo => 4,
        cubicTo => 6,
        close => 0,
        _ => throw FormatException('Unknown PathVerb: $verb'),
      };
}

/// Winding fill rules for vector paths.
enum PathFillRule {
  /// Non-zero winding rule (`PathFillType.nonZero`).
  nonZero,

  /// Even-odd winding rule (`PathFillType.evenOdd`).
  evenOdd,
}

/// Types of geometry entries in the geometry table.
enum GeometryKind {
  /// Static path defined by [PathVerb] verbs and coordinates.
  staticPath,

  /// Parametric rectangle `(x, y, width, height, rx, ry)`.
  rect,

  /// Parametric ellipse `(cx, cy, rx, ry)`.
  ellipse,

  /// Parametric polygon or star.
  polystar,

  /// Morphable Bezier path whose coordinates are animated by a path track.
  morphPath,

  /// Deformable UV-mapped triangle mesh (`coordinates` = xy positions,
  /// `params` = normalized uv texture coordinates, `indices` = uint16 triangle
  /// indices). Animated via [AnimatedProperty.pathVertices] tracks.
  uvMesh,
}

/// Types of embedded raster images.
enum CodecImageFormat {
  /// PNG encoded bytes.
  png,

  /// JPEG encoded bytes.
  jpeg,

  /// WebP encoded bytes.
  webp,

  /// Raw RGBA8888 pixel bytes (prefixed with width and height).
  rgba8888,
}

/// Encoded container/codec formats for embedded or external audio assets.
enum CodecAudioFormat {
  /// MPEG Layer III (`audio/mpeg`, `.mp3`).
  mp3,

  /// RIFF WAVE PCM (`audio/wav`, `.wav`).
  wav,

  /// Ogg Vorbis/Opus (`audio/ogg`, `.ogg`).
  ogg,

  /// Free Lossless Audio Codec (`audio/flac`, `.flac`).
  flac,

  /// MPEG-4 Audio / AAC (`audio/mp4`, `.m4a`).
  m4a,

  /// Unrecognized or container-agnostic binary audio payload.
  unknown;

  /// Canonical file extension (without a leading dot) for this audio format.
  String get extension => switch (this) {
        mp3 => 'mp3',
        wav => 'wav',
        ogg => 'ogg',
        flac => 'flac',
        m4a => 'm4a',
        unknown => 'bin',
      };

  /// Canonical IANA MIME type for this audio format.
  String get mimeType => switch (this) {
        mp3 => 'audio/mpeg',
        wav => 'audio/wav',
        ogg => 'audio/ogg',
        flac => 'audio/flac',
        m4a => 'audio/mp4',
        unknown => 'application/octet-stream',
      };
}

/// Playback synchronization modes for `AudioCueData` entries.
enum AudioCueKind {
  /// Triggered once at a specific animation event or timeline frame crossing.
  oneShot,

  /// Synchronized over a `[startFrame, endFrame)` timeline span (e.g. SVGA
  /// `AudioEntity` or Lottie `ty: 6` audio layer).
  ranged,

  /// Stops active voices playing `AudioCueData.assetId` (or all active voices
  /// when `assetId == kNoResourceId`) when its event or frame triggers.
  stop,
}

/// Types of shaders in the shader table.
enum ShaderKind {
  /// Linear gradient between two points.
  linearGradient,

  /// Radial gradient with optional focal point.
  radialGradient,

  /// Sweep (angular) gradient.
  sweepGradient,

  /// Custom GLSL fragment shader effect.
  customGlsl,
}

/// Tile modes matching Flutter's `TileMode`.
enum CodecTileMode {
  /// Edge pixels are extended indefinitely.
  clamp,

  /// Pattern repeats tiled.
  repeated,

  /// Pattern mirrors alternately.
  mirror,

  /// Out-of-bounds pixels are transparent.
  decal,
}

/// Paint rendering styles.
enum CodecPaintStyle {
  /// Fills the interior of the shape.
  fill,

  /// Strokes the outline of the shape.
  stroke,
}

/// Stroke line caps matching Flutter's `StrokeCap`.
enum CodecStrokeCap {
  /// Flat end cap.
  butt,

  /// Semicircular end cap.
  round,

  /// Square projecting end cap.
  square,
}

/// Stroke line joins matching Flutter's `StrokeJoin`.
enum CodecStrokeJoin {
  /// Sharp miter join.
  miter,

  /// Rounded join.
  round,

  /// Beveled join.
  bevel,
}

/// Compositing blend modes aligned with Flutter's `BlendMode` indices.
enum CodecBlendMode {
  /// Standard source-over compositing.
  srcOver,

  /// Multiply blend mode.
  multiply,

  /// Screen blend mode.
  screen,

  /// Overlay blend mode.
  overlay,

  /// Darken blend mode.
  darken,

  /// Lighten blend mode.
  lighten,

  /// Color dodge blend mode.
  colorDodge,

  /// Color burn blend mode.
  colorBurn,

  /// Hard light blend mode.
  hardLight,

  /// Soft light blend mode.
  softLight,

  /// Difference blend mode.
  difference,

  /// Exclusion blend mode.
  exclusion,

  /// Hue blend mode.
  hue,

  /// Saturation blend mode.
  saturation,

  /// Color blend mode.
  color,

  /// Luminosity blend mode.
  luminosity,

  /// Additive (plus) blend mode.
  plus,

  /// Destination-in masking blend mode.
  dstIn,

  /// Destination-out inverted masking blend mode.
  dstOut,

  /// Source-in blend mode.
  srcIn,

  /// Source-atop blend mode.
  srcATop,

  /// Clear blend mode.
  clear,
}

/// Track matte modes supported by Lottie, Rive, and SVG.
enum MatteMode {
  /// No matte applied.
  none,

  /// Alpha channel of the matte layer masks this layer.
  alpha,

  /// Inverted alpha channel masks this layer.
  alphaInverted,

  /// Luminance of the matte layer masks this layer (uses GLSL shader).
  luma,

  /// Inverted luminance masks this layer (uses GLSL shader).
  lumaInverted,
}

/// Boolean mask combination modes for per-layer vector masks.
enum MaskMode {
  /// No masking effect.
  none,

  /// Additive union mask.
  add,

  /// Subtractive mask.
  subtract,

  /// Intersection mask.
  intersect,

  /// Difference mask.
  difference,
}

/// Trim path application modes for multi-path shapes.
enum TrimPathMode {
  /// Applies trim simultaneously to each subpath.
  simultaneously,

  /// Applies trim sequentially across concatenated subpaths.
  individually,
}

/// Types of layer and shape effects.
enum EffectKind {
  /// Gaussian blur (`sigmaX`, `sigmaY`).
  gaussianBlur,

  /// Drop shadow (`dx`, `dy`, `sigma`, `color`).
  dropShadow,

  /// 4x5 RGBA color matrix transformation (20 floats).
  colorMatrix,

  /// Two-color luminance tint (uses GLSL `tint_effect.frag` shader).
  tint,

  /// Solid color fill overlay (`color`, `opacity`).
  fillOverlay,

  /// Trim path modifier (`start`, `end`, `offset`, `mode`).
  trimPath,

  /// Round corners path modifier (`radius`).
  roundCorners,

  /// Repeater modifier (`copies`, `offset`, transform, opacity ramp).
  repeater,
}

/// Scene-graph node kinds.
enum NodeKind {
  /// Container group node with transform, opacity, blend mode, clips, effects.
  group,

  /// Vector shape node with geometries, paints, and shape modifiers.
  shape,

  /// Raster image sprite node.
  image,

  /// Text rendering node.
  text,

  /// Nested composition / precomp / nested artboard instance node.
  precomp,

  /// Null / transform-only parent helper node.
  nullNode,

  /// Skeletal bone node for Rive-style hierarchical rigging.
  bone,

  /// Solo node that renders only a single active child index.
  solo,
}

/// Playback looping behaviors for animations.
enum AnimationLoopMode {
  /// Plays once and stops at the end frame.
  oneShot,

  /// Repeats continuously from start to end.
  loop,

  /// Alternates forward and backward playback.
  pingPong,
}

/// Property target categories for animation tracks.
enum TrackTargetKind {
  /// Targets a scene-graph node by `(compositionIndex, nodeIndex)`.
  node,

  /// Targets a paint entry in the paint table.
  paint,

  /// Targets a gradient/shader entry in the shader table.
  shader,

  /// Targets a geometry entry in the geometry table.
  geometry,

  /// Targets an effect entry in the effect table.
  effect,

  /// Targets a live nested state machine input on a precomp node.
  ///
  /// `compositionIndex` identifies the parent composition and `targetId` packs
  /// `(precompNodeIndex << 6) | (inputIndex & 0x3F)`.
  nestedInput,

  /// Targets a live ViewModel property updated by a timeline track (e.g., a
  /// keyed Rive `CustomPropertyNumber` with a target-to-source DataBinding).
  ///
  /// `targetId` packs `(viewModelIndex << 8) | (propertyIndex & 0xFF)`.
  viewModelProperty,

  /// Targets a single run of a multi-run `TextConfigData` (e.g., a Rive
  /// `TextModifierGroup` scoped via `TextModifierRange.runId`).
  ///
  /// `targetId` packs `(textConfigId << 6) | (runIndex & 0x3F)`.
  textRun,

  /// Targets a live runtime constraint in `VectorAnimationData.liveConstraints`
  /// by index (e.g., animated `constraintStrength` on cursor/IK chains).
  liveConstraint,

  /// Targets a live runtime Flexbox layout node in
  /// `VectorAnimationData.liveFlexNodes` by index (e.g., animated `flexGapX`,
  /// `flexGapY`, `sizeX`, `sizeY`).
  liveFlex,
}

/// Animatable properties across nodes, paints, shaders, geometries, and effects.
enum AnimatedProperty {
  /// Node X position (`scalar`).
  positionX,

  /// Node Y position (`scalar`).
  positionY,

  /// Node 2D position `(x, y)` with optional spatial bezier tangents (`vec2`).
  position,

  /// Node anchor / pivot `(ax, ay)` (`vec2`).
  anchor,

  /// Node scale `(sx, sy)` (`vec2`).
  scale,

  /// Node X scale (`scalar`).
  scaleX,

  /// Node Y scale (`scalar`).
  scaleY,

  /// Node rotation in radians (`scalar`).
  rotation,

  /// Node skew angle in radians (`scalar`).
  skew,

  /// Node skew axis angle in radians (`scalar`).
  skewAxis,

  /// Node or paint opacity in `[0.0, 1.0]` (`scalar`).
  opacity,

  /// Node visibility boolean (`boolVal`).
  visible,

  /// Node motion path progress along a path geometry (`scalar`, autoOrient).
  motionPathProgress,

  /// Paint or stop ARGB32 color (`color`).
  color,

  /// Stroke width (`scalar`).
  strokeWidth,

  /// Stroke dash offset (`scalar`).
  dashOffset,

  /// Gradient start point `(x, y)` (`vec2`).
  gradientStart,

  /// Gradient end point `(x, y)` (`vec2`).
  gradientEnd,

  /// Gradient color stops packed `[offset, r, g, b, a, ...]` (`floatList`, 5 floats/stop).
  gradientStops,

  /// Morphable path vertex coordinates (`floatList`).
  pathVertices,

  /// Parametric rectangle/ellipse width or rx (`scalar`).
  sizeX,

  /// Parametric rectangle/ellipse height or ry (`scalar`).
  sizeY,

  /// Parametric rectangle corner radius (`scalar`).
  cornerRadius,

  /// Polystar outer radius (`scalar`).
  outerRadius,

  /// Polystar inner radius (`scalar`).
  innerRadius,

  /// Polystar point count (`scalar`).
  starPoints,

  /// Polystar rotation in radians (`scalar`).
  starRotation,

  /// Trim path start percentage in `[0.0, 1.0]` (`scalar`).
  trimStart,

  /// Trim path end percentage in `[0.0, 1.0]` (`scalar`).
  trimEnd,

  /// Trim path offset in rotations (`scalar`).
  trimOffset,

  /// Blur sigma X (`scalar`).
  blurSigmaX,

  /// Blur sigma Y (`scalar`).
  blurSigmaY,

  /// Repeater copy count (`scalar`).
  repeaterCopies,

  /// Repeater offset (`scalar`).
  repeaterOffset,

  /// Round corners radius (`scalar`).
  roundRadius,

  /// Precomposition time remap in seconds (`scalar`).
  timeRemap,

  /// Solo node active child index (`intVal`).
  soloActiveChild,

  /// Bone length (`scalar`).
  boneLength,

  /// 2D affine matrix `[a, b, c, d, tx, ty]` (`floatList`, e.g. SVGA).
  affineMatrix,

  /// Animated stroke dash pattern `[dash, gap, ...]` (`floatList`).
  dashArray,

  /// Animated nested state machine numeric (`scalar`) or boolean (`boolVal`) input.
  nestedInputValue,

  /// Animated ViewModel numeric property (`scalar`).
  vmNumberValue,

  /// Animated text run string value (`intVal` indexing the string table).
  textValue,

  /// Additive per-layer Flexbox X offset from rest position (`scalar`).
  flexOffsetX,

  /// Additive per-layer Flexbox Y offset from rest position (`scalar`).
  flexOffsetY,

  /// Animated live constraint strength in `[0.0, 1.0]` (`scalar`).
  constraintStrength,

  /// Animated horizontal Flexbox gap (`gapH`, `scalar`) on a `liveFlex` node.
  flexGapX,

  /// Animated vertical Flexbox gap (`gapV`, `scalar`) on a `liveFlex` node.
  flexGapY,
}

/// Value representations carried by keyframes.
enum KeyframeValueType {
  /// Single 32-bit float scalar.
  scalar,

  /// Two 32-bit floats `(x, y)`.
  vec2,

  /// Packed 32-bit ARGB color.
  color,

  /// Variable-length `Float32List` (morph vertices, gradient stops, matrices).
  floatList,

  /// Boolean value (`0` or `1`).
  boolVal,

  /// Signed integer value.
  intVal,
}

/// Keyframe interpolation modes.
enum InterpolationMode {
  /// Constant step hold until the next keyframe.
  hold,

  /// Linear interpolation.
  linear,

  /// Cubic Bézier temporal easing `(x1, y1, x2, y2)`.
  cubicBezier,
}

/// State machine input types.
enum StateMachineInputKind {
  /// Boolean toggle input.
  boolean,

  /// Floating-point numeric input.
  number,

  /// One-shot trigger event input.
  trigger,
}

/// State machine node kinds.
enum StateKind {
  /// Entry pseudo-state.
  entry,

  /// Exit pseudo-state.
  exit,

  /// Wildcard any-state.
  any,

  /// Plays a single timeline animation.
  animation,

  /// Blends multiple animations along a 1D numeric input axis.
  blend1D,

  /// Blends multiple animations directly via per-child numeric input weights.
  blendDirect,
}

/// Comparison operators for state machine transition conditions.
enum ConditionOp {
  /// Equal (`==`).
  equal,

  /// Not equal (`!=`).
  notEqual,

  /// Less than (`<`).
  lessThan,

  /// Less than or equal (`<=`).
  lessThanOrEqual,

  /// Greater than (`>`).
  greaterThan,

  /// Greater than or equal (`>=`).
  greaterThanOrEqual,
}

/// Pointer listener event kinds for interactive state machines.
enum PointerListenerEvent {
  /// Pointer entered hit target bounds.
  pointerEnter,

  /// Pointer exited hit target bounds.
  pointerExit,

  /// Pointer pressed down on hit target.
  pointerDown,

  /// Pointer released on hit target.
  pointerUp,

  /// Pointer moved within hit target.
  pointerMove,

  /// Pointer pressed down and released on the same hit target (`Rive ListenerType.click = 6`).
  click,

  /// Pointer dragged while pressed on hit target (`Rive ListenerType.drag = 12`).
  drag,

  /// Drag gesture started on hit target (`Rive ListenerType.dragStart = 9`).
  dragStart,

  /// Drag gesture ended on hit target (`Rive ListenerType.dragEnd = 10`).
  dragEnd,
}
