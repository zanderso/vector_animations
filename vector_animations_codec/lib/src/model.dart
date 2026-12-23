// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Immutable data model decoded from or encoded into a VANIM binary stream.
library;

import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'constants.dart';
import 'view_model_model.dart';
import 'zlib_platform.dart';

/// Root decoded animated vector graphic asset.
@immutable
final class VectorAnimationData {
  /// Creates a decoded animation asset.
  const VectorAnimationData({
    required this.width,
    required this.height,
    required this.fps,
    required this.inPoint,
    required this.outPoint,
    required this.flags,
    required this.strings,
    required this.images,
    required this.geometries,
    required this.shaders,
    required this.paints,
    required this.textConfigs,
    required this.effects,
    required this.compositions,
    required this.animations,
    required this.stateMachines,
    this.skins = const <GeometrySkinData>[],
    this.fonts = const <FontAssetData>[],
    this.viewModelEnums = const <ViewModelEnumData>[],
    this.viewModels = const <ViewModelDefData>[],
    this.viewModelInstances = const <ViewModelInstanceData>[],
    this.compositionViewModelIds = const <int>[],
    this.dataBindings = const <DataBindData>[],
    this.artboardLists = const <ArtboardListData>[],
    this.vmTransitionConditions = const <VmTransitionConditionData>[],
    this.vmListenerActions = const <VmListenerActionData>[],
    this.nestedStateMachines = const <NestedStateMachineData>[],
    this.followPaths = const <FollowPathConstraintData>[],
    this.liveConstraints = const <LiveConstraintData>[],
    this.liveFlexNodes = const <LiveFlexNodeData>[],
    this.audioAssets = const <AudioAssetData>[],
    this.audioCues = const <AudioCueData>[],
    this.defaultCompositionIndex = 0,
    this.defaultAnimationIndex = 0,
  });

  /// Logical canvas width in pixels.
  final double width;

  /// Logical canvas height in pixels.
  final double height;

  /// Default frames per second for playback.
  final double fps;

  /// Default starting frame index.
  final double inPoint;

  /// Default ending frame index.
  final double outPoint;

  /// Header encoding flags from [CodecFlags].
  final int flags;

  /// Deduplicated UTF-8 string table.
  final List<String> strings;

  /// Embedded raster image assets.
  final List<ImageAssetData> images;

  /// Vector paths, parametric shapes, and morphable paths.
  final List<GeometryData> geometries;

  /// Gradients and custom GLSL shader definitions.
  final List<ShaderData> shaders;

  /// Fill and stroke paint definitions.
  final List<PaintData> paints;

  /// Text configuration entries.
  final List<TextConfigData> textConfigs;

  /// Layer and shape effects.
  final List<EffectData> effects;

  /// Compositions (root artboard/comp plus precomps or nested artboards).
  final List<CompositionData> compositions;

  /// Timeline animation clips.
  final List<AnimationClipData> animations;

  /// Interactive state machines.
  final List<StateMachineData> stateMachines;

  /// Per-geometry 2D skeletal Linear Blend Skinning bindings.
  final List<GeometrySkinData> skins;

  /// Embedded TrueType/OpenType font assets registered at runtime.
  final List<FontAssetData> fonts;

  /// Declared ViewModel enums (Rive Data Binding).
  final List<ViewModelEnumData> viewModelEnums;

  /// Declared ViewModel schemas.
  final List<ViewModelDefData> viewModels;

  /// Pre-authored ViewModel instance presets.
  final List<ViewModelInstanceData> viewModelInstances;

  /// Per-composition default ViewModel index (`kNoResourceId` if unbound).
  final List<int> compositionViewModelIds;

  /// Live ViewModel -> scene property data bindings.
  final List<DataBindData> dataBindings;

  /// Dynamic artboard list hosts (`Rive ArtboardList`).
  final List<ArtboardListData> artboardLists;

  /// ViewModel-backed state machine transition conditions.
  final List<VmTransitionConditionData> vmTransitionConditions;

  /// ViewModel mutation actions triggered by pointer listeners or events.
  final List<VmListenerActionData> vmListenerActions;

  /// Live nested state machine bindings on `NodeKind.precomp` nodes.
  final List<NestedStateMachineData> nestedStateMachines;

  /// Live runtime FollowPathConstraint bindings on constrained scene nodes.
  final List<FollowPathConstraintData> followPaths;

  /// Live runtime IK, Distance, and JoystickHandle constraints.
  final List<LiveConstraintData> liveConstraints;

  /// Live runtime Flexbox layout tree nodes for multi-layer or dynamic wrapping
  /// `LayoutComponent` subtrees.
  final List<LiveFlexNodeData> liveFlexNodes;

  /// Embedded or externally-referenced audio clip assets.
  final List<AudioAssetData> audioAssets;

  /// Timed and event-bound audio playback cues referencing [audioAssets].
  final List<AudioCueData> audioCues;

  /// Index of the primary root composition in [compositions].
  final int defaultCompositionIndex;

  /// Index of the default timeline animation in [animations].
  final int defaultAnimationIndex;

  /// Total default duration in frames.
  double get durationFrames => outPoint - inPoint;

  /// Total default duration in seconds.
  double get durationSeconds => fps > 0 ? durationFrames / fps : 0.0;

  /// Resolves a string table index, returning `null` if [id] is [kNoResourceId]
  /// or out of bounds.
  String? stringAt(int id) =>
      (id == kNoResourceId || id < 0 || id >= strings.length)
          ? null
          : strings[id];
}

/// Embedded raster image data.
@immutable
final class ImageAssetData {
  /// Creates an image asset entry.
  const ImageAssetData({
    required this.format,
    required this.width,
    required this.height,
    required this.bytes,
    this.nameId = kNoResourceId,
  });

  /// Encoded image format.
  final CodecImageFormat format;

  /// Pixel width of the image.
  final int width;

  /// Pixel height of the image.
  final int height;

  /// Encoded or raw pixel bytes.
  final Uint8List bytes;

  /// Optional string table index for the asset name.
  final int nameId;
}

/// Embedded font file asset (TTF/OTF) registered via `ui.loadFontFromList`.
///
/// When decoded from a VANIM file with [CodecFlags.compressedFontTrailer], the
/// raw font bytes are held in zlib-compressed form and inflated lazily on first
/// access to [bytes] (cached via an [Expando]), avoiding cold-load decompression
/// overhead and duplicated uncompressed heap buffers across retained instances.
@immutable
final class FontAssetData {
  /// Creates a font asset entry from raw uncompressed TTF/OTF [bytes].
  const FontAssetData({
    required this.nameId,
    required Uint8List bytes,
    this.ascentRatio,
    this.isVariableWght,
  })  : _rawBytes = bytes,
        _compressedBytes = null;

  /// Creates a lazily-decompressed font asset entry backed by zlib-compressed
  /// trailer bytes.
  const FontAssetData.compressed({
    required this.nameId,
    required Uint8List compressedBytes,
    this.ascentRatio,
    this.isVariableWght,
  })  : _rawBytes = null,
        _compressedBytes = compressedBytes;

  static final Expando<Uint8List> _decompressedCache = Expando<Uint8List>();

  /// String table index for the registered font family name.
  final int nameId;

  /// Optional precomputed TrueType/OpenType typographic ascent ratio
  /// (`ascent / unitsPerEm`), stored in the binary header when
  /// [CodecFlags.compressedFontTrailer] is enabled so runtime startup does not
  /// need to decompress [bytes] solely to parse font metrics.
  final double? ascentRatio;

  /// Optional precomputed flag indicating whether the embedded TTF/OTF contains
  /// an `'fvar'` table with a `'wght'` variable weight axis.
  final bool? isVariableWght;

  final Uint8List? _rawBytes;
  final Uint8List? _compressedBytes;

  /// Whether this font asset currently stores zlib-compressed bytes.
  bool get isCompressed => _compressedBytes != null;

  /// Zlib-compressed bytes when constructed via [FontAssetData.compressed], or
  /// `null` when constructed from raw bytes.
  Uint8List? get compressedBytes => _compressedBytes;

  /// Encoded byte slice (compressed if available, otherwise raw) suitable for
  /// fast deduplication hashing without triggering lazy decompression.
  Uint8List get signatureBytes => _compressedBytes ?? _rawBytes!;

  /// Length in bytes of [signatureBytes].
  int get encodedByteLength => signatureBytes.length;

  /// Raw TrueType/OpenType font binary bytes (lazily inflated if stored
  /// compressed).
  Uint8List get bytes {
    final Uint8List? raw = _rawBytes;
    if (raw != null) return raw;
    final Uint8List? cached = _decompressedCache[this];
    if (cached != null) return cached;
    final Uint8List inflated;
    try {
      inflated = zlibDecompress(_compressedBytes!);
    } on Object catch (e) {
      throw FormatException('Corrupt compressed VANIM font trailer: $e');
    }
    _decompressedCache[this] = inflated;
    return inflated;
  }
}

/// Embedded or externally-referenced audio asset stored in a VANIM file.
///
/// Pre-compressed formats (`mp3`, `ogg`, `flac`, `m4a`) are stored raw in the
/// binary trailer when [CodecFlags.rawAudioTrailer] is enabled so cold decode
/// performs zero decompression. Uncompressed `wav` assets may be stored
/// zlib-compressed via [AudioAssetData.compressed] and lazily inflated on first
/// access to [bytes]. Externally-referenced assets use
/// [AudioAssetData.external] with `bytes == null`.
@immutable
final class AudioAssetData {
  /// Creates an audio asset entry backed by raw encoded audio [bytes].
  const AudioAssetData({
    required this.format,
    required Uint8List bytes,
    this.nameId = kNoResourceId,
    this.durationMs = 0,
  })  : _rawBytes = bytes,
        _compressedBytes = null;

  /// Creates a lazily-decompressed audio asset entry backed by zlib-compressed
  /// trailer bytes (typically used for uncompressed `wav` payloads).
  const AudioAssetData.compressed({
    required this.format,
    required Uint8List compressedBytes,
    this.nameId = kNoResourceId,
    this.durationMs = 0,
  })  : _rawBytes = null,
        _compressedBytes = compressedBytes;

  /// Creates an externally-referenced audio asset entry carrying metadata
  /// without embedded bytes (`bytes == null`).
  const AudioAssetData.external({
    required this.format,
    this.nameId = kNoResourceId,
    this.durationMs = 0,
  })  : _rawBytes = null,
        _compressedBytes = null;

  static final Expando<Uint8List> _decompressedCache = Expando<Uint8List>();

  /// Encoded audio container/codec format.
  final CodecAudioFormat format;

  /// Optional string table index for the asset name or external key.
  final int nameId;

  /// Optional total clip duration hint in milliseconds (`0` if unknown).
  final int durationMs;

  final Uint8List? _rawBytes;
  final Uint8List? _compressedBytes;

  /// Whether this asset has no embedded bytes and must be resolved externally.
  bool get isExternal => _rawBytes == null && _compressedBytes == null;

  /// Whether this asset currently stores zlib-compressed bytes.
  bool get isCompressed => _compressedBytes != null;

  /// Zlib-compressed bytes when constructed via [AudioAssetData.compressed], or
  /// `null` otherwise.
  Uint8List? get compressedBytes => _compressedBytes;

  /// Byte length stored on disk (compressed length when compressed, raw length
  /// when raw, or `0` when external).
  int get encodedByteLength => (_compressedBytes ?? _rawBytes)?.length ?? 0;

  /// Decoded audio container bytes (`mp3`, `wav`, `flac`, `ogg`, `m4a`), or
  /// `null` for externally-referenced assets.
  ///
  /// When [isCompressed] is `true`, bytes are lazily inflated and cached on
  /// first access.
  Uint8List? get bytes {
    final Uint8List? raw = _rawBytes;
    if (raw != null) return raw;
    final Uint8List? compressed = _compressedBytes;
    if (compressed == null) return null;
    final Uint8List? cached = _decompressedCache[this];
    if (cached != null) return cached;
    final Uint8List inflated;
    try {
      inflated = zlibDecompress(compressed);
    } on Object catch (e) {
      throw FormatException('Corrupt compressed VANIM audio trailer: $e');
    }
    _decompressedCache[this] = inflated;
    return inflated;
  }
}

/// Timed or event-bound audio playback cue referencing [VectorAnimationData.audioAssets].
@immutable
final class AudioCueData {
  /// Creates an audio playback cue.
  const AudioCueData({
    required this.assetId,
    required this.kind,
    this.compositionIndex = 0,
    this.animationIndex = kNoResourceId,
    this.eventNameId = kNoResourceId,
    this.startFrame = 0.0,
    this.endFrame = 0.0,
    this.clipOffsetMs = 0,
    this.volume = 1.0,
    this.loop = false,
  });

  /// Index into [VectorAnimationData.audioAssets].
  final int assetId;

  /// Synchronization mode (`oneShot` or `ranged`).
  final AudioCueKind kind;

  /// Composition index owning this cue.
  final int compositionIndex;

  /// Animation clip index in [VectorAnimationData.animations], or
  /// [kNoResourceId] when the cue applies to any clip/state machine in
  /// [compositionIndex].
  final int animationIndex;

  /// Optional string table index of the animation/state-machine event name that
  /// triggers this [AudioCueKind.oneShot] cue, or [kNoResourceId] for
  /// frame-scheduled cues.
  final int eventNameId;

  /// Start frame on the animation timeline (trigger frame for frame-scheduled
  /// [AudioCueKind.oneShot] cues; range start for [AudioCueKind.ranged] cues).
  final double startFrame;

  /// Exclusive end frame for [AudioCueKind.ranged] cues (`0.0` for one-shot).
  final double endFrame;

  /// Initial seek offset into the audio clip in milliseconds when playback
  /// begins at [startFrame].
  final int clipOffsetMs;

  /// Linear playback gain multiplier in `[0.0, 1.0]` (default `1.0`).
  final double volume;

  /// Whether the audio clip should loop while active.
  final bool loop;
}

/// Vector geometry resource (static path, parametric primitive, or morph path).
@immutable
final class GeometryData {
  /// Creates a geometry entry.
  const GeometryData({
    required this.kind,
    this.fillRule = PathFillRule.nonZero,
    this.verbs,
    this.coordinates,
    this.params,
    this.indices,
  });

  /// Creates a static path geometry.
  factory GeometryData.staticPath({
    required Uint8List verbs,
    required Float32List coordinates,
    PathFillRule fillRule = PathFillRule.nonZero,
  }) =>
      GeometryData(
        kind: GeometryKind.staticPath,
        fillRule: fillRule,
        verbs: verbs,
        coordinates: coordinates,
      );

  /// Creates a morphable Bezier path geometry with base topology and default
  /// coordinates.
  factory GeometryData.morphPath({
    required Uint8List verbs,
    required Float32List coordinates,
    PathFillRule fillRule = PathFillRule.nonZero,
  }) =>
      GeometryData(
        kind: GeometryKind.morphPath,
        fillRule: fillRule,
        verbs: verbs,
        coordinates: coordinates,
      );

  /// Creates a parametric rectangle `(x, y, width, height, rx, ry)`.
  factory GeometryData.rect({
    required double x,
    required double y,
    required double width,
    required double height,
    double rx = 0.0,
    double ry = 0.0,
    PathFillRule fillRule = PathFillRule.nonZero,
  }) =>
      GeometryData(
        kind: GeometryKind.rect,
        fillRule: fillRule,
        params: Float32List.fromList(<double>[x, y, width, height, rx, ry]),
      );

  /// Creates a parametric ellipse `(cx, cy, rx, ry)`.
  factory GeometryData.ellipse({
    required double cx,
    required double cy,
    required double rx,
    required double ry,
    PathFillRule fillRule = PathFillRule.nonZero,
  }) =>
      GeometryData(
        kind: GeometryKind.ellipse,
        fillRule: fillRule,
        params: Float32List.fromList(<double>[cx, cy, rx, ry]),
      );

  /// Creates a parametric polygon or star.
  ///
  /// [params] layout: `[isStar(0|1), points, cx, cy, outerRadius, innerRadius,
  /// outerRoundness, innerRoundness, rotationRad]`.
  factory GeometryData.polystar({
    required bool isStar,
    required double points,
    required double cx,
    required double cy,
    required double outerRadius,
    double innerRadius = 0.0,
    double outerRoundness = 0.0,
    double innerRoundness = 0.0,
    double rotation = 0.0,
    PathFillRule fillRule = PathFillRule.nonZero,
  }) =>
      GeometryData(
        kind: GeometryKind.polystar,
        fillRule: fillRule,
        params: Float32List.fromList(<double>[
          isStar ? 1.0 : 0.0,
          points,
          cx,
          cy,
          outerRadius,
          innerRadius,
          outerRoundness,
          innerRoundness,
          rotation,
        ]),
      );

  /// Creates a deformable UV-mapped triangle mesh geometry.
  factory GeometryData.uvMesh({
    required Float32List coordinates,
    required Float32List uvs,
    required Uint16List indices,
  }) =>
      GeometryData(
        kind: GeometryKind.uvMesh,
        coordinates: coordinates,
        params: uvs,
        indices: indices,
      );

  /// Discriminator for this geometry's representation.
  final GeometryKind kind;

  /// Winding fill rule.
  final PathFillRule fillRule;

  /// Sequence of [PathVerb] bytes for [GeometryKind.staticPath] and
  /// [GeometryKind.morphPath].
  final Uint8List? verbs;

  /// Flat `[x0, y0, ...]` coordinate buffer corresponding to [verbs], or rest
  /// `[x0, y0, ...]` vertex positions for [GeometryKind.uvMesh].
  final Float32List? coordinates;

  /// Fixed parameter vector for parametric primitives, or flat normalized
  /// `[u0, v0, ...]` texture coordinates for [GeometryKind.uvMesh].
  final Float32List? params;

  /// Triangle vertex indices (`3 * triangleCount`) for [GeometryKind.uvMesh].
  final Uint16List? indices;
}

/// Gradient or custom GLSL shader resource.
@immutable
final class ShaderData {
  /// Creates a shader definition.
  const ShaderData({
    required this.kind,
    this.tileMode = CodecTileMode.clamp,
    this.startX = 0.0,
    this.startY = 0.0,
    this.endX = 0.0,
    this.endY = 0.0,
    this.radius = 0.0,
    this.focalX,
    this.focalY,
    this.focalRadius = 0.0,
    this.colors,
    this.stops,
    this.transform,
    this.customShaderNameId = kNoResourceId,
    this.customUniforms,
  });

  /// Type of shader.
  final ShaderKind kind;

  /// Edge tiling mode.
  final CodecTileMode tileMode;

  /// Start X (linear) or center X (radial/sweep).
  final double startX;

  /// Start Y (linear) or center Y (radial/sweep).
  final double startY;

  /// End X (linear) or startAngle radians (sweep).
  final double endX;

  /// End Y (linear) or endAngle radians (sweep).
  final double endY;

  /// Radius for radial gradients.
  final double radius;

  /// Optional focal point X for radial gradients.
  final double? focalX;

  /// Optional focal point Y for radial gradients.
  final double? focalY;

  /// Optional focal radius for two-point conical radial gradients.
  final double focalRadius;

  /// Packed ARGB32 stop colors.
  final Uint32List? colors;

  /// Normalized stop offsets in `[0.0, 1.0]`.
  final Float32List? stops;

  /// Optional 6-element 2D affine gradient transform `[a, b, c, d, tx, ty]`.
  final Float32List? transform;

  /// String table index naming a custom GLSL shader asset when
  /// [kind] is [ShaderKind.customGlsl].
  final int customShaderNameId;

  /// Initial uniform float values for custom GLSL shaders.
  final Float32List? customUniforms;
}

/// Fill or stroke paint resource.
@immutable
final class PaintData {
  /// Creates a paint definition.
  const PaintData({
    required this.style,
    required this.color,
    this.opacity = 1.0,
    this.blendMode = CodecBlendMode.srcOver,
    this.shaderId = kNoResourceId,
    this.strokeWidth = 1.0,
    this.strokeCap = CodecStrokeCap.butt,
    this.strokeJoin = CodecStrokeJoin.miter,
    this.miterLimit = 4.0,
    this.dashArray,
    this.dashOffset = 0.0,
  });

  /// Fill or stroke rendering style.
  final CodecPaintStyle style;

  /// Base ARGB32 color.
  final int color;

  /// Multiplier opacity in `[0.0, 1.0]`.
  final double opacity;

  /// Compositing blend mode.
  final CodecBlendMode blendMode;

  /// Optional index into [VectorAnimationData.shaders], or [kNoResourceId].
  final int shaderId;

  /// Stroke width in logical pixels (stroke paints only).
  final double strokeWidth;

  /// Stroke line cap (stroke paints only).
  final CodecStrokeCap strokeCap;

  /// Stroke line join (stroke paints only).
  final CodecStrokeJoin strokeJoin;

  /// Stroke miter limit (stroke paints only).
  final double miterLimit;

  /// Optional dash pattern `[dash, gap, ...]` (stroke paints only).
  final Float32List? dashArray;

  /// Initial dash phase offset (stroke paints only).
  final double dashOffset;
}

/// Individual styled run inside a [TextConfigData].
@immutable
final class TextRunData {
  /// Creates a styled text run.
  const TextRunData({
    required this.textId,
    this.fontFamilyId = kNoResourceId,
    this.fontSize = 16.0,
    this.fontWeight = 400,
    this.italic = false,
    this.letterSpacing = 0.0,
    this.fillPaintId = kNoResourceId,
    this.strokePaintId = kNoResourceId,
    this.blurSigma = 0.0,
    this.extraFillPaintIds = const <int>[],
    this.extraFillBlurSigmas = const <double>[],
    this.strokeFirst = false,
  });

  /// String table index for this run's substring.
  final int textId;

  /// Optional string table index for font family.
  final int fontFamilyId;

  /// Font size in logical pixels.
  final double fontSize;

  /// CSS/Flutter numeric font weight (`100..900`).
  final int fontWeight;

  /// Whether italic font style is enabled.
  final bool italic;

  /// Extra tracking / letter spacing in logical pixels.
  final double letterSpacing;

  /// Optional primary fill paint index.
  final int fillPaintId;

  /// Optional stroke paint index.
  final int strokePaintId;

  /// Optional Gaussian blur sigma (e.g. Rive feathered text fill).
  final double blurSigma;

  /// Additional stacked fill paint indices for multi-fill Rive `TextStyle`s.
  final List<int> extraFillPaintIds;

  /// Per-extra-fill Gaussian blur sigmas aligned with [extraFillPaintIds].
  final List<double> extraFillBlurSigmas;

  /// Whether stroke is painted behind fill (`SVG paint-order: stroke`).
  final bool strokeFirst;
}

/// Text configuration resource.
@immutable
final class TextConfigData {
  /// Creates a text configuration.
  const TextConfigData({
    required this.textId,
    this.fontFamilyId = kNoResourceId,
    this.fontSize = 16.0,
    this.fontWeight = 400,
    this.italic = false,
    this.letterSpacing = 0.0,
    this.lineHeight = 1.2,
    this.textAlign = 0,
    this.fillPaintId = kNoResourceId,
    this.strokePaintId = kNoResourceId,
    this.boxWidth = 0.0,
    this.boxHeight = 0.0,
    this.verticalAlign = 0,
    this.baselineMode = 0,
    this.overflow = 0,
    this.strokeFirst = false,
    this.runs = const <TextRunData>[],
  });

  /// String table index for the text string.
  final int textId;

  /// Optional string table index for font family.
  final int fontFamilyId;

  /// Font size in logical pixels.
  final double fontSize;

  /// CSS/Flutter numeric font weight (`100..900`).
  final int fontWeight;

  /// Whether italic font style is enabled.
  final bool italic;

  /// Extra tracking / letter spacing in logical pixels.
  final double letterSpacing;

  /// Line height multiplier.
  final double lineHeight;

  /// Horizontal alignment (`0` = left, `1` = center, `2` = right).
  final int textAlign;

  /// Optional fill paint index.
  final int fillPaintId;

  /// Optional stroke paint index.
  final int strokePaintId;

  /// Optional paragraph box width in logical pixels (`<= 0` = unconstrained point text).
  final double boxWidth;

  /// Optional paragraph box height in logical pixels (`<= 0` = unconstrained).
  final double boxHeight;

  /// Text overflow behavior (`0` = visible, `1` = hidden, `2` = clipped, `3` = ellipsis).
  final int overflow;

  /// Vertical alignment inside [boxHeight] (`0` = top, `1` = middle, `2` = bottom).
  final int verticalAlign;

  /// Vertical baseline convention (`0` = Lottie `-fontSize`, `1` = Rive top-origin).
  final int baselineMode;

  /// Whether stroke is painted behind fill (`SVG paint-order: stroke`).
  final bool strokeFirst;

  /// Optional ordered styled runs for multi-style text.
  final List<TextRunData> runs;
}

/// Layer or shape modifier effect definition.
@immutable
final class EffectData {
  /// Creates an effect definition.
  const EffectData({
    required this.kind,
    required this.params,
    this.intParams,
  });

  /// Effect category.
  final EffectKind kind;

  /// Floating-point effect parameters whose layout depends on [kind]:
  /// - `gaussianBlur`: `[sigmaX, sigmaY]`
  /// - `dropShadow`: `[dx, dy, sigma]` (color in `intParams[0]`)
  /// - `colorMatrix`: 20 floats (4x5 matrix)
  /// - `tint`: `[amount]` (`intParams`: `[blackArgb, whiteArgb]`)
  /// - `fillOverlay`: `[opacity]` (`intParams`: `[colorArgb]`)
  /// - `trimPath`: `[start, end, offset]` (`intParams`: `[TrimPathMode.index]`)
  /// - `roundCorners`: `[radius]`
  /// - `repeater`: `[copies, offset, anchorX, anchorY, posX, posY, scaleX,
  ///   scaleY, rotationRad, startOpacity, endOpacity]`
  final Float32List params;

  /// Optional integer parameters (ARGB colors, enum modes).
  final Uint32List? intParams;
}

/// Static 2D transform representation supporting Lottie, Rive, SVG, and SVGA.
@immutable
final class TransformData {
  /// Creates a 2D transform.
  const TransformData({
    this.anchorX = 0.0,
    this.anchorY = 0.0,
    this.posX = 0.0,
    this.posY = 0.0,
    this.scaleX = 1.0,
    this.scaleY = 1.0,
    this.rotation = 0.0,
    this.skew = 0.0,
    this.skewAxis = 0.0,
    this.affineMatrix,
  });

  /// Identity transform constant.
  static const TransformData identity = TransformData();

  /// Anchor / pivot X.
  final double anchorX;

  /// Anchor / pivot Y.
  final double anchorY;

  /// Translation X.
  final double posX;

  /// Translation Y.
  final double posY;

  /// Horizontal scale factor (`1.0` = 100%).
  final double scaleX;

  /// Vertical scale factor (`1.0` = 100%).
  final double scaleY;

  /// Rotation in radians.
  final double rotation;

  /// Skew angle in radians.
  final double skew;

  /// Skew axis angle in radians.
  final double skewAxis;

  /// Optional explicit 6-element 2D affine matrix `[a, b, c, d, tx, ty]`.
  /// When non-null, overrides TRS decomposition (used for SVGA / arbitrary SVG
  /// `matrix(...)`).
  final Float32List? affineMatrix;

  /// Whether this transform equals the identity transform.
  bool get isIdentity =>
      affineMatrix == null &&
      anchorX == 0.0 &&
      anchorY == 0.0 &&
      posX == 0.0 &&
      posY == 0.0 &&
      scaleX == 1.0 &&
      scaleY == 1.0 &&
      rotation == 0.0 &&
      skew == 0.0 &&
      skewAxis == 0.0;
}

/// Vector mask entry attached to a node.
@immutable
final class MaskData {
  /// Creates a mask entry.
  const MaskData({
    required this.geometryId,
    required this.mode,
    this.inverted = false,
    this.opacity = 1.0,
  });

  /// Index into [VectorAnimationData.geometries].
  final int geometryId;

  /// Boolean combination mode.
  final MaskMode mode;

  /// Whether the mask region is inverted.
  final bool inverted;

  /// Mask opacity in `[0.0, 1.0]`.
  final double opacity;
}

/// Legacy v1 per-node skeletal vertex skinning binding.
///
/// Superseded by [GeometrySkinData] / [VectorAnimationData.skins]
/// (`SectionTag.skins`); retained in the binary schema for backward-compatible
/// decoding.
@immutable
final class SkinBindingData {
  /// Creates a skin binding buffer for a morph/static path's vertices.
  const SkinBindingData({
    required this.boneNodeIndices,
    required this.weights,
    required this.bindMatrices,
  });

  /// Flat array of 4 bone node indices per vertex (`kNoResourceId` if unused).
  final Uint16List boneNodeIndices;

  /// Flat array of 4 normalized weights per vertex.
  final Float32List weights;

  /// Inverse bind 2D affine matrices (6 floats per unique bone).
  final Float32List bindMatrices;
}

/// Compact per-geometry 2D skeletal Linear Blend Skinning (LBS) binding.
///
/// Deforms every 2D point `(baseCoords[2*p], baseCoords[2*p + 1])` of
/// `geometries[geometryId]` using up to 4 weighted tendon bones from
/// `compositions[compositionIndex].nodes`, projecting the world-space skinned
/// result back into `shapeNodeIndex`'s local coordinate space.
@immutable
final class GeometrySkinData {
  /// Creates a [GeometrySkinData].
  const GeometrySkinData({
    required this.compositionIndex,
    required this.shapeNodeIndex,
    required this.geometryId,
    required this.tendonBoneNodeIndices,
    required this.tendonInvBindMatrices,
    required this.baseCoords,
    required this.packedBoneIndices,
    required this.packedWeights,
  });

  /// Owning composition index in [VectorAnimationData.compositions].
  final int compositionIndex;

  /// Owning shape or image node index in `compositions[compositionIndex].nodes`.
  final int shapeNodeIndex;

  /// Target geometry index in [VectorAnimationData.geometries].
  final int geometryId;

  /// Bone node indices (length `B`) in `compositions[compositionIndex].nodes`,
  /// or [kNoResourceId] for an identity skin-root tendon (Rive tendon slot 0).
  final Uint16List tendonBoneNodeIndices;

  /// Pre-multiplied inverse-bind × skin 2D affine matrices (length `B * 6`,
  /// `[a, b, c, d, tx, ty]` per tendon).
  final Float32List tendonInvBindMatrices;

  /// Un-skinned base coordinates `[x0, y0, x1, y1, ...]` (length `P * 2`).
  final Float32List baseCoords;

  /// Packed 4×`uint8` tendon indices (`0..B-1`) per point (length `P`).
  final Uint32List packedBoneIndices;

  /// Packed 4×`uint8` weights (`0..255`, normalized by `/255.0`) per point
  /// (length `P`).
  final Uint32List packedWeights;
}

/// Single node inside a composition's flat pre-order scene graph.
@immutable
final class NodeData {
  /// Creates a scene-graph node.
  const NodeData({
    required this.id,
    required this.kind,
    this.parentIndex = -1,
    this.nameId = kNoResourceId,
    this.inFrame = 0.0,
    this.outFrame = double.infinity,
    this.visible = true,
    this.opacity = 1.0,
    this.blendMode = CodecBlendMode.srcOver,
    this.transform = TransformData.identity,
    this.matteMode = MatteMode.none,
    this.matteSourceNodeIndex = -1,
    this.isMatteSource = false,
    this.masks = const <MaskData>[],
    this.effectIds = const <int>[],
    this.isStaticSubtree = false,
    this.geometryIds = const <int>[],
    this.paintIds = const <int>[],
    this.imageId = kNoResourceId,
    this.imageWidth = 0.0,
    this.imageHeight = 0.0,
    this.textConfigId = kNoResourceId,
    this.precompIndex = kNoResourceId,
    this.precompStartTime = 0.0,
    this.precompAnimationIndex = kNoResourceId,
    this.boneLength = 0.0,
    this.motionPathGeometryId = kNoResourceId,
    this.motionAutoOrient = false,
    this.soloActiveChild = 0,
    this.skinBinding,
  });

  /// Stable node index within the owning [CompositionData.nodes] list.
  final int id;

  /// Structural node kind.
  final NodeKind kind;

  /// Parent node index in [CompositionData.nodes], or `-1` for top-level.
  final int parentIndex;

  /// Optional string table index for node name.
  final int nameId;

  /// First active frame (inclusive).
  final double inFrame;

  /// Last active frame (exclusive; `infinity` if always active).
  final double outFrame;

  /// Initial visibility flag.
  final bool visible;

  /// Initial opacity in `[0.0, 1.0]`.
  final double opacity;

  /// Compositing blend mode.
  final CodecBlendMode blendMode;

  /// Initial local transform.
  final TransformData transform;

  /// Track matte mode applied to this node.
  final MatteMode matteMode;

  /// Index of the matte source node in [CompositionData.nodes], or `-1`.
  final int matteSourceNodeIndex;

  /// Whether this node serves strictly as a matte source (not drawn directly).
  final bool isMatteSource;

  /// Clip / vector masks applied to this node.
  final List<MaskData> masks;

  /// Ordered effect indices into [VectorAnimationData.effects].
  final List<int> effectIds;

  /// Compiler hint indicating no node in this subtree is animated, allowing
  /// the runtime to cache a `ui.Picture`.
  final bool isStaticSubtree;

  /// Geometry indices for [NodeKind.shape].
  final List<int> geometryIds;

  /// Paint indices (fills and strokes in paint order) for [NodeKind.shape].
  final List<int> paintIds;

  /// Image asset index for [NodeKind.image].
  final int imageId;

  /// Logical draw width for [NodeKind.image].
  final double imageWidth;

  /// Logical draw height for [NodeKind.image].
  final double imageHeight;

  /// Text config index for [NodeKind.text].
  final int textConfigId;

  /// Referenced composition index for [NodeKind.precomp].
  final int precompIndex;

  /// Start frame offset for [NodeKind.precomp].
  final double precompStartTime;

  /// Optional target clip index in [VectorAnimationData.animations] for a
  /// remapped [NodeKind.precomp] (`Rive NestedRemapAnimation.animationId`).
  final int precompAnimationIndex;

  /// Length of a [NodeKind.bone] node.
  final double boneLength;

  /// Optional geometry ID used as a motion path for SVG `<animateMotion>`.
  final int motionPathGeometryId;

  /// Whether motion path playback auto-orients rotation along path tangents.
  final bool motionAutoOrient;

  /// Initial active child index for [NodeKind.solo].
  final int soloActiveChild;

  /// Optional skeletal skin binding for [NodeKind.shape].
  final SkinBindingData? skinBinding;
}

/// Composition or artboard containing a flat pre-order scene graph.
@immutable
final class CompositionData {
  /// Creates a composition.
  const CompositionData({
    required this.width,
    required this.height,
    required this.nodes,
    this.nameId = kNoResourceId,
    this.clipToBounds = true,
  });

  /// Optional string table index for composition / artboard name.
  final int nameId;

  /// Logical width of this composition.
  final double width;

  /// Logical height of this composition.
  final double height;

  /// Whether rendering clips to `(0, 0, width, height)`. Defaults to `true`.
  final bool clipToBounds;

  /// Flat array of scene-graph nodes stored in pre-order draw order.
  final List<NodeData> nodes;
}

/// Single keyframe within an animation track.
@immutable
final class KeyframeData {
  /// Creates a keyframe.
  const KeyframeData({
    required this.frame,
    required this.valueType,
    this.interpolation = InterpolationMode.linear,
    this.easingX1 = 0.0,
    this.easingY1 = 0.0,
    this.easingX2 = 1.0,
    this.easingY2 = 1.0,
    this.scalarValue = 0.0,
    this.vec2X = 0.0,
    this.vec2Y = 0.0,
    this.colorValue = 0,
    this.boolValue = false,
    this.intValue = 0,
    this.floatListValue,
    this.spatialOutX = 0.0,
    this.spatialOutY = 0.0,
    this.spatialInX = 0.0,
    this.spatialInY = 0.0,
    this.hasSpatialTangents = false,
  });

  /// Frame timestamp on the animation timeline.
  final double frame;

  /// Representation kind of the keyframe value.
  final KeyframeValueType valueType;

  /// Interpolation mode from this keyframe to the next.
  final InterpolationMode interpolation;

  /// Cubic Bézier temporal easing control point 1 X.
  final double easingX1;

  /// Cubic Bézier temporal easing control point 1 Y.
  final double easingY1;

  /// Cubic Bézier temporal easing control point 2 X.
  final double easingX2;

  /// Cubic Bézier temporal easing control point 2 Y.
  final double easingY2;

  /// Scalar value for [KeyframeValueType.scalar].
  final double scalarValue;

  /// X value for [KeyframeValueType.vec2].
  final double vec2X;

  /// Y value for [KeyframeValueType.vec2].
  final double vec2Y;

  /// Packed ARGB32 color for [KeyframeValueType.color].
  final int colorValue;

  /// Boolean value for [KeyframeValueType.boolVal].
  final bool boolValue;

  /// Signed integer value for [KeyframeValueType.intVal].
  final int intValue;

  /// Float list payload for [KeyframeValueType.floatList].
  final Float32List? floatListValue;

  /// Optional Lottie spatial out-tangent X (relative to keyframe point).
  final double spatialOutX;

  /// Optional Lottie spatial out-tangent Y.
  final double spatialOutY;

  /// Optional Lottie spatial in-tangent X (relative to next keyframe point).
  final double spatialInX;

  /// Optional Lottie spatial in-tangent Y.
  final double spatialInY;

  /// Whether spatial tangents are present for curved 2D motion paths.
  final bool hasSpatialTangents;
}

/// Single animated property track belonging to an [AnimationClipData].
@immutable
final class TrackData {
  /// Creates an animation track.
  const TrackData({
    required this.targetKind,
    required this.targetId,
    required this.property,
    required this.valueType,
    required this.keyframes,
    this.compositionIndex = 0,
  });

  /// Category of the targeted entity.
  final TrackTargetKind targetKind;

  /// Composition index when [targetKind] is [TrackTargetKind.node].
  final int compositionIndex;

  /// Target entity index (node index, paint ID, shader ID, geometry ID, or
  /// effect ID).
  final int targetId;

  /// Property driven by this track.
  final AnimatedProperty property;

  /// Value representation shared by all [keyframes] in this track.
  final KeyframeValueType valueType;

  /// Keyframes sorted in ascending order by [KeyframeData.frame].
  final List<KeyframeData> keyframes;
}

/// Timeline event callback fired when an [AnimationClipData] crosses [frame].
@immutable
final class AnimationEventData {
  /// Creates a timeline event callback entry.
  const AnimationEventData({
    required this.frame,
    required this.nameId,
  });

  /// Frame timestamp on the clip's timeline.
  final double frame;

  /// String table index for the event name.
  final int nameId;
}

/// Named timeline animation clip.
@immutable
final class AnimationClipData {
  /// Creates an animation clip.
  const AnimationClipData({
    required this.fps,
    required this.inPoint,
    required this.outPoint,
    required this.tracks,
    this.nameId = kNoResourceId,
    this.compositionIndex = 0,
    this.loopMode = AnimationLoopMode.loop,
    this.speed = 1.0,
    this.events = const <AnimationEventData>[],
  });

  /// Optional string table index for animation name.
  final int nameId;

  /// Target composition index.
  final int compositionIndex;

  /// Frame rate in frames per second.
  final double fps;

  /// Start frame of the clip.
  final double inPoint;

  /// End frame of the clip.
  final double outPoint;

  /// Default loop mode.
  final AnimationLoopMode loopMode;

  /// Default playback speed multiplier.
  final double speed;

  /// Property animation tracks evaluated during playback.
  final List<TrackData> tracks;

  /// Timeline callback events fired when playback crosses their frames
  /// (`Rive KeyFrameCallback`, `tk=171`).
  final List<AnimationEventData> events;

  /// Total duration in frames.
  double get durationFrames => outPoint - inPoint;
}

/// State machine input declaration.
@immutable
final class StateMachineInputData {
  /// Creates a state machine input.
  const StateMachineInputData({
    required this.nameId,
    required this.kind,
    this.defaultBool = false,
    this.defaultNumber = 0.0,
  });

  /// String table index for input name.
  final int nameId;

  /// Input data type.
  final StateMachineInputKind kind;

  /// Default value when [kind] is [StateMachineInputKind.boolean].
  final bool defaultBool;

  /// Default value when [kind] is [StateMachineInputKind.number].
  final double defaultNumber;
}

/// Single condition evaluated on a state machine transition.
@immutable
final class TransitionConditionData {
  /// Creates a transition condition.
  const TransitionConditionData({
    required this.inputIndex,
    required this.op,
    this.boolValue = false,
    this.numberValue = 0.0,
  });

  /// Index into [StateMachineData.inputs].
  final int inputIndex;

  /// Comparison operator (ignored for trigger inputs).
  final ConditionOp op;

  /// Comparison boolean value.
  final bool boolValue;

  /// Comparison numeric value.
  final double numberValue;
}

/// Directed transition between two states in a state machine layer.
@immutable
final class StateTransitionData {
  /// Creates a state transition.
  const StateTransitionData({
    required this.fromStateIndex,
    required this.toStateIndex,
    this.durationSeconds = 0.0,
    this.hasExitTime = false,
    this.exitTimeNormalized = 1.0,
    this.hasCubicEasing = false,
    this.hasElasticEasing = false,
    this.enableEarlyExit = false,
    this.easingX1 = 0.0,
    this.easingY1 = 0.0,
    this.easingX2 = 1.0,
    this.easingY2 = 1.0,
    this.conditions = const <TransitionConditionData>[],
    this.startEventNameIds = const <int>[],
    this.endEventNameIds = const <int>[],
  });

  /// Source state index in the layer's state list.
  final int fromStateIndex;

  /// Destination state index in the layer's state list.
  final int toStateIndex;

  /// Cross-fade blend duration in seconds.
  final double durationSeconds;

  /// Whether the transition waits for the source animation to reach
  /// [exitTimeNormalized].
  final bool hasExitTime;

  /// Normalized `[0.0, 1.0]` exit time threshold.
  final double exitTimeNormalized;

  /// Whether cross-fade blend weight uses cubic Bézier easing.
  final bool hasCubicEasing;

  /// Whether cross-fade blend weight uses Rive `ElasticInterpolator` (`tk=174`).
  /// When true, [easingX1] stores the elastic easing mode (`0=in, 1=out, 2=inOut`),
  /// [easingY1] stores amplitude, and [easingX2] stores period.
  final bool hasElasticEasing;

  /// Whether this transition can be interrupted before its cross-fade finishes
  /// (Rive `StateTransitionFlags::EnableEarlyExit`).
  final bool enableEarlyExit;

  /// Cubic easing control point 1 X.
  final double easingX1;

  /// Cubic easing control point 1 Y.
  final double easingY1;

  /// Cubic easing control point 2 X.
  final double easingX2;

  /// Cubic easing control point 2 Y.
  final double easingY2;

  /// All conditions that must evaluate true (logical AND) to fire.
  final List<TransitionConditionData> conditions;

  /// Optional Rive event name IDs fired when this transition begins
  /// (`Rive StateMachineFireEvent`, `occursValue == 0`).
  final List<int> startEventNameIds;

  /// Optional Rive event name IDs fired when this transition finishes
  /// (`Rive StateMachineFireEvent`, `occursValue == 1`).
  final List<int> endEventNameIds;
}

/// Child entry of a 1D or direct blend state.
@immutable
final class Blend1DChildData {
  /// Creates a blend child.
  const Blend1DChildData({
    required this.animationIndex,
    required this.value,
    this.mixVmPath,
  });

  /// Index into [VectorAnimationData.animations].
  final int animationIndex;

  /// Input threshold value (for `blend1D`), input index (`>= 0`) or static mix
  /// `-(mixPercent + 1)` (for `blendDirect`).
  final double value;

  /// Optional ViewModel `[vmIndex, propIndex, ...]` path driving this child's
  /// mix weight (`Rive BlendAnimationDirect`, `blendSource == 2`).
  final Uint16List? mixVmPath;
}

/// State node inside a state machine layer.
@immutable
final class StateData {
  /// Creates a state node.
  const StateData({
    required this.kind,
    this.nameId = kNoResourceId,
    this.animationIndex = kNoResourceId,
    this.speed = 1.0,
    this.blendInputIndex = kNoResourceId,
    this.blendChildren = const <Blend1DChildData>[],
    this.blendVmPath,
    this.blendAdditive = false,
    this.enterEventNameIds = const <int>[],
    this.exitEventNameIds = const <int>[],
  });

  /// State kind.
  final StateKind kind;

  /// Optional string table index for state name.
  final int nameId;

  /// Animation index when [kind] is [StateKind.animation].
  final int animationIndex;

  /// Playback speed multiplier when [kind] is [StateKind.animation]
  /// (`Rive AnimationState.speed`, `prop 292`; negative values play in reverse).
  final double speed;

  /// Input index driving blend weights when [kind] is [StateKind.blend1D].
  final int blendInputIndex;

  /// Children sorted by threshold value when [kind] is [StateKind.blend1D].
  final List<Blend1DChildData> blendChildren;

  /// Optional ViewModel `[vmIndex, propIndex, ...]` path driving a 1D blend
  /// state (`Rive BlendState1DViewModel`, `tk=528`).
  final Uint16List? blendVmPath;

  /// Whether a [StateKind.blendDirect] state blends additively relative to rest
  /// pose (`Rive LayerState.flags & 1 != 0`).
  final bool blendAdditive;

  /// Optional Rive event name IDs fired when entering this state
  /// (`Rive StateMachineFireEvent`, `occursValue == 0`).
  final List<int> enterEventNameIds;

  /// Optional Rive event name IDs fired when exiting this state
  /// (`Rive StateMachineFireEvent`, `occursValue == 1`).
  final List<int> exitEventNameIds;
}

/// Parallel execution layer within a state machine.
@immutable
final class StateMachineLayerData {
  /// Creates a state machine layer.
  const StateMachineLayerData({
    required this.states,
    required this.transitions,
    this.nameId = kNoResourceId,
  });

  /// Optional string table index for layer name.
  final int nameId;

  /// States belonging to this layer.
  final List<StateData> states;

  /// Transitions connecting [states].
  final List<StateTransitionData> transitions;
}

/// Interactive pointer listener binding a scene-graph node to an input change.
@immutable
final class StateMachineListenerData {
  /// Creates a pointer listener.
  const StateMachineListenerData({
    required this.targetNodeIndex,
    required this.event,
    required this.inputIndex,
    this.boolValue = true,
    this.toggleBool = false,
    this.numberValue = 0.0,
    this.nestedPrecompNodeIndex = kNoResourceId,
    this.fireEventNameId = kNoResourceId,
    this.listenEventNameId = kNoResourceId,
    this.alignTargetNodeIndex = kNoResourceId,
  });

  /// Node index in the composition whose bounds act as the hit target.
  final int targetNodeIndex;

  /// Pointer event triggering this listener.
  final PointerListenerEvent event;

  /// Input index in [StateMachineData.inputs] (or nested child SM inputs when
  /// [nestedPrecompNodeIndex] != [kNoResourceId]) modified on trigger.
  final int inputIndex;

  /// Value assigned if the input is boolean (ignored when [toggleBool] is true).
  final bool boolValue;

  /// Whether firing this listener toggles (`!current`) a boolean input
  /// (`Rive ListenerBoolChange.value == 2`).
  final bool toggleBool;

  /// Value assigned if the input is numeric.
  final double numberValue;

  /// Optional precomp node index in this composition whose nested state machine
  /// owns [inputIndex] (`Rive ListenerInputChange.nestedInputId`, `prop 400`).
  final int nestedPrecompNodeIndex;

  /// Optional string table index of a Rive Event fired by this listener
  /// (`Rive ListenerFireEvent`, `tk=168`).
  final int fireEventNameId;

  /// Optional string table index of a nested child Rive Event listened for on
  /// [targetNodeIndex] (`Rive StateMachineListener`, `listenerType=5`, `prop 399`).
  final int listenEventNameId;

  /// Optional node index in this composition whose position is aligned to the
  /// pointer coordinates (`Rive ListenerAlignTarget`, `tk=126`, `prop 240`).
  final int alignTargetNodeIndex;
}

/// Interactive state machine definition (Rive-compatible and general-purpose).
@immutable
final class StateMachineData {
  /// Creates a state machine.
  const StateMachineData({
    required this.nameId,
    required this.inputs,
    required this.layers,
    this.compositionIndex = 0,
    this.listeners = const <StateMachineListenerData>[],
  });

  /// String table index for the state machine name.
  final int nameId;

  /// Composition driven by this state machine.
  final int compositionIndex;

  /// Declared interactive inputs.
  final List<StateMachineInputData> inputs;

  /// Parallel execution layers.
  final List<StateMachineLayerData> layers;

  /// Interactive pointer listeners.
  final List<StateMachineListenerData> listeners;
}
