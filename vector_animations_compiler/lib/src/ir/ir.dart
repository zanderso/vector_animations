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
        liveFlexNodes = liveFlexNodes ?? <IrLiveFlexNode>[];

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
    for (int ci = 0; ci < compositions.length; ci++) {
      final IrComposition comp = compositions[ci];
      for (int ni = 0; ni < comp.nodes.length; ni++) {
        final IrNode n = comp.nodes[ni];
        for (final int gid in n.geometryIds) {
          if (gid < 0 || gid >= geometries.length) {
            errors.add(
                'comp[$ci].node[$ni].geometryId=$gid out of 0..${geometries.length - 1}');
          }
        }
        for (final int pid in n.paintIds) {
          if (pid < 0 || pid >= paints.length) {
            errors.add(
                'comp[$ci].node[$ni].paintId=$pid out of 0..${paints.length - 1}');
          }
        }
        for (final int eid in n.effectIds) {
          if (eid < 0 || eid >= effects.length) {
            errors.add(
                'comp[$ci].node[$ni].effectId=$eid out of 0..${effects.length - 1}');
          }
        }
        for (final IrMask m in n.masks) {
          if (m.geometryId < 0 || m.geometryId >= geometries.length) {
            errors.add(
                'comp[$ci].node[$ni].mask.geometryId=${m.geometryId} out of 0..${geometries.length - 1}');
          }
        }
        if (n.imageId != null &&
            (n.imageId! < 0 || n.imageId! >= images.length)) {
          errors.add(
              'comp[$ci].node[$ni].imageId=${n.imageId} out of 0..${images.length - 1}');
        }
        if (n.textConfigId != null &&
            (n.textConfigId! < 0 || n.textConfigId! >= textConfigs.length)) {
          errors.add(
              'comp[$ci].node[$ni].textConfigId=${n.textConfigId} out of 0..${textConfigs.length - 1}');
        }
        if (n.precompIndex != null &&
            (n.precompIndex! < 0 || n.precompIndex! >= compositions.length)) {
          errors.add(
              'comp[$ci].node[$ni].precompIndex=${n.precompIndex} out of 0..${compositions.length - 1}');
        }
        if (n.motionPathGeometryId != null &&
            (n.motionPathGeometryId! < 0 ||
                n.motionPathGeometryId! >= geometries.length)) {
          errors.add(
              'comp[$ci].node[$ni].motionPathGeometryId=${n.motionPathGeometryId} out of 0..${geometries.length - 1}');
        }
      }
    }
    for (int pi = 0; pi < paints.length; pi++) {
      final int? sid = paints[pi].shaderId;
      if (sid != null && (sid < 0 || sid >= shaders.length)) {
        errors.add('paint[$pi].shaderId=$sid out of 0..${shaders.length - 1}');
      }
    }
    for (int ti = 0; ti < textConfigs.length; ti++) {
      final IrTextConfig tc = textConfigs[ti];
      if (tc.fillPaintId != null &&
          (tc.fillPaintId! < 0 || tc.fillPaintId! >= paints.length)) {
        errors.add(
            'textConfig[$ti].fillPaintId=${tc.fillPaintId} out of 0..${paints.length - 1}');
      }
      if (tc.strokePaintId != null &&
          (tc.strokePaintId! < 0 || tc.strokePaintId! >= paints.length)) {
        errors.add(
            'textConfig[$ti].strokePaintId=${tc.strokePaintId} out of 0..${paints.length - 1}');
      }
      for (int ri = 0; ri < tc.runs.length; ri++) {
        final IrTextRun r = tc.runs[ri];
        if (r.fillPaintId != null &&
            (r.fillPaintId! < 0 || r.fillPaintId! >= paints.length)) {
          errors.add(
              'textConfig[$ti].run[$ri].fillPaintId=${r.fillPaintId} out of 0..${paints.length - 1}');
        }
        if (r.strokePaintId != null &&
            (r.strokePaintId! < 0 || r.strokePaintId! >= paints.length)) {
          errors.add(
              'textConfig[$ti].run[$ri].strokePaintId=${r.strokePaintId} out of 0..${paints.length - 1}');
        }
        for (int ei = 0; ei < r.extraFillPaintIds.length; ei++) {
          final int epid = r.extraFillPaintIds[ei];
          if (epid < 0 || epid >= paints.length) {
            errors.add(
                'textConfig[$ti].run[$ri].extraFillPaintIds[$ei]=$epid out of 0..${paints.length - 1}');
          }
        }
      }
    }
    for (int ai = 0; ai < animations.length; ai++) {
      final IrAnimation a = animations[ai];
      for (int ki = 0; ki < a.tracks.length; ki++) {
        final IrTrack tr = a.tracks[ki];
        switch (tr.targetKind) {
          case TrackTargetKind.paint:
            if (tr.targetId < 0 || tr.targetId >= paints.length) {
              errors.add(
                  'anim[$ai].track[$ki].paint=${tr.targetId} out of 0..${paints.length - 1}');
            }
          case TrackTargetKind.geometry:
            if (tr.targetId < 0 || tr.targetId >= geometries.length) {
              errors.add(
                  'anim[$ai].track[$ki].geometry=${tr.targetId} out of 0..${geometries.length - 1}');
            }
          case TrackTargetKind.effect:
            if (tr.targetId < 0 || tr.targetId >= effects.length) {
              errors.add(
                  'anim[$ai].track[$ki].effect=${tr.targetId} out of 0..${effects.length - 1}');
            }
          case TrackTargetKind.shader:
            if (tr.targetId < 0 || tr.targetId >= shaders.length) {
              errors.add(
                  'anim[$ai].track[$ki].shader=${tr.targetId} out of 0..${shaders.length - 1}');
            }
          case TrackTargetKind.textRun:
            final int tcId = tr.targetId >> 6;
            if (tcId < 0 || tcId >= textConfigs.length) {
              errors.add(
                  'anim[$ai].track[$ki].textRun tcId=$tcId out of 0..${textConfigs.length - 1}');
            }
          case TrackTargetKind.node:
            if (tr.compositionIndex < 0 ||
                tr.compositionIndex >= compositions.length ||
                tr.targetId < 0 ||
                tr.targetId >= compositions[tr.compositionIndex].nodes.length) {
              errors.add(
                  'anim[$ai].track[$ki].node=${tr.targetId} in comp=${tr.compositionIndex} out of bounds');
            }
          case TrackTargetKind.liveConstraint:
            if (tr.targetId < 0 || tr.targetId >= liveConstraints.length) {
              errors.add(
                  'anim[$ai].track[$ki].liveConstraint=${tr.targetId} out of 0..${liveConstraints.length - 1}');
            }
          case TrackTargetKind.liveFlex:
            if (tr.targetId < 0 || tr.targetId >= liveFlexNodes.length) {
              errors.add(
                  'anim[$ai].track[$ki].liveFlex=${tr.targetId} out of 0..${liveFlexNodes.length - 1}');
            }
          case TrackTargetKind.nestedInput:
          case TrackTargetKind.viewModelProperty:
            break;
        }
      }
    }
    for (int fi = 0; fi < liveFlexNodes.length; fi++) {
      final IrLiveFlexNode lf = liveFlexNodes[fi];
      if (lf.compositionIndex < 0 ||
          lf.compositionIndex >= compositions.length) {
        errors.add(
            'liveFlex[$fi].compositionIndex=${lf.compositionIndex} out of bounds');
      } else {
        if (lf.nodeId < 0 ||
            lf.nodeId >= compositions[lf.compositionIndex].nodes.length) {
          errors.add(
              'liveFlex[$fi].nodeId=${lf.nodeId} out of bounds in comp ${lf.compositionIndex}');
        }
        if (lf.textNodeIndex >= 0 &&
            lf.textNodeIndex >=
                compositions[lf.compositionIndex].nodes.length) {
          errors.add(
              'liveFlex[$fi].textNodeIndex=${lf.textNodeIndex} out of bounds in comp ${lf.compositionIndex}');
        }
      }
      if (lf.parentFlexIndex >= fi || lf.parentFlexIndex < -1) {
        errors.add(
            'liveFlex[$fi].parentFlexIndex=${lf.parentFlexIndex} not topological');
      }
      if (lf.rectGeometryId != kNoResourceId &&
          (lf.rectGeometryId < 0 || lf.rectGeometryId >= geometries.length)) {
        errors.add(
            'liveFlex[$fi].rectGeometryId=${lf.rectGeometryId} out of 0..${geometries.length - 1}');
      }
    }
    for (int di = 0; di < dataBindings.length; di++) {
      final IrDataBind db = dataBindings[di];
      switch (db.targetKind) {
        case DataBindTargetKind.paintColor:
        case DataBindTargetKind.paintOpacity:
        case DataBindTargetKind.strokeThickness:
          if (db.targetId < 0 || db.targetId >= paints.length) {
            errors.add(
                'dataBind[$di].${db.targetKind.name}=${db.targetId} out of 0..${paints.length - 1}');
          }
        case DataBindTargetKind.shaderGradStartX:
        case DataBindTargetKind.shaderGradStartY:
        case DataBindTargetKind.shaderGradEndX:
        case DataBindTargetKind.shaderGradEndY:
        case DataBindTargetKind.gradientStopColor:
        case DataBindTargetKind.gradientStopPos:
          if (db.targetId < 0 || db.targetId >= shaders.length) {
            errors.add(
                'dataBind[$di].${db.targetKind.name}=${db.targetId} out of 0..${shaders.length - 1}');
          }
        case DataBindTargetKind.textRun:
          if (db.targetId < 0 || db.targetId >= textConfigs.length) {
            errors.add(
                'dataBind[$di].textRun=${db.targetId} out of 0..${textConfigs.length - 1}');
          }
        case DataBindTargetKind.trimStart:
        case DataBindTargetKind.trimEnd:
        case DataBindTargetKind.trimOffset:
          if (db.targetId < 0 || db.targetId >= effects.length) {
            errors.add(
                'dataBind[$di].${db.targetKind.name}=${db.targetId} out of 0..${effects.length - 1}');
          }
        case DataBindTargetKind.layoutWidth:
          if (db.targetId < 0 || db.targetId >= geometries.length) {
            errors.add(
                'dataBind[$di].layoutWidth=${db.targetId} out of 0..${geometries.length - 1}');
          }
        default:
          break;
      }
    }
    return errors;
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
