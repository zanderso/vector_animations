// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Common Intermediate Representation (IR) for animated vector graphics.
///
/// All frontends (Animated SVG/SMIL, SVGA 2.0, Lottie, Rive) lower into this
/// mutable, graph-structured IR. Optimization passes transform the IR in-place
/// or functionally before the backend lowers it to `vector_animations_codec`.
library;

import 'dart:typed_data';

import 'package:vector_animations_codec/vector_animations_codec.dart';

import 'view_model_ir.dart';

export 'view_model_ir.dart';

/// Root IR document representing an entire animated vector asset.
final class IrDocument {
  /// Creates a mutable IR document.
  IrDocument({
    required this.width,
    required this.height,
    required this.fps,
    this.inPoint = 0.0,
    this.outPoint = 60.0,
    this.sourceFormat = 'unknown',
    this.defaultCompositionIndex = 0,
    this.defaultAnimationIndex = 0,
    List<IrImageAsset>? images,
    List<IrGeometry>? geometries,
    List<IrShader>? shaders,
    List<IrPaint>? paints,
    List<IrTextConfig>? textConfigs,
    List<IrEffect>? effects,
    List<IrComposition>? compositions,
    List<IrAnimation>? animations,
    List<IrStateMachine>? stateMachines,
    List<IrGeometrySkin>? skins,
    List<IrFontAsset>? fonts,
    List<IrViewModelEnum>? viewModelEnums,
    List<IrViewModelDef>? viewModels,
    List<IrViewModelInstance>? viewModelInstances,
    List<int>? compositionViewModelIds,
    List<IrDataBind>? dataBindings,
    List<IrArtboardList>? artboardLists,
    List<IrVmTransitionCondition>? vmTransitionConditions,
    List<IrVmListenerAction>? vmListenerActions,
    List<IrNestedStateMachine>? nestedStateMachines,
    List<IrFollowPath>? followPaths,
    List<IrLiveConstraint>? liveConstraints,
    List<IrLiveFlexNode>? liveFlexNodes,
    List<IrAudioAsset>? audioAssets,
    List<IrAudioCue>? audioCues,
  })  : images = images ?? <IrImageAsset>[],
        geometries = geometries ?? <IrGeometry>[],
        shaders = shaders ?? <IrShader>[],
        paints = paints ?? <IrPaint>[],
        textConfigs = textConfigs ?? <IrTextConfig>[],
        effects = effects ?? <IrEffect>[],
        compositions = compositions ?? <IrComposition>[],
        animations = animations ?? <IrAnimation>[],
        stateMachines = stateMachines ?? <IrStateMachine>[],
        skins = skins ?? <IrGeometrySkin>[],
        fonts = fonts ?? <IrFontAsset>[],
        viewModelEnums = viewModelEnums ?? <IrViewModelEnum>[],
        viewModels = viewModels ?? <IrViewModelDef>[],
        viewModelInstances = viewModelInstances ?? <IrViewModelInstance>[],
        compositionViewModelIds = compositionViewModelIds ?? <int>[],
        dataBindings = dataBindings ?? <IrDataBind>[],
        artboardLists = artboardLists ?? <IrArtboardList>[],
        vmTransitionConditions =
            vmTransitionConditions ?? <IrVmTransitionCondition>[],
        vmListenerActions = vmListenerActions ?? <IrVmListenerAction>[],
        nestedStateMachines = nestedStateMachines ?? <IrNestedStateMachine>[],
        followPaths = followPaths ?? <IrFollowPath>[],
        liveConstraints = liveConstraints ?? <IrLiveConstraint>[],
        liveFlexNodes = liveFlexNodes ?? <IrLiveFlexNode>[],
        audioAssets = audioAssets ?? <IrAudioAsset>[],
        audioCues = audioCues ?? <IrAudioCue>[];

  /// Logical canvas width.
  double width;

  /// Logical canvas height.
  double height;

  /// Default frame rate in frames per second.
  double fps;

  /// Default starting frame.
  double inPoint;

  /// Default ending frame.
  double outPoint;

  /// Diagnostic tag identifying the input format (`svg`, `svga`, `lottie`,
  /// `rive`).
  String sourceFormat;

  /// Default composition index.
  int defaultCompositionIndex;

  /// Default animation index.
  int defaultAnimationIndex;

  /// Embedded raster images.
  final List<IrImageAsset> images;

  /// Vector geometries (paths, parametric shapes, morph paths).
  final List<IrGeometry> geometries;

  /// Gradient and custom GLSL shaders.
  final List<IrShader> shaders;

  /// Fill and stroke paints.
  final List<IrPaint> paints;

  /// Text configuration table.
  final List<IrTextConfig> textConfigs;

  /// Layer and shape effects.
  final List<IrEffect> effects;

  /// Compositions / artboards.
  final List<IrComposition> compositions;

  /// Timeline animation clips.
  final List<IrAnimation> animations;

  /// Interactive state machines.
  final List<IrStateMachine> stateMachines;

  /// Runtime 2D skeletal skin bindings per geometry.
  final List<IrGeometrySkin> skins;

  /// Embedded TrueType/OpenType font assets.
  final List<IrFontAsset> fonts;

  /// Declared ViewModel enums.
  final List<IrViewModelEnum> viewModelEnums;

  /// Declared ViewModel definitions.
  final List<IrViewModelDef> viewModels;

  /// Pre-authored ViewModel instances.
  final List<IrViewModelInstance> viewModelInstances;

  /// Per-composition default ViewModel index (`kNoResourceId` if unbound).
  final List<int> compositionViewModelIds;

  /// Live ViewModel -> scene data bindings.
  final List<IrDataBind> dataBindings;

  /// Dynamic artboard lists (`Rive ArtboardList`).
  final List<IrArtboardList> artboardLists;

  /// ViewModel state machine transition conditions.
  final List<IrVmTransitionCondition> vmTransitionConditions;

  /// ViewModel pointer/event actions.
  final List<IrVmListenerAction> vmListenerActions;

  /// Live nested state machines on precomp nodes.
  final List<IrNestedStateMachine> nestedStateMachines;

  /// Live runtime FollowPathConstraints on constrained nodes.
  final List<IrFollowPath> followPaths;

  /// Live runtime IK, Distance, and JoystickHandle constraints.
  final List<IrLiveConstraint> liveConstraints;

  /// Live runtime Flexbox layout nodes for multi-layer or dynamic wrapping
  /// `LayoutComponent` subtrees.
  final List<IrLiveFlexNode> liveFlexNodes;

  /// Embedded or externally-referenced audio clip assets.
  final List<IrAudioAsset> audioAssets;

  /// Timed and event-bound audio playback cues referencing [audioAssets].
  final List<IrAudioCue> audioCues;

  /// Encoding flags requested by optimization passes.
  int codecFlags = CodecFlags.none;

  /// Formats a human-readable textual dump of this IR document.
  String dump() {
    final StringBuffer sb = StringBuffer()
      ..writeln(
        'IrDocument(format=$sourceFormat, size=${width}x$height, '
        'fps=$fps, range=[$inPoint..$outPoint], flags=0x${codecFlags.toRadixString(16)})',
      )
      ..writeln(
        '  Resources: images=${images.length}, fonts=${fonts.length}, '
        'audio=${audioAssets.length} (cues=${audioCues.length}), '
        'geometries=${geometries.length}, shaders=${shaders.length}, '
        'paints=${paints.length}, text=${textConfigs.length}, '
        'effects=${effects.length}, skins=${skins.length}',
      );
    if (viewModels.isNotEmpty ||
        dataBindings.isNotEmpty ||
        artboardLists.isNotEmpty ||
        nestedStateMachines.isNotEmpty ||
        followPaths.isNotEmpty ||
        liveConstraints.isNotEmpty) {
      sb.writeln(
        '  RuntimeExtras: viewModels=${viewModels.length} '
        '(instances=${viewModelInstances.length}, enums=${viewModelEnums.length}), '
        'dataBindings=${dataBindings.length}, artboardLists=${artboardLists.length}, '
        'vmConds=${vmTransitionConditions.length}, vmActions=${vmListenerActions.length}, '
        'nestedSMs=${nestedStateMachines.length}, followPaths=${followPaths.length}, '
        'liveConstraints=${liveConstraints.length}',
      );
    }

    for (int ci = 0; ci < compositions.length; ci++) {
      final IrComposition comp = compositions[ci];
      sb.writeln(
        '  Composition[$ci] "${comp.name ?? 'root'}" '
        '(${comp.width}x${comp.height}, nodes=${comp.nodes.length}):',
      );
      for (final IrNode node in comp.nodes) {
        sb.writeln(
          '    Node[${node.id}] ${node.kind.name} parent=${node.parentId} '
          'name="${node.name ?? ''}" op=${node.opacity.toStringAsFixed(2)} '
          'static=${node.isStaticSubtree} geoms=${node.geometryIds} '
          'paints=${node.paintIds} fx=${node.effectIds}',
        );
      }
    }

    for (int ai = 0; ai < animations.length; ai++) {
      final IrAnimation anim = animations[ai];
      sb.writeln(
        '  Animation[$ai] "${anim.name ?? 'default'}" '
        'fps=${anim.fps} range=[${anim.inPoint}..${anim.outPoint}] '
        'loop=${anim.loopMode.name} tracks=${anim.tracks.length}:',
      );
      for (final IrTrack t in anim.tracks) {
        sb.writeln(
          '    Track ${t.targetKind.name}[${t.targetId}].${t.property.name} '
          '(${t.valueType.name}, ${t.keyframes.length} kfs)',
        );
      }
    }

    for (int si = 0; si < stateMachines.length; si++) {
      final IrStateMachine sm = stateMachines[si];
      sb.writeln(
        '  StateMachine[$si] "${sm.name}" inputs=${sm.inputs.length} '
        'layers=${sm.layers.length} listeners=${sm.listeners.length}',
      );
    }

    return sb.toString();
  }

  /// Validates that all internal resource indices across nodes, paints,
  /// text configs/runs (including `extraFillPaintIds`), animation tracks,
  /// and data bindings are in bounds. Returns a list of violation descriptions
  /// (empty when valid).
  List<String> validateReferences() {
    final List<String> errors = <String>[];
    _validateCompositionNodes(errors);
    for (int pi = 0; pi < paints.length; pi++) {
      _checkIndex(
          errors, paints[pi].shaderId, shaders.length, 'paint[$pi].shaderId');
    }
    _validateTextConfigs(errors);
    _validateAnimationTracks(errors);
    _validateLiveFlexNodes(errors);
    _validateDataBindings(errors);
    _validateAudioCues(errors);
    return errors;
  }

  void _validateCompositionNodes(List<String> errors) {
    for (int ci = 0; ci < compositions.length; ci++) {
      final List<IrNode> nodes = compositions[ci].nodes;
      for (int ni = 0; ni < nodes.length; ni++) {
        _validateNodeReferences(errors, nodes[ni], 'comp[$ci].node[$ni]');
      }
    }
  }

  void _validateNodeReferences(List<String> errors, IrNode n, String prefix) {
    for (final int gid in n.geometryIds) {
      _checkIndex(errors, gid, geometries.length, '$prefix.geometryId');
    }
    for (final int pid in n.paintIds) {
      _checkIndex(errors, pid, paints.length, '$prefix.paintId');
    }
    for (final int eid in n.effectIds) {
      _checkIndex(errors, eid, effects.length, '$prefix.effectId');
    }
    for (final IrMask m in n.masks) {
      _checkIndex(
          errors, m.geometryId, geometries.length, '$prefix.mask.geometryId');
    }
    _checkIndex(errors, n.imageId, images.length, '$prefix.imageId');
    _checkIndex(
        errors, n.textConfigId, textConfigs.length, '$prefix.textConfigId');
    _checkIndex(
        errors, n.precompIndex, compositions.length, '$prefix.precompIndex');
    _checkIndex(errors, n.motionPathGeometryId, geometries.length,
        '$prefix.motionPathGeometryId');
  }

  void _validateTextConfigs(List<String> errors) {
    for (int ti = 0; ti < textConfigs.length; ti++) {
      final IrTextConfig tc = textConfigs[ti];
      _checkIndex(
          errors, tc.fillPaintId, paints.length, 'textConfig[$ti].fillPaintId');
      _checkIndex(errors, tc.strokePaintId, paints.length,
          'textConfig[$ti].strokePaintId');
      for (int ri = 0; ri < tc.runs.length; ri++) {
        final IrTextRun r = tc.runs[ri];
        _checkIndex(errors, r.fillPaintId, paints.length,
            'textConfig[$ti].run[$ri].fillPaintId');
        _checkIndex(errors, r.strokePaintId, paints.length,
            'textConfig[$ti].run[$ri].strokePaintId');
        for (int ei = 0; ei < r.extraFillPaintIds.length; ei++) {
          _checkIndex(errors, r.extraFillPaintIds[ei], paints.length,
              'textConfig[$ti].run[$ri].extraFillPaintIds[$ei]');
        }
      }
    }
  }

  void _validateAnimationTracks(List<String> errors) {
    for (int ai = 0; ai < animations.length; ai++) {
      final List<IrTrack> tracks = animations[ai].tracks;
      for (int ki = 0; ki < tracks.length; ki++) {
        final IrTrack tr = tracks[ki];
        final String prefix = 'anim[$ai].track[$ki]';
        switch (tr.targetKind) {
          case TrackTargetKind.paint:
            _checkIndex(errors, tr.targetId, paints.length, '$prefix.paint');
          case TrackTargetKind.geometry:
            _checkIndex(
                errors, tr.targetId, geometries.length, '$prefix.geometry');
          case TrackTargetKind.effect:
            _checkIndex(errors, tr.targetId, effects.length, '$prefix.effect');
          case TrackTargetKind.shader:
            _checkIndex(errors, tr.targetId, shaders.length, '$prefix.shader');
          case TrackTargetKind.textRun:
            _checkIndex(errors, tr.targetId >> 6, textConfigs.length,
                '$prefix.textRun tcId');
          case TrackTargetKind.node:
            if (tr.compositionIndex < 0 ||
                tr.compositionIndex >= compositions.length ||
                tr.targetId < 0 ||
                tr.targetId >= compositions[tr.compositionIndex].nodes.length) {
              errors.add(
                '$prefix.node=${tr.targetId} in comp=${tr.compositionIndex} '
                'out of bounds',
              );
            }
          case TrackTargetKind.liveConstraint:
            _checkIndex(errors, tr.targetId, liveConstraints.length,
                '$prefix.liveConstraint');
          case TrackTargetKind.liveFlex:
            _checkIndex(
                errors, tr.targetId, liveFlexNodes.length, '$prefix.liveFlex');
          case TrackTargetKind.nestedInput:
          case TrackTargetKind.viewModelProperty:
            break;
        }
      }
    }
  }

  void _validateLiveFlexNodes(List<String> errors) {
    for (int fi = 0; fi < liveFlexNodes.length; fi++) {
      final IrLiveFlexNode lf = liveFlexNodes[fi];
      if (lf.parentFlexIndex >= fi || lf.parentFlexIndex < -1) {
        errors.add(
            'liveFlex[$fi].parentFlexIndex=${lf.parentFlexIndex} not topological');
      }
      if (lf.rectGeometryId != kNoResourceId) {
        _checkIndex(errors, lf.rectGeometryId, geometries.length,
            'liveFlex[$fi].rectGeometryId');
      }
      if (lf.compositionIndex < 0 ||
          lf.compositionIndex >= compositions.length) {
        errors.add(
            'liveFlex[$fi].compositionIndex=${lf.compositionIndex} out of bounds');
        continue;
      }
      final int nodeCount = compositions[lf.compositionIndex].nodes.length;
      if (lf.nodeId < 0 || lf.nodeId >= nodeCount) {
        errors.add(
            'liveFlex[$fi].nodeId=${lf.nodeId} out of bounds in comp ${lf.compositionIndex}');
      }
      if (lf.textNodeIndex >= nodeCount) {
        errors.add(
            'liveFlex[$fi].textNodeIndex=${lf.textNodeIndex} out of bounds in comp ${lf.compositionIndex}');
      }
    }
  }

  void _validateDataBindings(List<String> errors) {
    for (int di = 0; di < dataBindings.length; di++) {
      final IrDataBind db = dataBindings[di];
      final String label = 'dataBind[$di].${db.targetKind.name}';
      switch (db.targetKind) {
        case DataBindTargetKind.paintColor:
        case DataBindTargetKind.paintOpacity:
        case DataBindTargetKind.strokeThickness:
          _checkIndex(errors, db.targetId, paints.length, label);
        case DataBindTargetKind.shaderGradStartX:
        case DataBindTargetKind.shaderGradStartY:
        case DataBindTargetKind.shaderGradEndX:
        case DataBindTargetKind.shaderGradEndY:
        case DataBindTargetKind.gradientStopColor:
        case DataBindTargetKind.gradientStopPos:
          _checkIndex(errors, db.targetId, shaders.length, label);
        case DataBindTargetKind.textRun:
          _checkIndex(errors, db.targetId, textConfigs.length, label);
        case DataBindTargetKind.trimStart:
        case DataBindTargetKind.trimEnd:
        case DataBindTargetKind.trimOffset:
          _checkIndex(errors, db.targetId, effects.length, label);
        case DataBindTargetKind.layoutWidth:
          _checkIndex(errors, db.targetId, geometries.length, label);
        default:
          break;
      }
    }
  }

  void _validateAudioCues(List<String> errors) {
    for (int ci = 0; ci < audioCues.length; ci++) {
      final IrAudioCue cue = audioCues[ci];
      _checkIndex(
          errors, cue.assetId, audioAssets.length, 'audioCue[$ci].assetId');
      _checkIndex(
        errors,
        cue.compositionIndex,
        compositions.length,
        'audioCue[$ci].compositionIndex',
      );
      _checkIndex(
        errors,
        cue.animationIndex,
        animations.length,
        'audioCue[$ci].animationIndex',
      );
    }
  }
}

void _checkIndex(List<String> errors, int? id, int length, String label) {
  if (id != null && (id < 0 || id >= length)) {
    errors.add('$label=$id out of 0..${length - 1}');
  }
}

/// Embedded raster image resource in IR.
final class IrImageAsset {
  /// Creates an IR image asset.
  IrImageAsset({
    required this.format,
    required this.width,
    required this.height,
    required this.bytes,
    this.name,
  });

  /// Encoded image format.
  CodecImageFormat format;

  /// Pixel width.
  int width;

  /// Pixel height.
  int height;

  /// Raw or compressed image bytes.
  Uint8List bytes;

  /// Optional asset name.
  String? name;
}

/// Embedded TrueType/OpenType font resource in IR.
final class IrFontAsset {
  /// Creates an IR font asset.
  IrFontAsset({
    required this.name,
    required this.bytes,
  });

  /// Registered font family name.
  String name;

  /// Raw TrueType/OpenType font binary bytes.
  Uint8List bytes;
}

/// Embedded or externally-referenced audio asset resource in IR.
final class IrAudioAsset {
  /// Creates an IR audio asset.
  IrAudioAsset({
    required this.format,
    this.bytes,
    this.name,
    this.durationMs = 0,
  });

  /// Encoded audio container/codec format.
  CodecAudioFormat format;

  /// Raw encoded audio container bytes, or `null` for external references.
  Uint8List? bytes;

  /// Optional asset name or external key.
  String? name;

  /// Optional total duration hint in milliseconds (`0` if unknown).
  int durationMs;
}

/// Timed or event-bound audio playback cue in IR.
final class IrAudioCue {
  /// Creates an IR audio cue.
  IrAudioCue({
    required this.assetId,
    required this.kind,
    this.compositionIndex = 0,
    this.animationIndex,
    this.eventName,
    this.startFrame = 0.0,
    this.endFrame = 0.0,
    this.clipOffsetMs = 0,
    this.volume = 1.0,
    this.loop = false,
  });

  /// Index into [IrDocument.audioAssets].
  int assetId;

  /// Synchronization mode (`oneShot` or `ranged`).
  AudioCueKind kind;

  /// Composition index owning this cue.
  int compositionIndex;

  /// Optional animation clip index in [IrDocument.animations] (`null` = any
  /// clip/state machine in [compositionIndex]).
  int? animationIndex;

  /// Optional event name triggering this [AudioCueKind.oneShot] cue.
  String? eventName;

  /// Timeline start frame (trigger frame for frame-bound one-shots, or span
  /// start for ranged cues).
  double startFrame;

  /// Exclusive timeline end frame for [AudioCueKind.ranged] cues.
  double endFrame;

  /// Seek offset into the audio clip in milliseconds at [startFrame].
  int clipOffsetMs;

  /// Linear playback volume multiplier in `[0.0, 1.0]`.
  double volume;

  /// Whether the clip loops while active.
  bool loop;
}

/// Detects [CodecAudioFormat] from magic header bytes with optional filename
/// or MIME-type [nameHint] fallback.
CodecAudioFormat probeAudioFormat(Uint8List bytes, {String? nameHint}) {
  final CodecAudioFormat? fromMagic = _probeAudioMagic(bytes);
  if (fromMagic != null) return fromMagic;
  if (nameHint == null || nameHint.isEmpty) return CodecAudioFormat.unknown;
  return _probeAudioNameHint(nameHint.toLowerCase());
}

CodecAudioFormat? _probeAudioMagic(Uint8List b) {
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x41 &&
      b[10] == 0x56 &&
      b[11] == 0x45) {
    return CodecAudioFormat.wav;
  }
  if (b.length >= 4 &&
      b[0] == 0x66 &&
      b[1] == 0x4C &&
      b[2] == 0x61 &&
      b[3] == 0x43) {
    return CodecAudioFormat.flac;
  }
  if (b.length >= 4 &&
      b[0] == 0x4F &&
      b[1] == 0x67 &&
      b[2] == 0x67 &&
      b[3] == 0x53) {
    return CodecAudioFormat.ogg;
  }
  if (b.length >= 8 &&
      b[4] == 0x66 &&
      b[5] == 0x74 &&
      b[6] == 0x79 &&
      b[7] == 0x70) {
    return CodecAudioFormat.m4a;
  }
  if ((b.length >= 3 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) ||
      (b.length >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0)) {
    return CodecAudioFormat.mp3;
  }
  return null;
}

CodecAudioFormat _probeAudioNameHint(String lower) {
  if (lower.contains('audio/mpeg') || lower.endsWith('.mp3')) {
    return CodecAudioFormat.mp3;
  }
  if (lower.contains('audio/wav') ||
      lower.contains('audio/x-wav') ||
      lower.endsWith('.wav')) {
    return CodecAudioFormat.wav;
  }
  if (lower.contains('audio/ogg') ||
      lower.endsWith('.ogg') ||
      lower.endsWith('.oga') ||
      lower.endsWith('.opus')) {
    return CodecAudioFormat.ogg;
  }
  if (lower.contains('audio/flac') || lower.endsWith('.flac')) {
    return CodecAudioFormat.flac;
  }
  if (lower.contains('audio/mp4') ||
      lower.contains('audio/aac') ||
      lower.endsWith('.m4a') ||
      lower.endsWith('.aac') ||
      lower.endsWith('.mp4')) {
    return CodecAudioFormat.m4a;
  }
  return CodecAudioFormat.unknown;
}

/// Vector geometry resource in IR.
final class IrGeometry {
  /// Creates an IR geometry.
  IrGeometry({
    required this.kind,
    this.fillRule = PathFillRule.nonZero,
    List<int>? verbs,
    List<double>? coordinates,
    List<double>? params,
    List<int>? indices,
  })  : verbs = verbs ?? <int>[],
        coordinates = coordinates ?? <double>[],
        params = params ?? <double>[],
        indices = indices ?? <int>[];

  /// Geometry kind.
  GeometryKind kind;

  /// Winding fill rule.
  PathFillRule fillRule;

  /// Path command verbs (`PathVerb.*`).
  List<int> verbs;

  /// Flat coordinate list matching [verbs], or `[x0, y0, ...]` mesh vertices.
  List<double> coordinates;

  /// Parametric shape parameters, or `[u0, v0, ...]` UV mesh coordinates.
  List<double> params;

  /// Triangle indices (`3 * triCount`) for [GeometryKind.uvMesh].
  List<int> indices;
}

/// Gradient or custom GLSL shader resource in IR.
final class IrShader {
  /// Creates an IR shader.
  IrShader({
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
    List<int>? colors,
    List<double>? stops,
    this.transform,
    this.customShaderName,
    List<double>? customUniforms,
  })  : colors = colors ?? <int>[],
        stops = stops ?? <double>[],
        customUniforms = customUniforms ?? <double>[];

  /// Shader kind.
  ShaderKind kind;

  /// Edge tile mode.
  CodecTileMode tileMode;

  /// Start or center X.
  double startX;

  /// Start or center Y.
  double startY;

  /// End X or sweep startAngle.
  double endX;

  /// End Y or sweep endAngle.
  double endY;

  /// Radial gradient radius.
  double radius;

  /// Optional radial focal X.
  double? focalX;

  /// Optional radial focal Y.
  double? focalY;

  /// Radial focal radius.
  double focalRadius;

  /// ARGB32 stop colors.
  List<int> colors;

  /// Normalized stop offsets.
  List<double> stops;

  /// Optional 6-element 2D affine transform.
  List<double>? transform;

  /// Asset name for `ShaderKind.customGlsl`.
  String? customShaderName;

  /// Uniform floats for `ShaderKind.customGlsl`.
  List<double> customUniforms;
}

/// Fill or stroke paint resource in IR.
final class IrPaint {
  /// Creates an IR paint.
  IrPaint({
    required this.style,
    required this.color,
    this.opacity = 1.0,
    this.blendMode = CodecBlendMode.srcOver,
    this.shaderId,
    this.strokeWidth = 1.0,
    this.strokeCap = CodecStrokeCap.butt,
    this.strokeJoin = CodecStrokeJoin.miter,
    this.miterLimit = 4.0,
    this.dashArray,
    this.dashOffset = 0.0,
  });

  /// Fill or stroke style.
  CodecPaintStyle style;

  /// ARGB32 base color.
  int color;

  /// Opacity multiplier in `[0.0, 1.0]`.
  double opacity;

  /// Compositing blend mode.
  CodecBlendMode blendMode;

  /// Optional index into [IrDocument.shaders].
  int? shaderId;

  /// Stroke width.
  double strokeWidth;

  /// Stroke cap.
  CodecStrokeCap strokeCap;

  /// Stroke join.
  CodecStrokeJoin strokeJoin;

  /// Miter limit.
  double miterLimit;

  /// Optional dash pattern `[dash, gap, ...]`.
  List<double>? dashArray;

  /// Initial dash offset.
  double dashOffset;
}

/// Styled text run inside an [IrTextConfig].
final class IrTextRun {
  /// Creates an IR styled text run.
  IrTextRun({
    required this.text,
    this.fontFamily,
    this.fontSize = 16.0,
    this.fontWeight = 400,
    this.italic = false,
    this.letterSpacing = 0.0,
    this.fillPaintId,
    this.strokePaintId,
    this.blurSigma = 0.0,
    this.strokeFirst = false,
    List<int>? extraFillPaintIds,
    List<double>? extraFillBlurSigmas,
  })  : extraFillPaintIds = extraFillPaintIds ?? <int>[],
        extraFillBlurSigmas = extraFillBlurSigmas ?? <double>[];

  /// Run string content.
  String text;

  /// Optional font family name.
  String? fontFamily;

  /// Font size in logical pixels.
  double fontSize;

  /// Font weight (`100..900`).
  int fontWeight;

  /// Whether italic style is enabled.
  bool italic;

  /// Extra tracking / letter spacing.
  double letterSpacing;

  /// Optional fill paint index.
  int? fillPaintId;

  /// Optional stroke paint index.
  int? strokePaintId;

  /// Optional Gaussian blur sigma (e.g. Rive feathered text fill).
  double blurSigma;

  /// Whether stroke is painted behind fill (`SVG paint-order: stroke`).
  bool strokeFirst;

  /// Additional stacked fill paint IDs for multi-fill Rive `TextStyle`s.
  final List<int> extraFillPaintIds;

  /// Per-extra-fill Gaussian blur sigmas aligned with [extraFillPaintIds].
  final List<double> extraFillBlurSigmas;
}

/// Text configuration resource in IR.
final class IrTextConfig {
  /// Creates an IR text configuration.
  IrTextConfig({
    required this.text,
    this.fontFamily,
    this.fontSize = 16.0,
    this.fontWeight = 400,
    this.italic = false,
    this.letterSpacing = 0.0,
    this.lineHeight = 1.2,
    this.textAlign = 0,
    this.fillPaintId,
    this.strokePaintId,
    this.boxWidth = 0.0,
    this.boxHeight = 0.0,
    this.verticalAlign = 0,
    this.baselineMode = 0,
    this.overflow = 0,
    this.strokeFirst = false,
    List<IrTextRun>? runs,
  }) : runs = runs ?? <IrTextRun>[];

  /// Rendered string content.
  String text;

  /// Optional font family name.
  String? fontFamily;

  /// Font size in logical pixels.
  double fontSize;

  /// Font weight (`100..900`).
  int fontWeight;

  /// Whether italic style is enabled.
  bool italic;

  /// Letter spacing.
  double letterSpacing;

  /// Line height multiplier.
  double lineHeight;

  /// Alignment (`0` left, `1` center, `2` right).
  int textAlign;

  /// Optional fill paint index.
  int? fillPaintId;

  /// Optional stroke paint index.
  int? strokePaintId;

  /// Optional box-text wrap width (`<= 0` = unconstrained point text).
  double boxWidth;

  /// Optional box-text height (`<= 0` = unconstrained).
  double boxHeight;

  /// Text overflow behavior (`0` = visible, `1` = hidden, `2` = clipped, `3` = ellipsis).
  int overflow;

  /// Vertical alignment inside [boxHeight] (`0` = top, `1` = middle, `2` = bottom).
  int verticalAlign;

  /// Vertical baseline mode (`0` = Lottie `-fontSize`, `1` = Rive top-origin).
  int baselineMode;

  /// Whether stroke is painted behind fill (`SVG paint-order: stroke`).
  bool strokeFirst;

  /// Optional ordered styled runs for multi-style text.
  List<IrTextRun> runs;
}

/// Layer or shape modifier effect in IR.
final class IrEffect {
  /// Creates an IR effect.
  IrEffect({
    required this.kind,
    List<double>? params,
    List<int>? intParams,
  })  : params = params ?? <double>[],
        intParams = intParams ?? <int>[];

  /// Effect category.
  EffectKind kind;

  /// Floating-point parameters.
  List<double> params;

  /// Integer/color/enum parameters.
  List<int> intParams;
}

/// Mutable 2D transform in IR.
final class IrTransform {
  /// Creates an IR transform.
  IrTransform({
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

  /// Anchor X.
  double anchorX;

  /// Anchor Y.
  double anchorY;

  /// Translation X.
  double posX;

  /// Translation Y.
  double posY;

  /// Scale X.
  double scaleX;

  /// Scale Y.
  double scaleY;

  /// Rotation in radians.
  double rotation;

  /// Skew in radians.
  double skew;

  /// Skew axis in radians.
  double skewAxis;

  /// Optional explicit 6-element affine matrix `[a, b, c, d, tx, ty]`.
  List<double>? affineMatrix;

  /// Whether this transform equals the identity transform.
  bool get isIdentity =>
      affineMatrix == null &&
      anchorX.abs() < 1e-6 &&
      anchorY.abs() < 1e-6 &&
      posX.abs() < 1e-6 &&
      posY.abs() < 1e-6 &&
      (scaleX - 1.0).abs() < 1e-6 &&
      (scaleY - 1.0).abs() < 1e-6 &&
      rotation.abs() < 1e-6 &&
      skew.abs() < 1e-6 &&
      skewAxis.abs() < 1e-6;

  /// Creates a shallow copy of this transform.
  IrTransform clone() => IrTransform(
        anchorX: anchorX,
        anchorY: anchorY,
        posX: posX,
        posY: posY,
        scaleX: scaleX,
        scaleY: scaleY,
        rotation: rotation,
        skew: skew,
        skewAxis: skewAxis,
        affineMatrix:
            affineMatrix == null ? null : List<double>.of(affineMatrix!),
      );
}

/// Mask attachment in IR.
final class IrMask {
  /// Creates an IR mask.
  IrMask({
    required this.geometryId,
    required this.mode,
    this.inverted = false,
    this.opacity = 1.0,
  });

  /// Referenced geometry ID.
  int geometryId;

  /// Boolean combination mode.
  MaskMode mode;

  /// Whether the mask is inverted.
  bool inverted;

  /// Mask opacity.
  double opacity;
}

/// Scene-graph node in IR.
final class IrNode {
  /// Creates an IR node.
  IrNode({
    required this.id,
    required this.kind,
    this.parentId = -1,
    this.name,
    this.inFrame = 0.0,
    this.outFrame = double.infinity,
    this.visible = true,
    this.opacity = 1.0,
    this.blendMode = CodecBlendMode.srcOver,
    IrTransform? transform,
    this.matteMode = MatteMode.none,
    this.matteSourceNodeId = -1,
    this.isMatteSource = false,
    List<IrMask>? masks,
    List<int>? effectIds,
    this.isStaticSubtree = false,
    List<int>? geometryIds,
    List<int>? paintIds,
    this.imageId,
    this.imageWidth = 0.0,
    this.imageHeight = 0.0,
    this.textConfigId,
    this.precompIndex,
    this.precompStartTime = 0.0,
    this.precompAnimationIndex,
    this.boneLength = 0.0,
    this.motionPathGeometryId,
    this.motionAutoOrient = false,
    this.soloActiveChild = 0,
    this.skinBinding,
  })  : transform = transform ?? IrTransform(),
        masks = masks ?? <IrMask>[],
        effectIds = effectIds ?? <int>[],
        geometryIds = geometryIds ?? <int>[],
        paintIds = paintIds ?? <int>[];

  /// Stable node ID within its [IrComposition].
  int id;

  /// Node kind.
  NodeKind kind;

  /// Parent node ID (`-1` if top-level).
  int parentId;

  /// Optional human-readable name.
  String? name;

  /// First active frame.
  double inFrame;

  /// Last active frame (`infinity` if always active).
  double outFrame;

  /// Visibility flag.
  bool visible;

  /// Local opacity in `[0.0, 1.0]`.
  double opacity;

  /// Blend mode.
  CodecBlendMode blendMode;

  /// Local transform.
  IrTransform transform;

  /// Matte mode.
  MatteMode matteMode;

  /// Matte source node ID (`-1` if none).
  int matteSourceNodeId;

  /// Whether this node is only drawn as a matte source.
  bool isMatteSource;

  /// Attached vector masks.
  final List<IrMask> masks;

  /// Attached effect IDs.
  final List<int> effectIds;

  /// Static subtree analysis flag set by the optimizer.
  bool isStaticSubtree;

  /// Geometry IDs (shape nodes).
  final List<int> geometryIds;

  /// Paint IDs in draw order (shape nodes).
  final List<int> paintIds;

  /// Image ID (image nodes).
  int? imageId;

  /// Logical image width.
  double imageWidth;

  /// Logical image height.
  double imageHeight;

  /// Text config ID (text nodes).
  int? textConfigId;

  /// Referenced composition index (precomp nodes).
  int? precompIndex;

  /// Precomp start time offset.
  double precompStartTime;

  /// Optional target clip index in `doc.animations` for a remapped precomp
  /// (`Rive NestedRemapAnimation.animationId`).
  int? precompAnimationIndex;

  /// Bone length (bone nodes).
  double boneLength;

  /// Optional motion path geometry ID.
  int? motionPathGeometryId;

  /// Whether motion path auto-orients rotation.
  bool motionAutoOrient;

  /// Initial active child index for solo nodes.
  int soloActiveChild;

  /// Optional skeletal skinning binding.
  SkinBindingData? skinBinding;
}

/// Composition or artboard in IR.
final class IrComposition {
  /// Creates an IR composition.
  IrComposition({
    required this.width,
    required this.height,
    this.name,
    this.clipToBounds = true,
    List<IrNode>? nodes,
  }) : nodes = nodes ?? <IrNode>[];

  /// Optional composition/artboard name.
  String? name;

  /// Logical width.
  double width;

  /// Logical height.
  double height;

  /// Whether rendering clips to `(0, 0, width, height)`. Defaults to `true`.
  bool clipToBounds;

  /// Nodes in pre-order draw order.
  final List<IrNode> nodes;
}

/// Single keyframe in IR.
final class IrKeyframe {
  /// Creates an IR keyframe.
  IrKeyframe({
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
    this.stringValue,
    this.floatListValue,
    this.spatialOutX = 0.0,
    this.spatialOutY = 0.0,
    this.spatialInX = 0.0,
    this.spatialInY = 0.0,
    this.hasSpatialTangents = false,
  });

  /// Frame timestamp.
  double frame;

  /// Value representation type.
  KeyframeValueType valueType;

  /// Interpolation mode.
  InterpolationMode interpolation;

  /// Cubic easing X1.
  double easingX1;

  /// Cubic easing Y1.
  double easingY1;

  /// Cubic easing X2.
  double easingX2;

  /// Cubic easing Y2.
  double easingY2;

  /// Scalar value.
  double scalarValue;

  /// Vec2 X value.
  double vec2X;

  /// Vec2 Y value.
  double vec2Y;

  /// ARGB32 color value.
  int colorValue;

  /// Boolean value.
  bool boolValue;

  /// Integer value.
  int intValue;

  /// Optional string value (interned into string table on emit for `intVal`).
  String? stringValue;

  /// Variable-length float list value.
  List<double>? floatListValue;

  /// Spatial out-tangent X.
  double spatialOutX;

  /// Spatial out-tangent Y.
  double spatialOutY;

  /// Spatial in-tangent X.
  double spatialInX;

  /// Spatial in-tangent Y.
  double spatialInY;

  /// Whether spatial tangents are active.
  bool hasSpatialTangents;
}

/// Single animated property track in IR.
final class IrTrack {
  /// Creates an IR track.
  IrTrack({
    required this.targetKind,
    required this.targetId,
    required this.property,
    required this.valueType,
    this.compositionIndex = 0,
    List<IrKeyframe>? keyframes,
  }) : keyframes = keyframes ?? <IrKeyframe>[];

  /// Target entity category.
  TrackTargetKind targetKind;

  /// Target composition index (for node targets).
  int compositionIndex;

  /// Target entity ID.
  int targetId;

  /// Animated property.
  AnimatedProperty property;

  /// Value type shared by all keyframes.
  KeyframeValueType valueType;

  /// Sorted keyframes.
  final List<IrKeyframe> keyframes;
}

/// Timeline event callback in IR (`Rive KeyFrameCallback`, `tk=171`).
final class IrAnimationEvent {
  /// Creates an IR animation event.
  IrAnimationEvent({required this.frame, required this.name});

  /// Frame timestamp on the clip timeline.
  double frame;

  /// Event name.
  String name;
}

/// Named timeline animation in IR.
final class IrAnimation {
  /// Creates an IR animation clip.
  IrAnimation({
    required this.fps,
    required this.inPoint,
    required this.outPoint,
    this.name,
    this.compositionIndex = 0,
    this.loopMode = AnimationLoopMode.loop,
    this.speed = 1.0,
    List<IrTrack>? tracks,
    List<IrAnimationEvent>? events,
  })  : tracks = tracks ?? <IrTrack>[],
        events = events ?? <IrAnimationEvent>[];

  /// Optional clip name.
  String? name;

  /// Target composition index.
  int compositionIndex;

  /// Frame rate in FPS.
  double fps;

  /// Start frame.
  double inPoint;

  /// End frame.
  double outPoint;

  /// Loop behavior.
  AnimationLoopMode loopMode;

  /// Speed multiplier.
  double speed;

  /// Property animation tracks.
  final List<IrTrack> tracks;

  /// Timeline callback events.
  final List<IrAnimationEvent> events;
}

/// State machine input declaration in IR.
final class IrStateMachineInput {
  /// Creates an IR state machine input.
  IrStateMachineInput({
    required this.name,
    required this.kind,
    this.defaultBool = false,
    this.defaultNumber = 0.0,
  });

  /// Input name.
  String name;

  /// Input kind.
  StateMachineInputKind kind;

  /// Default boolean value.
  bool defaultBool;

  /// Default number value.
  double defaultNumber;
}

/// State machine transition condition in IR.
final class IrTransitionCondition {
  /// Creates an IR transition condition.
  IrTransitionCondition({
    required this.inputIndex,
    required this.op,
    this.boolValue = false,
    this.numberValue = 0.0,
  });

  /// Input index.
  int inputIndex;

  /// Comparison operator.
  ConditionOp op;

  /// Target boolean value.
  bool boolValue;

  /// Target number value.
  double numberValue;
}

/// State machine transition in IR.
final class IrStateTransition {
  /// Creates an IR state transition.
  IrStateTransition({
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
    List<IrTransitionCondition>? conditions,
    List<String>? startEvents,
    List<String>? endEvents,
  })  : conditions = conditions ?? <IrTransitionCondition>[],
        startEvents = startEvents ?? <String>[],
        endEvents = endEvents ?? <String>[];

  /// Source state index.
  int fromStateIndex;

  /// Destination state index.
  int toStateIndex;

  /// Cross-fade duration in seconds.
  double durationSeconds;

  /// Whether exit time gating is enabled.
  bool hasExitTime;

  /// Normalized exit time threshold.
  double exitTimeNormalized;

  /// Whether cross-fade blend weight uses cubic Bézier easing.
  bool hasCubicEasing;

  /// Whether cross-fade blend weight uses Rive `ElasticInterpolator` (`tk=174`).
  bool hasElasticEasing;

  /// Whether this transition can be interrupted before its cross-fade finishes.
  bool enableEarlyExit;

  /// Cubic easing control point 1 X.
  double easingX1;

  /// Cubic easing control point 1 Y.
  double easingY1;

  /// Cubic easing control point 2 X.
  double easingX2;

  /// Cubic easing control point 2 Y.
  double easingY2;

  /// Logical-AND transition conditions.
  final List<IrTransitionCondition> conditions;

  /// Rive event names fired when this transition begins (`occursValue == 0`).
  final List<String> startEvents;

  /// Rive event names fired when this transition finishes (`occursValue == 1`).
  final List<String> endEvents;
}

/// 1D or direct blend state child in IR.
final class IrBlend1DChild {
  /// Creates a blend child.
  IrBlend1DChild({
    required this.animationIndex,
    required this.value,
    this.mixVmPath,
  });

  /// Animation index.
  int animationIndex;

  /// Input threshold value (or input index / static mix for `blendDirect`).
  double value;

  /// Optional ViewModel `[vmIndex, propIndex, ...]` path driving mix weight
  /// (`Rive BlendAnimationDirect`, `blendSource == 2`).
  List<int>? mixVmPath;
}

/// State node in an IR state machine layer.
final class IrState {
  /// Creates an IR state.
  IrState({
    required this.kind,
    this.name,
    this.animationIndex,
    this.speed = 1.0,
    this.blendInputIndex,
    this.blendVmPath,
    this.blendAdditive = false,
    List<IrBlend1DChild>? blendChildren,
    List<String>? enterEvents,
    List<String>? exitEvents,
  })  : blendChildren = blendChildren ?? <IrBlend1DChild>[],
        enterEvents = enterEvents ?? <String>[],
        exitEvents = exitEvents ?? <String>[];

  /// State kind.
  StateKind kind;

  /// Optional state name.
  String? name;

  /// Referenced animation index.
  int? animationIndex;

  /// Playback speed multiplier for `StateKind.animation` (`prop 292`).
  double speed;

  /// Driving input index for blend1D.
  int? blendInputIndex;

  /// Optional ViewModel `[vmIndex, propIndex, ...]` path for `BlendState1DViewModel`.
  List<int>? blendVmPath;

  /// Whether a `blendDirect` state blends additively (`LayerState.flags & 1 != 0`).
  bool blendAdditive;

  /// Children for blend1D / blendDirect.
  final List<IrBlend1DChild> blendChildren;

  /// Rive event names fired on state enter (`occursValue == 0`).
  final List<String> enterEvents;

  /// Rive event names fired on state exit (`occursValue == 1`).
  final List<String> exitEvents;
}

/// Parallel state machine layer in IR.
final class IrStateMachineLayer {
  /// Creates an IR state machine layer.
  IrStateMachineLayer({
    this.name,
    List<IrState>? states,
    List<IrStateTransition>? transitions,
  })  : states = states ?? <IrState>[],
        transitions = transitions ?? <IrStateTransition>[];

  /// Optional layer name.
  String? name;

  /// States in this layer.
  final List<IrState> states;

  /// Transitions connecting states.
  final List<IrStateTransition> transitions;
}

/// Pointer listener in an IR state machine.
final class IrStateMachineListener {
  /// Creates an IR state machine listener.
  IrStateMachineListener({
    required this.targetNodeId,
    required this.event,
    required this.inputIndex,
    this.boolValue = true,
    this.toggleBool = false,
    this.numberValue = 0.0,
    this.nestedPrecompNodeId,
    this.fireEventName,
    this.listenEventName,
    this.alignTargetNodeId,
  });

  /// Hit-test node ID.
  int targetNodeId;

  /// Pointer event type.
  PointerListenerEvent event;

  /// Target input index.
  int inputIndex;

  /// Value to assign for boolean inputs.
  bool boolValue;

  /// Whether to toggle (`!current`) a boolean input.
  bool toggleBool;

  /// Value to assign for numeric inputs.
  double numberValue;

  /// Optional precomp node ID hosting the target nested state machine input.
  int? nestedPrecompNodeId;

  /// Optional Rive event name fired by this listener (`tk=168`).
  String? fireEventName;

  /// Optional nested Rive event name listened for on `targetNodeId` (`225=5`).
  String? listenEventName;

  /// Optional node ID aligned to pointer coordinates (`tk=126`).
  int? alignTargetNodeId;
}

/// Interactive state machine in IR.
final class IrStateMachine {
  /// Creates an IR state machine.
  IrStateMachine({
    required this.name,
    this.compositionIndex = 0,
    List<IrStateMachineInput>? inputs,
    List<IrStateMachineLayer>? layers,
    List<IrStateMachineListener>? listeners,
  })  : inputs = inputs ?? <IrStateMachineInput>[],
        layers = layers ?? <IrStateMachineLayer>[],
        listeners = listeners ?? <IrStateMachineListener>[];

  /// State machine name.
  String name;

  /// Target composition index.
  int compositionIndex;

  /// Declared inputs.
  final List<IrStateMachineInput> inputs;

  /// Execution layers.
  final List<IrStateMachineLayer> layers;

  /// Interactive pointer listeners.
  final List<IrStateMachineListener> listeners;
}

/// Mutable IR representation of a per-geometry 2D skeletal LBS binding.
final class IrGeometrySkin {
  /// Creates an [IrGeometrySkin].
  IrGeometrySkin({
    required this.compositionIndex,
    required this.shapeNodeIndex,
    required this.geometryId,
    required this.tendonBoneNodeIndices,
    required this.tendonInvBindMatrices,
    required this.baseCoords,
    required this.packedBoneIndices,
    required this.packedWeights,
  });

  /// Owning composition index.
  int compositionIndex;

  /// Owning shape/image node ID in `compositions[compositionIndex].nodes`.
  int shapeNodeIndex;

  /// Target geometry ID in `doc.geometries`.
  int geometryId;

  /// Bone node IDs (length `B`; `kNoResourceId` for identity skin root).
  final List<int> tendonBoneNodeIndices;

  /// Pre-multiplied `invBind * skinMat` 2D affine matrices (length `B * 6`).
  final List<double> tendonInvBindMatrices;

  /// Un-skinned local base coordinates (length `P * 2`).
  final List<double> baseCoords;

  /// Packed 4×`uint8` tendon indices per point (length `P`).
  final List<int> packedBoneIndices;

  /// Packed 4×`uint8` weights (`0..255`) per point (length `P`).
  final List<int> packedWeights;
}

/// Mutable IR representation of a live runtime Flexbox layout node.
final class IrLiveFlexNode {
  /// Creates an [IrLiveFlexNode].
  IrLiveFlexNode({
    required this.compositionIndex,
    required this.nodeId,
    this.parentFlexIndex = -1,
    this.rectGeometryId = kNoResourceId,
    this.direction = 2,
    this.wrap = 0,
    this.hAlign = 0,
    this.vAlign = 0,
    this.justifyMode = 0,
    this.widthScaleType = 0,
    this.heightScaleType = 0,
    this.widthUnit = 1,
    this.heightUnit = 1,
    this.alignSelf = 0,
    this.isAbsolute = false,
    this.clipToBounds = false,
    this.baseWidth = 0.0,
    this.baseHeight = 0.0,
    this.maxWidth = 0.0,
    this.maxHeight = 0.0,
    this.padLeft = 0.0,
    this.padRight = 0.0,
    this.padTop = 0.0,
    this.padBottom = 0.0,
    this.marginLeft = 0.0,
    this.marginRight = 0.0,
    this.marginTop = 0.0,
    this.marginBottom = 0.0,
    this.gapH = 0.0,
    this.gapV = 0.0,
    this.flexGrow = 0.0,
    this.flexShrink = 0.0,
    this.textNodeIndex = -1,
    this.posEdgeUnits = 0,
    this.posLeft = 0.0,
    this.posRight = 0.0,
    this.posTop = 0.0,
    this.posBottom = 0.0,
  });

  /// Owning composition index.
  int compositionIndex;

  /// Target scene-graph node ID in `compositions[compositionIndex].nodes`.
  int nodeId;

  /// Parent index in `doc.liveFlexNodes`, or `-1` for a root flex container.
  int parentFlexIndex;

  /// Optional `GeometryKind.rect` ID resized to match solved `(w, h)`.
  int rectGeometryId;

  /// Flex direction (`0=col`, `1=colRev`, `2=row`, `3=rowRev`).
  int direction;

  /// Flex wrap (`0=noWrap`, `1=wrap`, `2=wrapReverse`).
  int wrap;

  /// Horizontal alignment (`0=start`, `1=center`, `2=end`).
  int hAlign;

  /// Vertical alignment (`0=start`, `1=center`, `2=end`).
  int vAlign;

  /// Justify distribution mode (`0=normal`, `1=spaceBetween`, `2=spaceAround`, `3=spaceEvenly`).
  int justifyMode;

  /// Width scale type (`0=fixed`, `1=fill`, `2=hug`).
  int widthScaleType;

  /// Height scale type (`0=fixed`, `1=fill`, `2=hug`).
  int heightScaleType;

  /// Width unit (`1=points`, `2=percent`).
  int widthUnit;

  /// Height unit (`1=points`, `2=percent`).
  int heightUnit;

  /// Cross-axis self alignment override (`0=auto`, `1=start`, `2=center`, `3=end`, `4=stretch`).
  int alignSelf;

  /// Whether this child uses absolute positioning.
  bool isAbsolute;

  /// Whether this node clips children to its resolved box.
  bool clipToBounds;

  /// Base fixed or measured intrinsic width.
  double baseWidth;

  /// Base fixed or measured intrinsic height.
  double baseHeight;

  /// Optional positive maximum width clamp (`0` = unclamped).
  double maxWidth;

  /// Optional positive maximum height clamp (`0` = unclamped).
  double maxHeight;

  /// Left padding in pixels.
  double padLeft;

  /// Right padding in pixels.
  double padRight;

  /// Top padding in pixels.
  double padTop;

  /// Bottom padding in pixels.
  double padBottom;

  /// Left margin in pixels.
  double marginLeft;

  /// Right margin in pixels.
  double marginRight;

  /// Top margin in pixels.
  double marginTop;

  /// Bottom margin in pixels.
  double marginBottom;

  /// Horizontal gap in pixels.
  double gapH;

  /// Vertical gap in pixels.
  double gapV;

  /// Flex grow factor.
  double flexGrow;

  /// Flex shrink factor.
  double flexShrink;

  /// Optional child `NodeKind.text` index in `compositions[compositionIndex]`,
  /// or `-1`.
  int textNodeIndex;

  /// Packed 2-bit Yoga edge units for `isAbsolute` positioning.
  int posEdgeUnits;

  /// Absolute left inset.
  double posLeft;

  /// Absolute right inset.
  double posRight;

  /// Absolute top inset.
  double posTop;

  /// Absolute bottom inset.
  double posBottom;
}
