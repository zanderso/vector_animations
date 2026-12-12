// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Rive binary format (`.riv` v7+) compiler frontend and spec-compliant binary
/// writer for test fixtures.
///
/// Decodes the `"RIVE"` header, Table of Contents (ToC) backing-type table,
/// LEB128 varuint object stream, artboards (including background fills and
/// origin framing), shapes, parametric/vertex paths (including `StraightVertex`
/// corner fillets), fills/strokes/gradients, trim paths, world-space clipping
/// shapes, `DrawRules`/`DrawTarget` z-ordering, `Solo` nodes, skeletal bones,
/// linear animations (`KeyedObject`, `KeyedProperty`, `KeyFrameDouble`,
/// `KeyFrameColor`, `KeyFrameBool`, `KeyFrameId`, `CubicEaseInterpolator`,
/// `CubicInterpolator`), and interactive State Machines.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';

/// Standard Rive v7 Core Object type keys (`rive-runtime`).
abstract final class RiveTypeKey {
  /// Root artboard (`1`).
  static const int artboard = 1;

  /// Transform group node (`2`).
  static const int node = 2;

  /// Vector shape container (`3`).
  static const int shape = 3;

  /// Parametric ellipse (`4`).
  static const int ellipse = 4;

  /// Straight path vertex (`5`).
  static const int straightVertex = 5;

  /// Cubic detached Bezier vertex (`6`).
  static const int cubicDetachedVertex = 6;

  /// Parametric rectangle (`7`).
  static const int rectangle = 7;

  /// Parametric triangle (`8`).
  static const int triangle = 8;

  /// Points-based vector path (`16`).
  static const int pointsPath = 16;

  /// Radial gradient paint (`17`).
  static const int radialGradient = 17;

  /// Solid color paint (`18`).
  static const int solidColor = 18;

  /// Gradient stop (`19`).
  static const int gradientStop = 19;

  /// Shape fill (`20`).
  static const int fill = 20;

  /// Linear gradient paint (`22`).
  static const int linearGradient = 22;

  /// Backboard container (`23`).
  static const int backboard = 23;

  /// Shape stroke (`24`).
  static const int stroke = 24;

  /// Animation keyed object (`25`).
  static const int keyedObject = 25;

  /// Animation keyed property (`26`).
  static const int keyedProperty = 26;

  /// Legacy cubic ease interpolator (`28`).
  static const int cubicInterpolator = 28;

  /// Keyframe targeting a double property (`30`).
  static const int keyFrameDouble = 30;

  /// Timeline linear animation (`31`).
  static const int linearAnimation = 31;

  /// Cubic asymmetric Bezier vertex (`34`).
  static const int cubicAsymmetricVertex = 34;

  /// Cubic mirrored Bezier vertex (`35`).
  static const int cubicMirroredVertex = 35;

  /// Keyframe targeting an ARGB32 color property (`37`).
  static const int keyFrameColor = 37;

  /// Skeletal bone (`40`).
  static const int bone = 40;

  /// Skeletal root bone (`41`).
  static const int rootBone = 41;

  /// Clipping shape (`42`).
  static const int clippingShape = 42;

  /// Trim path effect (`47`).
  static const int trimPath = 47;

  /// Draw target for custom draw order (`48`).
  static const int drawTarget = 48;

  /// Draw rules container (`49`).
  static const int drawRules = 49;

  /// Keyframe targeting an object ID property (`50`).
  static const int keyFrameId = 50;

  /// Parametric polygon (`51`).
  static const int polygon = 51;

  /// Parametric star (`52`).
  static const int star = 52;

  /// Interactive state machine (`53`).
  static const int stateMachine = 53;

  /// State machine numeric input (`56`).
  static const int stateMachineNumber = 56;

  /// State machine layer (`57`).
  static const int stateMachineLayer = 57;

  /// State machine trigger input (`58`).
  static const int stateMachineTrigger = 58;

  /// State machine boolean input (`59`).
  static const int stateMachineBool = 59;

  /// Animation state (`61`).
  static const int animationState = 61;

  /// Any-state (`62`).
  static const int anyState = 62;

  /// Entry state (`63`).
  static const int entryState = 63;

  /// Exit state (`64`).
  static const int exitState = 64;

  /// State transition (`65`).
  static const int stateTransition = 65;

  /// Blend state transition (`78`).
  static const int blendStateTransition = 78;

  /// Transition condition (`67`).
  static const int transitionCondition = 67;

  /// Transition trigger condition (`68`).
  static const int transitionTriggerCondition = 68;

  /// Transition value condition base (`69`).
  static const int transitionValueCondition = 69;

  /// Transition number condition (`70`).
  static const int transitionNumberCondition = 70;

  /// Transition bool condition (`71`).
  static const int transitionBoolCondition = 71;

  /// 1D blend animation child (`75`).
  static const int blendAnimation1D = 75;

  /// 1D blend state (`76`).
  static const int blendState1D = 76;

  /// ViewModel-bound 1D blend state (`528`).
  static const int blendState1DViewModel = 528;

  /// Boolean keyframe (`84`).
  static const int keyFrameBool = 84;

  /// Cubic value interpolator (`138`).
  static const int cubicValueInterpolator = 138;

  /// Modern cubic interpolator (`139`).
  static const int cubicInterpolatorV2 = 139;

  /// Solo exclusive-child node (`147`).
  static const int solo = 147;

  /// Skin deformer attached to a `PointsPath` or `Mesh` (`43`).
  static const int skin = 43;

  /// Bone tendon binding inside a `Skin` (`44`).
  static const int tendon = 44;

  /// Vertex bone weight (`45`).
  static const int weight = 45;

  /// Cubic vertex in/out handle bone weights (`46`).
  static const int cubicWeight = 46;

  /// Direct blend state (`73`).
  static const int blendStateDirect = 73;

  /// Direct blend animation child (`77`).
  static const int blendAnimationDirect = 77;

  /// 2-bone analytic IK constraint (`81`).
  static const int ikConstraint = 81;

  /// Distance constraint (`82`).
  static const int distanceConstraint = 82;

  /// Transform constraint (`83`).
  static const int transformConstraint = 83;

  /// Translation constraint (`87`).
  static const int translationConstraint = 87;

  /// Scale constraint (`88`).
  static const int scaleConstraint = 88;

  /// Rotation constraint (`89`).
  static const int rotationConstraint = 89;

  /// Nested artboard instance (`92`).
  static const int nestedArtboard = 92;

  /// Nested state machine child (`95`).
  static const int nestedStateMachine = 95;

  /// Nested simple timeline animation (`96`).
  static const int nestedSimpleAnimation = 96;

  /// Nested time-remapped animation (`98`).
  static const int nestedRemapAnimation = 98;

  /// Raster image drawable (`100`).
  static const int image = 100;

  /// Embedded image asset declaration (`105`).
  static const int imageAsset = 105;

  /// Embedded asset binary contents (`106`).
  static const int fileAssetContents = 106;

  /// Deformable UV mesh vertex (`108`).
  static const int meshVertex = 108;

  /// Deformable UV triangle mesh (`109`).
  static const int mesh = 109;

  /// Deformable UV contour mesh vertex (`111`).
  static const int contourMeshVertex = 111;

  /// Font file asset declaration (`141`).
  static const int fontAsset = 141;

  /// Audio file asset declaration (`406`).
  static const int audioAsset = 406;

  /// Responsive Yoga Flexbox layout container (`409`).
  static const int layoutComponent = 409;

  /// Flexbox layout style attached to a LayoutComponent or Artboard (`420`).
  static const int layoutComponentStyle = 420;

  /// Nested artboard leaf instance (`451`).
  static const int nestedArtboardLeaf = 451;

  /// NestedArtboard positioned/fitted inside a LayoutComponent (`452`).
  static const int nestedArtboardLayout = 452;

  /// Embedded Rive Luau script file asset (`529`).
  static const int scriptAsset = 529;

  /// Scripted transform/drawable node container (`603`).
  static const int scriptedNode = 603;

  /// Data-Binding ViewModel transition condition (`482`).
  static const int viewModelTransitionCondition = 482;

  /// Rive vector Text drawable (`134`).
  static const int text = 134;

  /// Rive TextValueRun string span (`135`).
  static const int textValueRun = 135;

  /// Rive TextStyle formatting container (`137`).
  static const int textStyle = 137;

  /// KeyFrameString (`142`).
  static const int keyFrameString = 142;

  /// TextStyleAxis variable font axis (`144`).
  static const int textStyleAxis = 144;

  /// Rive 9-slice group container (`508`).
  static const int nSlicer = 508;

  /// 2D joystick timeline mixer (`148`).
  static const int joystick = 148;

  /// Follow-path constraint (`165`).
  static const int followPathConstraint = 165;

  /// Elastic keyframe interpolator (`174`).
  static const int elasticInterpolator = 174;

  /// Rive v7+ feather blur effect (`533`).
  static const int feather = 533;

  /// StateMachine pointer/event listener (`114`).
  static const int stateMachineListener = 114;

  /// Listener trigger input change action (`115`).
  static const int listenerTriggerChange = 115;

  /// Listener boolean input change action (`117`).
  static const int listenerBoolChange = 117;

  /// Listener numeric input change action (`118`).
  static const int listenerNumberChange = 118;

  /// Listener align target to pointer position action (`126`).
  static const int listenerAlignTarget = 126;

  /// Rive named Event (`128`).
  static const int event = 128;

  /// TextModifierRange (`158`).
  static const int textModifierRange = 158;

  /// TextModifierGroup (`159`).
  static const int textModifierGroup = 159;

  /// TextVariationModifier (`163`).
  ///
  /// Reserved schema constant: per-glyph variable-font shaping is currently
  /// out-of-scope (see `ROUGH_EDGES.md` §2.3).
  static const int textVariationModifier = 163;

  /// Event callback keyframe (`171`).
  static const int keyFrameCallback = 171;

  /// Unsigned integer keyframe (`450`, e.g., LayoutComponentStyle enums).
  static const int keyFrameUint = 450;

  /// ViewModelInstanceListItem (`427`).
  static const int viewModelInstanceListItem = 427;

  /// Listener ViewModel string change action (`471`).
  static const int listenerVmStringChange = 471;

  /// Listener ViewModel boolean change action (`472`).
  static const int listenerVmBoolChange = 472;

  /// Listener ViewModel number change action (`473`).
  static const int listenerVmNumberChange = 473;

  /// Listener ViewModel enum change action (`474`).
  static const int listenerVmEnumChange = 474;

  /// Listener ViewModel color change action (`475`).
  static const int listenerVmColorChange = 475;

  /// Listener ViewModel trigger action (`503`).
  static const int listenerVmTriggerChange = 503;

  /// Dynamic artboard list (`559`).
  static const int artboardList = 559;

  /// DataBindContext (`447`).
  static const int dataBindContext = 447;

  /// Nested trigger input (`122`).
  static const int nestedTrigger = 122;

  /// NestedNumber input (`124`).
  static const int nestedNumber = 124;

  /// NestedBool input (`123`).
  static const int nestedBool = 123;

  /// Listener fire event action (`168`).
  static const int listenerFireEvent = 168;

  /// StateMachine fire event action (`169`).
  static const int stateMachineFireEvent = 169;

  /// CustomPropertyNumber (`127`, often used with target-to-source DataBindings).
  static const int customPropertyNumber = 127;
}

/// Standard Rive v7 Core Property keys (`rive-runtime`).
abstract final class RivePropKey {
  /// Component name (`string`, key `4`).
  static const int name = 4;

  /// Component parentId (`uint`, key `5`).
  static const int parentId = 5;

  /// Artboard/LayoutComponent width (`float`, key `7`).
  static const int width = 7;

  /// Artboard/LayoutComponent height (`float`, key `8`).
  static const int height = 8;

  /// Artboard originX (`float`, key `11`).
  static const int artboardOriginX = 11;

  /// Artboard originY (`float`, key `12`).
  static const int artboardOriginY = 12;

  /// Node/TransformComponent X (`float`, key `13`).
  static const int x = 13;

  /// Node/TransformComponent Y (`float`, key `14`).
  static const int y = 14;

  /// TransformComponent rotation in radians (`float`, key `15`).
  static const int rotation = 15;

  /// TransformComponent scaleX (`float`, key `16`).
  static const int scaleX = 16;

  /// TransformComponent scaleY (`float`, key `17`).
  static const int scaleY = 17;

  /// WorldTransformComponent opacity (`float`, key `18`).
  static const int opacity = 18;

  /// ParametricPath width (`float`, key `20`).
  static const int paramWidth = 20;

  /// ParametricPath height (`float`, key `21`).
  static const int paramHeight = 21;

  /// Drawable blendModeValue (`uint`, key `23`).
  static const int blendModeValue = 23;

  /// Vertex X (`float`, key `24`).
  static const int vertexX = 24;

  /// Vertex Y (`float`, key `25`).
  static const int vertexY = 25;

  /// StraightVertex corner radius (`float`, key `26`).
  static const int vertexRadius = 26;

  /// Rectangle cornerRadiusTL (`float`, key `31`).
  static const int cornerRadius = 31;

  /// PointsPath isClosed (`bool/uint`, key `32`).
  static const int isClosed = 32;

  /// LinearGradient startY (`float`, key `33`).
  static const int gradStartY = 33;

  /// LinearGradient endX (`float`, key `34`).
  static const int gradEndX = 34;

  /// LinearGradient endY (`float`, key `35`).
  static const int gradEndY = 35;

  /// SolidColor colorValue (`color`, key `37`).
  static const int colorValue = 37;

  /// GradientStop colorValue (`color`, key `38`).
  static const int stopColor = 38;

  /// GradientStop position (`float`, key `39`).
  static const int stopPosition = 39;

  /// Fill fillRule (`uint`, key `40`).
  static const int fillRule = 40;

  /// ShapePaint isVisible (`bool/uint`, key `41`).
  static const int paintIsVisible = 41;

  /// LinearGradient startX (`float`, key `42`).
  static const int gradStartX = 42;

  /// LinearGradient/RadialGradient opacity (`float`, key `46`).
  static const int paintOpacity = 46;

  /// Stroke thickness (`float`, key `47`).
  static const int thickness = 47;

  /// Stroke cap (`uint`, key `48`).
  static const int strokeCap = 48;

  /// Stroke join (`uint`, key `49`).
  static const int strokeJoin = 49;

  /// Stroke transformAffectsStroke (`uint`/bool, key `50`, default `1`).
  static const int transformAffectsStroke = 50;

  /// KeyedObject objectId (`uint`, key `51`).
  static const int keyedObjectId = 51;

  /// KeyedProperty propertyKey (`uint`, key `53`).
  static const int keyedPropertyKey = 53;

  /// Animation name (`string`, key `55`).
  static const int animName = 55;

  /// LinearAnimation fps (`uint`, key `56`).
  static const int animFps = 56;

  /// LinearAnimation duration (`uint`, key `57`).
  static const int animDuration = 57;

  /// LinearAnimation speed (`float`, key `58`).
  static const int animSpeed = 58;

  /// LinearAnimation loopValue (`uint`, key `59`).
  static const int animLoop = 59;

  /// LinearAnimation workStart (`uint`, key `60`).
  static const int animWorkStart = 60;

  /// LinearAnimation workEnd (`uint`, key `61`).
  static const int animWorkEnd = 61;

  /// LinearAnimation enableWorkArea (`bool/uint`, key `62`).
  static const int animEnableWorkArea = 62;

  /// CubicInterpolator x1 (`float`, key `63`).
  static const int interpX1 = 63;

  /// CubicInterpolator y1 (`float`, key `64`).
  static const int interpY1 = 64;

  /// CubicInterpolator x2 (`float`, key `65`).
  static const int interpX2 = 65;

  /// CubicInterpolator y2 (`float`, key `66`).
  static const int interpY2 = 66;

  /// KeyFrame frame (`uint`, key `67`).
  static const int kfFrame = 67;

  /// InterpolatingKeyFrame interpolationType (`uint`, key `68`).
  static const int kfInterpolationType = 68;

  /// InterpolatingKeyFrame interpolatorId (`uint`, key `69`).
  static const int kfInterpolatorId = 69;

  /// KeyFrameDouble value (`float`, key `70`).
  static const int kfDoubleValue = 70;

  /// CubicAsymmetricVertex rotation (`float`, key `79`).
  static const int asymRotation = 79;

  /// CubicAsymmetricVertex inDistance (`float`, key `80`).
  static const int asymInDistance = 80;

  /// CubicAsymmetricVertex outDistance (`float`, key `81`).
  static const int asymOutDistance = 81;

  /// CubicMirroredVertex rotation (`float`, key `82`).
  static const int mirrorRotation = 82;

  /// CubicMirroredVertex distance (`float`, key `83`).
  static const int mirrorDistance = 83;

  /// CubicDetachedVertex inRotation (`float`, key `84`).
  static const int inRotation = 84;

  /// CubicDetachedVertex inDistance (`float`, key `85`).
  static const int inDistance = 85;

  /// CubicDetachedVertex outRotation (`float`, key `86`).
  static const int outRotation = 86;

  /// CubicDetachedVertex outDistance (`float`, key `87`).
  static const int outDistance = 87;

  /// KeyFrameColor value (`color`, key `88`).
  static const int kfColorValue = 88;

  /// Bone length (`float`, key `89`).
  static const int boneLength = 89;

  /// Tendon boneId (`uint`, key `95`).
  static const int tendonBoneId = 95;

  /// Tendon inverse-bind matrix `xx` (`float`, key `96`).
  static const int tendonXx = 96;

  /// Tendon inverse-bind matrix `yx` (`float`, key `97`).
  static const int tendonYx = 97;

  /// Tendon inverse-bind matrix `xy` (`float`, key `98`).
  static const int tendonXy = 98;

  /// Tendon inverse-bind matrix `yy` (`float`, key `99`).
  static const int tendonYy = 99;

  /// Tendon inverse-bind matrix `tx` (`float`, key `100`).
  static const int tendonTx = 100;

  /// Tendon inverse-bind matrix `ty` (`float`, key `101`).
  static const int tendonTy = 101;

  /// Weight packed values (`uint`, key `102`).
  static const int weightValues = 102;

  /// Weight packed bone indices (`uint`, key `103`).
  static const int weightIndices = 103;

  /// Skin bind matrix `xx` (`float`, key `104`).
  static const int skinXx = 104;

  /// Skin bind matrix `yx` (`float`, key `105`).
  static const int skinYx = 105;

  /// Skin bind matrix `xy` (`float`, key `106`).
  static const int skinXy = 106;

  /// Skin bind matrix `yy` (`float`, key `107`).
  static const int skinYy = 107;

  /// Skin bind matrix `tx` (`float`, key `108`).
  static const int skinTx = 108;

  /// Skin bind matrix `ty` (`float`, key `109`).
  static const int skinTy = 109;

  /// CubicWeight packed in-handle values (`uint`, key `110`).
  static const int cubicWeightInValues = 110;

  /// CubicWeight packed in-handle indices (`uint`, key `111`).
  static const int cubicWeightInIndices = 111;

  /// CubicWeight packed out-handle values (`uint`, key `112`).
  static const int cubicWeightOutValues = 112;

  /// CubicWeight packed out-handle indices (`uint`, key `113`).
  static const int cubicWeightOutIndices = 113;

  /// BlendAnimationDirect inputId (`uint`, key `168`).
  static const int blendDirectInputId = 168;

  /// BlendAnimationDirect mixValue (`float`, key `297`).
  static const int blendDirectMixValue = 297;

  /// BlendAnimationDirect blendSource (`uint`, key `298`).
  static const int blendDirectSource = 298;

  /// Constraint strength (`float`, key `172`).
  static const int constraintStrength = 172;

  /// Constraint targetId (`uint`, key `173`).
  static const int constraintTargetId = 173;

  /// IKConstraint invertDirection (`uint`, key `174`).
  static const int ikInvertDirection = 174;

  /// IKConstraint parentBoneCount (`uint`, key `175`).
  static const int ikParentBoneCount = 175;

  /// DistanceConstraint distance (`float`, key `177`).
  static const int distanceConstraintDist = 177;

  /// DistanceConstraint mode (`uint`, key `178`).
  static const int distanceConstraintMode = 178;

  /// TransformSpaceConstraint sourceSpaceValue (`uint`, key `179`, 0=world, 1=local).
  static const int constraintSourceSpace = 179;

  /// TransformSpaceConstraint destSpaceValue (`uint`, key `180`, 0=world, 1=local).
  static const int constraintDestSpace = 180;

  /// TransformConstraint originX (`float`, key `372`).
  static const int constraintOriginX = 372;

  /// TransformConstraint originY (`float`, key `373`).
  static const int constraintOriginY = 373;

  /// StateMachineFireAction occursValue (`uint`, key `376`: 0=atStart/enter, 1=atEnd/exit).
  static const int fireActionOccurs = 376;

  /// StateMachineFireEvent eventId (`uint`, key `392`).
  static const int stateMachineFireEventId = 392;

  /// LayerState flags (`uint`, key `536`: bit 0 = additive blending on BlendStateDirect).
  static const int layerStateFlags = 536;

  /// TransformComponentConstraint copyFactor (`float`, key `182`, default `1.0`).
  static const int constraintCopyFactor = 182;

  /// TransformComponentConstraint minValue (`float`, key `183`).
  static const int constraintMinValue = 183;

  /// TransformComponentConstraint maxValue (`float`, key `184`).
  static const int constraintMaxValue = 184;

  /// TransformComponentConstraintY copyFactorY (`float`, key `185`, default `1.0`).
  static const int constraintCopyFactorY = 185;

  /// TransformComponentConstraintY minValueY (`float`, key `186`).
  static const int constraintMinValueY = 186;

  /// TransformComponentConstraintY maxValueY (`float`, key `187`).
  static const int constraintMaxValueY = 187;

  /// TransformComponentConstraint offset (`uint`/bool, key `188`, default `0`).
  static const int constraintOffset = 188;

  /// TransformComponentConstraint doesCopy (`uint`/bool, key `189`, default `1`).
  static const int constraintDoesCopy = 189;

  /// TransformComponentConstraint min (`uint`/bool, key `190`, default `0`).
  static const int constraintMin = 190;

  /// TransformComponentConstraint max (`uint`/bool, key `191`, default `0`).
  static const int constraintMax = 191;

  /// TransformComponentConstraintY doesCopyY (`uint`/bool, key `192`, default `1`).
  static const int constraintDoesCopyY = 192;

  /// TransformComponentConstraintY minY (`uint`/bool, key `193`, default `0`).
  static const int constraintMinY = 193;

  /// TransformComponentConstraintY maxY (`uint`/bool, key `194`, default `0`).
  static const int constraintMaxY = 194;

  /// TransformComponentConstraint minMaxSpaceValue (`uint`, key `195`, 0=world, 1=local).
  static const int constraintMinMaxSpace = 195;

  /// NestedArtboard artboardId (`uint`, key `197`).
  static const int nestedArtboardId = 197;

  /// NestedAnimation animationId (`uint`, key `198`).
  static const int nestedAnimationId = 198;

  /// NestedSimpleAnimation speed (`float`, key `199`).
  static const int nestedSimpleSpeed = 199;

  /// NestedArtboard speed multiplier (`float`, key `907`, default `1.0`).
  static const int nestedArtboardSpeed = 907;

  /// NestedRemapAnimation time (`float`, key `202`).
  static const int nestedRemapTime = 202;

  /// FileAsset name (`string`, key `203`).
  static const int fileAssetName = 203;

  /// FileAsset assetId (`uint`, key `204`).
  static const int fileAssetId = 204;

  /// Image assetId (`uint`, key `206`).
  static const int imageAssetId = 206;

  /// DrawableAsset original height (`float`, key `207`).
  static const int drawableAssetHeight = 207;

  /// DrawableAsset original width (`float`, key `208`).
  static const int drawableAssetWidth = 208;

  /// FileAssetContents bytes (`bytes`, key `212`).
  static const int fileAssetBytes = 212;

  /// MeshVertex U coordinate (`float`, key `215`).
  static const int meshVertexU = 215;

  /// MeshVertex V coordinate (`float`, key `216`).
  static const int meshVertexV = 216;

  /// Mesh triangle indices (`bytes`, key `223`).
  static const int meshTriangleIndices = 223;

  /// Joystick X value (`float`, key `299`).
  static const int joystickX = 299;

  /// Joystick Y value (`float`, key `300`).
  static const int joystickY = 300;

  /// Joystick X animation ID (`uint`, key `301`).
  static const int joystickXId = 301;

  /// Joystick Y animation ID (`uint`, key `302`).
  static const int joystickYId = 302;

  /// Joystick flags (`uint`, key `312`; bit 0 = invertX, bit 1 = invertY).
  static const int joystickFlags = 312;

  /// FollowPathConstraint distance (`float`, key `363`).
  static const int followPathDistance = 363;

  /// FollowPathConstraint orient flag (`uint`, key `364`).
  static const int followPathOrient = 364;

  /// FollowPathConstraint offset flag (`uint`, key `365`).
  static const int followPathOffset = 365;

  /// Image originX (`float`, key `380`).
  static const int imageOriginX = 380;

  /// Image originY (`float`, key `381`).
  static const int imageOriginY = 381;

  /// ElasticInterpolator easingValue (`uint`, key `405`: 0=in, 1=out, 2=inOut).
  static const int elasticEasingValue = 405;

  /// ElasticInterpolator amplitude (`float`, key `406`, default `1.0`).
  static const int elasticAmplitude = 406;

  /// ElasticInterpolator period (`float`, key `407`, default `1.0`).
  static const int elasticPeriod = 407;

  /// LayoutComponent clip flag (`bool/uint`, key `196`).
  static const int layoutClip = 196;

  /// TextValueRun string value (`string`, key `268`).
  static const int textRunText = 268;

  /// TextValueRun styleId (`uint`, key `272`).
  static const int textRunStyleId = 272;

  /// TextStyle fontSize (`float`, key `274`).
  static const int textStyleFontSize = 274;

  /// KeyFrameString value (`string`, key `280`).
  static const int kfStringValue = 280;

  /// Text alignValue (`uint`, key `281`: 0=left, 1=right, 2=center).
  static const int textAlign = 281;

  /// Text sizingValue (`uint`, key `284`: 0=autoWidth, 1=autoHeight, 2=fixed).
  static const int textSizing = 284;

  /// Text box width (`float`, key `285`).
  static const int textWidth = 285;

  /// Text box height (`float`, key `286`).
  static const int textHeight = 286;

  /// Text overflowValue (`uint`, key `287`: 0=visible, 1=hidden, 2=clipped, 3=ellipsis).
  static const int textOverflow = 287;

  /// TextStyleAxis axisValue (`float`, key `288`).
  static const int textStyleAxisValue = 288;

  /// TextStyleAxis tag (`uint`, key `289`, e.g. 0x77676874 = 'wght').
  static const int textStyleAxisTag = 289;

  /// TextStyle lineHeight (`float`, key `370`, `-1.0` = auto, else px).
  static const int textStyleLineHeight = 370;

  /// TextStyle letterSpacing (`float`, key `390`).
  static const int textStyleLetterSpacing = 390;

  /// Text verticalAlignValue (`uint`, key `685`: 0=top, 1=middle, 2=bottom).
  static const int textVerticalAlign = 685;

  /// Text originX (`float`, key `366`, default `0.0`).
  static const int textOriginX = 366;

  /// Text originY (`float`, key `367`, default `0.0`).
  static const int textOriginY = 367;

  /// Text originValue (`uint`, key `377`: 0=top, 1=baseline).
  static const int textOrigin = 377;

  /// LayoutComponent styleId (`uint`, key `494`).
  static const int layoutStyleId = 494;

  /// LayoutComponentStyle cornerRadiusTL (`float`, key `640`).
  static const int layoutCornerRadiusTL = 640;

  /// LayoutComponentStyle cornerRadiusTR (`float`, key `641`).
  static const int layoutCornerRadiusTR = 641;

  /// LayoutComponentStyle cornerRadiusBL (`float`, key `642`).
  static const int layoutCornerRadiusBL = 642;

  /// LayoutComponentStyle cornerRadiusBR (`float`, key `643`).
  static const int layoutCornerRadiusBR = 643;

  /// LayoutComponentStyle cornerRadiusLinked (`bool/uint`, key `644`).
  static const int layoutCornerRadiusLinked = 644;

  /// LayoutComponentStyle flexGrow (`float`, key `521`).
  static const int layoutFlexGrow = 521;

  /// LayoutComponentStyle flexShrink (`float`, key `522`).
  static const int layoutFlexShrink = 522;

  /// LayoutComponentStyle alignSelfValue (`uint`, key `602`: 0=auto, 1=flexStart, 2=center, 3=flexEnd, 4=stretch).
  static const int layoutAlignSelf = 602;

  /// LayoutComponentStyle justifyContentValue (`uint`, key `603`: 0=flexStart, 1=center, 2=flexEnd, 3=spaceBetween, 4=spaceAround, 5=spaceEvenly).
  static const int layoutJustifyContent = 603;

  /// DashPathEffect offsetIsPercentage (`bool/uint`, key `691`).
  static const int dashOffsetIsPercentage = 691;

  /// Dash lengthIsPercentage (`bool/uint`, key `693`).
  static const int dashLengthIsPercentage = 693;

  /// ViewModel defaultInstanceId (`uint`, key `567`).
  static const int vmDefaultInstanceId = 567;

  /// ShapePaint per-fill/stroke blendModeValue (`uint`, key `747`).
  static const int paintBlendMode = 747;

  /// Feather coordinate space (`uint`, key `748`: 0=world, 1=local).
  static const int featherSpace = 748;

  /// Feather strength / blur radius (`float`, key `749`, default `12.0`).
  static const int featherStrength = 749;

  /// Feather horizontal offset (`float`, key `750`).
  static const int featherOffsetX = 750;

  /// Feather vertical offset (`float`, key `751`).
  static const int featherOffsetY = 751;

  /// Feather inner-shadow flag (`bool/uint`, key `752`).
  static const int featherInner = 752;

  /// StateMachineListener targetId (`uint`, key `224`).
  static const int listenerTargetId = 224;

  /// StateMachineListener listenerTypeValue (`uint`, key `225`).
  static const int listenerTypeValue = 225;

  /// ListenerInputChange inputId (`uint`, key `227`).
  static const int listenerInputId = 227;

  /// ListenerBoolChange value (`uint`, key `228`: 0=false, 1=true, 2=toggle).
  static const int listenerBoolValue = 228;

  /// ListenerNumberChange value (`float`, key `229`).
  static const int listenerNumberValue = 229;

  /// StateMachineListener eventId (`uint`, key `399`).
  static const int listenerEventId = 399;

  /// TextStyle fontAssetId (`uint`, key `279`).
  static const int textStyleFontAssetId = 279;

  /// TextModifierGroup X offset (`float`, key `322`).
  static const int textModX = 322;

  /// TextModifierGroup Y offset (`float`, key `323`).
  static const int textModY = 323;

  /// TextModifierGroup opacity (`float`, key `324`).
  static const int textModOpacity = 324;

  /// TextModifierGroup originX (`float`, key `328`).
  ///
  /// Reserved schema constant: character-level `TextModifierGroup` deformation
  /// is currently out-of-scope (see `ROUGH_EDGES.md` §2.3).
  static const int textModOriginX = 328;

  /// TextModifierGroup originY (`float`, key `329`).
  ///
  /// Reserved schema constant: character-level `TextModifierGroup` deformation
  /// is currently out-of-scope (see `ROUGH_EDGES.md` §2.3).
  static const int textModOriginY = 329;

  /// TextModifierGroup rotation (`float`, key `332`).
  static const int textModRotation = 332;

  /// TextModifierGroup scaleX (`float`, key `330`).
  static const int textModScaleX = 330;

  /// TextModifierGroup scaleY (`float`, key `331`).
  static const int textModScaleY = 331;

  /// TextModifierRange runId (`uint`, key `378`).
  static const int textModRangeRunId = 378;

  /// CustomPropertyNumber propertyValue (`float`, key `243`).
  static const int customPropNumberValue = 243;

  /// KeyFrameUint value (`uint`, key `631`).
  static const int kfUintValue = 631;

  /// LayoutComponentStyle positionLeft (`float`, key `516`).
  static const int layoutPosLeft = 516;

  /// LayoutComponentStyle positionRight (`float`, key `517`).
  static const int layoutPosRight = 517;

  /// LayoutComponentStyle positionTop (`float`, key `518`).
  static const int layoutPosTop = 518;

  /// LayoutComponentStyle positionBottom (`float`, key `519`).
  static const int layoutPosBottom = 519;

  /// LayoutComponentStyle displayValue (`uint`, key `596`: 0=flex, 1=none).
  static const int layoutDisplay = 596;

  /// LayoutComponentStyle widthScaleType (`uint`, key `655`: 0=fixed, 1=fill, 2=hug).
  static const int layoutWidthScaleType = 655;

  /// LayoutComponentStyle heightScaleType (`uint`, key `656`: 0=fixed, 1=fill, 2=hug).
  static const int layoutHeightScaleType = 656;

  /// NestedArtboardLeaf fitValue (`uint`, key `538`: 0=fill, 1=contain, 2=cover, 3=fitWidth, 4=fitHeight, 5=none, 6=scaleDown, 7=layout).
  static const int nestedLeafFit = 538;

  /// NestedArtboardLeaf alignmentValue (`uint`, key `539`: 0..8 3x3 grid, default `4` = center).
  static const int nestedLeafAlignment = 539;

  /// NestedArtboardLayout fit mode (`uint`, key `667`: 0=contain, 1=Fit.layout 1:1, 2=cover, 3=fitWidth, 4=fitHeight, 5=none, 6=scaleDown, 7=fill).
  static const int nestedLayoutFit = 667;

  /// NestedArtboardLayout authored alignment (`uint`, key `668`: 0..8 3x3 grid; falls back to parent container alignment when omitted).
  static const int nestedLayoutAlignment = 668;

  /// RootBone X (`float`, key `90`).
  static const int rootBoneX = 90;

  /// RootBone Y (`float`, key `91`).
  static const int rootBoneY = 91;

  /// ClippingShape sourceId (`uint`, key `92`).
  static const int clippingSourceId = 92;

  /// ClippingShape fillRule (`uint`, key `93`).
  static const int clippingFillRule = 93;

  /// ClippingShape isVisible (`bool/uint`, key `94`).
  static const int clippingIsVisible = 94;

  /// TrimPath start (`float`, key `114`).
  static const int trimStart = 114;

  /// TrimPath end (`float`, key `115`).
  static const int trimEnd = 115;

  /// TrimPath offset (`float`, key `116`).
  static const int trimOffset = 116;

  /// TrimPath modeValue (`uint`, key `117`).
  static const int trimMode = 117;

  /// DrawTarget drawableId (`uint`, key `119`).
  static const int drawTargetDrawableId = 119;

  /// DrawTarget placementValue (`uint`, key `120`: `0`=before, `1`=after).
  static const int drawTargetPlacement = 120;

  /// DrawRules drawTargetId (`uint`, key `121`).
  static const int drawRulesTargetId = 121;

  /// KeyFrameId value (`uint`, key `122`).
  static const int kfIdValue = 122;

  /// ParametricPath originX (`float`, key `123`, default `0.5`).
  static const int paramOriginX = 123;

  /// ParametricPath originY (`float`, key `124`, default `0.5`).
  static const int paramOriginY = 124;

  /// Polygon/Star points (`uint`, key `125`).
  static const int polygonPoints = 125;

  /// Polygon/Star cornerRadius (`float`, key `126`).
  static const int polygonCornerRadius = 126;

  /// Star innerRadius (`float`, key `127`).
  static const int starInnerRadius = 127;

  /// Path pathFlags (`uint`, key `128`; bit 0 = hidden).
  static const int pathFlags = 128;

  /// Drawable drawableFlags (`uint`, key `129`; bit 0 = hidden).
  static const int drawableFlags = 129;

  /// StateMachineComponent name (`string`, key `138`).
  static const int smName = 138;

  /// StateMachineNumber value (`float`, key `140`).
  static const int smNumberValue = 140;

  /// StateMachineBool value (`uint`, key `141`).
  static const int smBoolValue = 141;

  /// AnimationState animationId (`uint`, key `149`).
  static const int stateAnimationId = 149;

  /// StateTransition stateToId (`uint`, key `151`).
  static const int transitionStateToId = 151;

  /// StateTransition flags (`uint`, key `152`).
  static const int transitionFlags = 152;

  /// TransitionCondition inputId (`uint`, key `155`).
  static const int conditionInputId = 155;

  /// TransitionCondition opValue (`uint`, key `156`).
  static const int conditionOp = 156;

  /// TransitionCondition numeric/bool value (`float`, key `157`).
  static const int conditionValue = 157;

  /// StateTransition duration (`uint`, key `158`).
  static const int transitionDuration = 158;

  /// StateTransition exitTime (`uint`, key `160`).
  static const int transitionExitTime = 160;

  /// StateTransition interpolationType (`uint`, key `349`).
  static const int transitionInterpolationType = 349;

  /// StateTransition interpolatorId (`uint`, key `350`).
  static const int transitionInterpolatorId = 350;

  /// Rectangle cornerRadiusTR (`float`, key `161`).
  static const int cornerRadiusTR = 161;

  /// Rectangle cornerRadiusBL (`float`, key `162`).
  static const int cornerRadiusBL = 162;

  /// Rectangle cornerRadiusBR (`float`, key `163`).
  static const int cornerRadiusBR = 163;

  /// Rectangle linkCornerRadius (`bool/uint`, key `164`, default `1`).
  static const int linkCornerRadius = 164;

  /// BlendAnimation animationId (`uint`, key `165`).
  static const int blendAnimationId = 165;

  /// BlendAnimation1D value (`float`, key `166`).
  static const int blendChildValue = 166;

  /// BlendState1D inputId (`uint`, key `167`).
  static const int blendInputId = 167;

  /// BlendStateTransition exitBlendAnimationId (`uint`, key `171`).
  static const int exitBlendAnimationId = 171;

  /// KeyFrameBool value (`uint`, key `181`).
  static const int kfBoolValue = 181;

  /// Artboard/LayoutComponent clip (`bool/uint`, key `196`, default `1`).
  static const int clip = 196;

  /// Solo activeComponentId (`uint`, key `296`).
  static const int soloActiveComponentId = 296;
}

/// Rive ToC backing value types (`0` = varuint, `1` = string/bytes,
/// `2` = float32, `3` = color uint32, `4` = callback 0-byte).
abstract final class RiveBackingType {
  /// Unsigned LEB128 varuint (`0`).
  static const int uint = 0;

  /// Length-prefixed UTF-8 string or byte buffer (`1`).
  static const int string = 1;

  /// IEEE 754 32-bit float (`2`).
  static const int float32 = 2;

  /// 32-bit ARGB color (`3`).
  static const int color = 3;

  /// Zero-byte callback property (`4`).
  static const int callback = 4;
}

const double _kCircleConstant = 0.5522847498307936;

/// Compiles Rive binary (`.riv` v7+) files into [IrDocument].
final class RiveFrontend {
  /// Creates a [RiveFrontend].
  const RiveFrontend();

  /// Decodes a `.riv` binary stream and lowers it into an [IrDocument].
  IrDocument compile(
    Uint8List bytes, {
    bool enableNativeSkins = true,
    String? artboardName,
    bool pruneUnusedArtboards = false,
  }) {
    if (bytes.length < 8 ||
        bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x56 ||
        bytes[3] != 0x45) {
      throw const FormatException(
        'Invalid Rive file: missing "RIVE" magic header.',
      );
    }

    final _RivReader reader = _RivReader(bytes)..skip(4);
    final int majorVersion = reader.readVarUint();
    reader.readVarUint(); // minorVersion
    if (majorVersion < 7) {
      throw FormatException(
        'Unsupported Rive major version $majorVersion (requires >= 7).',
      );
    }
    reader.readVarUint(); // fileId

    // Read Table of Contents: sequence of property keys terminated by 0,
    // followed by 2-bit backing types packed 4 per uint32 (LSB-first, matching
    // `RuntimeHeader.read` in `rive-runtime`).
    final List<int> tocKeys = <int>[];
    while (reader.hasMore) {
      final int key = reader.readVarUint();
      if (key == 0) break;
      tocKeys.add(key);
    }

    final Map<int, int> tocBackingTypes = <int, int>{};
    int curInt = 0;
    int curBit = 8;
    for (final int key in tocKeys) {
      if (curBit == 8) {
        curInt = reader.readUint32();
        curBit = 0;
      }
      tocBackingTypes[key] = (curInt >> curBit) & 0x03;
      curBit += 2;
    }

    // Read all core objects from stream
    final List<_RivObject> objects = <_RivObject>[];
    while (reader.hasMore) {
      final int typeKey = reader.readVarUint();
      if (typeKey == 0) continue;
      final Map<int, Object> props = <int, Object>{};
      while (reader.hasMore) {
        final int propKey = reader.readVarUint();
        if (propKey == 0) break;
        final int backing = _knownBackingType(propKey) ??
            tocBackingTypes[propKey] ??
            RiveBackingType.uint;
        switch (backing) {
          case RiveBackingType.uint:
            props[propKey] = reader.readVarUint();
          case RiveBackingType.string:
            // Preserve raw bytes for all string/bytes ToC properties so
            // binary payloads (assets, indices, VM paths, unknown blobs) are
            // never corrupted by eager UTF-8 replacement decoding.
            props[propKey] = reader.readBytes();
          case RiveBackingType.float32:
            props[propKey] = reader.readFloat32();
          case RiveBackingType.color:
            props[propKey] = reader.readUint32();
          case RiveBackingType.callback:
            props[propKey] = 0;
        }
      }
      objects.add(_RivObject(typeKey, props));
    }

    return _lowerRiveObjects(
      objects,
      enableNativeSkins: enableNativeSkins,
      artboardName: artboardName,
      pruneUnusedArtboards: pruneUnusedArtboards,
    );
  }

  IrDocument _lowerRiveObjects(
    List<_RivObject> objects, {
    bool enableNativeSkins = true,
    String? artboardName,
    bool pruneUnusedArtboards = false,
  }) {
    final IrDocument doc = IrDocument(
      width: 500.0,
      height: 500.0,
      fps: 60.0,
      inPoint: 0.0,
      outPoint: 60.0,
      sourceFormat: 'rive',
    );

    // H-RIV-3: Decode embedded and out-of-band FileAssets (`ImageAsset` 105 +
    // `FileAssetContents` 106). Rive `Image.assetId` (`206`) is a 0-based index
    // into the backboard FileAsset list (across Image/Font/Audio assets).
    final Map<int, int> imageIdByRiveAssetId = <int, int>{};
    final Map<int, (double w, double h)> imageDeclaredSizeByDocIdx =
        <int, (double w, double h)>{};
    final Map<int, String> fontNameByRiveAssetId = <int, String>{};
    final Map<int, _TtfMetrics> fontMetricsByRiveAssetId = <int, _TtfMetrics>{};
    final Set<String> usedFontFamilyNames = <String>{};
    int fileAssetListIndex = 0;
    int? pendingImageDocIdx;
    bool pendingFontAsset = false;
    int pendingFontListIdx = -1;
    int pendingFontRiveId = -1;
    String pendingFontName = '';

    final List<_RiveConverterInfo> converters = <_RiveConverterInfo>[];
    final List<int> pendingGroupConverterIds = <int>[];
    final List<_RivObject> globalInterpolators = <_RivObject>[];
    _RiveConverterInfo? currentConverter;
    IrViewModelEnum? currentEnum;
    IrViewModelDef? currentVm;
    IrViewModelInstance? currentVmInst;
    IrViewModelInstanceValue? currentVmListVal;
    final List<(IrViewModelInstanceValue listVal, int vmId, int localInstIdx)>
        pendingVmListItems = <(IrViewModelInstanceValue, int, int)>[];
    final List<List<_RivObject>> artboardGroups = <List<_RivObject>>[];
    List<_RivObject>? currentGroup;

    void finishCurrentConverter() {
      if (currentConverter != null &&
          currentConverter!.typeKey == 499 &&
          pendingGroupConverterIds.isNotEmpty) {
        converters[converters.length - 1] = _RiveConverterInfo(
          typeKey: currentConverter!.typeKey,
          name: currentConverter!.name,
          scaleParam: currentConverter!.scaleParam,
          opType: currentConverter!.opType,
          listVmIdx: currentConverter!.listVmIdx,
          rangeMinIn: currentConverter!.rangeMinIn,
          rangeMaxIn: currentConverter!.rangeMaxIn,
          hasExplicitRangeMaxIn: currentConverter!.hasExplicitRangeMaxIn,
          rangeMinOut: currentConverter!.rangeMinOut,
          rangeMaxOut: currentConverter!.rangeMaxOut,
          rangeFlags: currentConverter!.rangeFlags,
          toStringFlags: currentConverter!.toStringFlags,
          toStringDecimals: currentConverter!.toStringDecimals,
          toStringColorFormat: currentConverter!.toStringColorFormat,
          interpDuration: currentConverter!.interpDuration,
          interpId: currentConverter!.interpId,
          interpEasing: currentConverter!.interpEasing,
          interpElasticDir: currentConverter!.interpElasticDir,
          interpP1: currentConverter!.interpP1,
          interpP2: currentConverter!.interpP2,
          interpP3: currentConverter!.interpP3,
          interpP4: currentConverter!.interpP4,
          childConverterIds: List<int>.of(pendingGroupConverterIds),
          valuePath: currentConverter!.valuePath,
        );
      }
      pendingGroupConverterIds.clear();
      currentConverter = null;
    }

    for (final _RivObject obj in objects) {
      if (obj.typeKey == RiveTypeKey.backboard) continue;
      if (currentGroup == null && obj.typeKey == RiveTypeKey.fontAsset) {
        final int listIdx = fileAssetListIndex++;
        final int rAssetId = obj.u32(RivePropKey.fileAssetId, listIdx);
        String fontName = obj.str(RivePropKey.fileAssetName) ??
            obj.str(RivePropKey.name) ??
            'RiveFont_$listIdx';
        if (!usedFontFamilyNames.add(fontName)) {
          fontName = '${fontName}_$listIdx';
          usedFontFamilyNames.add(fontName);
        }
        pendingImageDocIdx = null;
        pendingFontAsset = true;
        pendingFontListIdx = listIdx;
        pendingFontRiveId = rAssetId;
        pendingFontName = fontName;
        continue;
      }
      if (currentGroup == null &&
          (obj.typeKey == RiveTypeKey.audioAsset ||
              obj.typeKey == RiveTypeKey.scriptAsset ||
              (obj.typeKey != RiveTypeKey.fontAsset &&
                  obj.typeKey != RiveTypeKey.imageAsset &&
                  obj.props.containsKey(RivePropKey.fileAssetName)))) {
        fileAssetListIndex++;
        pendingImageDocIdx = null;
        pendingFontAsset = false;
        continue;
      }
      if (obj.typeKey == RiveTypeKey.imageAsset && currentGroup == null) {
        pendingFontAsset = false;
        final int listIdx = fileAssetListIndex++;
        final int rAssetId = obj.u32(RivePropKey.fileAssetId, listIdx);
        final String? assetName =
            obj.str(RivePropKey.fileAssetName) ?? obj.str(RivePropKey.name);
        final double declW = obj.flt(RivePropKey.drawableAssetWidth, 0.0);
        final double declH = obj.flt(RivePropKey.drawableAssetHeight, 0.0);
        // Reserve a 1x1 transparent RGBA8888 placeholder slot so out-of-band
        // referenced ImageAssets (without embedded `FileAssetContents`) still
        // emit valid `NodeKind.image` / `GeometryKind.uvMesh` draw commands
        // and accept runtime `setImage` / `setImageRgba` overrides.
        final int imgIdx = doc.images.length;
        doc.images.add(
          IrImageAsset(
            format: CodecImageFormat.rgba8888,
            width: 1,
            height: 1,
            bytes: Uint8List(4),
            name: assetName,
          ),
        );
        if (declW > 0.0 && declH > 0.0) {
          imageDeclaredSizeByDocIdx[imgIdx] = (declW, declH);
        }
        imageIdByRiveAssetId[listIdx] = imgIdx;
        imageIdByRiveAssetId.putIfAbsent(rAssetId, () => imgIdx);
        pendingImageDocIdx = imgIdx;
        continue;
      }
      if (obj.typeKey == RiveTypeKey.fileAssetContents &&
          currentGroup == null) {
        final Object? rawBytes = obj.props[RivePropKey.fileAssetBytes];
        if (pendingFontAsset) {
          if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
            doc.fonts.add(IrFontAsset(name: pendingFontName, bytes: rawBytes));
            final _TtfMetrics? ttfMetrics = _TtfMetrics.tryParse(rawBytes);
            if (pendingFontListIdx >= 0) {
              fontNameByRiveAssetId[pendingFontListIdx] = pendingFontName;
              if (ttfMetrics != null) {
                fontMetricsByRiveAssetId[pendingFontListIdx] = ttfMetrics;
              }
            }
            if (pendingFontRiveId >= 0) {
              fontNameByRiveAssetId.putIfAbsent(
                pendingFontRiveId,
                () => pendingFontName,
              );
              if (ttfMetrics != null) {
                fontMetricsByRiveAssetId.putIfAbsent(
                  pendingFontRiveId,
                  () => ttfMetrics,
                );
              }
            }
          }
          pendingFontAsset = false;
          continue;
        }
        if (pendingImageDocIdx != null) {
          if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
            final (CodecImageFormat fmt, int iw, int ih) =
                inspectEncodedImage(rawBytes);
            final String? existingName = doc.images[pendingImageDocIdx].name;
            doc.images[pendingImageDocIdx] = IrImageAsset(
              format: fmt,
              width: iw,
              height: ih,
              bytes: rawBytes,
              name: existingName,
            );
          }
          pendingImageDocIdx = null;
        }
        continue;
      }
      if (currentGroup == null && obj.typeKey != RiveTypeKey.artboard) {
        // Parse global Data-Binding enums, converters, interpolators, ViewModels & instances.
        if (obj.typeKey != RiveTypeKey.viewModelInstanceListItem) {
          currentVmListVal = null;
        }
        switch (obj.typeKey) {
          case RiveTypeKey.cubicInterpolator:
          case RiveTypeKey.cubicValueInterpolator:
          case RiveTypeKey.elasticInterpolator:
            globalInterpolators.add(obj);
          case 438: // DataEnum
            finishCurrentConverter();
            currentVm = null;
            currentVmInst = null;
            currentEnum = IrViewModelEnum(
              name: obj.str(572) ??
                  obj.str(557) ??
                  'Enum_${doc.viewModelEnums.length}',
            );
            doc.viewModelEnums.add(currentEnum);
          case 445: // DataEnumValue
            currentEnum?.values.add(
              obj.str(578) ??
                  obj.str(557) ??
                  'Value_${currentEnum.values.length}',
            );
          case 490: // DataConverterToString
          case 499: // DataConverterGroup
          case 500: // DataConverterOperation (add/increase/bindable)
          case 504: // DataConverterTrigger
          case 514: // DataConverterOperation (e.g. Degrees to Radians)
          case 515: // DataConverterOperation (normalize/scale)
          case 519: // DataConverterRangeMapper
          case 534: // DataConverterInterpolator
          case 535: // DataConverterBooleanNegate
          case 536: // DataConverterFormula
          case 568: // DataConverterNumberToList
          case 617: // DataConverterBooleanToNumber
            finishCurrentConverter();
            currentEnum = null;
            currentVm = null;
            currentVmInst = null;
            final int? opType = obj.props.containsKey(683)
                ? obj.u32(683, 0)
                : (obj.typeKey == 500
                    ? 0
                    : ((obj.typeKey == 514 || obj.typeKey == 515) ? 2 : null));
            final double defaultOpVal =
                (opType == 0 || opType == 1) ? 0.0 : 1.0;
            final _RiveConverterInfo ci = _RiveConverterInfo(
              typeKey: obj.typeKey,
              name: obj.str(662),
              scaleParam: obj.flt(681, defaultOpVal),
              opType: opType,
              listVmIdx: obj.u32(816, 0),
              rangeMinIn: obj.flt(716, 0.0),
              rangeMaxIn: obj.flt(717, 100.0),
              hasExplicitRangeMaxIn: obj.props.containsKey(717),
              rangeMinOut: obj.flt(718, 0.0),
              rangeMaxOut: obj.flt(719, 1.0),
              rangeFlags: obj.u32(720, 0),
              toStringFlags: obj.u32(672, 0),
              toStringDecimals: obj.u32(673, 0),
              toStringColorFormat: obj.str(674),
              interpDuration: obj.typeKey == 534 ? obj.flt(756, 0.0) : 0.0,
              interpId: obj.typeKey == 534 ? obj.u32(757, -1) : -1,
            );
            converters.add(ci);
            currentConverter = ci;
          case 498: // DataConverterGroupItem
            pendingGroupConverterIds.add(obj.u32(679, 0));
          case 541: // DataConverterFormulaOperation
            if (currentConverter != null && currentConverter!.typeKey == 536) {
              currentConverter!.formulaOp = obj.u32(775, 0);
            }
          case 543: // DataConverterFormulaOperand
            if (currentConverter != null &&
                currentConverter!.typeKey == 536 &&
                obj.props.containsKey(777)) {
              currentConverter!.formulaConst = obj.flt(777, 0.0);
            }
          case 447: // DataBindContext on global converter (e.g. Increase_Value -> Price_Value)
            if (currentConverter != null) {
              final List<int> p = obj.pathIds(588);
              if (p.isNotEmpty) {
                currentConverter!.valuePath = p;
              }
            }
          case 435: // ViewModel
            finishCurrentConverter();
            currentEnum = null;
            currentVmInst = null;
            currentVm = IrViewModelDef(
              name: obj.str(557) ?? 'ViewModel_${doc.viewModels.length}',
              defaultInstanceId: obj.u32(RivePropKey.vmDefaultInstanceId, 0),
            );
            doc.viewModels.add(currentVm);
          case 431: // ViewModelPropertyNumber
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'num_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.number,
              ),
            );
          case 443: // ViewModelPropertyString
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'str_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.string,
              ),
            );
          case 448: // ViewModelPropertyBoolean (rive-runtime standard)
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'bool_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.boolean,
              ),
            );
          case 440: // ViewModelPropertyColor
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'color_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.color,
              ),
            );
          case 439: // ViewModelPropertyEnum
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'enum_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.enumVal,
                refIndex: obj.u32(574, 0),
              ),
            );
          case 502: // ViewModelPropertyTrigger
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'trig_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.trigger,
              ),
            );
          case 436: // ViewModelPropertyViewModel
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'vm_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.viewModel,
                refIndex: obj.u32(565, 0),
              ),
            );
          case 434: // ViewModelPropertyList (rive-runtime standard)
          case 564: // ViewModelPropertySymbolListIndex / list
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'list_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.list,
                refIndex: obj.u32(565, 0),
              ),
            );
          case 585: // ViewModelPropertyAssetImage
          case 590: // ViewModelPropertyArtboard
            currentVm?.properties.add(
              IrViewModelProperty(
                name: obj.str(557) ?? 'asset_${currentVm.properties.length}',
                kind: ViewModelPropertyKind.number,
              ),
            );
          case 437: // ViewModelInstance
            finishCurrentConverter();
            currentEnum = null;
            currentVm = null;
            currentVmInst = IrViewModelInstance(
              name: obj.str(RivePropKey.name) ??
                  obj.str(557) ??
                  'Instance_${doc.viewModelInstances.length}',
              viewModelIndex: obj.u32(566, 0),
            );
            doc.viewModelInstances.add(currentVmInst);
          case 442: // ViewModelInstanceNumber
            currentVmInst?.values.add(
              IrViewModelInstanceValue(
                propertyIndex: obj.u32(554, 0),
                numberValue: obj.flt(575, 0.0),
              ),
            );
          case 433: // ViewModelInstanceString
            currentVmInst?.values.add(
              IrViewModelInstanceValue(
                propertyIndex: obj.u32(554, 0),
                stringValue: obj.str(561) ?? '',
              ),
            );
          case 449: // ViewModelInstanceBoolean (rive-runtime standard, prop 593)
            currentVmInst?.values.add(
              IrViewModelInstanceValue(
                propertyIndex: obj.u32(554, 0),
                intValue: obj.props.containsKey(593)
                    ? obj.u32(593, 0)
                    : obj.u32(562, 0),
              ),
            );
          case 426: // ViewModelInstanceColor
            currentVmInst?.values.add(
              IrViewModelInstanceValue(
                propertyIndex: obj.u32(554, 0),
                intValue: obj.u32(555, 0),
              ),
            );
          case 432: // ViewModelInstanceEnum
            currentVmInst?.values.add(
              IrViewModelInstanceValue(
                propertyIndex: obj.u32(554, 0),
                intValue: obj.u32(560, 0),
              ),
            );
          case 444: // ViewModelInstanceViewModel (nested instance ref)
            currentVmInst?.values.add(
              IrViewModelInstanceValue(
                propertyIndex: obj.u32(554, 0),
                intValue: obj.u32(577, 0),
              ),
            );
          case 501: // ViewModelInstanceTrigger
            currentVmInst?.values.add(
              IrViewModelInstanceValue(
                propertyIndex: obj.u32(554, 0),
              ),
            );
          case 566: // ViewModelInstanceList
            if (currentVmInst != null) {
              final IrViewModelInstanceValue lv = IrViewModelInstanceValue(
                propertyIndex: obj.u32(554, 0),
              );
              currentVmInst.values.add(lv);
              currentVmListVal = lv;
            }
          case RiveTypeKey.viewModelInstanceListItem: // 427
            if (currentVmListVal != null) {
              pendingVmListItems.add((
                currentVmListVal,
                obj.u32(552, -1),
                obj.u32(553, 0),
              ));
            }
        }
        continue;
      }
      if (obj.typeKey == RiveTypeKey.artboard) {
        finishCurrentConverter();
        currentGroup = <_RivObject>[obj];
        artboardGroups.add(currentGroup);
      } else if (currentGroup != null) {
        // Attach out-of-band `DataBindContext` (447) to the immediately
        // preceding artboard object without shifting `artboard.objects` indices!
        if (obj.typeKey == RiveTypeKey.dataBindContext &&
            !obj.props.containsKey(RivePropKey.parentId)) {
          if (currentGroup.isNotEmpty) {
            currentGroup.last.dataBinds.add(obj);
          }
          continue;
        }
        // Rive Data-Binding / ViewModel / Feather out-of-band objects do not
        // occupy a slot in `artboard.objects`; skipping them prevents shifting
        // subsequent artboard object indices and corrupting parentId links!
        if (_isNonArtboardRuntimeObject(obj)) continue;
        currentGroup.add(obj);
      }
    }
    finishCurrentConverter();

    // Link global interpolator curves onto `DataConverterInterpolator` (`534`)
    // entries (`prop 757 = interpolatorId`).
    if (globalInterpolators.isNotEmpty) {
      for (final _RiveConverterInfo c in converters) {
        if (c.typeKey != 534) continue;
        if (c.interpId < 0 || c.interpId >= globalInterpolators.length) {
          continue;
        }
        final _RivObject io = globalInterpolators[c.interpId];
        if (io.typeKey == RiveTypeKey.cubicInterpolator ||
            io.typeKey == RiveTypeKey.cubicValueInterpolator) {
          c.interpEasing = DataConverterEasing.cubic;
          c.interpP1 = io.flt(RivePropKey.interpX1, 0.42);
          c.interpP2 = io.flt(RivePropKey.interpY1, 0.0);
          c.interpP3 = io.flt(RivePropKey.interpX2, 0.58);
          c.interpP4 = io.flt(RivePropKey.interpY2, 1.0);
        } else if (io.typeKey == RiveTypeKey.elasticInterpolator) {
          c.interpEasing = DataConverterEasing.elastic;
          c.interpElasticDir = io.u32(RivePropKey.elasticEasingValue, 1);
          c.interpP1 = io.flt(RivePropKey.elasticAmplitude, 1.0);
          c.interpP2 = io.flt(RivePropKey.elasticPeriod, 0.4);
        }
      }
    }

    // Resolve `ViewModelInstanceListItem` (`tk=427`) `(vmId, localInstIdx)`
    // entries into global `doc.viewModelInstances` indices.
    if (pendingVmListItems.isNotEmpty) {
      final Map<int, List<int>> globalInstIndicesByVm = <int, List<int>>{};
      for (int gi = 0; gi < doc.viewModelInstances.length; gi++) {
        globalInstIndicesByVm
            .putIfAbsent(
                doc.viewModelInstances[gi].viewModelIndex, () => <int>[])
            .add(gi);
      }
      for (final (IrViewModelInstanceValue lv, int vmId, int localIdx)
          in pendingVmListItems) {
        if (vmId >= 0) {
          final List<int>? locals = globalInstIndicesByVm[vmId];
          if (locals != null && localIdx >= 0 && localIdx < locals.length) {
            lv.listItemInstanceIndices.add(locals[localIdx]);
            continue;
          }
        }
        if (localIdx >= 0 && localIdx < doc.viewModelInstances.length) {
          lv.listItemInstanceIndices.add(localIdx);
        }
      }
    }

    if (artboardGroups.isEmpty) {
      doc.compositions
          .add(IrComposition(width: 500, height: 500, name: 'empty'));
      return doc;
    }

    // Artboard selection & transitive nested-artboard pruning (Task 4.1)
    int rootAbIdx = 0;
    if (artboardName != null) {
      final int found = artboardGroups.indexWhere(
        (List<_RivObject> g) => g.first.str(RivePropKey.name) == artboardName,
      );
      if (found < 0) {
        final List<String> avail = <String>[
          for (final List<_RivObject> g in artboardGroups)
            g.first.str(RivePropKey.name) ?? '<unnamed>',
        ];
        throw ArgumentError(
          'Rive artboard "$artboardName" not found. Available artboards: '
          '${avail.join(", ")}',
        );
      }
      rootAbIdx = found;
    }

    List<List<_RivObject>> effectiveArtboards = artboardGroups;
    if (artboardName != null || pruneUnusedArtboards) {
      // Trace transitive reachability through `NestedArtboard` / `NestedArtboardLayout`
      final Set<int> reachable = <int>{rootAbIdx};
      final List<int> queue = <int>[rootAbIdx];
      while (queue.isNotEmpty) {
        final int cur = queue.removeLast();
        for (final _RivObject o in artboardGroups[cur]) {
          if (o.typeKey == RiveTypeKey.nestedArtboard ||
              o.typeKey == RiveTypeKey.nestedArtboardLeaf ||
              o.typeKey == RiveTypeKey.nestedArtboardLayout) {
            final int targetAb = o.u32(RivePropKey.nestedArtboardId, 0);
            if (targetAb >= 0 &&
                targetAb < artboardGroups.length &&
                reachable.add(targetAb)) {
              queue.add(targetAb);
            }
          } else if (o.typeKey == RiveTypeKey.artboardList) {
            // Mark artboards referenced by `ArtboardList` (`tk=559`) via
            // `NumberToList` converter (`tk=568` `listVmIdx`) as reachable!
            int targetVmIdx = -1;
            for (final _RivObject db in o.dataBinds) {
              final int cid = db.u32(660, -1);
              if (cid >= 0 &&
                  cid < converters.length &&
                  converters[cid].typeKey == 568) {
                targetVmIdx = converters[cid].listVmIdx;
                break;
              }
            }
            for (int abI = 0; abI < artboardGroups.length; abI++) {
              final int abVm = artboardGroups[abI].first.u32(583, -1);
              if ((targetVmIdx >= 0 && abVm == targetVmIdx) ||
                  (targetVmIdx < 0 && abVm == 0)) {
                if (reachable.add(abI)) {
                  queue.add(abI);
                }
              }
            }
          }
        }
      }
      if (reachable.length < artboardGroups.length || rootAbIdx != 0) {
        final List<int> order = <int>[
          rootAbIdx,
          for (int i = 0; i < artboardGroups.length; i++)
            if (i != rootAbIdx && reachable.contains(i)) i,
        ];
        final Map<int, int> abRemap = <int, int>{
          for (int ni = 0; ni < order.length; ni++) order[ni]: ni,
        };
        effectiveArtboards = <List<_RivObject>>[
          for (final int oldIdx in order) artboardGroups[oldIdx],
        ];
        for (final List<_RivObject> group in effectiveArtboards) {
          for (final _RivObject o in group) {
            if (o.typeKey == RiveTypeKey.nestedArtboard ||
                o.typeKey == RiveTypeKey.nestedArtboardLeaf ||
                o.typeKey == RiveTypeKey.nestedArtboardLayout) {
              final int oldTarget = o.u32(RivePropKey.nestedArtboardId, 0);
              final int? mapped = abRemap[oldTarget];
              if (mapped != null) {
                o.props[RivePropKey.nestedArtboardId] = mapped;
              }
            }
          }
        }
      }
    }

    // Task 2.2: Specialize `NestedArtboardLayout` (`tk=452`) instances whose
    // `instanceWidthScaleType` (`667 == 1`) or `instanceHeightScaleType`
    // (`668 == 1`) stretches a target artboard containing `nSlicer` (`508`) or
    // fill-scaled visual `LayoutComponent` children (e.g., `Main` stretching
    // `Button` 742->852 and `Lives 2` 435->604) while keeping the standalone
    // artboard untouched at its native size.
    final Map<int, int> specializedListItemByHost = <int, int>{};
    {
      List<_RivObject> cloneArtboardGroup(
        List<_RivObject> src,
        double newW,
        double newH,
        String newName,
      ) {
        final List<_RivObject> cloned = <_RivObject>[];
        for (final _RivObject o in src) {
          final _RivObject copy = _RivObject(
            o.typeKey,
            Map<int, Object>.of(o.props),
          );
          for (final _RivObject db in o.dataBinds) {
            copy.dataBinds
                .add(_RivObject(db.typeKey, Map<int, Object>.of(db.props)));
          }
          cloned.add(copy);
        }
        cloned.first.props[RivePropKey.width] = newW;
        cloned.first.props[RivePropKey.height] = newH;
        cloned.first.props[RivePropKey.name] = newName;
        return cloned;
      }

      bool artboardStretchesWithBounds(List<_RivObject> g) {
        int sEnd = g.length;
        for (int i = 1; i < g.length; i++) {
          final int tk = g[i].typeKey;
          if (tk == RiveTypeKey.linearAnimation ||
              tk == RiveTypeKey.stateMachine) {
            sEnd = i;
            break;
          }
        }
        for (int i = 1; i < sEnd; i++) {
          if (g[i].typeKey == RiveTypeKey.nSlicer) return true;
        }
        // Check if any fill-width/height LayoutComponent contains a visual
        // background fill or shape (e.g., `Lives 2` fill energy bar), while
        // avoiding cloning huge centering-only artboards like `Chest`.
        final Set<int> fillLayoutObjs = <int>{};
        for (int i = 1; i < sEnd; i++) {
          if (g[i].typeKey == RiveTypeKey.layoutComponentStyle) {
            final int p = g[i].u32(RivePropKey.parentId, 0);
            if (p > 0 &&
                p < sEnd &&
                g[p].typeKey == RiveTypeKey.layoutComponent &&
                (g[i].u32(RivePropKey.layoutWidthScaleType, 0) == 1 ||
                    g[i].u32(RivePropKey.layoutHeightScaleType, 0) == 1)) {
              fillLayoutObjs.add(p);
            }
          }
        }
        if (fillLayoutObjs.isEmpty) return false;
        // Look for a LayoutComponent with fills (bar track/fill) or a hosted
        // RootBone (e.g. `Chest` top-right counter anchor driving skinned
        // FollowPath flight curves and path-length measurements) under a fill layout.
        for (int i = 1; i < sEnd; i++) {
          final int tk = g[i].typeKey;
          if (tk == RiveTypeKey.fill || tk == RiveTypeKey.rootBone) {
            final int p = g[i].u32(RivePropKey.parentId, 0);
            if (p > 0 &&
                p < sEnd &&
                g[p].typeKey == RiveTypeKey.layoutComponent) {
              int cur = p;
              final Set<int> seen = <int>{};
              while (cur > 0 && cur < sEnd && seen.add(cur)) {
                if (fillLayoutObjs.contains(cur)) return true;
                cur = g[cur].u32(RivePropKey.parentId, 0);
              }
            }
          }
        }
        return false;
      }

      final List<(double w, double h)> origSizes = <(double, double)>[
        for (final List<_RivObject> g in effectiveArtboards)
          (
            g.first.flt(RivePropKey.width, 500.0),
            g.first.flt(RivePropKey.height, 500.0)
          ),
      ];
      final Map<(int, int, int), int> specCache = <(int, int, int), int>{};
      final List<List<_RivObject>> mutableAbs =
          List<List<_RivObject>>.of(effectiveArtboards);
      final int origCount = mutableAbs.length;

      for (int abIdx = 0; abIdx < origCount; abIdx++) {
        final List<_RivObject> abObjs = mutableAbs[abIdx];
        int sEnd = abObjs.length;
        bool hasNestedLayout = false;
        for (int i = 1; i < abObjs.length; i++) {
          final int tk = abObjs[i].typeKey;
          if (tk == RiveTypeKey.linearAnimation ||
              tk == RiveTypeKey.stateMachine) {
            sEnd = i;
            break;
          }
          if (tk == RiveTypeKey.nestedArtboardLayout) hasNestedLayout = true;
        }
        if (!hasNestedLayout) continue;
        final Map<int, List<int>> kids = <int, List<int>>{};
        for (int i = 1; i < sEnd; i++) {
          final int p = abObjs[i].u32(RivePropKey.parentId, 0);
          kids.putIfAbsent(p, () => <int>[]).add(i);
        }
        final Map<int, ({double x, double y, double w, double h, bool visible})>
            preLayout = _resolveRiveFlexLayout(
          abObjs: abObjs,
          sceneEnd: sEnd,
          childrenOf: kids,
          artboardWidth: origSizes[abIdx].$1,
          artboardHeight: origSizes[abIdx].$2,
          artboardSizes: origSizes,
          fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
          writeBack: false,
        );
        for (int i = 1; i < sEnd; i++) {
          final _RivObject o = abObjs[i];
          if (o.typeKey != RiveTypeKey.nestedArtboardLayout) continue;
          final int targetAb = o.u32(RivePropKey.nestedArtboardId, 0);
          if (targetAb < 0 || targetAb >= origCount || targetAb == abIdx) {
            continue;
          }
          final bool fillW = o.u32(RivePropKey.nestedLayoutFit, 0) == 1;
          final bool fillH = o.u32(RivePropKey.nestedLayoutAlignment, 0) == 1;
          if (!fillW && !fillH) continue;
          if (!artboardStretchesWithBounds(mutableAbs[targetAb])) continue;
          final int parentObj = o.u32(RivePropKey.parentId, 0);
          final ({double x, double y, double w, double h, bool visible})? pBox =
              preLayout[parentObj];
          final double containerW = pBox?.w ?? origSizes[abIdx].$1;
          final double containerH = pBox?.h ?? origSizes[abIdx].$2;
          final double targetW = fillW ? containerW : origSizes[targetAb].$1;
          final double targetH = fillH ? containerH : origSizes[targetAb].$2;
          if ((targetW - origSizes[targetAb].$1).abs() <= 1.0 &&
              (targetH - origSizes[targetAb].$2).abs() <= 1.0) {
            continue;
          }
          final (int, int, int) key =
              (targetAb, targetW.round(), targetH.round());
          final int specIdx = specCache.putIfAbsent(key, () {
            final int newIdx = mutableAbs.length;
            final String origName =
                mutableAbs[targetAb].first.str(RivePropKey.name) ??
                    'Ab_$targetAb';
            final List<_RivObject> specGroup = cloneArtboardGroup(
              mutableAbs[targetAb],
              targetW,
              targetH,
              '__fit_${origName}_${targetW.round()}x${targetH.round()}',
            );
            mutableAbs.add(specGroup);
            // If this specialized host artboard contains an ArtboardList
            // (`tk=559`), also specialize its list item artboard so layout-
            // derived path-length anchors (e.g. `BoneTopLeftDistance`) bake
            // specifically for this host's responsive bounds.
            for (final _RivObject so in specGroup) {
              if (so.typeKey != RiveTypeKey.artboardList) continue;
              int listVmIdx = 0;
              for (final _RivObject db in so.dataBinds) {
                if (db.u32(586, -1) == 800) {
                  final int cid = db.u32(660, -1);
                  if (cid >= 0 &&
                      cid < converters.length &&
                      converters[cid].typeKey == 568) {
                    listVmIdx = converters[cid].listVmIdx;
                  }
                  break;
                }
              }
              int itemAbIdx = -1;
              for (int ai = 0; ai < origCount; ai++) {
                if (ai != targetAb &&
                    mutableAbs[ai].first.u32(583, -1) == listVmIdx) {
                  itemAbIdx = ai;
                  break;
                }
              }
              if (itemAbIdx >= 0) {
                final int specItemIdx = mutableAbs.length;
                final String itemName =
                    mutableAbs[itemAbIdx].first.str(RivePropKey.name) ??
                        'Ab_$itemAbIdx';
                mutableAbs.add(
                  cloneArtboardGroup(
                    mutableAbs[itemAbIdx],
                    origSizes[itemAbIdx].$1,
                    origSizes[itemAbIdx].$2,
                    '__fit_${itemName}_${targetW.round()}x${targetH.round()}',
                  ),
                );
                specializedListItemByHost[newIdx] = specItemIdx;
              }
              break;
            }
            return newIdx;
          });
          o.props[RivePropKey.nestedArtboardId] = specIdx;
        }
      }
      effectiveArtboards = mutableAbs;
    }

    final List<(double w, double h)> artboardSizes = <(double, double)>[
      for (final List<_RivObject> g in effectiveArtboards)
        (
          g.first.flt(RivePropKey.width, 500.0),
          g.first.flt(RivePropKey.height, 500.0)
        ),
    ];
    final List<(double ox, double oy)> artboardOrigins = <(double, double)>[
      for (final List<_RivObject> g in effectiveArtboards)
        (
          g.first.flt(RivePropKey.artboardOriginX, 0.0),
          g.first.flt(RivePropKey.artboardOriginY, 0.0),
        ),
    ];
    final List<int> artboardVmIds = <int>[
      for (final List<_RivObject> g in effectiveArtboards)
        g.first.props.containsKey(583)
            ? g.first.u32(583, kNoResourceId)
            : kNoResourceId,
    ];
    final List<Map<int, String>> artboardEventNames = <Map<int, String>>[
      for (final List<_RivObject> g in effectiveArtboards)
        <int, String>{
          for (int oi = 0; oi < g.length; oi++)
            if (g[oi].typeKey == RiveTypeKey.event ||
                g[oi].typeKey == 131 ||
                g[oi].typeKey == 407)
              oi: g[oi].str(RivePropKey.name) ?? 'Event_$oi',
        },
    ];
    if (doc.viewModels.isNotEmpty) {
      doc.compositionViewModelIds.addAll(artboardVmIds);
    }

    final List<(int parentCompIdx, int targetCompIdx, int nestedSmIdx)>
        nestedStateMachines = <(int, int, int)>[];
    final List<
        (
          int parentCompIdx,
          int precompNodeId,
          int targetCompIdx,
          int nestedSmLocalIdx,
          List<int>? boundVmPath,
          List<NestedInputInitData> initialInputs,
          double speed,
        )> liveNestedSmSpecs = <(
      int,
      int,
      int,
      int,
      List<int>?,
      List<NestedInputInitData>,
      double,
    )>[];
    final List<List<double>> artboardAnimDurationsSec = <List<double>>[
      for (final List<_RivObject> g in effectiveArtboards)
        <double>[
          for (final _RivObject o in g)
            if (o.typeKey == RiveTypeKey.linearAnimation)
              () {
                final double fps = o.u32(RivePropKey.animFps, 60).toDouble();
                final double dur =
                    o.u32(RivePropKey.animDuration, 60).toDouble();
                final bool enableWork =
                    o.u32(RivePropKey.animEnableWorkArea, 0) != 0;
                final double inP = enableWork
                    ? o.u32(RivePropKey.animWorkStart, 0).toDouble()
                    : 0.0;
                final double outP = enableWork
                    ? o.u32(RivePropKey.animWorkEnd, dur.round()).toDouble()
                    : dur;
                final double span = math.max(0.0, outP - inP);
                return fps > 0.0 ? span / fps : 1.0;
              }(),
        ],
    ];
    final List<
        (
          int parentCompIdx,
          int precompNodeId,
          int targetCompIdx,
          int localAnimIdx,
        )> nestedRemapSpecs = <(int, int, int, int)>[];
    final List<
        (
          int parentCompIdx,
          int precompNodeId,
          int targetCompIdx,
          int localAnimIdx,
          double speed,
          bool isPlaying,
        )> liveNestedSimpleSpecs = <(int, int, int, int, double, bool)>[];
    final Map<int, (int start, int end)> animRangeByComp = <int, (int, int)>{};
    final Map<int, List<int>> smIndicesByComp = <int, List<int>>{};
    final Map<int, Map<(int vmIdx, int propIdx), double>>
        layoutVmNumberOverridesByComp = <int, Map<(int, int), double>>{};

    for (int abIdx = 0; abIdx < effectiveArtboards.length; abIdx++) {
      final int animStart = doc.animations.length;
      final int smStart = doc.stateMachines.length;
      _lowerArtboard(
        effectiveArtboards[abIdx],
        abIdx,
        doc,
        totalArtboards: effectiveArtboards.length,
        artboardSizes: artboardSizes,
        artboardOrigins: artboardOrigins,
        artboardVmIds: artboardVmIds,
        artboardEventNames: artboardEventNames,
        artboardAnimDurationsSec: artboardAnimDurationsSec,
        converters: converters,
        imageIdByRiveAssetId: imageIdByRiveAssetId,
        imageDeclaredSizeByDocIdx: imageDeclaredSizeByDocIdx,
        fontNameByRiveAssetId: fontNameByRiveAssetId,
        fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
        nestedStateMachinesOut: nestedStateMachines,
        liveNestedSmSpecsOut: liveNestedSmSpecs,
        liveNestedSimpleSpecsOut: liveNestedSimpleSpecs,
        nestedRemapSpecsOut: nestedRemapSpecs,
        specializedListItemByHost: specializedListItemByHost,
        layoutVmNumberOverridesByComp: layoutVmNumberOverridesByComp,
        enableNativeSkins: enableNativeSkins,
      );
      animRangeByComp[abIdx] = (animStart, doc.animations.length);
      smIndicesByComp[abIdx] = <int>[
        for (int s = smStart; s < doc.stateMachines.length; s++) s,
      ];
    }

    // Resolve live NestedStateMachine target indices across all compositions.
    for (final (
          int parentCompIdx,
          int precompNodeId,
          int targetCompIdx,
          int nestedSmLocalIdx,
          List<int>? boundVmPath,
          List<NestedInputInitData> initialInputs,
          double speed,
        ) in liveNestedSmSpecs) {
      final List<int>? targetSms = smIndicesByComp[targetCompIdx];
      if (targetSms == null || targetSms.isEmpty) continue;
      final int resolvedSmIdx = nestedSmLocalIdx < targetSms.length
          ? targetSms[nestedSmLocalIdx]
          : targetSms.first;
      doc.nestedStateMachines.add(
        IrNestedStateMachine(
          compositionIndex: parentCompIdx,
          precompNodeId: precompNodeId,
          targetStateMachineIndex: resolvedSmIdx,
          boundVmPath: boundVmPath,
          initialInputs: initialInputs,
          speed: speed,
        ),
      );
    }

    // Synthesize lightweight 1-state runners for live `NestedSimpleAnimation`
    // (`tk=96`) precomp nodes so they advance independently in State Machine
    // mode and honor keyed `speed` (`prop 199`) and `isPlaying` (`prop 201`)
    // tracks (e.g. Dashboard `FAN LOOP` and `Cleaning hole` `Light 02` loops).
    final Map<(int, int), int> synthSimpleSmByCompAnim = <(int, int), int>{};
    for (final (
          int parentCompIdx,
          int precompNodeId,
          int targetCompIdx,
          int localAnimIdx,
          double speed,
          bool isPlaying,
        ) in liveNestedSimpleSpecs) {
      final (int aStart, int aEnd)? range = animRangeByComp[targetCompIdx];
      if (range == null || range.$1 >= range.$2) continue;
      final int targetAnimIdx =
          (range.$1 + localAnimIdx).clamp(range.$1, range.$2 - 1);
      final int synthSmIdx = synthSimpleSmByCompAnim.putIfAbsent(
        (targetCompIdx, targetAnimIdx),
        () {
          final int idx = doc.stateMachines.length;
          doc.stateMachines.add(
            IrStateMachine(
              name: '__nested_simple_${targetCompIdx}_$targetAnimIdx',
              compositionIndex: targetCompIdx,
              inputs: <IrStateMachineInput>[
                IrStateMachineInput(
                  name: 'speed',
                  kind: StateMachineInputKind.number,
                  defaultNumber: 1.0,
                ),
                IrStateMachineInput(
                  name: 'isPlaying',
                  kind: StateMachineInputKind.boolean,
                  defaultBool: false,
                ),
              ],
              layers: <IrStateMachineLayer>[
                IrStateMachineLayer(
                  name: 'Simple',
                  states: <IrState>[
                    IrState(kind: StateKind.entry, name: 'Entry'),
                    IrState(
                      kind: StateKind.animation,
                      name: doc.animations[targetAnimIdx].name,
                      animationIndex: targetAnimIdx,
                    ),
                  ],
                  transitions: <IrStateTransition>[
                    IrStateTransition(fromStateIndex: 0, toStateIndex: 1),
                  ],
                ),
              ],
            ),
          );
          return idx;
        },
      );
      doc.nestedStateMachines.add(
        IrNestedStateMachine(
          compositionIndex: parentCompIdx,
          precompNodeId: precompNodeId,
          targetStateMachineIndex: synthSmIdx,
          initialInputs: <NestedInputInitData>[
            NestedInputInitData(inputIndex: 0, numberValue: speed),
            NestedInputInitData(inputIndex: 1, boolValue: isPlaying),
          ],
        ),
      );
    }

    // Resolve target clip index for NestedRemapAnimation (tk=98) precomp nodes.
    for (final (
          int parentCompIdx,
          int precompNodeId,
          int targetCompIdx,
          int localAnimIdx,
        ) in nestedRemapSpecs) {
      final (int aStart, int aEnd)? range = animRangeByComp[targetCompIdx];
      if (range == null || range.$1 >= range.$2) continue;
      final int targetAnimIdx =
          (range.$1 + localAnimIdx).clamp(range.$1, range.$2 - 1);
      if (parentCompIdx >= 0 &&
          parentCompIdx < doc.compositions.length &&
          precompNodeId >= 0 &&
          precompNodeId < doc.compositions[parentCompIdx].nodes.length) {
        doc.compositions[parentCompIdx].nodes[precompNodeId]
            .precompAnimationIndex = targetAnimIdx;
      }
    }

    // Attach stable NestedStateMachine index hints (`eventFrame = nsmIdx + 1`)
    // to nested-event VmListenerActions so DCE node compaction never breaks
    // precomp matching at runtime.
    for (final IrVmListenerAction va in doc.vmListenerActions) {
      if (va.triggerKind != VmActionTriggerKind.nestedEvent) continue;
      if (va.targetNodeId <= 0 ||
          va.stateMachineIndex < 0 ||
          va.stateMachineIndex >= doc.stateMachines.length) {
        continue;
      }
      final int smComp =
          doc.stateMachines[va.stateMachineIndex].compositionIndex;
      for (int ni = 0; ni < doc.nestedStateMachines.length; ni++) {
        final IrNestedStateMachine nsm = doc.nestedStateMachines[ni];
        if (nsm.compositionIndex == smComp &&
            nsm.precompNodeId == va.targetNodeId) {
          va.eventFrame = (ni + 1).toDouble();
          break;
        }
      }
    }

    // Propagate Entry-state animations of `NestedStateMachine` (95) children
    // ONLY when live NestedStateMachines are absent (legacy fallback).
    if (doc.nestedStateMachines.isEmpty) {
      _propagateNestedStateMachineEntryPoses(
        doc: doc,
        nestedStateMachines: nestedStateMachines,
        animRangeByComp: animRangeByComp,
        smIndicesByComp: smIndicesByComp,
      );
    }

    if (doc.compositions.isNotEmpty) {
      doc.width = doc.compositions.first.width;
      doc.height = doc.compositions.first.height;
    }
    if (doc.animations.isNotEmpty) {
      doc.fps = doc.animations.first.fps;
      doc.inPoint = doc.animations.first.inPoint;
      doc.outPoint = doc.animations.first.outPoint;
    }
    return doc;
  }

  void _lowerArtboard(
    List<_RivObject> abObjs,
    int compIdx,
    IrDocument doc, {
    required int totalArtboards,
    required List<(double w, double h)> artboardSizes,
    required List<(double ox, double oy)> artboardOrigins,
    required List<int> artboardVmIds,
    required List<Map<int, String>> artboardEventNames,
    required List<List<double>> artboardAnimDurationsSec,
    required List<_RiveConverterInfo> converters,
    required Map<int, int> imageIdByRiveAssetId,
    required Map<int, (double w, double h)> imageDeclaredSizeByDocIdx,
    required Map<int, String> fontNameByRiveAssetId,
    required Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
    required List<(int parentCompIdx, int targetCompIdx, int nestedSmIdx)>
        nestedStateMachinesOut,
    required List<
            (
              int parentCompIdx,
              int precompNodeId,
              int targetCompIdx,
              int nestedSmLocalIdx,
              List<int>? boundVmPath,
              List<NestedInputInitData> initialInputs,
              double speed,
            )>
        liveNestedSmSpecsOut,
    required List<
            (
              int parentCompIdx,
              int precompNodeId,
              int targetCompIdx,
              int localAnimIdx,
              double speed,
              bool isPlaying,
            )>
        liveNestedSimpleSpecsOut,
    required List<
            (
              int parentCompIdx,
              int precompNodeId,
              int targetCompIdx,
              int localAnimIdx,
            )>
        nestedRemapSpecsOut,
    required Map<int, int> specializedListItemByHost,
    required Map<int, Map<(int vmIdx, int propIdx), double>>
        layoutVmNumberOverridesByComp,
    bool enableNativeSkins = true,
  }) {
    final _RivObject ab = abObjs.first;
    final double w = ab.flt(RivePropKey.width, 500.0);
    final double h = ab.flt(RivePropKey.height, 500.0);
    final double abOriginX = ab.flt(RivePropKey.artboardOriginX, 0.0);
    final double abOriginY = ab.flt(RivePropKey.artboardOriginY, 0.0);

    final IrComposition comp = IrComposition(
      name: ab.str(RivePropKey.name) ?? 'Artboard_$compIdx',
      width: w,
      height: h,
      clipToBounds: ab.u32(RivePropKey.clip, 1) != 0,
    );
    doc.compositions.add(comp);

    // Find boundary where scene components end and animations/state machines start.
    // All objects stay indexed in `abObjs` so ID lookups (including interpolatorId)
    // match `artboard.objects[id]` verbatim.
    int sceneEnd = abObjs.length;
    for (int i = 1; i < abObjs.length; i++) {
      final int tk = abObjs[i].typeKey;
      if (tk == RiveTypeKey.linearAnimation || tk == RiveTypeKey.stateMachine) {
        sceneEnd = i;
        break;
      }
    }

    // Build parent -> children adjacency list (in original Rive stream order)
    final Map<int, List<int>> childrenOf = <int, List<int>>{};
    final Map<int, List<int>> verticesByPathObj = <int, List<int>>{};
    final Map<int, List<int>> stopsByGradObj = <int, List<int>>{};
    final Map<int, List<int>> pathsByShapeObj = <int, List<int>>{};
    final Map<int, List<int>> fillsByContainerObj = <int, List<int>>{};
    final Map<int, List<int>> strokesByContainerObj = <int, List<int>>{};
    final Map<int, int> mutatorByPaintObj = <int, int>{};
    final Map<int, int> trimByStrokeObj = <int, int>{};
    final Map<int, int> dashEffectByStrokeObj = <int, int>{};
    final Map<int, List<int>> dashesByEffectObj = <int, List<int>>{};
    final Map<int, int> featherByPaintObj = <int, int>{};
    final Map<int, int> layoutStyleByOwnerObj = <int, int>{};
    final Map<int, List<int>> textRunsByTextObj = <int, List<int>>{};
    final Map<int, List<int>> textStylesByTextObj = <int, List<int>>{};
    final Map<int, List<int>> textStyleAxesByStyleObj = <int, List<int>>{};
    final Map<int, List<int>> clipsByNodeObj = <int, List<int>>{};
    final Map<int, int> drawRulesByNodeObj = <int, int>{};
    final Map<int, List<int>> drawTargetsByRulesObj = <int, List<int>>{};
    final Map<int, int> skinByPathObj = <int, int>{};
    final Map<int, int> meshByImageObj = <int, int>{};
    final Map<int, List<int>> meshVertsByMeshObj = <int, List<int>>{};
    final Map<int, List<int>> tendonsBySkinObj = <int, List<int>>{};
    final Map<int, int> weightByVertexObj = <int, int>{};
    final Map<int, List<int>> constraintsByOwnerObj = <int, List<int>>{};
    final List<int> joystickObjs = <int>[];
    final Map<int, (int precompNodeId, int targetCompIdx, int localAnimIdx)>
        nestedRemapToPrecompNode = <int, (int, int, int)>{};
    final Map<int, double> nestedSimpleSpeedByPrecompNode = <int, double>{};
    final Map<int, int> nestedSimpleAnimObjToPrecompNode = <int, int>{};
    final Map<int, (int precompNodeId, int inputIndex, bool isBool)>
        nestedInputByObjIdx = <int, (int, int, bool)>{};
    final Set<int> nestedTriggerObjIds = <int>{};

    for (int i = 1; i < sceneEnd; i++) {
      final _RivObject o = abObjs[i];
      final int parent = o.u32(RivePropKey.parentId, 0);
      childrenOf.putIfAbsent(parent, () => <int>[]).add(i);

      switch (o.typeKey) {
        case RiveTypeKey.straightVertex:
        case RiveTypeKey.cubicDetachedVertex:
        case RiveTypeKey.cubicMirroredVertex:
        case RiveTypeKey.cubicAsymmetricVertex:
          verticesByPathObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.gradientStop:
          stopsByGradObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.rectangle:
        case RiveTypeKey.ellipse:
        case RiveTypeKey.triangle:
        case RiveTypeKey.polygon:
        case RiveTypeKey.star:
        case RiveTypeKey.pointsPath:
          int shapeHost = parent;
          int hop = 0;
          while (shapeHost > 0 &&
              shapeHost < sceneEnd &&
              abObjs[shapeHost].typeKey != RiveTypeKey.shape &&
              hop++ < 16) {
            shapeHost = abObjs[shapeHost].u32(RivePropKey.parentId, 0);
          }
          if (shapeHost > 0 &&
              shapeHost < sceneEnd &&
              abObjs[shapeHost].typeKey == RiveTypeKey.shape) {
            pathsByShapeObj.putIfAbsent(shapeHost, () => <int>[]).add(i);
          } else {
            pathsByShapeObj.putIfAbsent(parent, () => <int>[]).add(i);
          }
        case RiveTypeKey.fill:
          fillsByContainerObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.stroke:
          strokesByContainerObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.solidColor:
        case RiveTypeKey.linearGradient:
        case RiveTypeKey.radialGradient:
          mutatorByPaintObj[parent] = i;
        case RiveTypeKey.trimPath:
          trimByStrokeObj[parent] = i;
        case 506: // DashPathEffect
          dashEffectByStrokeObj[parent] = i;
        case 507: // Dash
          dashesByEffectObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.feather:
          featherByPaintObj[parent] = i;
        case RiveTypeKey.layoutComponentStyle:
          layoutStyleByOwnerObj.putIfAbsent(parent, () => i);
        case RiveTypeKey.textValueRun:
          textRunsByTextObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.textStyle:
          textStylesByTextObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.textStyleAxis:
          textStyleAxesByStyleObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.clippingShape:
          clipsByNodeObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.drawRules:
          drawRulesByNodeObj[parent] = i;
        case RiveTypeKey.drawTarget:
          drawTargetsByRulesObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.skin:
          skinByPathObj[parent] = i;
        case RiveTypeKey.mesh:
          meshByImageObj[parent] = i;
        case RiveTypeKey.meshVertex:
        case RiveTypeKey.contourMeshVertex:
          meshVertsByMeshObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.tendon:
          tendonsBySkinObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.weight:
        case RiveTypeKey.cubicWeight:
          weightByVertexObj[parent] = i;
        case RiveTypeKey.ikConstraint:
        case RiveTypeKey.distanceConstraint:
        case RiveTypeKey.transformConstraint:
        case RiveTypeKey.translationConstraint:
        case RiveTypeKey.scaleConstraint:
        case RiveTypeKey.rotationConstraint:
        case RiveTypeKey.followPathConstraint:
          constraintsByOwnerObj.putIfAbsent(parent, () => <int>[]).add(i);
        case RiveTypeKey.joystick:
          joystickObjs.add(i);
      }
    }

    final Set<int> listenerTargetObjIds = <int>{};
    final Set<int> listenerTargetSubtreeObjIds = <int>{};
    final Set<int> listenerTargetAncestorObjIds = <int>{};
    final Set<int> alignTargetObjIds = <int>{};
    {
      void markListenerSubtree(int objIdx) {
        if (!listenerTargetSubtreeObjIds.add(objIdx)) return;
        for (final int c in childrenOf[objIdx] ?? const <int>[]) {
          markListenerSubtree(c);
        }
      }

      for (int i = sceneEnd; i < abObjs.length; i++) {
        if (abObjs[i].typeKey == RiveTypeKey.stateMachineListener) {
          final int tObj = abObjs[i].u32(RivePropKey.listenerTargetId, -1);
          if (tObj > 0 && tObj < sceneEnd) {
            listenerTargetObjIds.add(tObj);
            markListenerSubtree(tObj);
            int p = abObjs[tObj].u32(RivePropKey.parentId, 0);
            while (
                p > 0 && p < sceneEnd && listenerTargetAncestorObjIds.add(p)) {
              p = abObjs[p].u32(RivePropKey.parentId, 0);
            }
          }
        } else if (abObjs[i].typeKey == RiveTypeKey.listenerAlignTarget) {
          final int aObj = abObjs[i].u32(240, -1);
          if (aObj > 0 && aObj < sceneEnd) {
            alignTargetObjIds.add(aObj);
          }
        }
      }
    }

    // Snapshot original authored LayoutComponent / LayoutComponentStyle props
    // prior to static flex resolution so animated layout keyframes can re-solve
    // flex layout accurately at any animation frame.
    final Map<int, Map<int, Object>> origLayoutProps =
        <int, Map<int, Object>>{};
    for (int i = 0; i < sceneEnd; i++) {
      final int tk = abObjs[i].typeKey;
      if (tk == RiveTypeKey.layoutComponent ||
          tk == RiveTypeKey.layoutComponentStyle ||
          tk == RiveTypeKey.nestedArtboardLayout) {
        origLayoutProps[i] = Map<int, Object>.of(abObjs[i].props);
      }
    }

    // Resolve static Flexbox box positions/sizes for Rive LayoutComponent (409)
    // and NestedArtboardLayout (452) containers so all layout-hosted shapes,
    // bones, and nested artboards render in their authored positions.
    final Map<int, ({double x, double y, double w, double h, bool visible})>
        restFlexLayout = _resolveRiveFlexLayout(
      abObjs: abObjs,
      sceneEnd: sceneEnd,
      childrenOf: childrenOf,
      artboardWidth: w,
      artboardHeight: h,
      artboardSizes: artboardSizes,
      doc: doc,
      fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
    );

    // Apply layout-derived ViewModel number overrides (e.g. `Chest`'s measured
    // skinned path lengths `BoneTopDistance` / `BoneTopLeftDistance` via
    // `prop 781`) to DataBound `RootBone`/`Node` positions before static world
    // matrices and `FollowPathConstraint` flight paths are baked.
    final Map<(int, int), double>? hostVmNumOverrides =
        layoutVmNumberOverridesByComp[compIdx];
    if (hostVmNumOverrides != null && hostVmNumOverrides.isNotEmpty) {
      for (int i = 1; i < sceneEnd; i++) {
        final _RivObject o = abObjs[i];
        if (o.dataBinds.isEmpty) continue;
        final int tk = o.typeKey;
        if (tk != RiveTypeKey.rootBone && tk != RiveTypeKey.node) continue;
        for (final _RivObject db in o.dataBinds) {
          if ((db.u32(587, 0) & 1) != 0) continue; // source-to-target only
          if (db.u32(660, -1) >= 0) continue; // direct binding only
          final int pk = db.u32(586, -1);
          if (pk != RivePropKey.rootBoneX &&
              pk != RivePropKey.rootBoneY &&
              pk != RivePropKey.x &&
              pk != RivePropKey.y) {
            continue;
          }
          final List<int> path = db.pathIds(588);
          if (!_isValidVmPath(doc, path)) continue;
          final double? resolved = hostVmNumOverrides[(path[0], path[1])];
          if (resolved != null) {
            o.props[pk] = resolved;
          }
        }
      }
    }

    // Pre-scan animations to know which scene objects have keyframes
    // (important for clipping shapes, vertex morphing, skinning, and animated paths).
    final Set<int> keyedObjIds = <int>{};
    final Set<int> keyedTransformObjIds = <int>{};
    final Set<int> keyedRadiusVertexObjIds = <int>{};
    final Set<int> keyedActualVertexPaths = <int>{};
    final Set<int> keyedParamShapePaths = <int>{};
    final Set<int> keyedParamShapeCornerRadius = <int>{};
    final Set<int> keyedNonDistConstraintObjs = <int>{};
    final Set<int> keyedVertexPaths = <int>{...skinByPathObj.keys};
    final Map<int, Set<int>> animatedDrawRuleTargets = <int, Set<int>>{};
    {
      int curKeyObj = -1;
      int curKeyProp = -1;
      for (int i = sceneEnd; i < abObjs.length; i++) {
        final _RivObject o = abObjs[i];
        if (o.typeKey == RiveTypeKey.keyedObject) {
          curKeyObj = o.u32(RivePropKey.keyedObjectId, -1);
          curKeyProp = -1;
          if (curKeyObj >= 0 && curKeyObj < sceneEnd) {
            keyedObjIds.add(curKeyObj);
            final int tk = abObjs[curKeyObj].typeKey;
            if (tk == RiveTypeKey.straightVertex ||
                tk == RiveTypeKey.cubicDetachedVertex ||
                tk == RiveTypeKey.cubicMirroredVertex ||
                tk == RiveTypeKey.cubicAsymmetricVertex) {
              final int pPath = abObjs[curKeyObj].u32(RivePropKey.parentId, 0);
              keyedVertexPaths.add(pPath);
              keyedActualVertexPaths.add(pPath);
            }
          }
        } else if (o.typeKey == RiveTypeKey.keyedProperty &&
            curKeyObj >= 0 &&
            curKeyObj < sceneEnd) {
          final int pk = o.u32(RivePropKey.keyedPropertyKey, 0);
          curKeyProp = pk;
          final int otk = abObjs[curKeyObj].typeKey;
          if ((otk == RiveTypeKey.star ||
                  otk == RiveTypeKey.polygon ||
                  otk == RiveTypeKey.triangle) &&
              (pk == RivePropKey.paramWidth ||
                  pk == RivePropKey.paramHeight ||
                  pk == RivePropKey.width ||
                  pk == RivePropKey.height ||
                  pk == RivePropKey.polygonCornerRadius ||
                  pk == RivePropKey.starInnerRadius)) {
            keyedParamShapePaths.add(curKeyObj);
            if (pk == RivePropKey.polygonCornerRadius) {
              keyedParamShapeCornerRadius.add(curKeyObj);
            }
          }
          if (pk == RivePropKey.x ||
              pk == RivePropKey.y ||
              pk == RivePropKey.rotation ||
              pk == RivePropKey.scaleX ||
              pk == RivePropKey.scaleY) {
            keyedTransformObjIds.add(curKeyObj);
          } else if (pk == RivePropKey.vertexRadius) {
            keyedRadiusVertexObjIds.add(curKeyObj);
          } else if (pk == RivePropKey.constraintStrength ||
              pk == RivePropKey.followPathOrient ||
              pk == RivePropKey.ikInvertDirection) {
            keyedNonDistConstraintObjs.add(curKeyObj);
          }
        } else if (curKeyObj >= 0 &&
            curKeyObj < sceneEnd &&
            curKeyProp == RivePropKey.drawRulesTargetId &&
            abObjs[curKeyObj].typeKey == RiveTypeKey.drawRules &&
            o.typeKey == RiveTypeKey.keyFrameId) {
          final int defTgt =
              abObjs[curKeyObj].u32(RivePropKey.drawRulesTargetId, 0);
          final int kfTgt = o.u32(RivePropKey.kfIdValue, 0);
          animatedDrawRuleTargets
              .putIfAbsent(curKeyObj, () => <int>{defTgt})
              .add(kfTgt);
        }
      }
      // Drop rules that only ever keyframe a single constant target ID.
      animatedDrawRuleTargets.removeWhere((_, Set<int> s) => s.length < 2);
    }

    // Compute static world transforms for every scene component (used for
    // world-space ClippingShape projection).
    final List<Affine2D> staticWorld = List<Affine2D>.filled(
      sceneEnd,
      Affine2D.identity,
    );
    final List<bool> isSubtreeAnimated = List<bool>.filled(sceneEnd, false);
    void computeStaticWorld(int objIdx, Affine2D parentWorld, bool parentAnim) {
      final Affine2D local =
          objIdx == 0 ? Affine2D.identity : _objectLocalAffine(objIdx, abObjs);
      final Affine2D world = parentWorld.multiply(local);
      staticWorld[objIdx] = world;
      final bool anim = parentAnim || keyedObjIds.contains(objIdx);
      isSubtreeAnimated[objIdx] = anim;
      for (final int child in childrenOf[objIdx] ?? const <int>[]) {
        computeStaticWorld(child, world, anim);
      }
    }

    computeStaticWorld(0, Affine2D.identity, false);

    // Track object index -> IR IDs (nodes can map to multiple IR nodes if
    // DrawRules interleaves an ancestor group or ClippingShape clones a matte).
    final Map<int, List<int>> nodeIdsByObjIdx = <int, List<int>>{};
    final List<
        (
          int adjNodeId,
          int parentObjIdx,
          int lcaObjIdx,
          List<int> parentToLcaChain,
        )> clipSpaceNodes = <(int, int, int, List<int>)>[];
    final bool hasSkeletalOrConstraints =
        skinByPathObj.isNotEmpty || constraintsByOwnerObj.isNotEmpty;
    final Map<int, int> paintIdByObjIdx = <int, int>{};
    final Map<int, double> strokeWidthScaleByPaintId = <int, double>{};
    final List<(int paintId, int shapeObjIdx, double staticScale)>
        nonScaledStrokePaints = <(int, int, double)>[];
    final Map<int, int> shaderIdByObjIdx = <int, int>{};
    final Map<int, (int shaderId, int stopIndex)> stopIndexByObjIdx =
        <int, (int, int)>{};
    final Map<int, double> dashPathLenByEffectObj = <int, double>{};
    final Map<int, int> geomIdByObjIdx = <int, int>{};
    final Map<(int, PathFillRule), int> geomIdByObjAndRule =
        <(int, PathFillRule), int>{};
    final Map<int, List<int>> allGeomIdsByObjIdx = <int, List<int>>{};
    final Map<int, int> effectIdByObjIdx = <int, int>{};
    final Map<int, Map<int, int>> soloChildIndexBySoloObj =
        <int, Map<int, int>>{};
    final Map<int, Map<int, List<int>>> soloGateNodesBySoloObj =
        <int, Map<int, List<int>>>{};
    final Map<int, Map<int, List<int>>> drawRuleGateNodesByRuleObj =
        <int, Map<int, List<int>>>{};
    final Map<int, _VertexAnimBinding> vertexAnimByPathObj =
        <int, _VertexAnimBinding>{};
    final Map<int, (int geometryId, Affine2D transform, List<bool>? filletMask)>
        paramPolyAnimByPathObj = <int, (int, Affine2D, List<bool>?)>{};

    void bindNodeObj(int objIdx, int nid) {
      nodeIdsByObjIdx.putIfAbsent(objIdx, () => <int>[]).add(nid);
    }

    // Helper: create IrPaint (+ IrShader) for a Fill or Stroke object
    int? buildPaintForObj(int paintObjIdx, {List<int>? shapeGeomIds}) {
      final _RivObject po = abObjs[paintObjIdx];
      final bool isVisible = po.u32(RivePropKey.paintIsVisible, 1) != 0;
      final bool isFill = po.typeKey == RiveTypeKey.fill;
      final CodecBlendMode paintBlend = _mapRiveBlendMode(
        po.u32(RivePropKey.paintBlendMode, 3),
      );
      final int? mutIdx = mutatorByPaintObj[paintObjIdx];
      final _RivObject? mut = mutIdx != null ? abObjs[mutIdx] : null;

      int color = 0xFF747474;
      double paintOpacity = isVisible ? 1.0 : 0.0;
      int? shaderId;

      if (mut != null) {
        if (mut.typeKey == RiveTypeKey.solidColor) {
          color = mut.u32(RivePropKey.colorValue, 0xFF747474);
        } else if (mut.typeKey == RiveTypeKey.linearGradient ||
            mut.typeKey == RiveTypeKey.radialGradient) {
          final double sx = mut.flt(RivePropKey.gradStartX, 0.0);
          final double sy = mut.flt(RivePropKey.gradStartY, 0.0);
          final double ex = mut.flt(RivePropKey.gradEndX, 0.0);
          final double ey = mut.flt(RivePropKey.gradEndY, 0.0);
          paintOpacity *= mut.flt(RivePropKey.paintOpacity, 1.0);

          final List<int> stopIdxs =
              List<int>.of(stopsByGradObj[mutIdx!] ?? const <int>[]);
          // Rive sorts GradientStops ascending by position (`linear_gradient.dart:85`)
          stopIdxs.sort(
            (int a, int b) => abObjs[a]
                .flt(RivePropKey.stopPosition, 0.0)
                .compareTo(abObjs[b].flt(RivePropKey.stopPosition, 0.0)),
          );
          final List<int> colors = <int>[];
          final List<double> stops = <double>[];
          for (final int si in stopIdxs) {
            colors.add(abObjs[si].u32(RivePropKey.stopColor, 0xFFFFFFFF));
            stops.add(
              abObjs[si].flt(RivePropKey.stopPosition, 0.0).clamp(0.0, 1.0),
            );
          }
          if (colors.isEmpty) {
            colors.addAll(<int>[0xFFFFFFFF, 0xFF000000]);
            stops.addAll(<double>[0.0, 1.0]);
          } else if (colors.length == 1) {
            colors.add(colors.first);
            stops.add(1.0);
          }
          final double radius = math.sqrt(
            (ex - sx) * (ex - sx) + (ey - sy) * (ey - sy),
          );
          shaderId = doc.shaders.length;
          doc.shaders.add(
            IrShader(
              kind: mut.typeKey == RiveTypeKey.radialGradient
                  ? ShaderKind.radialGradient
                  : ShaderKind.linearGradient,
              startX: sx,
              startY: sy,
              endX: ex,
              endY: ey,
              radius: radius,
              colors: colors,
              stops: stops,
            ),
          );
          shaderIdByObjIdx[mutIdx] = shaderId;
          for (int siIdx = 0; siIdx < stopIdxs.length; siIdx++) {
            stopIndexByObjIdx[stopIdxs[siIdx]] = (shaderId, siIdx);
          }
          color = 0xFFFFFFFF;
        }
      }

      double strokeWidth = isFill ? 1.0 : po.flt(RivePropKey.thickness, 1.0);
      double strokeWidthScale = 1.0;
      double nonScaledStaticScale = 0.0;
      int nonScaledShapeObj = -1;
      if (!isFill && po.u32(RivePropKey.transformAffectsStroke, 1) == 0) {
        final int shapeObjIdx = po.u32(RivePropKey.parentId, 0);
        if (shapeObjIdx > 0 && shapeObjIdx < sceneEnd) {
          final Affine2D w = staticWorld[shapeObjIdx];
          final double sx = math.sqrt(w.a * w.a + w.b * w.b);
          final double sy = math.sqrt(w.c * w.c + w.d * w.d);
          final double avgScale = (sx + sy) * 0.5;
          nonScaledShapeObj = shapeObjIdx;
          nonScaledStaticScale = avgScale > 1e-4 ? avgScale : 1.0;
          if (avgScale > 1e-4 && (avgScale - 1.0).abs() > 1e-4) {
            strokeWidthScale = 1.0 / avgScale;
            strokeWidth *= strokeWidthScale;
          }
        }
      }

      List<double>? dashArray;
      double dashOffset = 0.0;
      if (!isFill) {
        final int? dashEffObj = dashEffectByStrokeObj[paintObjIdx];
        if (dashEffObj != null) {
          final _RivObject de = abObjs[dashEffObj];
          final List<int> dashObjs =
              dashesByEffectObj[dashEffObj] ?? const <int>[];
          final bool offsetIsPct =
              de.u32(RivePropKey.dashOffsetIsPercentage, 0) != 0;
          final bool anyDashIsPct = dashObjs.any(
            (int dObj) =>
                abObjs[dObj].u32(RivePropKey.dashLengthIsPercentage, 0) != 0,
          );
          double shapePathLen = 0.0;
          if ((offsetIsPct || anyDashIsPct) &&
              shapeGeomIds != null &&
              shapeGeomIds.isNotEmpty) {
            shapePathLen = _estimateGeometriesArcLength(doc, shapeGeomIds);
            if (shapePathLen > 1e-4) {
              dashPathLenByEffectObj[dashEffObj] = shapePathLen;
            }
          }
          // Rive `DashPath` shifts dash start forward (+offset), whereas
          // SVG/Lottie `dashOffset` shifts backward (-offset).
          final double rawOffset = de.flt(690, 0.0);
          dashOffset = -(offsetIsPct && shapePathLen > 1e-4
              ? rawOffset * shapePathLen
              : rawOffset);
          final List<double> dVals = <double>[];
          for (final int dObj in dashObjs) {
            final double rawLen = abObjs[dObj].flt(692, 0.0);
            final bool isPct =
                abObjs[dObj].u32(RivePropKey.dashLengthIsPercentage, 0) != 0;
            final double len =
                (isPct && shapePathLen > 1e-4) ? rawLen * shapePathLen : rawLen;
            if (len > 1e-3) dVals.add(len);
          }
          if (dVals.length == 1) {
            dVals.add(dVals.first);
          }
          if (dVals.isNotEmpty) {
            dashArray = dVals;
          }
        }
      }

      final int pid = doc.paints.length;
      doc.paints.add(
        IrPaint(
          style: isFill ? CodecPaintStyle.fill : CodecPaintStyle.stroke,
          color: color,
          opacity: paintOpacity,
          blendMode: paintBlend,
          shaderId: shaderId,
          strokeWidth: strokeWidth,
          strokeCap: isFill
              ? CodecStrokeCap.butt
              : CodecStrokeCap
                  .values[po.u32(RivePropKey.strokeCap, 0).clamp(0, 2)],
          strokeJoin: isFill
              ? CodecStrokeJoin.miter
              : CodecStrokeJoin
                  .values[po.u32(RivePropKey.strokeJoin, 0).clamp(0, 2)],
          dashArray: dashArray,
          dashOffset: dashOffset,
        ),
      );
      if (strokeWidthScale != 1.0) {
        strokeWidthScaleByPaintId[pid] = strokeWidthScale;
      }
      if (nonScaledShapeObj > 0) {
        nonScaledStrokePaints
            .add((pid, nonScaledShapeObj, nonScaledStaticScale));
      }
      paintIdByObjIdx[paintObjIdx] = pid;
      if (mutIdx != null) {
        paintIdByObjIdx[mutIdx] = pid;
      }
      return pid;
    }

    // Helper: build exact IrGeometry for a Rive Path child of a Shape
    int? buildGeometryForPathObj(
      int pathObjIdx, {
      PathFillRule fillRule = PathFillRule.nonZero,
      Affine2D? extraTransform,
      bool ignorePathTransform = false,
      bool allowHidden = false,
    }) {
      final _RivObject po = abObjs[pathObjIdx];
      if (!allowHidden && (po.u32(RivePropKey.pathFlags, 0) & 1) != 0) {
        return null;
      }

      final IrTransform pathTf =
          ignorePathTransform ? IrTransform() : _extractTransform(po);
      Affine2D localAffine = Affine2D.fromTransform(pathTf);
      // If this path sits under intermediate Node(s) inside a Shape (e.g.
      // `Shape -> Node -> PointsPath`), compose their relative transforms into
      // Shape-local space.
      {
        int anc = po.u32(RivePropKey.parentId, 0);
        int hop = 0;
        while (anc > 0 &&
            anc < sceneEnd &&
            abObjs[anc].typeKey != RiveTypeKey.shape &&
            hop++ < 16) {
          localAffine = _objectLocalAffine(anc, abObjs).multiply(localAffine);
          anc = abObjs[anc].u32(RivePropKey.parentId, 0);
        }
      }
      final Affine2D totalAffine = extraTransform != null
          ? extraTransform.multiply(localAffine)
          : localAffine;

      final bool isAnimParam = keyedObjIds.contains(pathObjIdx);
      final bool isAnimParamPoly = keyedParamShapePaths.contains(pathObjIdx);
      final bool isAnimVerts =
          keyedVertexPaths.contains(pathObjIdx) || isAnimParamPoly;

      // Build exact vertex path matching `rive-runtime`
      List<_RiveVertex>? verts;
      bool closed = true;

      switch (po.typeKey) {
        case RiveTypeKey.rectangle:
          final double rw =
              po.flt(RivePropKey.paramWidth, po.flt(RivePropKey.width, 0.0));
          final double rh =
              po.flt(RivePropKey.paramHeight, po.flt(RivePropKey.height, 0.0));
          final double ox = -po.flt(RivePropKey.paramOriginX, 0.5) * rw;
          final double oy = -po.flt(RivePropKey.paramOriginY, 0.5) * rh;
          final bool linked = po.u32(RivePropKey.linkCornerRadius, 1) != 0;
          final double rTL = po.flt(RivePropKey.cornerRadius, 0.0);
          final double rTR =
              linked ? rTL : po.flt(RivePropKey.cornerRadiusTR, 0.0);
          final double rBR =
              linked ? rTL : po.flt(RivePropKey.cornerRadiusBR, 0.0);
          final double rBL =
              linked ? rTL : po.flt(RivePropKey.cornerRadiusBL, 0.0);

          if (isAnimParam &&
              linked &&
              pathTf.rotation == 0 &&
              pathTf.scaleX == 1 &&
              pathTf.scaleY == 1 &&
              extraTransform == null) {
            final int gid = doc.geometries.length;
            doc.geometries.add(
              IrGeometry(
                kind: GeometryKind.rect,
                fillRule: fillRule,
                params: <double>[
                  pathTf.posX + ox,
                  pathTf.posY + oy,
                  rw,
                  rh,
                  rTL,
                  rTL,
                ],
              ),
            );
            geomIdByObjAndRule[(pathObjIdx, fillRule)] = gid;
            geomIdByObjIdx.putIfAbsent(pathObjIdx, () => gid);
            allGeomIdsByObjIdx.putIfAbsent(pathObjIdx, () => <int>[]).add(gid);
            return gid;
          }
          verts = <_RiveVertex>[
            _RiveVertex.straight(ox, oy, rTL),
            _RiveVertex.straight(ox + rw, oy, rTR),
            _RiveVertex.straight(ox + rw, oy + rh, rBR),
            _RiveVertex.straight(ox, oy + rh, rBL),
          ];

        case RiveTypeKey.ellipse:
          final double ew =
              po.flt(RivePropKey.paramWidth, po.flt(RivePropKey.width, 0.0));
          final double eh =
              po.flt(RivePropKey.paramHeight, po.flt(RivePropKey.height, 0.0));
          final double rx = ew / 2.0;
          final double ry = eh / 2.0;
          final double ox = -po.flt(RivePropKey.paramOriginX, 0.5) * ew + rx;
          final double oy = -po.flt(RivePropKey.paramOriginY, 0.5) * eh + ry;

          if (isAnimParam &&
              pathTf.rotation == 0 &&
              pathTf.scaleX == 1 &&
              pathTf.scaleY == 1 &&
              extraTransform == null) {
            final int gid = doc.geometries.length;
            doc.geometries.add(
              IrGeometry(
                kind: GeometryKind.ellipse,
                fillRule: fillRule,
                params: <double>[pathTf.posX + ox, pathTf.posY + oy, rx, ry],
              ),
            );
            geomIdByObjAndRule[(pathObjIdx, fillRule)] = gid;
            geomIdByObjIdx.putIfAbsent(pathObjIdx, () => gid);
            allGeomIdsByObjIdx.putIfAbsent(pathObjIdx, () => <int>[]).add(gid);
            return gid;
          }
          verts = <_RiveVertex>[
            _RiveVertex.cubic(
              ox,
              oy - ry,
              ox - rx * _kCircleConstant,
              oy - ry,
              ox + rx * _kCircleConstant,
              oy - ry,
            ),
            _RiveVertex.cubic(
              ox + rx,
              oy,
              ox + rx,
              oy - ry * _kCircleConstant,
              ox + rx,
              oy + ry * _kCircleConstant,
            ),
            _RiveVertex.cubic(
              ox,
              oy + ry,
              ox + rx * _kCircleConstant,
              oy + ry,
              ox - rx * _kCircleConstant,
              oy + ry,
            ),
            _RiveVertex.cubic(
              ox - rx,
              oy,
              ox - rx,
              oy + ry * _kCircleConstant,
              ox - rx,
              oy - ry * _kCircleConstant,
            ),
          ];

        case RiveTypeKey.triangle:
          final double tw =
              po.flt(RivePropKey.paramWidth, po.flt(RivePropKey.width, 0.0));
          final double th =
              po.flt(RivePropKey.paramHeight, po.flt(RivePropKey.height, 0.0));
          final double ox = -po.flt(RivePropKey.paramOriginX, 0.5) * tw;
          final double oy = -po.flt(RivePropKey.paramOriginY, 0.5) * th;
          verts = <_RiveVertex>[
            _RiveVertex.straight(ox + tw / 2.0, oy, 0.0),
            _RiveVertex.straight(ox + tw, oy + th, 0.0),
            _RiveVertex.straight(ox, oy + th, 0.0),
          ];

        case RiveTypeKey.polygon:
          final double pw =
              po.flt(RivePropKey.paramWidth, po.flt(RivePropKey.width, 0.0));
          final double ph =
              po.flt(RivePropKey.paramHeight, po.flt(RivePropKey.height, 0.0));
          final double hw = pw / 2.0;
          final double hh = ph / 2.0;
          final double ox = -po.flt(RivePropKey.paramOriginX, 0.5) * pw + hw;
          final double oy = -po.flt(RivePropKey.paramOriginY, 0.5) * ph + hh;
          final int pts = po.u32(RivePropKey.polygonPoints, 5).clamp(3, 64);
          final double cr = po.flt(RivePropKey.polygonCornerRadius, 0.0);
          verts = <_RiveVertex>[];
          double angle = -math.pi / 2.0;
          final double inc = 2.0 * math.pi / pts;
          for (int k = 0; k < pts; k++) {
            verts.add(
              _RiveVertex.straight(
                ox + math.cos(angle) * hw,
                oy + math.sin(angle) * hh,
                cr,
              ),
            );
            angle += inc;
          }

        case RiveTypeKey.star:
          final double pw =
              po.flt(RivePropKey.paramWidth, po.flt(RivePropKey.width, 0.0));
          final double ph =
              po.flt(RivePropKey.paramHeight, po.flt(RivePropKey.height, 0.0));
          final double hw = pw / 2.0;
          final double hh = ph / 2.0;
          final double ox = -po.flt(RivePropKey.paramOriginX, 0.5) * pw + hw;
          final double oy = -po.flt(RivePropKey.paramOriginY, 0.5) * ph + hh;
          final int pts = po.u32(RivePropKey.polygonPoints, 5).clamp(3, 64);
          final double cr = po.flt(RivePropKey.polygonCornerRadius, 0.0);
          final double innerRatio = po.flt(RivePropKey.starInnerRadius, 0.5);
          final double ihw = hw * innerRatio;
          final double ihh = hh * innerRatio;
          verts = <_RiveVertex>[];
          double angle = -math.pi / 2.0;
          final double inc = math.pi / pts;
          for (int k = 0; k < pts; k++) {
            verts.add(
              _RiveVertex.straight(
                ox + math.cos(angle) * hw,
                oy + math.sin(angle) * hh,
                cr,
              ),
            );
            angle += inc;
            verts.add(
              _RiveVertex.straight(
                ox + math.cos(angle) * ihw,
                oy + math.sin(angle) * ihh,
                cr,
              ),
            );
            angle += inc;
          }

        case RiveTypeKey.pointsPath:
          // `PointsPathBase.isClosedInitialValue` is `false` (`0`)!
          closed = po.u32(RivePropKey.isClosed, 0) != 0;
          final List<int> vIdxs =
              verticesByPathObj[pathObjIdx] ?? const <int>[];
          verts = <_RiveVertex>[
            for (final int vi in vIdxs) _vertexFromObj(abObjs[vi]),
          ];
      }

      if (verts == null || verts.isEmpty) return null;

      final List<_RiveVertex> pathVerts = verts;
      final List<int> pathVIdxs =
          verticesByPathObj[pathObjIdx] ?? const <int>[];
      final bool paramPolyHasRadius = isAnimParamPoly &&
          (keyedParamShapeCornerRadius.contains(pathObjIdx) ||
              pathVerts.any((_RiveVertex v) => v.radius > 0.0));
      final List<bool>? filletMask = isAnimVerts
          ? List<bool>.generate(
              pathVerts.length,
              (int i) =>
                  !pathVerts[i].isCubic &&
                  (closed || (i > 0 && i < pathVerts.length - 1)) &&
                  (paramPolyHasRadius ||
                      pathVerts[i].radius > 0.0 ||
                      (i < pathVIdxs.length &&
                          keyedRadiusVertexObjIds.contains(pathVIdxs[i]))),
              growable: false,
            )
          : null;
      final (List<int> verbs, List<double> coords) = isAnimVerts
          ? _buildUniformCubicVerticesPath(
              pathVerts,
              closed,
              filletMask: filletMask,
            )
          : _buildExactRiveVerticesPath(pathVerts, closed);
      if (!totalAffine.isIdentity) {
        totalAffine.applyToCoordinates(coords);
      }

      final int gid = doc.geometries.length;
      doc.geometries.add(
        IrGeometry(
          kind: isAnimVerts ? GeometryKind.morphPath : GeometryKind.staticPath,
          fillRule: fillRule,
          verbs: verbs,
          coordinates: coords,
        ),
      );
      if (extraTransform == null) {
        geomIdByObjAndRule[(pathObjIdx, fillRule)] = gid;
        geomIdByObjIdx.putIfAbsent(pathObjIdx, () => gid);
        allGeomIdsByObjIdx.putIfAbsent(pathObjIdx, () => <int>[]).add(gid);
        if (isAnimParamPoly) {
          paramPolyAnimByPathObj.putIfAbsent(
            pathObjIdx,
            () => (gid, totalAffine, filletMask),
          );
        } else if (isAnimVerts) {
          vertexAnimByPathObj.putIfAbsent(
            pathObjIdx,
            () => _VertexAnimBinding(
              geometryId: gid,
              vertexObjIdxs: pathVIdxs,
              closed: closed,
              transform: totalAffine,
              filletMask: filletMask,
            ),
          );
        }
      }
      return gid;
    }

    int? getOrBuildPathGeometry(
      int pathObjIdx, {
      PathFillRule fillRule = PathFillRule.nonZero,
      bool ignorePathTransform = false,
      bool allowHidden = false,
    }) {
      final int? existing = geomIdByObjAndRule[(pathObjIdx, fillRule)];
      if (existing != null) return existing;
      return buildGeometryForPathObj(
        pathObjIdx,
        fillRule: fillRule,
        ignorePathTransform: ignorePathTransform,
        allowHidden: allowHidden,
      );
    }

    // Create root Artboard node (ID 0), applying Rive's `frameOrigin` shift.
    final int artboardNodeId = comp.nodes.length;
    bindNodeObj(0, artboardNodeId);
    comp.nodes.add(
      IrNode(
        id: artboardNodeId,
        kind: NodeKind.group,
        parentId: -1,
        name: ab.str(RivePropKey.name) ?? 'Artboard',
        opacity: ab.flt(RivePropKey.opacity, 1.0),
        transform: IrTransform(posX: w * abOriginX, posY: h * abOriginY),
      ),
    );

    // Emit Artboard background Fill(s) as the FIRST child (drawn behind all
    // drawables, matching `Artboard.draw`).
    final List<int> abFills = fillsByContainerObj[0] ?? const <int>[];
    if (abFills.isNotEmpty) {
      final List<int> bgPaintIds = <int>[];
      for (final int fIdx in abFills) {
        final int? pid = buildPaintForObj(fIdx);
        if (pid != null) bgPaintIds.add(pid);
      }
      if (bgPaintIds.isNotEmpty) {
        final int bgGeomId = doc.geometries.length;
        doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[-w * abOriginX, -h * abOriginY, w, h, 0.0, 0.0],
          ),
        );
        comp.nodes.add(
          IrNode(
            id: comp.nodes.length,
            kind: NodeKind.shape,
            parentId: artboardNodeId,
            name: '__artboard_bg',
            geometryIds: <int>[bgGeomId],
            paintIds: bgPaintIds,
          ),
        );
      }
    }

    // Collect descendant Shape objects for any ClippingShape source node
    List<int> collectSourceShapes(int sourceObjIdx) {
      final List<int> result = <int>[];
      final Set<int> walkVisited = <int>{};
      void walk(int idx) {
        if (idx < 0 || idx >= sceneEnd || !walkVisited.add(idx)) return;
        if (abObjs[idx].typeKey == RiveTypeKey.shape) result.add(idx);
        for (final int c in childrenOf[idx] ?? const <int>[]) {
          walk(c);
        }
      }

      walk(sourceObjIdx);
      return result;
    }

    // Build ClippingShape masks on a target IR node (or wrap in a stationary
    // parent mask group / animated alpha matte when required).
    final Map<int, List<int>> clipBypassNodeIdsByClipObj = <int, List<int>>{};
    int attachClippingShapes({
      required int clipOwnerObjIdx,
      required int targetNodeId,
      required int parentNodeId,
      required int parentObjIdx,
    }) {
      final List<int> clips = clipsByNodeObj[clipOwnerObjIdx] ?? const <int>[];
      if (clips.isEmpty) return targetNodeId;

      final List<IrMask> staticMasksForNode = <IrMask>[];
      final List<IrMask> staticMasksForParent = <IrMask>[];
      final List<
          (
            int clipObjIdx,
            int sourceObjIdx,
            PathFillRule fillRule,
            bool clipVisAnimated
          )> animatedClips = <(int, int, PathFillRule, bool)>[];

      final bool ownerAnimated = keyedObjIds.contains(clipOwnerObjIdx);
      final Affine2D? invOwnerWorld = staticWorld[clipOwnerObjIdx].invert();
      final Affine2D? invParentWorld = staticWorld[parentObjIdx].invert();

      for (final int clipObjIdx in clips) {
        final _RivObject co = abObjs[clipObjIdx];
        final bool clipVisAnimated = keyedObjIds.contains(clipObjIdx);
        if (co.u32(RivePropKey.clippingIsVisible, 1) == 0 && !clipVisAnimated) {
          continue;
        }
        final int sourceObj = co.u32(RivePropKey.clippingSourceId, -1);
        if (sourceObj < 0 || sourceObj >= sceneEnd) continue;
        final PathFillRule rule = co.u32(RivePropKey.clippingFillRule, 0) == 1
            ? PathFillRule.evenOdd
            : PathFillRule.nonZero;

        final List<int> srcShapes = collectSourceShapes(sourceObj);
        if (srcShapes.isEmpty) {
          if (co.u32(RivePropKey.clippingIsVisible, 1) != 0 &&
              !clipVisAnimated) {
            comp.nodes[targetNodeId].visible = false;
          }
          continue;
        }

        // Collect shared ancestors between clipOwner and sourceObj so we only
        // test relative motion (shared ancestors move both identically!).
        final Set<int> ownerAncestors = <int>{};
        int curAnc = parentObjIdx;
        while (curAnc > 0 && curAnc < sceneEnd && ownerAncestors.add(curAnc)) {
          curAnc = abObjs[curAnc].u32(RivePropKey.parentId, 0);
        }
        bool isRelativelyAnimated(int obj) {
          final Set<int> seen = <int>{};
          int c = obj;
          while (c > 0 &&
              c < sceneEnd &&
              !ownerAncestors.contains(c) &&
              seen.add(c)) {
            if (keyedObjIds.contains(c)) return true;
            c = abObjs[c].u32(RivePropKey.parentId, 0);
          }
          return false;
        }

        final bool sourceAnimated = srcShapes.any(
          (int s) =>
              isRelativelyAnimated(s) ||
              (pathsByShapeObj[s]?.any(
                    (int p) =>
                        keyedObjIds.contains(p) || keyedVertexPaths.contains(p),
                  ) ??
                  false),
        );

        // Also check whether any ancestor of `clipOwnerObjIdx` strictly below
        // the LCA with `sourceObj` is animated/constrained: in Rive, ClipShape
        // is always world-space, so if a parent group translates/rotates (e.g.
        // Glass Battery's `Liquid top/bg layer`), the stationary clip must stay
        // anchored in world space via an alpha matte + space compensation node
        // rather than moving inside the parent group.
        final Set<int> sourceAncestors = <int>{0};
        {
          int sa = sourceObj;
          while (sa > 0 && sa < sceneEnd && sourceAncestors.add(sa)) {
            sa = abObjs[sa].u32(RivePropKey.parentId, 0);
          }
        }
        bool ancestorRelAnimated = false;
        {
          int pa = parentObjIdx;
          final Set<int> pSeen = <int>{};
          while (pa > 0 &&
              pa < sceneEnd &&
              !sourceAncestors.contains(pa) &&
              pSeen.add(pa)) {
            if (keyedObjIds.contains(pa) ||
                constraintsByOwnerObj.containsKey(pa)) {
              ancestorRelAnimated = true;
              break;
            }
            pa = abObjs[pa].u32(RivePropKey.parentId, 0);
          }
        }

        if (sourceAnimated || ancestorRelAnimated || clipVisAnimated) {
          animatedClips.add((clipObjIdx, sourceObj, rule, clipVisAnimated));
          continue;
        }

        // Static clip source: project into `parentObjIdx` space if owner is
        // animated (so clip stays stationary while clipped node moves inside),
        // else into `clipOwnerObjIdx` post-anchor local space.
        Affine2D? invTarget = ownerAnimated ? invParentWorld : invOwnerWorld;
        if (!ownerAnimated && invTarget != null) {
          final IrTransform nt = comp.nodes[targetNodeId].transform;
          if (nt.anchorX.abs() > 1e-4 || nt.anchorY.abs() > 1e-4) {
            invTarget = Affine2D(1.0, 0.0, 0.0, 1.0, nt.anchorX, nt.anchorY)
                .multiply(invTarget);
          }
        }
        if (invTarget == null) continue;

        // Combine all paths of all source shapes into one clip geometry
        final List<int> combinedVerbs = <int>[];
        final List<double> combinedCoords = <double>[];
        for (final int sObj in srcShapes) {
          final Affine2D rel = invTarget.multiply(staticWorld[sObj]);
          for (final int pObj in pathsByShapeObj[sObj] ?? const <int>[]) {
            final int? tmpGid = buildGeometryForPathObj(
              pObj,
              fillRule: rule,
              extraTransform: rel,
            );
            if (tmpGid != null) {
              final IrGeometry g = doc.geometries.removeLast();
              combinedVerbs.addAll(g.verbs);
              combinedCoords.addAll(g.coordinates);
            }
          }
        }
        if (combinedVerbs.isNotEmpty) {
          final int maskGid = doc.geometries.length;
          doc.geometries.add(
            IrGeometry(
              kind: GeometryKind.staticPath,
              fillRule: rule,
              verbs: combinedVerbs,
              coordinates: combinedCoords,
            ),
          );
          final IrMask mask =
              IrMask(geometryId: maskGid, mode: MaskMode.intersect);
          if (ownerAnimated) {
            staticMasksForParent.add(mask);
          } else {
            staticMasksForNode.add(mask);
          }
        }
      }

      if (staticMasksForNode.isNotEmpty) {
        comp.nodes[targetNodeId].masks.addAll(staticMasksForNode);
      }

      int outerNodeId = targetNodeId;
      if (staticMasksForParent.isNotEmpty) {
        final int wrapperId = comp.nodes.length;
        comp.nodes.add(
          IrNode(
            id: wrapperId,
            kind: NodeKind.group,
            parentId: parentNodeId,
            name: '__clip_wrap_$clipOwnerObjIdx',
            masks: staticMasksForParent,
          ),
        );
        comp.nodes[targetNodeId].parentId = wrapperId;
        outerNodeId = wrapperId;
      }

      // Handle ALL animated clip sources via nested Alpha Track Mattes
      // (`MatteMode.alpha`). `AnimationRenderer._paintNodeWithMatte` draws
      // `matteSourceNodeIndex` inside `parentObjIdx`'s current canvas space,
      // so build `srcChain` ONLY below the lowest common ancestor (`lca`) of
      // `parentObjIdx` and `sourceObj`, prepending `inv(parentObjIdx) * lca`
      // whenever `parentObjIdx != lca`.
      for (int acIdx = 0; acIdx < animatedClips.length; acIdx++) {
        final (
          int clipObjIdx,
          int sourceObj,
          PathFillRule rule,
          bool clipVisAnimated,
        ) = animatedClips[acIdx];
        if (acIdx > 0) {
          final int nextWrapId = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: nextWrapId,
              kind: NodeKind.group,
              parentId: comp.nodes[outerNodeId].parentId,
              name: '__clip_matte_nest_${clipOwnerObjIdx}_$acIdx',
            ),
          );
          comp.nodes[outerNodeId].parentId = nextWrapId;
          outerNodeId = nextWrapId;
        }
        final int whitePaintId = doc.paints.length;
        doc.paints.add(
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
        );

        final Set<int> parentAncestors = <int>{0};
        {
          int a = parentObjIdx;
          while (a > 0 && a < sceneEnd && parentAncestors.add(a)) {
            a = abObjs[a].u32(RivePropKey.parentId, 0);
          }
        }
        final List<int> srcChain = <int>[];
        final Set<int> srcVisited = <int>{};
        int cur = sourceObj;
        int lca = 0;
        while (cur > 0 && cur < sceneEnd && srcVisited.add(cur)) {
          if (parentAncestors.contains(cur)) {
            lca = cur;
            break;
          }
          srcChain.add(cur);
          cur = abObjs[cur].u32(RivePropKey.parentId, 0);
        }

        int matteParent = artboardNodeId;
        int matteRootId = -1;
        if (clipVisAnimated) {
          // Wrap the matte in a dedicated root group so a sibling bypass rect
          // can disable clipping (`clippingIsVisible == 0`) without hiding the
          // clipped content.
          final int wrapId = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: wrapId,
              kind: NodeKind.group,
              parentId: artboardNodeId,
              name: '__clip_matte_root_${clipOwnerObjIdx}_$clipObjIdx',
              isMatteSource: true,
            ),
          );
          matteRootId = wrapId;
          matteParent = wrapId;

          final int bypassGeomId = doc.geometries.length;
          doc.geometries.add(
            IrGeometry(
              kind: GeometryKind.rect,
              params: <double>[-10000.0, -10000.0, 20000.0, 20000.0, 0.0, 0.0],
            ),
          );
          final int bypassNid = comp.nodes.length;
          final bool initBypass =
              abObjs[clipObjIdx].u32(RivePropKey.clippingIsVisible, 1) == 0;
          comp.nodes.add(
            IrNode(
              id: bypassNid,
              kind: NodeKind.shape,
              parentId: wrapId,
              name: '__clip_bypass_${clipOwnerObjIdx}_$clipObjIdx',
              visible: initBypass,
              geometryIds: <int>[bypassGeomId],
              paintIds: <int>[whitePaintId],
            ),
          );
          clipBypassNodeIdsByClipObj
              .putIfAbsent(clipObjIdx, () => <int>[])
              .add(bypassNid);
        }

        if (parentObjIdx != lca) {
          final List<int> parentToLcaChain = <int>[];
          final Set<int> pSeen = <int>{};
          int pCur = parentObjIdx;
          while (
              pCur > 0 && pCur < sceneEnd && pCur != lca && pSeen.add(pCur)) {
            parentToLcaChain.add(pCur);
            pCur = abObjs[pCur].u32(RivePropKey.parentId, 0);
          }
          // Factor `inv(W_parent) * W_lca` into per-link inverse nodes
          // `inv(M_{p_0}) * inv(M_{p_1}) * ... * inv(M_{p_{k-1}})` so
          // independent SM layers animating different ancestors in the chain
          // (e.g. motionPath on one ancestor + bobbing/scale on a child)
          // compose cleanly without overwriting each other's matte space.
          for (int ci = 0; ci < parentToLcaChain.length; ci++) {
            final int stepObj = parentToLcaChain[ci];
            final int stepPar = (ci + 1 < parentToLcaChain.length)
                ? parentToLcaChain[ci + 1]
                : lca;
            final bool stepAnimated = keyedObjIds.contains(stepObj);
            final Affine2D? invStep = staticWorld[stepObj].invert();
            final Affine2D stepRel = invStep != null
                ? invStep.multiply(staticWorld[stepPar])
                : Affine2D.identity;
            final bool stepIsIdent = invStep != null &&
                (stepRel.a - 1.0).abs() < 1e-4 &&
                stepRel.b.abs() < 1e-4 &&
                stepRel.c.abs() < 1e-4 &&
                (stepRel.d - 1.0).abs() < 1e-4 &&
                stepRel.tx.abs() < 1e-3 &&
                stepRel.ty.abs() < 1e-3;
            if (!stepIsIdent || stepAnimated || hasSkeletalOrConstraints) {
              final dec = _decomposeAffine(stepRel);
              final int adjId = comp.nodes.length;
              comp.nodes.add(
                IrNode(
                  id: adjId,
                  kind: NodeKind.group,
                  parentId: matteParent,
                  name: '__clip_matte_space_${clipOwnerObjIdx}_$stepObj',
                  isMatteSource: matteRootId == -1,
                  transform: IrTransform(
                    posX: dec.x,
                    posY: dec.y,
                    rotation: dec.rotation,
                    scaleX: dec.scaleX,
                    scaleY: dec.scaleY,
                    skew: dec.skew,
                  ),
                ),
              );
              if (matteRootId == -1) matteRootId = adjId;
              matteParent = adjId;
              clipSpaceNodes.add((adjId, stepObj, stepPar, <int>[stepObj]));
            }
          }
        }

        void emitMatteShapeContent(
          int shapeObj,
          int matteNodeId,
          PathFillRule rule,
        ) {
          final List<int> sPaths = pathsByShapeObj[shapeObj] ?? const <int>[];
          final bool hasAnimPathTf = sPaths.any(keyedTransformObjIds.contains);
          if (hasAnimPathTf) {
            comp.nodes[matteNodeId].kind = NodeKind.group;
            for (final int pObj in sPaths) {
              final bool animTf = keyedTransformObjIds.contains(pObj);
              final int? gid = getOrBuildPathGeometry(
                pObj,
                fillRule: rule,
                ignorePathTransform: animTf,
              );
              if (gid != null) {
                final int childNid = comp.nodes.length;
                comp.nodes.add(
                  IrNode(
                    id: childNid,
                    kind: NodeKind.shape,
                    parentId: matteNodeId,
                    name: '__clip_matte_path_${clipOwnerObjIdx}_$pObj',
                    transform: animTf
                        ? _extractTransform(abObjs[pObj])
                        : IrTransform(),
                    geometryIds: <int>[gid],
                    paintIds: <int>[whitePaintId],
                  ),
                );
                if (animTf) {
                  bindNodeObj(pObj, childNid);
                }
              }
            }
          } else {
            final List<int> gids = <int>[];
            for (final int pObj in sPaths) {
              final int? gid = getOrBuildPathGeometry(
                pObj,
                fillRule: rule,
                ignorePathTransform: false,
              );
              if (gid != null) gids.add(gid);
            }
            comp.nodes[matteNodeId].geometryIds.addAll(gids);
            if (gids.isNotEmpty) {
              comp.nodes[matteNodeId].paintIds.add(whitePaintId);
            }
          }
        }

        // Preserve all intermediate sub-group transforms between a Group
        // `sourceObj` and its descendant clip shapes (e.g. Glass Battery's
        // `Liquid BG` clipping against Group 75 whose sub-groups translate by
        // `(-43.9, -71.0)`).
        void emitDescendantMatteShapes(
          int rootObj,
          int rootMatteNid,
          PathFillRule rule,
        ) {
          final Map<int, int> descNodeByObj = <int, int>{rootObj: rootMatteNid};
          for (final int sObj in collectSourceShapes(rootObj)) {
            if (sObj == rootObj) continue;
            final List<int> chain = <int>[];
            int c = sObj;
            final Set<int> seen = <int>{};
            while (c > 0 && c < sceneEnd && c != rootObj && seen.add(c)) {
              chain.add(c);
              c = abObjs[c].u32(RivePropKey.parentId, 0);
            }
            if (c != rootObj) continue;
            int pNid = rootMatteNid;
            for (int ci = chain.length - 1; ci >= 0; ci--) {
              final int mObj = chain[ci];
              final bool isLeafShape = ci == 0;
              if (!isLeafShape) {
                final int? existing = descNodeByObj[mObj];
                if (existing != null) {
                  pNid = existing;
                } else {
                  final int midNid = comp.nodes.length;
                  comp.nodes.add(
                    IrNode(
                      id: midNid,
                      kind: NodeKind.group,
                      parentId: pNid,
                      name: '__clip_matte_grp_${clipOwnerObjIdx}_$mObj',
                      transform: _extractBoneOrNodeTransform(mObj, abObjs),
                    ),
                  );
                  bindNodeObj(mObj, midNid);
                  descNodeByObj[mObj] = midNid;
                  pNid = midNid;
                }
              } else {
                final int snid = comp.nodes.length;
                comp.nodes.add(
                  IrNode(
                    id: snid,
                    kind: NodeKind.shape,
                    parentId: pNid,
                    name: '__clip_matte_shape_$sObj',
                    transform: _extractBoneOrNodeTransform(sObj, abObjs),
                  ),
                );
                emitMatteShapeContent(sObj, snid, rule);
                bindNodeObj(sObj, snid);
                descNodeByObj[sObj] = snid;
              }
            }
          }
        }

        // If `sourceObj == lca` (clip source is an ancestor of the clipped
        // node), still emit `sourceObj`'s own shapes in local `lca` space.
        if (srcChain.isEmpty && sourceObj > 0 && sourceObj < sceneEnd) {
          final int nid = comp.nodes.length;
          final bool isShape = abObjs[sourceObj].typeKey == RiveTypeKey.shape;
          comp.nodes.add(
            IrNode(
              id: nid,
              kind: isShape ? NodeKind.shape : NodeKind.group,
              parentId: matteParent,
              name: '__clip_matte_${clipOwnerObjIdx}_$sourceObj',
              isMatteSource: matteRootId == -1,
            ),
          );
          if (isShape) {
            emitMatteShapeContent(sourceObj, nid, rule);
          } else {
            emitDescendantMatteShapes(sourceObj, nid, rule);
          }
          if (matteRootId == -1) matteRootId = nid;
          matteParent = nid;
        }

        for (int k = srcChain.length - 1; k >= 0; k--) {
          final int aObj = srcChain[k];
          final _RivObject ao = abObjs[aObj];
          final int nid = comp.nodes.length;
          final bool isSource = k == 0;
          final bool isShape = ao.typeKey == RiveTypeKey.shape;
          comp.nodes.add(
            IrNode(
              id: nid,
              kind: isShape ? NodeKind.shape : NodeKind.group,
              parentId: matteParent,
              name: '__clip_matte_${clipOwnerObjIdx}_$aObj',
              isMatteSource: matteRootId == -1,
              transform: _extractBoneOrNodeTransform(aObj, abObjs),
            ),
          );
          if (isShape) emitMatteShapeContent(aObj, nid, rule);
          if (matteRootId == -1) matteRootId = nid;
          bindNodeObj(aObj, nid);
          matteParent = nid;
          if (isSource && !isShape) {
            emitDescendantMatteShapes(sourceObj, nid, rule);
          }
        }
        if (matteRootId >= 0) {
          comp.nodes[outerNodeId].matteMode = MatteMode.alpha;
          comp.nodes[outerNodeId].matteSourceNodeId = matteRootId;
        }
      }

      return outerNodeId;
    }

    // Helper: attach fills, strokes, Feather (533) outer/inner blur effects,
    // per-fill blendModes (747), and TrimPath strokes to a Shape or
    // LayoutComponent background node.
    void attachPaintsToShapeNode({
      required int containerObjIdx,
      required int targetShapeNodeId,
      required int shapeNodeId,
      required int parentNodeId,
      required int? singleAnimatedPathObjIdx,
      int? splitMatteGroupId,
    }) {
      final _RivObject so = abObjs[containerObjIdx];
      final List<int> fills =
          fillsByContainerObj[containerObjIdx] ?? const <int>[];
      final List<int> strokes =
          strokesByContainerObj[containerObjIdx] ?? const <int>[];
      final List<int> geomIds = comp.nodes[targetShapeNodeId].geometryIds;
      if (geomIds.isEmpty) return;

      final List<(int paintId, int? featherObjIdx, CodecBlendMode blend)>
          orderedFills = <(int, int?, CodecBlendMode)>[];
      final List<int> plainFillPaintIds = <int>[];
      final List<(int paintId, int? featherObjIdx, CodecBlendMode blend)>
          specialFills = <(int, int?, CodecBlendMode)>[];
      bool seenSpecialFill = false;
      bool specialBeforePlain = false;

      for (final int fIdx in fills) {
        final int? pid = buildPaintForObj(fIdx);
        if (pid == null) continue;
        final int? featherObjIdx = featherByPaintObj[fIdx];
        final CodecBlendMode fillBlend = _mapRiveBlendMode(
          abObjs[fIdx].u32(RivePropKey.paintBlendMode, 3),
        );
        orderedFills.add((pid, featherObjIdx, fillBlend));
        if (featherObjIdx != null || fillBlend != CodecBlendMode.srcOver) {
          seenSpecialFill = true;
          specialFills.add((pid, featherObjIdx, fillBlend));
        } else {
          if (seenSpecialFill) specialBeforePlain = true;
          plainFillPaintIds.add(pid);
        }
      }

      // Build strokes and inspect TrimPath, Feather (533), and per-stroke blendMode (747)
      final List<
          (
            int paintId,
            int? trimFxId,
            int? featherObjIdx,
            CodecBlendMode blend
          )> orderedStrokes = <(int, int?, int?, CodecBlendMode)>[];
      final List<int> plainStrokePaintIds = <int>[];
      final List<(int paintId, int trimFxId)> trimmedStrokes = <(int, int)>[];
      final List<
          (
            int paintId,
            int? trimFxId,
            int? featherObjIdx,
            CodecBlendMode blend
          )> specialStrokes = <(int, int?, int?, CodecBlendMode)>[];
      bool seenNonPlainStroke = false;
      bool strokeOrderSensitive = false;

      for (final int sIdx in strokes) {
        final int? pid = buildPaintForObj(sIdx, shapeGeomIds: geomIds);
        if (pid == null) continue;
        int? featherObjIdx = featherByPaintObj[sIdx];
        if (featherObjIdx != null) {
          final _RivObject fo = abObjs[featherObjIdx];
          final double fSigma = fo.flt(RivePropKey.featherStrength, 12.0) * 0.5;
          final double fOffX = fo.flt(RivePropKey.featherOffsetX, 0.0);
          final double fOffY = fo.flt(RivePropKey.featherOffsetY, 0.0);
          if (fSigma <= 0.25 &&
              !keyedObjIds.contains(featherObjIdx) &&
              fOffX == 0.0 &&
              fOffY == 0.0) {
            featherObjIdx = null;
          }
        }
        final CodecBlendMode strokeBlend = _mapRiveBlendMode(
          abObjs[sIdx].u32(RivePropKey.paintBlendMode, 3),
        );
        final int? trimObjIdx = trimByStrokeObj[sIdx];
        int? trimFxId;
        if (trimObjIdx != null) {
          final _RivObject to = abObjs[trimObjIdx];
          final int modeRaw = to.u32(RivePropKey.trimMode, 0);
          // In `package:rive`, `TrimPath` always trims when attached to a
          // Stroke (even when `modeValue == 0`, treated as synchronized).
          final int fxId = doc.effects.length;
          doc.effects.add(
            IrEffect(
              kind: EffectKind.trimPath,
              params: <double>[
                to.flt(RivePropKey.trimStart, 0.0),
                to.flt(RivePropKey.trimEnd, 0.0),
                to.flt(RivePropKey.trimOffset, 0.0),
              ],
              intParams: <int>[
                // Rive TrimPathMode: 1 = sequential (individually),
                // 0 or 2 = synchronized (simultaneously).
                modeRaw == 1
                    ? TrimPathMode.individually.index
                    : TrimPathMode.simultaneously.index,
              ],
            ),
          );
          effectIdByObjIdx[trimObjIdx] = fxId;
          trimFxId = fxId;
        }
        orderedStrokes.add((pid, trimFxId, featherObjIdx, strokeBlend));
        if (featherObjIdx != null || strokeBlend != CodecBlendMode.srcOver) {
          seenNonPlainStroke = true;
          specialStrokes.add((pid, trimFxId, featherObjIdx, strokeBlend));
        } else if (trimFxId != null) {
          seenNonPlainStroke = true;
          trimmedStrokes.add((pid, trimFxId));
        } else {
          if (seenNonPlainStroke) strokeOrderSensitive = true;
          plainStrokePaintIds.add(pid);
        }
      }

      // Helper to build a Rive-accurate Inner Feather complement path:
      // `Rect(bounds.pad(strength * 1.5 + max(|offX|,|offY|) + 4)) XOR (path + offset)`
      // matching `Feather::rebuildInnerPath` (`feather.cpp:73-89`). Returns
      // `null` if any geometry is animated/skinned (caller falls back to stroke).
      int? buildInnerFeatherComplement(
        List<int> shapeGeomIds,
        double localOffX,
        double localOffY,
        double strength,
      ) {
        // Multi-path shapes (e.g. branching wooden staff) may have overlapping
        // sub-geometries whose concatenated contours would invert fill parity
        // under `evenOdd`; route them to the live inner-feather path which
        // computes `PathOperation.union` before building the complement.
        if (shapeGeomIds.length > 1) {
          return null;
        }
        // Dynamic-size LayoutComponents (e.g. DataBound energy/progress bar
        // width) resize their `rect` geometry at runtime via
        // `DataBindTargetKind.layoutWidth`; baking a static complement cutout
        // freezes the cutout at the authoring width and causes dark artifacts
        // when the bar grows beyond it. Fall back to the live-resizing clipped
        // perimeter stroke on `geomIds` instead.
        if (abObjs[containerObjIdx].typeKey == RiveTypeKey.layoutComponent &&
            abObjs[containerObjIdx].dataBinds.any(
                  (_RivObject db) =>
                      (db.u32(587, 0) & 1) == 0 &&
                      (db.u32(586, -1) == RivePropKey.width ||
                          db.u32(586, -1) == RivePropKey.height),
                )) {
          return null;
        }
        final List<int> innerVerbs = <int>[];
        final List<double> innerCoords = <double>[];
        double minX = double.infinity;
        double minY = double.infinity;
        double maxX = double.negativeInfinity;
        double maxY = double.negativeInfinity;

        void recordPt(double x, double y) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }

        void addShiftedPt(double x, double y) {
          recordPt(x, y);
          innerCoords
            ..add(x + localOffX)
            ..add(y + localOffY);
        }

        for (final int gid in shapeGeomIds) {
          if (gid < 0 || gid >= doc.geometries.length) return null;
          final IrGeometry g = doc.geometries[gid];
          switch (g.kind) {
            case GeometryKind.staticPath:
              innerVerbs.addAll(g.verbs);
              for (int i = 0; i + 1 < g.coordinates.length; i += 2) {
                addShiftedPt(g.coordinates[i], g.coordinates[i + 1]);
              }
            case GeometryKind.rect:
              if (g.params.length < 4) return null;
              final double rx = g.params[0];
              final double ry = g.params[1];
              final double rw = g.params[2];
              final double rh = g.params[3];
              final double radX = (g.params.length > 4 ? g.params[4] : 0.0)
                  .clamp(0.0, rw * 0.5);
              final double radY = (g.params.length > 5 ? g.params[5] : radX)
                  .clamp(0.0, rh * 0.5);
              if (radX <= 1e-4 && radY <= 1e-4) {
                innerVerbs.addAll(<int>[
                  PathVerb.moveTo,
                  PathVerb.lineTo,
                  PathVerb.lineTo,
                  PathVerb.lineTo,
                  PathVerb.close,
                ]);
                addShiftedPt(rx, ry);
                addShiftedPt(rx + rw, ry);
                addShiftedPt(rx + rw, ry + rh);
                addShiftedPt(rx, ry + rh);
              } else {
                final double kx = radX * _kCircleConstant;
                final double ky = radY * _kCircleConstant;
                final double x0 = rx;
                final double y0 = ry;
                final double x1 = rx + rw;
                final double y1 = ry + rh;
                innerVerbs.addAll(<int>[
                  PathVerb.moveTo,
                  PathVerb.lineTo,
                  PathVerb.cubicTo,
                  PathVerb.lineTo,
                  PathVerb.cubicTo,
                  PathVerb.lineTo,
                  PathVerb.cubicTo,
                  PathVerb.lineTo,
                  PathVerb.cubicTo,
                  PathVerb.close,
                ]);
                addShiftedPt(x0 + radX, y0);
                addShiftedPt(x1 - radX, y0);
                addShiftedPt(x1 - radX + kx, y0);
                addShiftedPt(x1, y0 + radY - ky);
                addShiftedPt(x1, y0 + radY);
                addShiftedPt(x1, y1 - radY);
                addShiftedPt(x1, y1 - radY + ky);
                addShiftedPt(x1 - radX + kx, y1);
                addShiftedPt(x1 - radX, y1);
                addShiftedPt(x0 + radX, y1);
                addShiftedPt(x0 + radX - kx, y1);
                addShiftedPt(x0, y1 - radY + ky);
                addShiftedPt(x0, y1 - radY);
                addShiftedPt(x0, y0 + radY);
                addShiftedPt(x0, y0 + radY - ky);
                addShiftedPt(x0 + radX - kx, y0);
                addShiftedPt(x0 + radX, y0);
              }
            case GeometryKind.ellipse:
              if (g.params.length < 4) return null;
              final double cx = g.params[0];
              final double cy = g.params[1];
              final double erx = g.params[2];
              final double ery = g.params[3];
              final double kx = erx * _kCircleConstant;
              final double ky = ery * _kCircleConstant;
              innerVerbs.addAll(<int>[
                PathVerb.moveTo,
                PathVerb.cubicTo,
                PathVerb.cubicTo,
                PathVerb.cubicTo,
                PathVerb.cubicTo,
                PathVerb.close,
              ]);
              addShiftedPt(cx, cy - ery);
              addShiftedPt(cx + kx, cy - ery);
              addShiftedPt(cx + erx, cy - ky);
              addShiftedPt(cx + erx, cy);
              addShiftedPt(cx + erx, cy + ky);
              addShiftedPt(cx + kx, cy + ery);
              addShiftedPt(cx, cy + ery);
              addShiftedPt(cx - kx, cy + ery);
              addShiftedPt(cx - erx, cy + ky);
              addShiftedPt(cx - erx, cy);
              addShiftedPt(cx - erx, cy - ky);
              addShiftedPt(cx - kx, cy - ery);
              addShiftedPt(cx, cy - ery);
            default:
              return null;
          }
        }
        if (!minX.isFinite || !maxX.isFinite || innerVerbs.isEmpty) {
          return null;
        }
        final double pad = math.max(strength * 1.5, 4.0) +
            math.max(localOffX.abs(), localOffY.abs()) +
            4.0;
        final double ox0 = minX - pad;
        final double oy0 = minY - pad;
        final double ox1 = maxX + pad;
        final double oy1 = maxY + pad;
        final List<int> compVerbs = <int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
          ...innerVerbs,
        ];
        final List<double> compCoords = <double>[
          ox0,
          oy0,
          ox1,
          oy0,
          ox1,
          oy1,
          ox0,
          oy1,
          ...innerCoords,
        ];
        final int compGid = doc.geometries.length;
        doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.staticPath,
            fillRule: PathFillRule.evenOdd,
            verbs: compVerbs,
            coordinates: compCoords,
          ),
        );
        return compGid;
      }

      // Helper to emit a single feathered / blended fill as a child of
      // `targetShapeNodeId`.
      void emitSpecialFillChild(
        int pid,
        int? fObjIdx,
        CodecBlendMode fillBlend,
        int si,
      ) {
        // When `fillBlend` is hoisted onto the child `IrNode.blendMode`, clear
        // the duplicate `paint.blendMode` so `AnimationRenderer` can fold
        // blendMode directly onto `Paint` without redundant `saveLayer`s.
        if (fillBlend != CodecBlendMode.srcOver) {
          doc.paints[pid].blendMode = CodecBlendMode.srcOver;
        }
        if (fObjIdx == null) {
          final int blendNid = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: blendNid,
              kind: NodeKind.shape,
              parentId: targetShapeNodeId,
              name: '__fill_blend_${containerObjIdx}_$si',
              blendMode: fillBlend,
              geometryIds: List<int>.of(geomIds),
              paintIds: <int>[pid],
            ),
          );
          return;
        }
        final _RivObject fo = abObjs[fObjIdx];
        final double strength = fo.flt(RivePropKey.featherStrength, 12.0);
        final double offX = fo.flt(RivePropKey.featherOffsetX, 0.0);
        final double offY = fo.flt(RivePropKey.featherOffsetY, 0.0);
        final bool isInner = fo.u32(RivePropKey.featherInner, 0) != 0;
        // Rive `Feather.space` (`prop 748`): 0 = TransformSpace::world (default),
        // 1 = TransformSpace::local. Transform world offset into shape-local
        // direction space (`feather.cpp:80-84`, `shape_paint.cpp:91-104`).
        final int space = fo.u32(RivePropKey.featherSpace, 0);
        double localOffX = offX;
        double localOffY = offY;
        if (space == 0 && (offX != 0.0 || offY != 0.0)) {
          final Affine2D? invW = staticWorld[containerObjIdx].invert();
          if (invW != null) {
            localOffX = invW.a * offX + invW.c * offY;
            localOffY = invW.b * offX + invW.d * offY;
          }
        }
        // Rive `draw.cpp:319`: `featherRadius = paintFeather * (STDDEVS / 2)`,
        // so `sigma = paintFeather * 0.5` in shape-local space.
        final double sigma = strength * 0.5;
        if (isInner) {
          final int? compGid = splitMatteGroupId != null
              ? null
              : buildInnerFeatherComplement(
                  geomIds,
                  localOffX,
                  localOffY,
                  strength,
                );
          if (compGid != null) {
            final List<int> fxIds = <int>[];
            if (sigma > 0.25 || keyedObjIds.contains(fObjIdx)) {
              final int blurFxId = doc.effects.length;
              doc.effects.add(
                IrEffect(
                  kind: EffectKind.gaussianBlur,
                  params: <double>[sigma, sigma],
                ),
              );
              effectIdByObjIdx[fObjIdx] = blurFxId;
              fxIds.add(blurFxId);
            }
            final int clipGrpId = comp.nodes.length;
            comp.nodes.add(
              IrNode(
                id: clipGrpId,
                kind: NodeKind.group,
                parentId: targetShapeNodeId,
                name: '__inner_feather_clip_${containerObjIdx}_$si',
                masks: <IrMask>[
                  for (final int gid in geomIds)
                    IrMask(geometryId: gid, mode: MaskMode.add),
                ],
              ),
            );
            final int rimNid = comp.nodes.length;
            comp.nodes.add(
              IrNode(
                id: rimNid,
                kind: NodeKind.shape,
                parentId: clipGrpId,
                name: '__inner_feather_rim_${containerObjIdx}_$si',
                blendMode: fillBlend,
                geometryIds: <int>[compGid],
                paintIds: <int>[pid],
                effectIds: fxIds,
              ),
            );
          } else {
            // Live inner feather (`intParams: [1]`): dynamic/skinned/morphed
            // shapes, resizing LayoutComponents, and split multi-path gradient
            // matte shapes build the exact `evenOdd` complement + clipPath at
            // paint time in `AnimationRenderer` using `params = [sigma, sigma,
            // localOffX, localOffY]`.
            final int liveFxId = doc.effects.length;
            doc.effects.add(
              IrEffect(
                kind: EffectKind.gaussianBlur,
                params: <double>[sigma, sigma, localOffX, localOffY],
                intParams: <int>[1],
              ),
            );
            effectIdByObjIdx[fObjIdx] = liveFxId;
            final int rimNid = comp.nodes.length;
            comp.nodes.add(
              IrNode(
                id: rimNid,
                kind: NodeKind.shape,
                parentId: targetShapeNodeId,
                name: '__inner_feather_rim_${containerObjIdx}_$si',
                blendMode: fillBlend,
                matteMode: splitMatteGroupId != null
                    ? MatteMode.alpha
                    : MatteMode.none,
                matteSourceNodeId: splitMatteGroupId ?? -1,
                geometryIds: splitMatteGroupId != null
                    ? const <int>[]
                    : List<int>.of(geomIds),
                paintIds: <int>[pid],
                effectIds: <int>[liveFxId],
              ),
            );
          }
        } else {
          final List<int> fxIds = <int>[];
          if (sigma > 0.25 || keyedObjIds.contains(fObjIdx)) {
            final int blurFxId = doc.effects.length;
            doc.effects.add(
              IrEffect(
                kind: EffectKind.gaussianBlur,
                params: <double>[sigma, sigma],
              ),
            );
            effectIdByObjIdx[fObjIdx] = blurFxId;
            fxIds.add(blurFxId);
          }
          final int outerNid = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: outerNid,
              kind: NodeKind.shape,
              parentId: targetShapeNodeId,
              name: '__outer_feather_${containerObjIdx}_$si',
              blendMode: fillBlend,
              transform: IrTransform(posX: localOffX, posY: localOffY),
              geometryIds: List<int>.of(geomIds),
              paintIds: <int>[pid],
              effectIds: fxIds,
            ),
          );
        }
      }

      // Helper to emit a single feathered / blended stroke (with optional
      // TrimPath) as a local child of `targetShapeNodeId`.
      void emitSpecialStrokeChild(
        int spid,
        int? tfx,
        int? fObjIdx,
        CodecBlendMode sBlend,
        int si,
      ) {
        double localOffX = 0.0;
        double localOffY = 0.0;
        final List<int> fxIds = <int>[if (tfx != null) tfx];
        if (fObjIdx != null) {
          final _RivObject fo = abObjs[fObjIdx];
          final double offX = fo.flt(RivePropKey.featherOffsetX, 0.0);
          final double offY = fo.flt(RivePropKey.featherOffsetY, 0.0);
          final int space = fo.u32(RivePropKey.featherSpace, 0);
          localOffX = offX;
          localOffY = offY;
          if (space == 0 && (offX != 0.0 || offY != 0.0)) {
            final Affine2D? invW = staticWorld[containerObjIdx].invert();
            if (invW != null) {
              localOffX = invW.a * offX + invW.c * offY;
              localOffY = invW.b * offX + invW.d * offY;
            }
          }
          final double strength = fo.flt(RivePropKey.featherStrength, 12.0);
          final double sigma = strength * 0.5;
          if (sigma > 0.25 || keyedObjIds.contains(fObjIdx)) {
            // Match `rive_render_paint.hpp:56-63`: feathered strokes always
            // use round cap and join.
            doc.paints[spid].strokeCap = CodecStrokeCap.round;
            doc.paints[spid].strokeJoin = CodecStrokeJoin.round;
            final int blurFxId = doc.effects.length;
            doc.effects.add(
              IrEffect(
                kind: EffectKind.gaussianBlur,
                params: <double>[sigma, sigma],
              ),
            );
            effectIdByObjIdx[fObjIdx] = blurFxId;
            fxIds.add(blurFxId);
          }
        }
        final int strokeNid = comp.nodes.length;
        comp.nodes.add(
          IrNode(
            id: strokeNid,
            kind: NodeKind.shape,
            parentId: targetShapeNodeId,
            name: '__special_stroke_${containerObjIdx}_$si',
            blendMode: sBlend,
            transform: IrTransform(posX: localOffX, posY: localOffY),
            geometryIds: List<int>.of(geomIds),
            paintIds: <int>[spid],
            effectIds: fxIds,
          ),
        );
      }

      // When a feathered or custom-blend fill precedes a plain fill (e.g. a
      // dark outer glow/shadow behind a bright base fill in `Rewards` Heart,
      // Button, and Chest), OR a feathered/trimmed stroke precedes a plain
      // stroke, emit every fill and stroke as ordered child shape nodes under
      // `targetShapeNodeId` so authored paint order is preserved while keeping
      // masks, mattes, transforms, and skin bindings anchored on
      // `targetShapeNodeId`.
      if (specialBeforePlain || strokeOrderSensitive) {
        for (int fi = 0; fi < orderedFills.length; fi++) {
          final (int pid, int? fObjIdx, CodecBlendMode fillBlend) =
              orderedFills[fi];
          if (fObjIdx != null || fillBlend != CodecBlendMode.srcOver) {
            emitSpecialFillChild(pid, fObjIdx, fillBlend, fi);
          } else {
            final int fillNid = comp.nodes.length;
            comp.nodes.add(
              IrNode(
                id: fillNid,
                kind: NodeKind.shape,
                parentId: targetShapeNodeId,
                name: '__fill_ordered_${containerObjIdx}_$fi',
                geometryIds: List<int>.of(geomIds),
                paintIds: <int>[pid],
              ),
            );
          }
        }
        for (int si = 0; si < orderedStrokes.length; si++) {
          final (int spid, int? tfx, int? fObjIdx, CodecBlendMode sBlend) =
              orderedStrokes[si];
          if (fObjIdx != null || sBlend != CodecBlendMode.srcOver) {
            emitSpecialStrokeChild(spid, tfx, fObjIdx, sBlend, si);
          } else if (tfx != null) {
            final int strokeNid = comp.nodes.length;
            comp.nodes.add(
              IrNode(
                id: strokeNid,
                kind: NodeKind.shape,
                parentId: targetShapeNodeId,
                name: '${so.str(RivePropKey.name) ?? 'Shape'}_trimStroke',
                geometryIds: List<int>.of(geomIds),
                paintIds: <int>[spid],
                effectIds: <int>[tfx],
              ),
            );
          } else {
            final int strokeNid = comp.nodes.length;
            comp.nodes.add(
              IrNode(
                id: strokeNid,
                kind: NodeKind.shape,
                parentId: targetShapeNodeId,
                name: '__stroke_ordered_${containerObjIdx}_$si',
                geometryIds: List<int>.of(geomIds),
                paintIds: <int>[spid],
              ),
            );
          }
        }
        return;
      }

      // Fast path: single outer-feathered / blended fill with no other paints
      // attaches directly onto `targetShapeNodeId` (zero extra nodes).
      if (plainFillPaintIds.isEmpty &&
          plainStrokePaintIds.isEmpty &&
          trimmedStrokes.isEmpty &&
          specialStrokes.isEmpty &&
          specialFills.length == 1) {
        final (int pid, int? fObjIdx, CodecBlendMode fillBlend) =
            specialFills.first;
        final bool isInner = fObjIdx != null &&
            abObjs[fObjIdx].u32(RivePropKey.featherInner, 0) != 0;
        final double offX = fObjIdx != null
            ? abObjs[fObjIdx].flt(RivePropKey.featherOffsetX, 0.0)
            : 0.0;
        final double offY = fObjIdx != null
            ? abObjs[fObjIdx].flt(RivePropKey.featherOffsetY, 0.0)
            : 0.0;
        if (!isInner && offX == 0.0 && offY == 0.0) {
          if (fillBlend != CodecBlendMode.srcOver) {
            doc.paints[pid].blendMode = CodecBlendMode.srcOver;
            comp.nodes[targetShapeNodeId].blendMode = fillBlend;
          }
          comp.nodes[targetShapeNodeId].paintIds.add(pid);
          if (fObjIdx != null) {
            final double strength =
                abObjs[fObjIdx].flt(RivePropKey.featherStrength, 12.0);
            final double sigma = strength * 0.5;
            if (sigma > 0.25 || keyedObjIds.contains(fObjIdx)) {
              final int blurFxId = doc.effects.length;
              doc.effects.add(
                IrEffect(
                  kind: EffectKind.gaussianBlur,
                  params: <double>[sigma, sigma],
                ),
              );
              effectIdByObjIdx[fObjIdx] = blurFxId;
              comp.nodes[targetShapeNodeId].effectIds.add(blurFxId);
            }
          }
          return;
        }
      }

      if (trimmedStrokes.isEmpty) {
        comp.nodes[targetShapeNodeId].paintIds
          ..addAll(plainFillPaintIds)
          ..addAll(plainStrokePaintIds);
      } else if (plainFillPaintIds.isEmpty &&
          plainStrokePaintIds.isEmpty &&
          specialFills.isEmpty &&
          trimmedStrokes.length == 1) {
        comp.nodes[targetShapeNodeId].paintIds.add(trimmedStrokes.first.$1);
        comp.nodes[targetShapeNodeId].effectIds.add(trimmedStrokes.first.$2);
      } else {
        // Shape has fills (or multiple strokes) + trimmed stroke(s): keep fills
        // & plain strokes on primary node, and emit sibling node(s) for trimmed
        // strokes so TrimPath only trims strokes, never fills!
        comp.nodes[targetShapeNodeId].paintIds
          ..addAll(plainFillPaintIds)
          ..addAll(plainStrokePaintIds);
        for (final (int spid, int tfx) in trimmedStrokes) {
          final int strokeNid = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: strokeNid,
              kind: NodeKind.shape,
              parentId:
                  targetShapeNodeId != shapeNodeId ? shapeNodeId : parentNodeId,
              name: '${so.str(RivePropKey.name) ?? 'Shape'}_trimStroke',
              opacity: targetShapeNodeId != shapeNodeId
                  ? 1.0
                  : so.flt(RivePropKey.opacity, 1.0),
              blendMode: targetShapeNodeId != shapeNodeId
                  ? CodecBlendMode.srcOver
                  : _mapRiveBlendMode(
                      so.u32(RivePropKey.blendModeValue, 3),
                    ),
              transform: targetShapeNodeId != shapeNodeId
                  ? comp.nodes[targetShapeNodeId].transform
                  : _extractTransform(so),
              geometryIds: List<int>.of(geomIds),
              paintIds: <int>[spid],
              effectIds: <int>[tfx],
              masks: targetShapeNodeId != shapeNodeId
                  ? const <IrMask>[]
                  : List<IrMask>.of(comp.nodes[shapeNodeId].masks),
            ),
          );
          if (targetShapeNodeId != shapeNodeId &&
              singleAnimatedPathObjIdx != null) {
            bindNodeObj(singleAnimatedPathObjIdx, strokeNid);
          } else {
            bindNodeObj(containerObjIdx, strokeNid);
          }
        }
      }

      // Emit feathered and/or custom-blendMode fills as local child nodes of
      // `targetShapeNodeId` so they draw in order right over the base fill and
      // automatically inherit transforms, opacity, clipping, and skin morphs!
      for (int si = 0; si < specialFills.length; si++) {
        final (int pid, int? fObjIdx, CodecBlendMode fillBlend) =
            specialFills[si];
        emitSpecialFillChild(pid, fObjIdx, fillBlend, si);
      }

      // Emit feathered and/or custom-blendMode strokes (with optional TrimPath)
      // as local child nodes of `targetShapeNodeId`.
      for (int si = 0; si < specialStrokes.length; si++) {
        final (int spid, int? tfx, int? fObjIdx, CodecBlendMode sBlend) =
            specialStrokes[si];
        emitSpecialStrokeChild(spid, tfx, fObjIdx, sBlend, si);
      }
    }

    // Helper: populate a Shape's geometries, fills, strokes, feathers, and trimPaths.
    void populateShapeNode(int shapeObjIdx, int shapeNodeId, int parentNodeId) {
      final List<int> fills = fillsByContainerObj[shapeObjIdx] ?? const <int>[];

      // Determine fillRule from first fill (if any)
      PathFillRule fillRule = PathFillRule.nonZero;
      for (final int fIdx in fills) {
        if (abObjs[fIdx].u32(RivePropKey.fillRule, 0) == 1) {
          fillRule = PathFillRule.evenOdd;
          break;
        }
      }

      // Build geometries. If a Shape has a single child Path whose own
      // transform (x/y/scale/rotation) is keyframed in an animation, host its
      // geometry & paints on a child shape node bound to that Path object so
      // both Shape and Path transform tracks compose cleanly without collision.
      final List<int> shapePaths =
          pathsByShapeObj[shapeObjIdx] ?? const <int>[];
      int targetShapeNodeId = shapeNodeId;
      int? singleAnimatedPathObjIdx;
      final bool hasAnimatedPathTransform = shapePaths.any(
        (int p) =>
            keyedTransformObjIds.contains(p) ||
            constraintsByOwnerObj.containsKey(p),
      );
      final bool allowHiddenHitbox =
          listenerTargetSubtreeObjIds.contains(shapeObjIdx);
      bool allPathsHiddenHitbox = allowHiddenHitbox && shapePaths.isNotEmpty;
      if (allPathsHiddenHitbox) {
        for (final int pObj in shapePaths) {
          if ((abObjs[pObj].u32(RivePropKey.pathFlags, 0) & 1) == 0) {
            allPathsHiddenHitbox = false;
            break;
          }
        }
      }
      if (shapePaths.length == 1 && hasAnimatedPathTransform) {
        final int pObj = shapePaths.first;
        singleAnimatedPathObjIdx = pObj;
        comp.nodes[shapeNodeId].kind = NodeKind.group;
        final int childNid = comp.nodes.length;
        final _RivObject po = abObjs[pObj];
        final IrTransform pTf = _extractTransform(po);
        comp.nodes.add(
          IrNode(
            id: childNid,
            kind: NodeKind.shape,
            parentId: shapeNodeId,
            name: po.str(RivePropKey.name),
            transform: pTf,
          ),
        );
        bindNodeObj(pObj, childNid);
        final int? gid = getOrBuildPathGeometry(
          pObj,
          fillRule: fillRule,
          ignorePathTransform: true,
        );
        if (gid != null) {
          comp.nodes[childNid].geometryIds.add(gid);
        }
        targetShapeNodeId = childNid;
        attachPaintsToShapeNode(
          containerObjIdx: shapeObjIdx,
          targetShapeNodeId: targetShapeNodeId,
          shapeNodeId: shapeNodeId,
          parentNodeId: parentNodeId,
          singleAnimatedPathObjIdx: singleAnimatedPathObjIdx,
        );
      } else if (shapePaths.length > 1 && hasAnimatedPathTransform) {
        // Multi-path Shape where one or more child Paths have keyframed or
        // constrained transforms (e.g. `rive_bone_length_skills` hair puffs or
        // `dashboard` Digital eye's 20 rotated tick bars): promote the Shape to
        // a group. When the Shape has a Shape-space gradient fill, render all
        // child paths into an alpha matte group and fill a Shape-space rect so
        // the gradient stays fixed in Shape coordinates rather than rotating
        // with each individual path!
        comp.nodes[shapeNodeId].kind = NodeKind.group;
        final bool hasShapeSpaceGradFill =
            (fillsByContainerObj[shapeObjIdx] ?? const <int>[]).any((int fObj) {
          final int? mIdx = mutatorByPaintObj[fObj];
          if (mIdx == null) return false;
          final int mtk = abObjs[mIdx].typeKey;
          return mtk == RiveTypeKey.linearGradient ||
              mtk == RiveTypeKey.radialGradient;
        });
        final bool hasShapeStrokes =
            (strokesByContainerObj[shapeObjIdx] ?? const <int>[]).isNotEmpty;
        if (hasShapeSpaceGradFill && !hasShapeStrokes) {
          final int whitePaintId = doc.paints.length;
          doc.paints.add(
            IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
          );
          final int matteGrpId = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: matteGrpId,
              kind: NodeKind.group,
              parentId: shapeNodeId,
              name: '__shape_grad_matte_$shapeObjIdx',
              isMatteSource: true,
            ),
          );
          for (final int pObj in shapePaths) {
            final bool animTf = keyedTransformObjIds.contains(pObj) ||
                constraintsByOwnerObj.containsKey(pObj);
            final _RivObject po = abObjs[pObj];
            final int childNid = comp.nodes.length;
            comp.nodes.add(
              IrNode(
                id: childNid,
                kind: NodeKind.shape,
                parentId: matteGrpId,
                name: po.str(RivePropKey.name),
                transform: animTf ? _extractTransform(po) : IrTransform(),
                paintIds: <int>[whitePaintId],
              ),
            );
            if (animTf) {
              bindNodeObj(pObj, childNid);
            }
            final int? gid = getOrBuildPathGeometry(
              pObj,
              fillRule: fillRule,
              ignorePathTransform: animTf,
            );
            if (gid != null) {
              comp.nodes[childNid].geometryIds.add(gid);
            }
          }
          final int gradRectGid = doc.geometries.length;
          final double span = math.max(w, h) * 2.0 + 1000.0;
          doc.geometries.add(
            IrGeometry(
              kind: GeometryKind.rect,
              params: <double>[-span, -span, span * 2.0, span * 2.0, 0.0, 0.0],
            ),
          );
          final int fillHostId = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: fillHostId,
              kind: NodeKind.shape,
              parentId: shapeNodeId,
              name: '__shape_grad_fill_$shapeObjIdx',
              matteMode: MatteMode.alpha,
              matteSourceNodeId: matteGrpId,
              geometryIds: <int>[gradRectGid],
            ),
          );
          attachPaintsToShapeNode(
            containerObjIdx: shapeObjIdx,
            targetShapeNodeId: fillHostId,
            shapeNodeId: shapeNodeId,
            parentNodeId: parentNodeId,
            singleAnimatedPathObjIdx: null,
            splitMatteGroupId: matteGrpId,
          );
        } else {
          final List<int> childNids = <int>[];
          for (final int pObj in shapePaths) {
            final bool animTf = keyedTransformObjIds.contains(pObj) ||
                constraintsByOwnerObj.containsKey(pObj);
            final _RivObject po = abObjs[pObj];
            final int childNid = comp.nodes.length;
            comp.nodes.add(
              IrNode(
                id: childNid,
                kind: NodeKind.shape,
                parentId: shapeNodeId,
                name: po.str(RivePropKey.name),
                transform: animTf ? _extractTransform(po) : IrTransform(),
              ),
            );
            if (animTf) {
              bindNodeObj(pObj, childNid);
            }
            final int? gid = getOrBuildPathGeometry(
              pObj,
              fillRule: fillRule,
              ignorePathTransform: animTf,
            );
            if (gid != null) {
              comp.nodes[childNid].geometryIds.add(gid);
            }
            childNids.add(childNid);
          }
          if (childNids.isNotEmpty) {
            final int firstChild = childNids.first;
            final int nodesBefore = comp.nodes.length;
            attachPaintsToShapeNode(
              containerObjIdx: shapeObjIdx,
              targetShapeNodeId: firstChild,
              shapeNodeId: shapeNodeId,
              parentNodeId: parentNodeId,
              singleAnimatedPathObjIdx:
                  keyedTransformObjIds.contains(shapePaths.first)
                      ? shapePaths.first
                      : null,
            );
            final bool emittedPaintChildNodes = comp.nodes.length > nodesBefore;
            if (emittedPaintChildNodes) {
              for (int ci = 1; ci < childNids.length; ci++) {
                attachPaintsToShapeNode(
                  containerObjIdx: shapeObjIdx,
                  targetShapeNodeId: childNids[ci],
                  shapeNodeId: shapeNodeId,
                  parentNodeId: parentNodeId,
                  singleAnimatedPathObjIdx:
                      keyedTransformObjIds.contains(shapePaths[ci])
                          ? shapePaths[ci]
                          : null,
                );
              }
            } else {
              final List<int> sharedPaints = comp.nodes[firstChild].paintIds;
              final List<int> sharedEffects = comp.nodes[firstChild].effectIds;
              final CodecBlendMode sharedBlend =
                  comp.nodes[firstChild].blendMode;
              for (int ci = 1; ci < childNids.length; ci++) {
                final IrNode sibling = comp.nodes[childNids[ci]];
                sibling.paintIds.addAll(sharedPaints);
                sibling.effectIds.addAll(sharedEffects);
                sibling.blendMode = sharedBlend;
              }
            }
          }
        }
      } else {
        final List<int> geomIds = <int>[];
        for (final int pObj in shapePaths) {
          final int? gid = getOrBuildPathGeometry(
            pObj,
            fillRule: fillRule,
            ignorePathTransform: false,
            allowHidden: allowHiddenHitbox,
          );
          if (gid != null) geomIds.add(gid);
        }
        comp.nodes[shapeNodeId].geometryIds.addAll(geomIds);
        if (!allPathsHiddenHitbox) {
          attachPaintsToShapeNode(
            containerObjIdx: shapeObjIdx,
            targetShapeNodeId: targetShapeNodeId,
            shapeNodeId: shapeNodeId,
            parentNodeId: parentNodeId,
            singleAnimatedPathObjIdx: singleAnimatedPathObjIdx,
          );
        }
      }
    }

    // Helper: attach LayoutComponent (409) rounded-rect clip (196) and direct
    // Fill/Stroke background shapes using its resolved Flexbox box size.
    final Set<int> decoratedLayoutObjs = <int>{};
    final Map<int, int> layoutRectGeomIdByObjIdx = <int, int>{};
    final Map<int, (int textConfigId, int runIdx)> textConfigRunByRunObj =
        <int, (int, int)>{};
    void populateLayoutComponentDecorations(
        int layoutObjIdx, int layoutNodeId) {
      if (!decoratedLayoutObjs.add(layoutObjIdx)) return;
      final _RivObject lo = abObjs[layoutObjIdx];
      final double lw = lo.flt(RivePropKey.width, 0.0);
      final double lh = lo.flt(RivePropKey.height, 0.0);
      final bool hasClip = lo.u32(RivePropKey.layoutClip, 0) != 0;
      final int styleId = lo.u32(
        RivePropKey.layoutStyleId,
        layoutStyleByOwnerObj[layoutObjIdx] ?? -1,
      );
      final double rawCrTL = (styleId > 0 && styleId < sceneEnd)
          ? abObjs[styleId].flt(RivePropKey.layoutCornerRadiusTL, 0.0)
          : 0.0;
      final bool hasIndividualCorners = styleId > 0 &&
          styleId < sceneEnd &&
          (abObjs[styleId].u32(RivePropKey.layoutCornerRadiusLinked, 1) == 0 ||
              abObjs[styleId]
                  .props
                  .containsKey(RivePropKey.layoutCornerRadiusTR) ||
              abObjs[styleId]
                  .props
                  .containsKey(RivePropKey.layoutCornerRadiusBL) ||
              abObjs[styleId]
                  .props
                  .containsKey(RivePropKey.layoutCornerRadiusBR));
      final double rawCrTR = hasIndividualCorners
          ? abObjs[styleId].flt(RivePropKey.layoutCornerRadiusTR, rawCrTL)
          : rawCrTL;
      final double rawCrBL = hasIndividualCorners
          ? abObjs[styleId].flt(RivePropKey.layoutCornerRadiusBL, rawCrTL)
          : rawCrTL;
      final double rawCrBR = hasIndividualCorners
          ? abObjs[styleId].flt(RivePropKey.layoutCornerRadiusBR, rawCrTL)
          : rawCrTL;
      final bool cornersDiffer = (rawCrTL - rawCrTR).abs() > 1e-3 ||
          (rawCrTL - rawCrBL).abs() > 1e-3 ||
          (rawCrTL - rawCrBR).abs() > 1e-3;
      if (lw <= 1e-3 || lh <= 1e-3) {
        if (hasClip) {
          comp.nodes[layoutNodeId].visible = false;
          // Still allocate and attach a clip rect preserving any non-zero
          // axis (e.g. a vertically-collapsed `564 x 0` flex container) so
          // animated Flexbox layout tracks that only expand one axis don't
          // leave the static axis stuck at `0`.
          final int rectGid = doc.geometries.length;
          doc.geometries.add(
            IrGeometry(
              kind: GeometryKind.rect,
              params: <double>[
                0.0,
                0.0,
                math.max(0.0, lw),
                math.max(0.0, lh),
                rawCrTL,
                rawCrTL,
              ],
            ),
          );
          layoutRectGeomIdByObjIdx[layoutObjIdx] = rectGid;
          comp.nodes[layoutNodeId].masks.add(
            IrMask(geometryId: rectGid, mode: MaskMode.intersect),
          );
        }
        return;
      }
      final double cr = rawCrTL.clamp(0.0, math.min(lw, lh) * 0.5);
      final bool hasPaints =
          (fillsByContainerObj[layoutObjIdx]?.isNotEmpty ?? false) ||
              (strokesByContainerObj[layoutObjIdx]?.isNotEmpty ?? false);
      final bool isListenerTarget = listenerTargetObjIds.contains(layoutObjIdx);
      if (!hasClip && !hasPaints && !isListenerTarget) return;

      final int rectGid = doc.geometries.length;
      if (cornersDiffer) {
        doc.geometries.add(
          _buildIndividualCornerRectGeometry(
            lw,
            lh,
            tl: rawCrTL,
            tr: rawCrTR,
            br: rawCrBR,
            bl: rawCrBL,
          ),
        );
      } else {
        doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[0.0, 0.0, lw, lh, cr, cr],
          ),
        );
      }
      layoutRectGeomIdByObjIdx[layoutObjIdx] = rectGid;
      if (hasClip) {
        comp.nodes[layoutNodeId].masks.add(
          IrMask(geometryId: rectGid, mode: MaskMode.intersect),
        );
      }
      if (hasPaints) {
        final int bgNid = comp.nodes.length;
        comp.nodes.add(
          IrNode(
            id: bgNid,
            kind: NodeKind.shape,
            parentId: layoutNodeId,
            name: '__layout_bg_$layoutObjIdx',
            geometryIds: <int>[rectGid],
          ),
        );
        attachPaintsToShapeNode(
          containerObjIdx: layoutObjIdx,
          targetShapeNodeId: bgNid,
          shapeNodeId: bgNid,
          parentNodeId: layoutNodeId,
          singleAnimatedPathObjIdx: null,
        );
      } else if (isListenerTarget && !hasClip) {
        // Rive `HitLayout` hit-tests the LayoutComponent's computed box even
        // when it has no fills/strokes/clip. Attach the box geometry directly
        // on the LayoutComponent group node (ignored by renderer, hit-tested
        // by `hitSubtree` and preserved by optimizer).
        comp.nodes[layoutNodeId].geometryIds.add(rectGid);
      }
    }

    // Helper: build an IrTextConfig for a Rive Text (134) object from its
    // TextValueRun (135) and TextStyle (137) children, preserving embedded
    // font families, per-run styles, and Rive top-origin baseline alignment.
    (
      int textConfigId,
      double fontSize,
      int align,
      double anchorX,
      double anchorY
    )? buildTextConfigForObj(
      int textObjIdx,
    ) {
      final _RivObject to = abObjs[textObjIdx];
      final List<int> runObjs = textRunsByTextObj[textObjIdx] ?? const <int>[];
      final List<int> styleObjs =
          textStylesByTextObj[textObjIdx] ?? const <int>[];

      (
        String? fontFamily,
        bool missingExternalFont,
        double fontSize,
        int fontWeight,
        bool italic,
        double letterSpacing,
        double lineHeight,
        int? fillPaintId,
        int? strokePaintId,
        double blurSigma,
        List<int> extraFillPaintIds,
        List<double> extraFillBlurSigmas,
      ) resolveStyle(int? styleIdx) {
        int? resolvedIdx = styleIdx;
        if (resolvedIdx == null ||
            resolvedIdx <= 0 ||
            resolvedIdx >= sceneEnd ||
            abObjs[resolvedIdx].typeKey != RiveTypeKey.textStyle) {
          resolvedIdx = styleObjs.isNotEmpty ? styleObjs.first : null;
        }
        String? fontFamily;
        bool missingExternalFont = false;
        double fontSize = 16.0;
        int fontWeight = 400;
        bool italic = false;
        double letterSpacing = 0.0;
        double lineHeight = 0.0;
        int? fillPaintId;
        int? strokePaintId;
        double blurSigma = 0.0;
        final List<int> extraFillPaintIds = <int>[];
        final List<double> extraFillBlurSigmas = <double>[];
        if (resolvedIdx != null) {
          final _RivObject sto = abObjs[resolvedIdx];
          fontSize = sto.flt(RivePropKey.textStyleFontSize, 16.0);
          letterSpacing = sto.flt(RivePropKey.textStyleLetterSpacing, 0.0);
          final double lhPx = sto.flt(RivePropKey.textStyleLineHeight, -1.0);
          if (lhPx > 0.0 && fontSize > 0.0) {
            lineHeight = lhPx / fontSize;
          }
          for (final int axObj
              in textStyleAxesByStyleObj[resolvedIdx] ?? const <int>[]) {
            final int tag = abObjs[axObj].u32(RivePropKey.textStyleAxisTag, 0);
            final double val =
                abObjs[axObj].flt(RivePropKey.textStyleAxisValue, 0.0);
            if (tag == 0x77676874) {
              // 'wght'
              fontWeight = val.round().clamp(100, 900);
            } else if (tag == 0x6974616C && val >= 0.5) {
              // 'ital'
              italic = true;
            }
          }
          final int fontAssetId = sto.u32(RivePropKey.textStyleFontAssetId, -1);
          if (fontAssetId >= 0) {
            fontFamily = fontNameByRiveAssetId[fontAssetId];
            if (fontFamily == null) {
              // Explicitly references an out-of-band/CDN FontAsset with no
              // embedded FileAssetContents — Rive skips rendering unloaded
              // external fonts (and Yoga hug layout cannot measure them).
              missingExternalFont = true;
            }
          }
          final List<int> sFills =
              fillsByContainerObj[resolvedIdx] ?? const <int>[];
          if (sFills.isNotEmpty) {
            for (int fi = 0; fi < sFills.length; fi++) {
              final int fObj = sFills[fi];
              final int? pid = buildPaintForObj(fObj);
              if (pid == null) continue;
              double fBlur = 0.0;
              final int? featherObj = featherByPaintObj[fObj];
              if (featherObj != null) {
                final double fStr =
                    abObjs[featherObj].flt(RivePropKey.featherStrength, 12.0);
                if (fStr > 1e-3) {
                  fBlur = fStr * 0.5;
                }
              }
              if (fillPaintId == null) {
                fillPaintId = pid;
                blurSigma = fBlur;
              } else {
                extraFillPaintIds.add(pid);
                extraFillBlurSigmas.add(fBlur);
              }
            }
          }
          final List<int> sStrokes =
              strokesByContainerObj[resolvedIdx] ?? const <int>[];
          if (sStrokes.isNotEmpty) {
            strokePaintId = buildPaintForObj(sStrokes.first);
          }
        }
        return (
          fontFamily,
          missingExternalFont,
          fontSize,
          fontWeight,
          italic,
          letterSpacing,
          lineHeight,
          fillPaintId,
          strokePaintId,
          blurSigma,
          extraFillPaintIds,
          extraFillBlurSigmas,
        );
      }

      final StringBuffer sb = StringBuffer();
      final List<IrTextRun> builtRuns = <IrTextRun>[];
      int? firstStyleObjIdx;
      bool anyExtraFills = false;
      bool anyRenderableRun = false;
      for (final int rIdx in runObjs) {
        final String? s = abObjs[rIdx].str(RivePropKey.textRunText);
        final int rStyleIdx = abObjs[rIdx].u32(RivePropKey.textRunStyleId, -1);
        firstStyleObjIdx ??= rStyleIdx;
        if (s != null) {
          final (
            String? rFam,
            bool rMissingExtFont,
            double rSize,
            int rWeight,
            bool rItalic,
            double rLs,
            double _,
            int? rFill,
            int? rStroke,
            double rBlur,
            List<int> rExtraFills,
            List<double> rExtraBlurs,
          ) = resolveStyle(rStyleIdx);
          if (!rMissingExtFont) anyRenderableRun = true;
          sb.write(s);
          if (rExtraFills.isNotEmpty) anyExtraFills = true;
          builtRuns.add(
            IrTextRun(
              text: s,
              fontFamily: rFam,
              fontSize: rSize,
              fontWeight: rWeight,
              italic: rItalic,
              letterSpacing: rLs,
              fillPaintId: rFill,
              strokePaintId: rStroke,
              blurSigma: rBlur,
              extraFillPaintIds: rExtraFills,
              extraFillBlurSigmas: rExtraBlurs,
            ),
          );
        }
      }
      final String fullText = sb.toString();
      if (fullText.isEmpty || !anyRenderableRun) return null;

      final (
        String? primaryFontFamily,
        bool _,
        double fontSize,
        int primaryFontWeight,
        bool primaryItalic,
        double letterSpacing,
        double primaryLineHeight,
        int? fillPaintId,
        int? strokePaintId,
        double primaryBlur,
        List<int> primaryExtraFills,
        List<double> _,
      ) = resolveStyle(firstStyleObjIdx);
      if (primaryExtraFills.isNotEmpty) anyExtraFills = true;

      // Rive Text alignValue: 0=left, 1=right, 2=center -> Codec: 0=left, 1=center, 2=right
      final int riveAlign = to.u32(RivePropKey.textAlign, 0);
      int codecAlign = switch (riveAlign) {
        2 => 1,
        1 => 2,
        _ => 0,
      };
      final int textParentObj = to.u32(RivePropKey.parentId, 0);
      final bool parentIsLayout = textParentObj > 0 &&
          textParentObj < sceneEnd &&
          abObjs[textParentObj].typeKey == RiveTypeKey.layoutComponent;
      // Rive Text sizingValue: 0=autoWidth, 1=autoHeight, 2=fixed
      final int sizing = to.u32(RivePropKey.textSizing, 0);
      double boxWidth = (sizing == 1 || sizing == 2)
          ? to.flt(RivePropKey.textWidth, 0.0)
          : 0.0;
      if (boxWidth <= 0.0 && parentIsLayout) {
        // In Rive's Yoga layout engine, a `Text` child inside a constrained-width
        // `LayoutComponent` (`widthScaleType != 2`, i.e. fixed or fill rather
        // than `hug`) wraps against the parent's inner content width even when
        // the `Text` itself has `sizing == 0` (`autoWidth`).
        final int pStyleId = abObjs[textParentObj].u32(
          RivePropKey.layoutStyleId,
          layoutStyleByOwnerObj[textParentObj] ?? -1,
        );
        final int pWMode = (pStyleId > 0 && pStyleId < sceneEnd)
            ? abObjs[pStyleId].u32(RivePropKey.layoutWidthScaleType, 0)
            : 0;
        if (pWMode != 2) {
          final double pw = abObjs[textParentObj].flt(RivePropKey.width, 0.0);
          final double pPadL = (pStyleId > 0 && pStyleId < sceneEnd)
              ? abObjs[pStyleId].flt(512, 0.0)
              : 0.0;
          final double pPadR = (pStyleId > 0 && pStyleId < sceneEnd)
              ? abObjs[pStyleId].flt(513, 0.0)
              : 0.0;
          final double innerPw = pw - pPadL - pPadR;
          if (innerPw > 1e-3) {
            boxWidth = innerPw;
          }
        }
      }
      final double boxHeight =
          sizing == 2 ? to.flt(RivePropKey.textHeight, 0.0) : 0.0;
      // Rive VerticalTextAlign (prop 685): 0=top, 1=bottom, 2=middle
      // Codec verticalAlign: 0=top, 1=middle, 2=bottom
      final int riveVAlign = to.u32(RivePropKey.textVerticalAlign, 0);
      final int verticalAlign = switch (riveVAlign) {
        2 => 1,
        1 => 2,
        _ => 0,
      };
      final int textOrigin = to.u32(RivePropKey.textOrigin, 0);
      final double textOriginX = to.flt(RivePropKey.textOriginX, 0.0);
      final double textOriginY = to.flt(RivePropKey.textOriginY, 0.0);
      double originAnchorX = 0.0;
      double originAnchorY = 0.0;
      if (boxWidth > 0.0) {
        if (textOriginX.abs() > 1e-4) {
          originAnchorX = boxWidth * textOriginX;
        }
      } else if (!parentIsLayout) {
        // For standalone `autoWidth` (`sizing == 0`) text, Rive anchors the
        // text box horizontally by `originX` (`0.0`=left, `0.5`=center,
        // `1.0`=right), regardless of `alignValue` (which only aligns lines
        // within the auto-sized bounding box).
        if ((textOriginX - 0.5).abs() < 0.01) {
          codecAlign = 1;
        } else if ((textOriginX - 1.0).abs() < 0.01) {
          codecAlign = 2;
        } else {
          codecAlign = 0;
        }
      } else if (textOriginX.abs() > 1e-4) {
        if ((textOriginX - 0.5).abs() < 0.01) {
          codecAlign = 1;
        } else if ((textOriginX - 1.0).abs() < 0.01) {
          codecAlign = 2;
        }
      } else if (!fullText.contains('\n')) {
        // Single-line `autoWidth` text inside a `hug`-width `LayoutComponent`
        // fills its parent's inner width edge-to-edge regardless of
        // `text.alignValue`; anchor it according to the parent's alignment in
        // its grandparent so any minor compiler-vs-SkParagraph glyph-advance
        // delta does not shift left-aligned text horizontally.
        final int pStyleId = abObjs[textParentObj].u32(
          RivePropKey.layoutStyleId,
          layoutStyleByOwnerObj[textParentObj] ?? -1,
        );
        final bool pIsHugW = pStyleId > 0 &&
            pStyleId < sceneEnd &&
            abObjs[pStyleId].u32(RivePropKey.layoutWidthScaleType, 0) == 2;
        final double pPadL = (pStyleId > 0 && pStyleId < sceneEnd)
            ? abObjs[pStyleId].flt(512, 0.0)
            : 0.0;
        final double pPadR = (pStyleId > 0 && pStyleId < sceneEnd)
            ? abObjs[pStyleId].flt(513, 0.0)
            : 0.0;
        // Only override `text.alignValue` with the grandparent's alignment when
        // the `hug`-width parent has no horizontal padding (so the text fills
        // the parent edge-to-edge). When `pPadL`/`pPadR` is non-zero, Rive's
        // `LayoutComponent` passes its full `(textW + pPadL + pPadR)` layout
        // box to its direct `Text` child without a `pPadL` offset, so
        // `text.alignValue` governs horizontal placement inside `[0..pw]`.
        if (pIsHugW && pPadL.abs() <= 1e-3 && pPadR.abs() <= 1e-3) {
          final int gpObj = abObjs[textParentObj].u32(RivePropKey.parentId, 0);
          final int gpStyleId = (gpObj > 0 &&
                  gpObj < sceneEnd &&
                  abObjs[gpObj].typeKey == RiveTypeKey.layoutComponent)
              ? abObjs[gpObj].u32(
                  RivePropKey.layoutStyleId,
                  layoutStyleByOwnerObj[gpObj] ?? -1,
                )
              : -1;
          final int gpAlign = (gpStyleId > 0 && gpStyleId < sceneEnd)
              ? abObjs[gpStyleId].u32(632, 0)
              : 0;
          final int gpHAlign =
              gpAlign >= 9 && gpAlign <= 11 ? 1 : (gpAlign.clamp(0, 8) % 3);
          codecAlign = gpHAlign;
        }
      }
      if (textOriginY.abs() > 1e-4) {
        if (boxHeight > 0.0) {
          originAnchorY = boxHeight * textOriginY;
        } else if (fontSize > 0.0) {
          final int lineCount = fullText.split('\n').length;
          final double lineH =
              (primaryLineHeight > 0.0 ? primaryLineHeight : 1.2) * fontSize;
          originAnchorY = lineCount * lineH * textOriginY;
        }
      }
      final int textOverflow = to.u32(RivePropKey.textOverflow, 0).clamp(0, 3);
      final bool emitMultiRun =
          builtRuns.length > 1 || primaryBlur > 1e-3 || anyExtraFills;
      final int cfgId = doc.textConfigs.length;
      int runSlot = 0;
      for (final int rIdx in runObjs) {
        if (abObjs[rIdx].str(RivePropKey.textRunText) != null) {
          textConfigRunByRunObj[rIdx] = (cfgId, runSlot++);
        }
      }
      doc.textConfigs.add(
        IrTextConfig(
          text: fullText,
          fontFamily: primaryFontFamily,
          fontSize: fontSize,
          fontWeight: primaryFontWeight,
          italic: primaryItalic,
          letterSpacing: letterSpacing,
          lineHeight: primaryLineHeight,
          textAlign: codecAlign,
          fillPaintId: fillPaintId,
          strokePaintId: strokePaintId,
          boxWidth: boxWidth,
          boxHeight: boxHeight,
          verticalAlign: verticalAlign,
          baselineMode: textOrigin == 1 ? 0 : 1,
          overflow: textOverflow,
          runs: emitMultiRun ? builtRuns : null,
        ),
      );
      return (cfgId, fontSize, codecAlign, originAnchorX, originAnchorY);
    }

    // Check if Artboard uses DrawRules or Shape-inside-Shape (requiring flat
    // draw-order emission with shared ancestor prefixes).
    final bool hasDrawRules = drawRulesByNodeObj.isNotEmpty;
    bool hasShapeInsideShape = false;
    for (int i = 1; i < sceneEnd; i++) {
      if (abObjs[i].typeKey == RiveTypeKey.shape) {
        final Set<int> seen = <int>{i};
        int p = abObjs[i].u32(RivePropKey.parentId, 0);
        while (p > 0 && p < sceneEnd && seen.add(p)) {
          if (abObjs[p].typeKey == RiveTypeKey.shape) {
            hasShapeInsideShape = true;
            break;
          }
          p = abObjs[p].u32(RivePropKey.parentId, 0);
        }
        if (hasShapeInsideShape) break;
      }
    }

    if (!hasDrawRules &&
        !hasShapeInsideShape &&
        animatedDrawRuleTargets.isEmpty) {
      // Standard tree emission with REVERSED child order (Rive draws children
      // back-to-front in reverse hierarchy order!).
      final Set<int> emittedObjs = <int>{};
      void emitSubtree(int objIdx, int parentNodeId, int parentObjIdx) {
        if (!emittedObjs.add(objIdx)) return;
        final _RivObject o = abObjs[objIdx];
        final int tk = o.typeKey;
        if (tk != RiveTypeKey.node &&
            tk != RiveTypeKey.shape &&
            tk != RiveTypeKey.bone &&
            tk != RiveTypeKey.rootBone &&
            tk != RiveTypeKey.solo &&
            tk != RiveTypeKey.image &&
            tk != RiveTypeKey.text &&
            tk != RiveTypeKey.nSlicer &&
            tk != RiveTypeKey.nestedArtboard &&
            tk != RiveTypeKey.nestedArtboardLeaf &&
            tk != RiveTypeKey.layoutComponent &&
            tk != RiveTypeKey.nestedArtboardLayout &&
            tk != RiveTypeKey.artboardList &&
            tk != RiveTypeKey.scriptedNode) {
          return;
        }
        final bool isListenerTarget =
            listenerTargetSubtreeObjIds.contains(objIdx);
        final bool staticallyHidden = (tk == RiveTypeKey.shape ||
                tk == RiveTypeKey.image ||
                tk == RiveTypeKey.text ||
                tk == RiveTypeKey.nestedArtboard ||
                tk == RiveTypeKey.nestedArtboardLeaf ||
                tk == RiveTypeKey.nestedArtboardLayout) &&
            (o.u32(RivePropKey.drawableFlags, 0) & 1) != 0;
        if (staticallyHidden &&
            !keyedObjIds.contains(objIdx) &&
            !isListenerTarget) {
          return;
        }

        int? resolvedTextConfigId;
        double textFontSize = 0.0;
        int textAlignCodec = 0;
        double textOriginAnchorX = 0.0;
        double textOriginAnchorY = 0.0;
        if (tk == RiveTypeKey.text) {
          final (int, double, int, double, double)? built =
              buildTextConfigForObj(objIdx);
          if (built == null) return;
          resolvedTextConfigId = built.$1;
          textFontSize = built.$2;
          textAlignCodec = built.$3;
          textOriginAnchorX = built.$4;
          textOriginAnchorY = built.$5;
        }

        final int nid = comp.nodes.length;
        bindNodeObj(objIdx, nid);
        final IrTransform tf = _extractBoneOrNodeTransform(objIdx, abObjs);
        if (tk == RiveTypeKey.text) {
          if (parentObjIdx > 0 &&
              abObjs[parentObjIdx].typeKey == RiveTypeKey.layoutComponent &&
              tf.posX == 0.0 &&
              tf.posY == 0.0) {
            final double pw = abObjs[parentObjIdx].flt(RivePropKey.width, 0.0);
            double ph = abObjs[parentObjIdx].flt(RivePropKey.height, 0.0);
            final int pStyleId = abObjs[parentObjIdx].u32(
              RivePropKey.layoutStyleId,
              layoutStyleByOwnerObj[parentObjIdx] ?? -1,
            );
            final double pPadL = (pStyleId > 0 && pStyleId < sceneEnd)
                ? abObjs[pStyleId].flt(512, 0.0)
                : 0.0;
            final double pPadR = (pStyleId > 0 && pStyleId < sceneEnd)
                ? abObjs[pStyleId].flt(513, 0.0)
                : 0.0;
            final double pPadT = (pStyleId > 0 && pStyleId < sceneEnd)
                ? abObjs[pStyleId].flt(514, 0.0)
                : 0.0;
            final double pPadB = (pStyleId > 0 && pStyleId < sceneEnd)
                ? abObjs[pStyleId].flt(515, 0.0)
                : 0.0;
            if (ph <= 1e-3 && textFontSize > 0.0) {
              ph = textFontSize * 1.25 + pPadT + pPadB;
            }
            final double innerPw = math.max(0.0, pw - pPadL - pPadR);
            final double innerPh = math.max(0.0, ph - pPadT - pPadB);
            final bool hasTextBox = resolvedTextConfigId != null &&
                doc.textConfigs[resolvedTextConfigId].boxWidth > 0.0;
            final bool pIsHugW = pStyleId > 0 &&
                pStyleId < sceneEnd &&
                abObjs[pStyleId].u32(RivePropKey.layoutWidthScaleType, 0) == 2;
            if (hasTextBox) {
              if (pPadL != 0.0) {
                tf.posX = pPadL;
              }
            } else if (pIsHugW && pw > 0.0) {
              // In Rive's Yoga integration, a `hug`-width `LayoutComponent`
              // wrapping a direct `Text` leaf uses `Text::measureLayout` on its
              // own Yoga node (`pw = textW + pPadL + pPadR`) and passes the
              // full `[0..pw]` box to `Text` without offsetting by `pPadL`.
              tf.posX = switch (textAlignCodec) {
                1 => pw * 0.5,
                2 => pw,
                _ => 0.0,
              };
            } else if (textAlignCodec == 1 && pw > 0.0) {
              tf.posX = pPadL + innerPw * 0.5;
            } else if (textAlignCodec == 2 && pw > 0.0) {
              tf.posX = pw - pPadR;
            } else if (pPadL != 0.0) {
              tf.posX = pPadL;
            }
            final bool pIsHugH = pStyleId > 0 &&
                pStyleId < sceneEnd &&
                abObjs[pStyleId].u32(RivePropKey.layoutHeightScaleType, 0) == 2;
            if (!keyedTransformObjIds.contains(objIdx) &&
                !(hasTextBox && pIsHugH)) {
              final int pAlignType = (pStyleId > 0 && pStyleId < sceneEnd)
                  ? abObjs[pStyleId].u32(632, 0)
                  : 0;
              final int pVAlign = pAlignType >= 9 && pAlignType <= 11
                  ? (pAlignType - 9)
                  : (pAlignType.clamp(0, 8) ~/ 3);
              final double extraY = innerPh > textFontSize * 1.2
                  ? switch (pVAlign) {
                      1 => (innerPh - textFontSize * 1.2) * 0.5,
                      2 => innerPh - textFontSize * 1.2,
                      _ => 0.0,
                    }
                  : 0.0;
              tf.posY = pPadT + extraY;
            } else if (pPadT != 0.0) {
              tf.posY = pPadT;
            }
          } else if (textOriginAnchorX != 0.0 || textOriginAnchorY != 0.0) {
            tf.anchorX += textOriginAnchorX;
            tf.anchorY += textOriginAnchorY;
          }
        }

        final NodeKind kind = switch (tk) {
          RiveTypeKey.shape => NodeKind.shape,
          RiveTypeKey.bone || RiveTypeKey.rootBone => NodeKind.bone,
          RiveTypeKey.solo => NodeKind.solo,
          RiveTypeKey.image => NodeKind.image,
          RiveTypeKey.text => NodeKind.text,
          RiveTypeKey.nestedArtboard ||
          RiveTypeKey.nestedArtboardLeaf ||
          RiveTypeKey.nestedArtboardLayout =>
            NodeKind.precomp,
          _ => NodeKind.group,
        };

        int? resolvedImgId;
        double imgW = 0.0;
        double imgH = 0.0;
        if (tk == RiveTypeKey.image) {
          final int rAssetId = o.u32(RivePropKey.imageAssetId, -1);
          resolvedImgId = imageIdByRiveAssetId[rAssetId];
          final int? meshObjIdx = meshByImageObj[objIdx];
          if (resolvedImgId != null && resolvedImgId < doc.images.length) {
            final IrImageAsset img = doc.images[resolvedImgId];
            final (double w, double h)? decl =
                imageDeclaredSizeByDocIdx[resolvedImgId];
            imgW = (img.width > 1 || img.height > 1)
                ? img.width.toDouble()
                : (decl?.$1 ?? img.width.toDouble());
            imgH = (img.width > 1 || img.height > 1)
                ? img.height.toDouble()
                : (decl?.$2 ?? img.height.toDouble());
            if (meshObjIdx == null) {
              final double ox = o.flt(RivePropKey.imageOriginX, 0.5);
              final double oy = o.flt(RivePropKey.imageOriginY, 0.5);
              tf.anchorX += ox * imgW;
              tf.anchorY += oy * imgH;
            }
          }
        }
        final List<int> imageMeshGids = <int>[];
        if (tk == RiveTypeKey.image && meshByImageObj.containsKey(objIdx)) {
          final int meshObjIdx = meshByImageObj[objIdx]!;
          final int? meshGid = _buildUvMeshGeometry(
            meshObjIdx: meshObjIdx,
            abObjs: abObjs,
            meshVertsByMeshObj: meshVertsByMeshObj,
            doc: doc,
            vertexAnimByPathObj: vertexAnimByPathObj,
          );
          if (meshGid != null) {
            imageMeshGids.add(meshGid);
            geomIdByObjIdx[meshObjIdx] = meshGid;
          }
        }

        int? resolvedPrecompIdx;
        if (tk == RiveTypeKey.nestedArtboard ||
            tk == RiveTypeKey.nestedArtboardLeaf ||
            tk == RiveTypeKey.nestedArtboardLayout) {
          final int targetAb = o.u32(RivePropKey.nestedArtboardId, 0);
          if (targetAb >= 0 &&
              targetAb < totalArtboards &&
              targetAb != compIdx) {
            resolvedPrecompIdx = targetAb;
            if (tk != RiveTypeKey.nestedArtboardLayout &&
                targetAb < artboardSizes.length &&
                targetAb < artboardOrigins.length) {
              final (double tw, double th) = artboardSizes[targetAb];
              final (double tox, double toy) = artboardOrigins[targetAb];
              tf.anchorX += tw * tox;
              tf.anchorY += th * toy;
            }
          }
          for (final int childObj in childrenOf[objIdx] ?? const <int>[]) {
            final _RivObject co = abObjs[childObj];
            if (co.typeKey == RiveTypeKey.nestedSimpleAnimation) {
              final double spd = co.flt(RivePropKey.nestedSimpleSpeed, 1.0);
              if ((spd - 1.0).abs() > 1e-4) {
                nestedSimpleSpeedByPrecompNode[nid] = spd;
              }
              if (resolvedPrecompIdx != null) {
                final int localAnimIdx =
                    co.u32(RivePropKey.nestedAnimationId, 0);
                final bool playing = co.u32(201, 0) != 0;
                nestedSimpleAnimObjToPrecompNode[childObj] = nid;
                liveNestedSimpleSpecsOut.add((
                  compIdx,
                  nid,
                  resolvedPrecompIdx,
                  localAnimIdx,
                  spd,
                  playing,
                ));
              }
            } else if (co.typeKey == RiveTypeKey.nestedRemapAnimation) {
              final int localAnimIdx = co.u32(RivePropKey.nestedAnimationId, 0);
              if (resolvedPrecompIdx != null) {
                nestedRemapToPrecompNode[childObj] =
                    (nid, resolvedPrecompIdx, localAnimIdx);
                nestedRemapSpecsOut.add(
                  (compIdx, nid, resolvedPrecompIdx, localAnimIdx),
                );
              }
            } else if (co.typeKey == RiveTypeKey.nestedStateMachine &&
                resolvedPrecompIdx != null) {
              final int smLocalIdx = co.u32(RivePropKey.nestedAnimationId, 0);
              nestedStateMachinesOut.add((
                compIdx,
                resolvedPrecompIdx,
                smLocalIdx,
              ));
              final List<int> bPath = o.pathIds(582);
              final List<NestedInputInitData> inits = <NestedInputInitData>[];
              for (final int nChild in childrenOf[childObj] ?? const <int>[]) {
                final _RivObject nco = abObjs[nChild];
                if (nco.typeKey == RiveTypeKey.nestedNumber) {
                  final int inpIdx = nco.u32(237, 0);
                  nestedInputByObjIdx[nChild] = (nid, inpIdx, false);
                  if (nco.props.containsKey(239)) {
                    inits.add(
                      NestedInputInitData(
                        inputIndex: inpIdx,
                        numberValue: nco.flt(239, 0.0),
                      ),
                    );
                  }
                } else if (nco.typeKey == RiveTypeKey.nestedBool) {
                  final int inpIdx = nco.u32(237, 0);
                  nestedInputByObjIdx[nChild] = (nid, inpIdx, true);
                  if (nco.props.containsKey(238)) {
                    inits.add(
                      NestedInputInitData(
                        inputIndex: inpIdx,
                        boolValue: nco.u32(238, 0) != 0,
                      ),
                    );
                  }
                } else if (nco.typeKey == RiveTypeKey.nestedTrigger) {
                  final int inpIdx = nco.u32(237, 0);
                  nestedInputByObjIdx[nChild] = (nid, inpIdx, false);
                  nestedTriggerObjIds.add(nChild);
                }
              }
              liveNestedSmSpecsOut.add((
                compIdx,
                nid,
                resolvedPrecompIdx,
                smLocalIdx,
                bPath.isEmpty ? null : bPath,
                inits,
                o.flt(RivePropKey.nestedArtboardSpeed, 1.0),
              ));
            }
          }
        }

        comp.nodes.add(
          IrNode(
            id: nid,
            kind: kind,
            parentId: parentNodeId,
            name: o.str(RivePropKey.name),
            opacity: (staticallyHidden && isListenerTarget)
                ? 0.0
                : o.flt(RivePropKey.opacity, 1.0),
            blendMode: (tk == RiveTypeKey.shape ||
                    tk == RiveTypeKey.image ||
                    tk == RiveTypeKey.text)
                ? _mapRiveBlendMode(o.u32(RivePropKey.blendModeValue, 3))
                : CodecBlendMode.srcOver,
            boneLength: (tk == RiveTypeKey.bone || tk == RiveTypeKey.rootBone)
                ? o.flt(RivePropKey.boneLength, 50.0)
                : 0.0,
            imageId: resolvedImgId,
            imageWidth: imgW,
            imageHeight: imgH,
            geometryIds: imageMeshGids,
            precompIndex: resolvedPrecompIdx,
            textConfigId: resolvedTextConfigId,
            visible: !staticallyHidden || isListenerTarget,
            transform: tf,
          ),
        );

        final int effectiveParentForShape = attachClippingShapes(
          clipOwnerObjIdx: objIdx,
          targetNodeId: nid,
          parentNodeId: parentNodeId,
          parentObjIdx: parentObjIdx,
        );
        final int shapeSiblingParent = effectiveParentForShape != nid
            ? effectiveParentForShape
            : parentNodeId;

        if (tk == RiveTypeKey.shape) {
          populateShapeNode(objIdx, nid, shapeSiblingParent);
        } else if (tk == RiveTypeKey.layoutComponent) {
          populateLayoutComponentDecorations(objIdx, nid);
        }

        final List<int> kids = childrenOf[objIdx] ?? const <int>[];
        if (tk == RiveTypeKey.solo) {
          // Preserve child mapping for Solo activeComponentId
          final Map<int, int> childIndexMap = <int, int>{};
          int childSlot = 0;
          for (int k = kids.length - 1; k >= 0; k--) {
            final int cObj = kids[k];
            final int ctk = abObjs[cObj].typeKey;
            if (ctk == RiveTypeKey.node ||
                ctk == RiveTypeKey.shape ||
                ctk == RiveTypeKey.solo ||
                ctk == RiveTypeKey.image ||
                ctk == RiveTypeKey.text ||
                ctk == RiveTypeKey.nSlicer ||
                ctk == RiveTypeKey.nestedArtboard ||
                ctk == RiveTypeKey.nestedArtboardLeaf ||
                ctk == RiveTypeKey.layoutComponent ||
                ctk == RiveTypeKey.nestedArtboardLayout ||
                ctk == RiveTypeKey.scriptedNode) {
              childIndexMap[cObj] = childSlot++;
              emitSubtree(cObj, nid, objIdx);
            }
          }
          soloChildIndexBySoloObj[objIdx] = childIndexMap;
          final int activeObjId = o.u32(RivePropKey.soloActiveComponentId, -1);
          comp.nodes[nid].soloActiveChild = childIndexMap[activeObjId] ?? 0;
        } else {
          // Reverse order: last child in Rive hierarchy renders FIRST (back)
          for (int k = kids.length - 1; k >= 0; k--) {
            emitSubtree(kids[k], nid, objIdx);
          }
        }
      }

      final List<int> rootKids = childrenOf[0] ?? const <int>[];
      for (int k = rootKids.length - 1; k >= 0; k--) {
        emitSubtree(rootKids[k], artboardNodeId, 0);
      }
    } else {
      // Exact Rive DrawOrder emission (handles DrawRules/DrawTarget and
      // Shape-inside-Shape while sharing ancestor group chains!).
      final Map<int, int?> effectiveRuleByDrawable = <int, int?>{};
      final List<int> drawOrderBackToFront = _computeRiveBackToFrontDrawOrder(
        abObjs: abObjs,
        sceneEnd: sceneEnd,
        childrenOf: childrenOf,
        drawRulesByNodeObj: drawRulesByNodeObj,
        drawTargetsByRulesObj: drawTargetsByRulesObj,
        effectiveRuleByDrawableOut: effectiveRuleByDrawable,
      );

      // Build ordered draw entries, inserting mutually-exclusive z-order slots
      // for any DrawRules whose `drawRulesTargetId` (prop 121) is animated.
      final List<(int drawableObj, int? gateRuleObj, int? gateTargetId)>
          drawEntries = <(int, int?, int?)>[
        for (final int d in drawOrderBackToFront)
          if (effectiveRuleByDrawable[d] != null &&
              animatedDrawRuleTargets.containsKey(effectiveRuleByDrawable[d]))
            (
              d,
              effectiveRuleByDrawable[d]!,
              abObjs[effectiveRuleByDrawable[d]!]
                  .u32(RivePropKey.drawRulesTargetId, 0),
            )
          else
            (d, null, null),
      ];
      for (final MapEntry<int, Set<int>> e in animatedDrawRuleTargets.entries) {
        final int ruleObj = e.key;
        final int defaultTgt =
            abObjs[ruleObj].u32(RivePropKey.drawRulesTargetId, 0);
        final Set<int> governedDrawables = <int>{
          for (final MapEntry<int, int?> de in effectiveRuleByDrawable.entries)
            if (de.value == ruleObj) de.key,
        };
        if (governedDrawables.isEmpty) continue;
        for (final int altTgt in e.value) {
          if (altTgt == defaultTgt) continue;
          final List<int> altOrder = _computeRiveBackToFrontDrawOrder(
            abObjs: abObjs,
            sceneEnd: sceneEnd,
            childrenOf: childrenOf,
            drawRulesByNodeObj: drawRulesByNodeObj,
            drawTargetsByRulesObj: drawTargetsByRulesObj,
            ruleTargetOverrides: <int, int>{ruleObj: altTgt},
          );
          int idx = 0;
          while (idx < altOrder.length) {
            if (!governedDrawables.contains(altOrder[idx])) {
              idx++;
              continue;
            }
            int? prevAnchor;
            for (int p = idx - 1; p >= 0; p--) {
              if (!governedDrawables.contains(altOrder[p])) {
                prevAnchor = altOrder[p];
                break;
              }
            }
            final List<(int, int?, int?)> slice = <(int, int?, int?)>[];
            while (idx < altOrder.length &&
                governedDrawables.contains(altOrder[idx])) {
              slice.add((altOrder[idx], ruleObj, altTgt));
              idx++;
            }
            int insertPos = 0;
            if (prevAnchor != null) {
              for (int k = drawEntries.length - 1; k >= 0; k--) {
                if (drawEntries[k].$1 == prevAnchor &&
                    drawEntries[k].$2 == null) {
                  insertPos = k + 1;
                  break;
                }
              }
            }
            drawEntries.insertAll(insertPos, slice);
          }
        }
      }

      int maybeInsertSoloGate(int parentObj, int childObj, int parentNid) {
        if (parentObj <= 0 || abObjs[parentObj].typeKey != RiveTypeKey.solo) {
          return parentNid;
        }
        int activeObjId =
            abObjs[parentObj].u32(RivePropKey.soloActiveComponentId, -1);
        if (activeObjId < 0) {
          final List<int> sKids = childrenOf[parentObj] ?? const <int>[];
          if (sKids.isNotEmpty) activeObjId = sKids.last;
        }
        final int gateNid = comp.nodes.length;
        comp.nodes.add(
          IrNode(
            id: gateNid,
            kind: NodeKind.group,
            parentId: parentNid,
            name: '__solo_gate_${parentObj}_$childObj',
            visible: childObj == activeObjId,
          ),
        );
        soloGateNodesBySoloObj
            .putIfAbsent(parentObj, () => <int, List<int>>{})
            .putIfAbsent(childObj, () => <int>[])
            .add(gateNid);
        return gateNid;
      }

      // Maintain currently open ancestor chain `[objIdx -> irNodeId]` so
      // consecutive drawables with shared ancestors share the exact same
      // parent `IrNode` (minimal node overhead!).
      final List<int> openChainObjs = <int>[0];
      final List<int> openChainNodeIds = <int>[artboardNodeId];

      for (final (int shapeObjIdx, int? gateRuleObj, int? gateTargetId)
          in drawEntries) {
        final _RivObject so = abObjs[shapeObjIdx];
        final bool isListenerTarget =
            listenerTargetSubtreeObjIds.contains(shapeObjIdx);
        final bool shapeHidden =
            (so.u32(RivePropKey.drawableFlags, 0) & 1) != 0;
        if (shapeHidden &&
            !keyedObjIds.contains(shapeObjIdx) &&
            !isListenerTarget) {
          continue;
        }

        // Build ancestor chain from Artboard(0) down to parent of `shapeObjIdx`
        final List<int> desiredAncestors = <int>[];
        final Set<int> ancSeen = <int>{shapeObjIdx};
        int cur = so.u32(RivePropKey.parentId, 0);
        while (cur > 0 && cur < sceneEnd && ancSeen.add(cur)) {
          desiredAncestors.add(cur);
          cur = abObjs[cur].u32(RivePropKey.parentId, 0);
        }
        final List<int> chain = <int>[0, ...desiredAncestors.reversed];

        // Find longest common prefix with `openChainObjs`
        int common = 0;
        while (common < openChainObjs.length &&
            common < chain.length &&
            openChainObjs[common] == chain[common]) {
          common++;
        }
        openChainObjs.length = common;
        openChainNodeIds.length = common;

        // Open any new ancestor group nodes
        for (int ci = common; ci < chain.length; ci++) {
          final int aObj = chain[ci];
          final _RivObject ao = abObjs[aObj];
          final int pObjIdx = openChainObjs.last;
          final int pNodeId =
              maybeInsertSoloGate(pObjIdx, aObj, openChainNodeIds.last);
          final int gNid = comp.nodes.length;
          bindNodeObj(aObj, gNid);
          final bool isBoneAnc = ao.typeKey == RiveTypeKey.bone ||
              ao.typeKey == RiveTypeKey.rootBone;
          comp.nodes.add(
            IrNode(
              id: gNid,
              kind: isBoneAnc ? NodeKind.bone : NodeKind.group,
              parentId: pNodeId,
              name: ao.str(RivePropKey.name),
              opacity: ao.flt(RivePropKey.opacity, 1.0),
              boneLength:
                  isBoneAnc ? ao.flt(RivePropKey.boneLength, 50.0) : 0.0,
              transform: _extractBoneOrNodeTransform(aObj, abObjs),
            ),
          );
          attachClippingShapes(
            clipOwnerObjIdx: aObj,
            targetNodeId: gNid,
            parentNodeId: pNodeId,
            parentObjIdx: pObjIdx,
          );
          if (ao.typeKey == RiveTypeKey.layoutComponent) {
            populateLayoutComponentDecorations(aObj, gNid);
          }
          openChainObjs.add(aObj);
          openChainNodeIds.add(gNid);
        }

        final int parentObjIdx = openChainObjs.last;
        int parentNodeId = maybeInsertSoloGate(
            parentObjIdx, shapeObjIdx, openChainNodeIds.last);
        if (gateRuleObj != null && gateTargetId != null) {
          final int defaultTgt =
              abObjs[gateRuleObj].u32(RivePropKey.drawRulesTargetId, 0);
          final int drGateNid = comp.nodes.length;
          comp.nodes.add(
            IrNode(
              id: drGateNid,
              kind: NodeKind.group,
              parentId: parentNodeId,
              name: '__drawrule_gate_${gateRuleObj}_$gateTargetId',
              visible: gateTargetId == defaultTgt,
            ),
          );
          drawRuleGateNodesByRuleObj
              .putIfAbsent(gateRuleObj, () => <int, List<int>>{})
              .putIfAbsent(gateTargetId, () => <int>[])
              .add(drGateNid);
          parentNodeId = drGateNid;
        }
        final int stk = so.typeKey;
        int? flatTextConfigId;
        double flatTextFontSize = 0.0;
        int flatTextAlignCodec = 0;
        double flatTextOriginAnchorX = 0.0;
        double flatTextOriginAnchorY = 0.0;
        if (stk == RiveTypeKey.text) {
          final (int, double, int, double, double)? built =
              buildTextConfigForObj(shapeObjIdx);
          if (built == null) continue;
          flatTextConfigId = built.$1;
          flatTextFontSize = built.$2;
          flatTextAlignCodec = built.$3;
          flatTextOriginAnchorX = built.$4;
          flatTextOriginAnchorY = built.$5;
        }
        final int shapeNid = comp.nodes.length;
        bindNodeObj(shapeObjIdx, shapeNid);
        final IrTransform stf = _extractTransform(so);
        if (stk == RiveTypeKey.text) {
          if (parentObjIdx > 0 &&
              abObjs[parentObjIdx].typeKey == RiveTypeKey.layoutComponent &&
              stf.posX == 0.0 &&
              stf.posY == 0.0) {
            final double pw = abObjs[parentObjIdx].flt(RivePropKey.width, 0.0);
            double ph = abObjs[parentObjIdx].flt(RivePropKey.height, 0.0);
            final int pStyleId = abObjs[parentObjIdx].u32(
              RivePropKey.layoutStyleId,
              layoutStyleByOwnerObj[parentObjIdx] ?? -1,
            );
            final double pPadL = (pStyleId > 0 && pStyleId < sceneEnd)
                ? abObjs[pStyleId].flt(512, 0.0)
                : 0.0;
            final double pPadR = (pStyleId > 0 && pStyleId < sceneEnd)
                ? abObjs[pStyleId].flt(513, 0.0)
                : 0.0;
            final double pPadT = (pStyleId > 0 && pStyleId < sceneEnd)
                ? abObjs[pStyleId].flt(514, 0.0)
                : 0.0;
            final double pPadB = (pStyleId > 0 && pStyleId < sceneEnd)
                ? abObjs[pStyleId].flt(515, 0.0)
                : 0.0;
            if (ph <= 1e-3 && flatTextFontSize > 0.0) {
              ph = flatTextFontSize * 1.25 + pPadT + pPadB;
            }
            final double innerPw = math.max(0.0, pw - pPadL - pPadR);
            final double innerPh = math.max(0.0, ph - pPadT - pPadB);
            final bool hasFlatTextBox = flatTextConfigId != null &&
                doc.textConfigs[flatTextConfigId].boxWidth > 0.0;
            final bool pIsHugW = pStyleId > 0 &&
                pStyleId < sceneEnd &&
                abObjs[pStyleId].u32(RivePropKey.layoutWidthScaleType, 0) == 2;
            if (hasFlatTextBox) {
              if (pPadL != 0.0) {
                stf.posX = pPadL;
              }
            } else if (pIsHugW && pw > 0.0) {
              stf.posX = switch (flatTextAlignCodec) {
                1 => pw * 0.5,
                2 => pw,
                _ => 0.0,
              };
            } else if (flatTextAlignCodec == 1 && pw > 0.0) {
              stf.posX = pPadL + innerPw * 0.5;
            } else if (flatTextAlignCodec == 2 && pw > 0.0) {
              stf.posX = pw - pPadR;
            } else if (pPadL != 0.0) {
              stf.posX = pPadL;
            }
            final bool pIsHugH = pStyleId > 0 &&
                pStyleId < sceneEnd &&
                abObjs[pStyleId].u32(RivePropKey.layoutHeightScaleType, 0) == 2;
            if (!keyedTransformObjIds.contains(shapeObjIdx) &&
                !(hasFlatTextBox && pIsHugH)) {
              stf.posY = pPadT +
                  (innerPh > flatTextFontSize * 1.2
                      ? (innerPh - flatTextFontSize * 1.2) * 0.5
                      : 0.0);
            } else if (pPadT != 0.0) {
              stf.posY = pPadT;
            }
          } else if (flatTextOriginAnchorX != 0.0 ||
              flatTextOriginAnchorY != 0.0) {
            stf.anchorX += flatTextOriginAnchorX;
            stf.anchorY += flatTextOriginAnchorY;
          }
        }
        int? imgId;
        double imgW = 0.0;
        double imgH = 0.0;
        int? precompIdx;
        final List<int> flatImageMeshGids = <int>[];
        if (stk == RiveTypeKey.image) {
          final int rAssetId = so.u32(RivePropKey.imageAssetId, -1);
          imgId = imageIdByRiveAssetId[rAssetId];
          final int? meshObjIdx = meshByImageObj[shapeObjIdx];
          if (imgId != null && imgId < doc.images.length) {
            final IrImageAsset img = doc.images[imgId];
            final (double w, double h)? decl = imageDeclaredSizeByDocIdx[imgId];
            imgW = (img.width > 1 || img.height > 1)
                ? img.width.toDouble()
                : (decl?.$1 ?? img.width.toDouble());
            imgH = (img.width > 1 || img.height > 1)
                ? img.height.toDouble()
                : (decl?.$2 ?? img.height.toDouble());
            if (meshObjIdx == null) {
              stf.anchorX += so.flt(RivePropKey.imageOriginX, 0.5) * imgW;
              stf.anchorY += so.flt(RivePropKey.imageOriginY, 0.5) * imgH;
            }
          }
          if (meshObjIdx != null) {
            final int? meshGid = _buildUvMeshGeometry(
              meshObjIdx: meshObjIdx,
              abObjs: abObjs,
              meshVertsByMeshObj: meshVertsByMeshObj,
              doc: doc,
              vertexAnimByPathObj: vertexAnimByPathObj,
            );
            if (meshGid != null) {
              flatImageMeshGids.add(meshGid);
              geomIdByObjIdx[meshObjIdx] = meshGid;
            }
          }
        } else if (stk == RiveTypeKey.nestedArtboard ||
            stk == RiveTypeKey.nestedArtboardLeaf ||
            stk == RiveTypeKey.nestedArtboardLayout) {
          final int targetAb = so.u32(RivePropKey.nestedArtboardId, 0);
          if (targetAb >= 0 &&
              targetAb < totalArtboards &&
              targetAb != compIdx) {
            precompIdx = targetAb;
            if (stk != RiveTypeKey.nestedArtboardLayout &&
                targetAb < artboardSizes.length &&
                targetAb < artboardOrigins.length) {
              final (double tw, double th) = artboardSizes[targetAb];
              final (double tox, double toy) = artboardOrigins[targetAb];
              stf.anchorX += tw * tox;
              stf.anchorY += th * toy;
            }
          }
          for (final int childObj in childrenOf[shapeObjIdx] ?? const <int>[]) {
            final _RivObject co = abObjs[childObj];
            if (co.typeKey == RiveTypeKey.nestedSimpleAnimation) {
              final double spd = co.flt(RivePropKey.nestedSimpleSpeed, 1.0);
              if ((spd - 1.0).abs() > 1e-4) {
                nestedSimpleSpeedByPrecompNode[shapeNid] = spd;
              }
              if (precompIdx != null) {
                final int localAnimIdx =
                    co.u32(RivePropKey.nestedAnimationId, 0);
                final bool playing = co.u32(201, 0) != 0;
                nestedSimpleAnimObjToPrecompNode[childObj] = shapeNid;
                liveNestedSimpleSpecsOut.add((
                  compIdx,
                  shapeNid,
                  precompIdx,
                  localAnimIdx,
                  spd,
                  playing,
                ));
              }
            } else if (co.typeKey == RiveTypeKey.nestedRemapAnimation) {
              final int localAnimIdx = co.u32(RivePropKey.nestedAnimationId, 0);
              if (precompIdx != null) {
                nestedRemapToPrecompNode[childObj] =
                    (shapeNid, precompIdx, localAnimIdx);
                nestedRemapSpecsOut.add(
                  (compIdx, shapeNid, precompIdx, localAnimIdx),
                );
              }
            } else if (co.typeKey == RiveTypeKey.nestedStateMachine &&
                precompIdx != null) {
              final int smLocalIdx = co.u32(RivePropKey.nestedAnimationId, 0);
              nestedStateMachinesOut.add((
                compIdx,
                precompIdx,
                smLocalIdx,
              ));
              final List<int> bPath = so.pathIds(582);
              final List<NestedInputInitData> inits = <NestedInputInitData>[];
              for (final int nChild in childrenOf[childObj] ?? const <int>[]) {
                final _RivObject nco = abObjs[nChild];
                if (nco.typeKey == RiveTypeKey.nestedNumber) {
                  final int inpIdx = nco.u32(237, 0);
                  nestedInputByObjIdx[nChild] = (shapeNid, inpIdx, false);
                  if (nco.props.containsKey(239)) {
                    inits.add(
                      NestedInputInitData(
                        inputIndex: inpIdx,
                        numberValue: nco.flt(239, 0.0),
                      ),
                    );
                  }
                } else if (nco.typeKey == RiveTypeKey.nestedBool) {
                  final int inpIdx = nco.u32(237, 0);
                  nestedInputByObjIdx[nChild] = (shapeNid, inpIdx, true);
                  if (nco.props.containsKey(238)) {
                    inits.add(
                      NestedInputInitData(
                        inputIndex: inpIdx,
                        boolValue: nco.u32(238, 0) != 0,
                      ),
                    );
                  }
                } else if (nco.typeKey == RiveTypeKey.nestedTrigger) {
                  final int inpIdx = nco.u32(237, 0);
                  nestedInputByObjIdx[nChild] = (shapeNid, inpIdx, false);
                  nestedTriggerObjIds.add(nChild);
                }
              }
              liveNestedSmSpecsOut.add((
                compIdx,
                shapeNid,
                precompIdx,
                smLocalIdx,
                bPath.isEmpty ? null : bPath,
                inits,
                so.flt(RivePropKey.nestedArtboardSpeed, 1.0),
              ));
            }
          }
        }
        comp.nodes.add(
          IrNode(
            id: shapeNid,
            kind: switch (stk) {
              RiveTypeKey.image => NodeKind.image,
              RiveTypeKey.text => NodeKind.text,
              RiveTypeKey.nestedArtboard ||
              RiveTypeKey.nestedArtboardLeaf ||
              RiveTypeKey.nestedArtboardLayout =>
                NodeKind.precomp,
              RiveTypeKey.artboardList => NodeKind.group,
              _ => NodeKind.shape,
            },
            parentId: parentNodeId,
            name: so.str(RivePropKey.name),
            opacity: (shapeHidden && isListenerTarget)
                ? 0.0
                : so.flt(RivePropKey.opacity, 1.0),
            visible: !shapeHidden || isListenerTarget,
            blendMode: (stk == RiveTypeKey.shape ||
                    stk == RiveTypeKey.image ||
                    stk == RiveTypeKey.text)
                ? _mapRiveBlendMode(so.u32(RivePropKey.blendModeValue, 3))
                : CodecBlendMode.srcOver,
            imageId: imgId,
            imageWidth: imgW,
            imageHeight: imgH,
            geometryIds: flatImageMeshGids,
            precompIndex: precompIdx,
            textConfigId: flatTextConfigId,
            transform: stf,
          ),
        );
        final int effectiveNode = attachClippingShapes(
          clipOwnerObjIdx: shapeObjIdx,
          targetNodeId: shapeNid,
          parentNodeId: parentNodeId,
          parentObjIdx: parentObjIdx,
        );
        final int siblingParent =
            effectiveNode != shapeNid ? effectiveNode : parentNodeId;
        if (stk == RiveTypeKey.shape) {
          populateShapeNode(shapeObjIdx, shapeNid, siblingParent);
        }
      }
    }

    // Task 3.2: Ensure every bone referenced by a Skin Tendon (and its
    // ancestor chain up to artboard root 0) has a real node in `comp.nodes`
    // even when DrawRules flattened only drawables!
    int ensureSceneObjAncestors(int objIdx) {
      if (objIdx <= 0 || objIdx >= sceneEnd) return artboardNodeId;
      final List<int>? existing = nodeIdsByObjIdx[objIdx];
      if (existing != null && existing.isNotEmpty) return existing.first;
      final int pObj = abObjs[objIdx].u32(RivePropKey.parentId, 0);
      final int parentNid = ensureSceneObjAncestors(pObj);
      final _RivObject bo = abObjs[objIdx];
      final int btk = bo.typeKey;
      final int nid = comp.nodes.length;
      bindNodeObj(objIdx, nid);
      comp.nodes.add(
        IrNode(
          id: nid,
          kind: (btk == RiveTypeKey.bone || btk == RiveTypeKey.rootBone)
              ? NodeKind.bone
              : NodeKind.group,
          parentId: parentNid,
          name: bo.str(RivePropKey.name),
          boneLength: (btk == RiveTypeKey.bone || btk == RiveTypeKey.rootBone)
              ? bo.flt(RivePropKey.boneLength, 50.0)
              : 0.0,
          transform: _extractBoneOrNodeTransform(objIdx, abObjs),
        ),
      );
      return nid;
    }

    bool isObjOrAncestorDynamic(int objIdx) {
      int cur = objIdx;
      int guard = 0;
      while (cur > 0 && cur < sceneEnd && guard++ < 64) {
        if (keyedObjIds.contains(cur) || abObjs[cur].dataBinds.isNotEmpty) {
          return true;
        }
        if (abObjs[cur].typeKey == RiveTypeKey.layoutComponent) {
          final int stId = abObjs[cur].u32(RivePropKey.layoutStyleId, -1);
          if (stId > 0 && stId < sceneEnd && keyedObjIds.contains(stId)) {
            return true;
          }
          for (final int ch in childrenOf[cur] ?? const <int>[]) {
            if (abObjs[ch].typeKey == RiveTypeKey.layoutComponentStyle &&
                keyedObjIds.contains(ch)) {
              return true;
            }
          }
        }
        cur = abObjs[cur].u32(RivePropKey.parentId, 0);
      }
      return false;
    }

    bool isSkinnedPathDynamic(int pObj) {
      final int? skinObj = skinByPathObj[pObj];
      if (skinObj == null) return false;
      if (keyedActualVertexPaths.contains(pObj)) return false;
      for (final int tObj in tendonsBySkinObj[skinObj] ?? const <int>[]) {
        final int bObj = abObjs[tObj].u32(RivePropKey.tendonBoneId, 0);
        if (bObj > 0 && bObj < sceneEnd && isObjOrAncestorDynamic(bObj)) {
          return true;
        }
      }
      return false;
    }

    final Set<int> liveFollowPathConstraintObjs = <int>{};
    final Set<int> liveFollowPathOwnerObjs = <int>{};
    final Map<int, List<int>> followPathIdsByObjIdx = <int, List<int>>{};

    if (enableNativeSkins && skinByPathObj.isNotEmpty) {
      for (final List<int> tendonObjs in tendonsBySkinObj.values) {
        for (final int tObj in tendonObjs) {
          final int bObj = abObjs[tObj].u32(RivePropKey.tendonBoneId, 0);
          if (bObj > 0 && bObj < sceneEnd) {
            ensureSceneObjAncestors(bObj);
          }
        }
      }
    }

    // Emit live runtime FollowPathConstraints whenever a constrained owner
    // follows a runtime-skinned path whose tendon bones animate across
    // state-machine layers or DataBindings (e.g. Chest fixed coins switching
    // Coin/Gem targets on Layer 2, or itemsList coins bound to Rewards[6]),
    // OR when `followPathDistance (363)` is DataBound.
    for (final MapEntry<int, List<int>> entry
        in constraintsByOwnerObj.entries) {
      final int ownerIdx = entry.key;
      final List<int> cList = entry.value;
      for (final int cIdx in cList) {
        final _RivObject co = abObjs[cIdx];
        if (co.typeKey != RiveTypeKey.followPathConstraint) continue;
        final bool hasDataBoundDist = co.dataBinds.any(
          (_RivObject db) =>
              (db.u32(587, 0) & 1) == 0 &&
              db.u32(586, -1) == RivePropKey.followPathDistance,
        );
        if (!hasDataBoundDist && cList.length != 1) continue;
        if (!hasDataBoundDist && keyedNonDistConstraintObjs.contains(cIdx)) {
          continue;
        }
        final double strength = co.flt(RivePropKey.constraintStrength, 1.0);
        if (!hasDataBoundDist && strength.abs() <= 1e-4) continue;
        final List<int>? ownerNids = nodeIdsByObjIdx[ownerIdx];
        if (ownerNids == null || ownerNids.isEmpty) continue;
        final int targetIdx = co.u32(RivePropKey.constraintTargetId, -1);
        if (targetIdx <= 0 || targetIdx >= sceneEnd) continue;
        final List<int> pathObjs =
            abObjs[targetIdx].typeKey == RiveTypeKey.shape
                ? (pathsByShapeObj[targetIdx] ?? const <int>[])
                : <int>[targetIdx];
        if (pathObjs.length != 1) continue;
        final int pObj = pathObjs.first;
        if (pObj <= 0 || pObj >= sceneEnd) continue;
        if (!hasDataBoundDist) {
          if (!enableNativeSkins || skinByPathObj.isEmpty) continue;
          if (abObjs[pObj].typeKey != RiveTypeKey.pointsPath) continue;
          if (!isSkinnedPathDynamic(pObj)) continue;
        }
        final int pShapeObj = abObjs[targetIdx].typeKey == RiveTypeKey.shape
            ? targetIdx
            : abObjs[pObj].u32(RivePropKey.parentId, 0);
        final int shapeNid = ensureSceneObjAncestors(pShapeObj);
        final int? gid = geomIdByObjIdx[pObj] ??
            buildGeometryForPathObj(pObj, allowHidden: true);
        if (gid == null) continue;
        liveFollowPathConstraintObjs.add(cIdx);
        liveFollowPathOwnerObjs.add(ownerIdx);
        final double defDist = co.flt(RivePropKey.followPathDistance, 0.0);
        final bool orient = co.u32(RivePropKey.followPathOrient, 1) != 0;
        final bool offset = co.u32(RivePropKey.followPathOffset, 0) != 0;
        for (final int ownerNid in ownerNids) {
          final int fpIdx = doc.followPaths.length;
          followPathIdsByObjIdx.putIfAbsent(cIdx, () => <int>[]).add(fpIdx);
          doc.followPaths.add(
            IrFollowPath(
              compositionIndex: compIdx,
              ownerNodeId: ownerNid,
              pathGeometryId: gid,
              pathShapeNodeId: shapeNid,
              defaultDistance: defDist,
              strength: strength,
              orient: orient,
              offset: offset,
            ),
          );
        }
      }
    }

    // Ensure hidden FollowPathConstraint target paths (e.g. `pathFlags & 1 != 0`)
    // have geometries built so `_bakeSkeletalRigAndConstraints` can sample them.
    for (final List<int> cList in constraintsByOwnerObj.values) {
      for (final int cIdx in cList) {
        if (abObjs[cIdx].typeKey != RiveTypeKey.followPathConstraint) continue;
        final int tgt = abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
        if (tgt <= 0 || tgt >= sceneEnd) continue;
        final List<int> pathObjs = abObjs[tgt].typeKey == RiveTypeKey.shape
            ? (pathsByShapeObj[tgt] ?? const <int>[])
            : <int>[tgt];
        for (final int pObj in pathObjs) {
          if (pObj > 0 &&
              pObj < sceneEnd &&
              !geomIdByObjIdx.containsKey(pObj)) {
            buildGeometryForPathObj(pObj, allowHidden: true);
          }
        }
      }
    }

    // Materialize non-drawable Joystick handle nodes (`prop 313`) and
    // DataBound `Node`/`RootBone` targets even when DrawRules omits them.
    for (final int jObj in joystickObjs) {
      final int handleObj = abObjs[jObj].u32(313, -1);
      if (handleObj > 0 && handleObj < sceneEnd) {
        ensureSceneObjAncestors(handleObj);
      }
    }
    if (doc.viewModels.isNotEmpty) {
      for (int objIdx = 1; objIdx < sceneEnd; objIdx++) {
        final _RivObject o = abObjs[objIdx];
        if (o.dataBinds.isEmpty) continue;
        final int tk = o.typeKey;
        if (tk == RiveTypeKey.node || tk == RiveTypeKey.rootBone) {
          ensureSceneObjAncestors(objIdx);
        }
      }
    }

    // Emit live runtime constraints (`distance`, `translation`, `rotation`, `ik`)
    // for any constraint chain transitively driven by `ListenerAlignTarget`
    // (`tk=126`), plus cross-layer `TranslationConstraint`s without min/max clamps.
    final Set<int> liveConstraintOwnerObjs = <int>{};
    final Map<int, List<int>> liveConstraintIdsByObjIdx = <int, List<int>>{};
    if (constraintsByOwnerObj.isNotEmpty) {
      final Set<int> liveCursorObjs = <int>{...alignTargetObjIds};
      final List<int> liveConstraintOwners = <int>[];
      final Set<int> liveOwnerSet = <int>{};
      if (alignTargetObjIds.isNotEmpty) {
        bool changed = true;
        while (changed) {
          changed = false;
          // Propagate down parent->child hierarchy so bone tips / child markers
          // moved by a live constraint also drive downstream constraints.
          for (final int obj in liveCursorObjs.toList()) {
            for (final int child in childrenOf[obj] ?? const <int>[]) {
              if (liveCursorObjs.add(child)) {
                changed = true;
              }
            }
          }
          for (final MapEntry<int, List<int>> e
              in constraintsByOwnerObj.entries) {
            final int ownerObj = e.key;
            if (liveOwnerSet.contains(ownerObj)) continue;
            for (final int cIdx in e.value) {
              final int tgt =
                  abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
              if (liveCursorObjs.contains(tgt)) {
                liveOwnerSet.add(ownerObj);
                liveConstraintOwners.add(ownerObj);
                if (liveCursorObjs.add(ownerObj)) {
                  changed = true;
                }
                break;
              }
            }
          }
        }
      }

      // Also promote constraints whose `constraintStrength (172)` is DataBound
      // so runtime ViewModel updates drive live constraint strength.
      if (doc.viewModels.isNotEmpty) {
        for (final MapEntry<int, List<int>> e
            in constraintsByOwnerObj.entries) {
          final int ownerObj = e.key;
          if (liveOwnerSet.contains(ownerObj)) continue;
          final bool anyStrengthBound = e.value.any(
            (int cIdx) => abObjs[cIdx].dataBinds.any(
                  (_RivObject db) =>
                      (db.u32(587, 0) & 1) == 0 &&
                      db.u32(586, -1) == RivePropKey.constraintStrength,
                ),
          );
          if (anyStrengthBound) {
            liveOwnerSet.add(ownerObj);
            liveConstraintOwners.add(ownerObj);
          }
        }
      }

      // Also promote simple unclamped TranslationConstraints whose target is
      // animated across clips/layers (e.g. Kuzu pupils constrained across layers)
      // when there are no baked-only skins depending on pre-runtime poses.
      final Set<int> standaloneLiveTransOwners = <int>{};
      if (skinByPathObj.isEmpty || enableNativeSkins) {
        for (final MapEntry<int, List<int>> e
            in constraintsByOwnerObj.entries) {
          final int ownerObj = e.key;
          if (liveOwnerSet.contains(ownerObj)) continue;
          if (e.value.length != 1) continue;
          final int cIdx = e.value.first;
          final _RivObject co = abObjs[cIdx];
          if (co.typeKey != RiveTypeKey.translationConstraint) continue;
          if (keyedNonDistConstraintObjs.contains(cIdx)) continue;
          if (co.u32(RivePropKey.constraintMin, 0) != 0 ||
              co.u32(RivePropKey.constraintMax, 0) != 0 ||
              co.u32(RivePropKey.constraintMinY, 0) != 0 ||
              co.u32(RivePropKey.constraintMaxY, 0) != 0) {
            continue;
          }
          final int tgt = co.u32(RivePropKey.constraintTargetId, -1);
          if (tgt <= 0 || tgt >= sceneEnd) continue;
          if (!isObjOrAncestorDynamic(tgt)) continue;
          // Ensure the owner itself does not host children with baked skins
          // or other constraints depending on baked poses.
          final int otk = abObjs[ownerObj].typeKey;
          if (otk == RiveTypeKey.bone || otk == RiveTypeKey.rootBone) continue;
          standaloneLiveTransOwners.add(ownerObj);
          liveOwnerSet.add(ownerObj);
          liveConstraintOwners.add(ownerObj);
        }
      }

      // Also promote any constraint whose `constraintStrength (172)` is
      // DataBound so `DataBindTargetKind.constraintStrength` has a live
      // runtime constraint entry even without cursor alignment.
      final Set<int> dataBoundStrengthConstraints = <int>{};
      for (final MapEntry<int, List<int>> e in constraintsByOwnerObj.entries) {
        final int ownerObj = e.key;
        for (final int cIdx in e.value) {
          final _RivObject co = abObjs[cIdx];
          final int ctk = co.typeKey;
          if (ctk != RiveTypeKey.ikConstraint &&
              ctk != RiveTypeKey.distanceConstraint &&
              ctk != RiveTypeKey.transformConstraint &&
              ctk != RiveTypeKey.translationConstraint &&
              ctk != RiveTypeKey.scaleConstraint &&
              ctk != RiveTypeKey.rotationConstraint) {
            continue;
          }
          final bool hasBoundStrength = co.dataBinds.any(
            (_RivObject db) =>
                (db.u32(587, 0) & 1) == 0 &&
                db.u32(586, -1) == RivePropKey.constraintStrength,
          );
          if (!hasBoundStrength) continue;
          dataBoundStrengthConstraints.add(cIdx);
          standaloneLiveTransOwners.add(ownerObj);
          if (liveOwnerSet.add(ownerObj)) {
            liveConstraintOwners.add(ownerObj);
          }
        }
      }

      if (liveConstraintOwners.isNotEmpty) {
        // Detect constraints whose `constraintStrength (172)` is animated so
        // live cursor-following Transform/Translation/Rotation constraints only
        // engage once a pointer has actually aligned an upstream target.
        final Set<int> animatedStrengthConstraints = <int>{
          ...dataBoundStrengthConstraints,
        };
        {
          int curKeyedObj = -1;
          for (int k = sceneEnd; k < abObjs.length; k++) {
            final _RivObject ko = abObjs[k];
            if (ko.typeKey == RiveTypeKey.keyedObject) {
              curKeyedObj = ko.u32(RivePropKey.keyedObjectId, -1);
            } else if (ko.typeKey == RiveTypeKey.keyedProperty &&
                ko.u32(RivePropKey.keyedPropertyKey, -1) ==
                    RivePropKey.constraintStrength &&
                curKeyedObj >= 0) {
              animatedStrengthConstraints.add(curKeyedObj);
            }
          }
        }

        int objDepth(int obj) {
          int d = 0;
          int cur = obj;
          while (cur > 0 && cur < sceneEnd && d < 64) {
            cur = abObjs[cur].u32(RivePropKey.parentId, 0);
            d++;
          }
          return d;
        }

        bool isObjAncestorOf(int anc, int desc) {
          int cur = desc;
          int g = 0;
          while (cur > 0 && cur < sceneEnd && g++ < 64) {
            if (cur == anc) return true;
            cur = abObjs[cur].u32(RivePropKey.parentId, 0);
          }
          return false;
        }

        // Topologically sort `liveConstraintOwners` by target dependency
        // (`u` before `v` if `v`'s constraint target is `u` or a descendant
        // of `u`), breaking ties by ascending ancestor depth so multi-bone IK
        // chains (e.g. Aquarium 6-bone fern) solve root-to-tip.
        final Map<int, Set<int>> depsOf = <int, Set<int>>{
          for (final int o in liveConstraintOwners) o: <int>{},
        };
        for (final int v in liveConstraintOwners) {
          for (final int cIdx in constraintsByOwnerObj[v] ?? const <int>[]) {
            final int tgt =
                abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
            if (tgt <= 0 || tgt >= sceneEnd) continue;
            for (final int u in liveConstraintOwners) {
              if (u != v && isObjAncestorOf(u, tgt)) {
                depsOf[v]!.add(u);
              }
            }
          }
        }
        final List<int> sortedOwners = <int>[];
        final Set<int> placed = <int>{};
        final List<int> remaining = List<int>.of(liveConstraintOwners)
          ..sort((int a, int b) => objDepth(a).compareTo(objDepth(b)));
        while (remaining.isNotEmpty) {
          int pickIdx = -1;
          for (int ri = 0; ri < remaining.length; ri++) {
            final int cand = remaining[ri];
            if (depsOf[cand]!.every(placed.contains)) {
              pickIdx = ri;
              break;
            }
          }
          if (pickIdx < 0) pickIdx = 0;
          final int chosen = remaining.removeAt(pickIdx);
          placed.add(chosen);
          sortedOwners.add(chosen);
        }

        for (final int ownerObj in sortedOwners) {
          ensureSceneObjAncestors(ownerObj);
          final List<int> ownerNids =
              nodeIdsByObjIdx[ownerObj] ?? const <int>[];
          if (ownerNids.isEmpty) continue;
          final bool isStandalone =
              standaloneLiveTransOwners.contains(ownerObj);
          for (final int cIdx
              in constraintsByOwnerObj[ownerObj] ?? const <int>[]) {
            final _RivObject co = abObjs[cIdx];
            final int tgtObj = co.u32(RivePropKey.constraintTargetId, -1);
            if (tgtObj <= 0 || tgtObj >= sceneEnd) continue;
            if (!isStandalone && !liveCursorObjs.contains(tgtObj)) continue;
            final int tgtNid = ensureSceneObjAncestors(tgtObj);
            final bool animStrength =
                animatedStrengthConstraints.contains(cIdx);
            final double strength = co.flt(RivePropKey.constraintStrength, 1.0);
            if (strength.abs() <= 1e-4 && !animStrength) continue;
            ({
              int clampFlags,
              double minX,
              double maxX,
              double minY,
              double maxY,
            }) readClamps({required bool twoAxis}) {
              final bool hasMinX = co.u32(RivePropKey.constraintMin, 0) != 0;
              final bool hasMaxX = co.u32(RivePropKey.constraintMax, 0) != 0;
              final bool hasMinY =
                  twoAxis && co.u32(RivePropKey.constraintMinY, 0) != 0;
              final bool hasMaxY =
                  twoAxis && co.u32(RivePropKey.constraintMaxY, 0) != 0;
              final bool minMaxLocal =
                  co.u32(RivePropKey.constraintMinMaxSpace, 0) == 1;
              final int cf = (hasMinX ? 1 : 0) |
                  (hasMaxX ? 2 : 0) |
                  (hasMinY ? 4 : 0) |
                  (hasMaxY ? 8 : 0) |
                  ((hasMinX || hasMaxX || hasMinY || hasMaxY) && minMaxLocal
                      ? 16
                      : 0);
              return (
                clampFlags: cf,
                minX:
                    hasMinX ? co.flt(RivePropKey.constraintMinValue, 0.0) : 0.0,
                maxX:
                    hasMaxX ? co.flt(RivePropKey.constraintMaxValue, 0.0) : 0.0,
                minY: hasMinY
                    ? co.flt(RivePropKey.constraintMinValueY, 0.0)
                    : 0.0,
                maxY: hasMaxY
                    ? co.flt(RivePropKey.constraintMaxValueY, 0.0)
                    : 0.0,
              );
            }

            for (final int ownerNid in ownerNids) {
              if (co.typeKey == RiveTypeKey.distanceConstraint) {
                liveConstraintOwnerObjs.add(ownerObj);
                final int lcIdx = doc.liveConstraints.length;
                liveConstraintIdsByObjIdx
                    .putIfAbsent(cIdx, () => <int>[])
                    .add(lcIdx);
                final int dFlags =
                    (co.u32(RivePropKey.distanceConstraintMode, 0) & 3) |
                        (co.u32(RivePropKey.constraintDestSpace, 0) != 0
                            ? 8
                            : 0) |
                        (co.u32(RivePropKey.constraintSourceSpace, 0) != 0
                            ? 16
                            : 0);
                doc.liveConstraints.add(
                  IrLiveConstraint(
                    kind: LiveConstraintKind.distance,
                    compositionIndex: compIdx,
                    ownerNodeId: ownerNid,
                    targetNodeId: tgtNid,
                    flags: dFlags,
                    param0: co.flt(RivePropKey.distanceConstraintDist, 100.0),
                    param1: strength.clamp(0.0, 1.0),
                  ),
                );
              } else if (co.typeKey == RiveTypeKey.transformConstraint) {
                liveConstraintOwnerObjs.add(ownerObj);
                final int lcIdx = doc.liveConstraints.length;
                liveConstraintIdsByObjIdx
                    .putIfAbsent(cIdx, () => <int>[])
                    .add(lcIdx);
                final int tFlags =
                    (co.u32(RivePropKey.constraintDestSpace, 0) != 0 ? 2 : 0) |
                        (co.u32(RivePropKey.constraintSourceSpace, 0) != 0
                            ? 8
                            : 0);
                // Per `package:rive` `TransformConstraint.targetTransform`,
                // `originX`/`originY` are normalized `[0, 1]` fractions of
                // `target.constraintBounds` (collapsed `(0,0,0,0)` on Node/Bone).
                final (double cbL, double cbT, double cbW, double cbH) =
                    _constraintTargetBounds(abObjs, tgtObj);
                final double oxPx =
                    cbL + cbW * co.flt(RivePropKey.constraintOriginX, 0.0);
                final double oyPx =
                    cbT + cbH * co.flt(RivePropKey.constraintOriginY, 0.0);
                doc.liveConstraints.add(
                  IrLiveConstraint(
                    kind: LiveConstraintKind.transform,
                    compositionIndex: compIdx,
                    ownerNodeId: ownerNid,
                    targetNodeId: tgtNid,
                    flags: tFlags,
                    param0: strength,
                    param1: oxPx,
                    param2: oyPx,
                  ),
                );
              } else if (co.typeKey == RiveTypeKey.translationConstraint) {
                liveConstraintOwnerObjs.add(ownerObj);
                final int lcIdx = doc.liveConstraints.length;
                liveConstraintIdsByObjIdx
                    .putIfAbsent(cIdx, () => <int>[])
                    .add(lcIdx);
                final bool doesCopyX =
                    co.u32(RivePropKey.constraintDoesCopy, 1) != 0;
                final bool doesCopyY =
                    co.u32(RivePropKey.constraintDoesCopyY, 1) != 0;
                final double copyX = doesCopyX
                    ? co.flt(RivePropKey.constraintCopyFactor, 1.0)
                    : 0.0;
                final double copyY = doesCopyY
                    ? co.flt(RivePropKey.constraintCopyFactorY, 1.0)
                    : 0.0;
                final int cFlags = (co.u32(RivePropKey.constraintOffset, 0) != 0
                        ? 1
                        : 0) |
                    (co.u32(RivePropKey.constraintDestSpace, 0) != 0 ? 2 : 0) |
                    (co.u32(RivePropKey.constraintSourceSpace, 0) != 0
                        ? 8
                        : 0) |
                    (!doesCopyX ? 16 : 0) |
                    (!doesCopyY ? 32 : 0);
                final cl = readClamps(twoAxis: true);
                doc.liveConstraints.add(
                  IrLiveConstraint(
                    kind: LiveConstraintKind.translation,
                    compositionIndex: compIdx,
                    ownerNodeId: ownerNid,
                    targetNodeId: tgtNid,
                    flags: cFlags,
                    param0: strength,
                    param1: copyX,
                    param2: copyY,
                    clampFlags: cl.clampFlags,
                    minX: cl.minX,
                    maxX: cl.maxX,
                    minY: cl.minY,
                    maxY: cl.maxY,
                  ),
                );
              } else if (co.typeKey == RiveTypeKey.scaleConstraint) {
                liveConstraintOwnerObjs.add(ownerObj);
                final int lcIdx = doc.liveConstraints.length;
                liveConstraintIdsByObjIdx
                    .putIfAbsent(cIdx, () => <int>[])
                    .add(lcIdx);
                final bool doesCopyX =
                    co.u32(RivePropKey.constraintDoesCopy, 1) != 0;
                final bool doesCopyY =
                    co.u32(RivePropKey.constraintDoesCopyY, 1) != 0;
                final double copyX = doesCopyX
                    ? co.flt(RivePropKey.constraintCopyFactor, 1.0)
                    : 0.0;
                final double copyY = doesCopyY
                    ? co.flt(RivePropKey.constraintCopyFactorY, 1.0)
                    : 0.0;
                final int cFlags = (co.u32(RivePropKey.constraintOffset, 0) != 0
                        ? 1
                        : 0) |
                    (co.u32(RivePropKey.constraintDestSpace, 0) != 0 ? 2 : 0) |
                    (co.u32(RivePropKey.constraintSourceSpace, 0) != 0
                        ? 8
                        : 0) |
                    (!doesCopyX ? 16 : 0) |
                    (!doesCopyY ? 32 : 0);
                final cl = readClamps(twoAxis: true);
                doc.liveConstraints.add(
                  IrLiveConstraint(
                    kind: LiveConstraintKind.scale,
                    compositionIndex: compIdx,
                    ownerNodeId: ownerNid,
                    targetNodeId: tgtNid,
                    flags: cFlags,
                    param0: strength,
                    param1: copyX,
                    param2: copyY,
                    clampFlags: cl.clampFlags,
                    minX: cl.minX,
                    maxX: cl.maxX,
                    minY: cl.minY,
                    maxY: cl.maxY,
                  ),
                );
              } else if (co.typeKey == RiveTypeKey.rotationConstraint) {
                liveConstraintOwnerObjs.add(ownerObj);
                final int lcIdx = doc.liveConstraints.length;
                liveConstraintIdsByObjIdx
                    .putIfAbsent(cIdx, () => <int>[])
                    .add(lcIdx);
                final bool doesCopy =
                    co.u32(RivePropKey.constraintDoesCopy, 1) != 0;
                final double copyF = doesCopy
                    ? co.flt(RivePropKey.constraintCopyFactor, 1.0)
                    : 0.0;
                final int cFlags = (co.u32(RivePropKey.constraintOffset, 0) != 0
                        ? 1
                        : 0) |
                    (co.u32(RivePropKey.constraintDestSpace, 0) != 0 ? 2 : 0) |
                    (co.u32(RivePropKey.constraintSourceSpace, 0) != 0
                        ? 8
                        : 0) |
                    (!doesCopy ? 16 : 0);
                final cl = readClamps(twoAxis: false);
                doc.liveConstraints.add(
                  IrLiveConstraint(
                    kind: LiveConstraintKind.rotation,
                    compositionIndex: compIdx,
                    ownerNodeId: ownerNid,
                    targetNodeId: tgtNid,
                    flags: cFlags,
                    param0: strength,
                    param1: copyF,
                    clampFlags: cl.clampFlags,
                    minX: cl.minX,
                    maxX: cl.maxX,
                  ),
                );
              } else if (co.typeKey == RiveTypeKey.ikConstraint) {
                liveConstraintOwnerObjs.add(ownerObj);
                final int parentBoneCount =
                    co.u32(RivePropKey.ikParentBoneCount, 0);
                int secNid = kNoResourceId;
                if (parentBoneCount >= 1) {
                  int curBoneObj =
                      abObjs[ownerObj].u32(RivePropKey.parentId, 0);
                  for (int step = 0;
                      step < parentBoneCount &&
                          curBoneObj > 0 &&
                          curBoneObj < sceneEnd;
                      step++) {
                    liveConstraintOwnerObjs.add(curBoneObj);
                    if (step == 0) {
                      final int directParentNid = comp.nodes[ownerNid].parentId;
                      secNid = (directParentNid >= 0 &&
                              directParentNid < comp.nodes.length)
                          ? directParentNid
                          : ensureSceneObjAncestors(curBoneObj);
                    } else {
                      ensureSceneObjAncestors(curBoneObj);
                    }
                    curBoneObj =
                        abObjs[curBoneObj].u32(RivePropKey.parentId, 0);
                  }
                }
                final int lcIdx = doc.liveConstraints.length;
                liveConstraintIdsByObjIdx
                    .putIfAbsent(cIdx, () => <int>[])
                    .add(lcIdx);
                doc.liveConstraints.add(
                  IrLiveConstraint(
                    kind: LiveConstraintKind.ik,
                    compositionIndex: compIdx,
                    ownerNodeId: ownerNid,
                    secondaryNodeId: secNid,
                    targetNodeId: tgtNid,
                    flags:
                        co.u32(RivePropKey.ikInvertDirection, 0) != 0 ? 1 : 0,
                    param0: strength.clamp(0.0, 1.0),
                    param1: parentBoneCount.toDouble(),
                  ),
                );
              }
            }
          }
        }
      }
    }

    // Emit live `inverseLocal` constraints for any `__clip_matte_space_*` node
    // whose compensated ancestor is driven at runtime by a live FollowPath or
    // live cursor/translation/rotation/IK constraint (e.g. Raivu portal enemy).
    for (final (int adjId, int stepObj, int _, List<int> _) in clipSpaceNodes) {
      if (!liveFollowPathOwnerObjs.contains(stepObj) &&
          !liveConstraintOwnerObjs.contains(stepObj)) {
        continue;
      }
      final List<int>? stepNids = nodeIdsByObjIdx[stepObj];
      if (stepNids == null || stepNids.isEmpty) continue;
      doc.liveConstraints.add(
        IrLiveConstraint(
          kind: LiveConstraintKind.inverseLocal,
          compositionIndex: compIdx,
          ownerNodeId: adjId,
          targetNodeId: stepNids.first,
        ),
      );
    }

    // Emit scene DataBindings (`tk=447`) and ArtboardLists (`tk=559`).
    final Map<int, (int vmIdx, int propIdx)> vmWriteBackByCustomPropObj =
        <int, (int, int)>{};
    final List<int> hostedListItemComps = <int>[];
    if (doc.viewModels.isNotEmpty) {
      void collectConverterSteps(
        int cid,
        List<DataConverterStepData> out,
        Set<int> visited,
      ) {
        if (cid < 0 || cid >= converters.length || !visited.add(cid)) return;
        final _RiveConverterInfo c = converters[cid];
        switch (c.typeKey) {
          case 490: // DataConverterToString
            final int decimals = c.toStringDecimals.clamp(0, 15);
            final int roundBits = (c.toStringFlags & 0x03) << 4;
            final bool stripTrailing = (c.toStringFlags & 0x04) != 0;
            final bool hexFmt = (c.toStringFlags & 0x08) != 0 ||
                (c.toStringColorFormat != null &&
                    c.toStringColorFormat!.toLowerCase().contains('hex'));
            final int fmtFlags = decimals |
                roundBits |
                (stripTrailing ? 0x40 : 0) |
                (hexFmt ? 0x80 : 0);
            out.add(
              DataConverterStepData(
                kind: DataConverterStepKind.toStringFmt,
                flags: fmtFlags,
              ),
            );
          case 500: // DataConverterOperation
          case 514:
          case 515:
            final int opIdx = (c.opType ?? (c.typeKey == 500 ? 0 : 2))
                .clamp(0, DataConverterOp.values.length - 1);
            out.add(
              DataConverterStepData(
                kind: DataConverterStepKind.operation,
                flags: opIdx,
                p0: c.scaleParam,
              ),
            );
          case 519: // DataConverterRangeMapper
            final double maxIn = c.hasExplicitRangeMaxIn ? c.rangeMaxIn : 1.0;
            out.add(
              DataConverterStepData(
                kind: DataConverterStepKind.rangeMapper,
                flags: c.rangeFlags,
                p0: c.rangeMinIn,
                p1: maxIn,
                p2: c.rangeMinOut,
                p3: c.rangeMaxOut,
              ),
            );
          case 534: // DataConverterInterpolator
            if (c.interpDuration > 1e-4) {
              final int iFlags =
                  c.interpEasing.index | ((c.interpElasticDir & 0x03) << 4);
              out.add(
                DataConverterStepData(
                  kind: DataConverterStepKind.interpolate,
                  flags: iFlags,
                  p0: c.interpDuration,
                  p1: c.interpP1,
                  p2: c.interpP2,
                  p3: c.interpP3,
                  p4: c.interpP4,
                ),
              );
            }
          case 535: // DataConverterBooleanNegate
            out.add(
              const DataConverterStepData(
                kind: DataConverterStepKind.boolNegate,
              ),
            );
          case 617: // DataConverterBooleanToNumber
            out.add(
              const DataConverterStepData(
                kind: DataConverterStepKind.boolToNumber,
                p0: 1.0,
                p1: 0.0,
              ),
            );
          case 499: // DataConverterGroup (arbitrary ordered chain)
            for (final int childCid in c.childConverterIds) {
              collectConverterSteps(childCid, out, visited);
            }
        }
        visited.remove(cid);
      }

      (DataBindConverterKind, double, List<DataConverterStepData>)
          resolveConverter(int cid) {
        if (cid < 0 || cid >= converters.length) {
          return (
            DataBindConverterKind.none,
            0.0,
            const <DataConverterStepData>[],
          );
        }
        final List<DataConverterStepData> steps = <DataConverterStepData>[];
        collectConverterSteps(cid, steps, <int>{});
        if (steps.isEmpty) {
          return (
            DataBindConverterKind.none,
            0.0,
            const <DataConverterStepData>[],
          );
        }
        // Keep compact legacy wire encoding for simple single-step / legacy
        // interpolator+toStringInt cases so existing assets stay zero-overhead.
        if (steps.length == 1) {
          final DataConverterStepData s = steps.first;
          if (s.kind == DataConverterStepKind.toStringFmt && s.flags == 0) {
            return (
              DataBindConverterKind.toStringInt,
              0.0,
              const <DataConverterStepData>[],
            );
          }
          if (s.kind == DataConverterStepKind.operation &&
              s.flags == DataConverterOp.mul.index) {
            return (
              DataBindConverterKind.scale,
              s.p0,
              const <DataConverterStepData>[],
            );
          }
          if (s.kind == DataConverterStepKind.operation &&
              s.flags == DataConverterOp.add.index) {
            return (
              DataBindConverterKind.offset,
              s.p0,
              const <DataConverterStepData>[],
            );
          }
          if (s.kind == DataConverterStepKind.boolToNumber &&
              s.p0 == 1.0 &&
              s.p1 == 0.0) {
            return (
              DataBindConverterKind.boolToNumber,
              1.0,
              const <DataConverterStepData>[],
            );
          }
          if (s.kind == DataConverterStepKind.interpolate &&
              (s.flags & 0x0F) == DataConverterEasing.linear.index) {
            return (
              DataBindConverterKind.interpolate,
              s.p0,
              const <DataConverterStepData>[],
            );
          }
        } else if (steps.length == 2 &&
            steps[0].kind == DataConverterStepKind.interpolate &&
            (steps[0].flags & 0x0F) == DataConverterEasing.linear.index &&
            steps[1].kind == DataConverterStepKind.toStringFmt &&
            steps[1].flags == 0) {
          return (
            DataBindConverterKind.interpolateToStringInt,
            steps[0].p0,
            const <DataConverterStepData>[],
          );
        }
        return (DataBindConverterKind.none, 0.0, steps);
      }

      final List<IrDataBind> derivedVmRangeBinds = <IrDataBind>[];
      for (int objIdx = 0; objIdx < sceneEnd; objIdx++) {
        final _RivObject o = abObjs[objIdx];
        if (o.dataBinds.isEmpty) continue;
        final int tk = o.typeKey;
        for (final _RivObject db in o.dataBinds) {
          final int propKey = db.u32(586, -1);
          final int flags = db.u32(587, 0);
          final List<int> path = db.pathIds(588);
          if (!_isValidVmPath(doc, path)) continue;
          final int convId = db.u32(660, -1);

          // Target-to-source write-back DataBindings (`flags & 1 != 0`) on
          // `CustomPropertyNumber` (`tk=127`, `prop=243`): e.g. `Chest` writing
          // animated `Counter` (`[1, 2]`), derived `ItemCount` (`[1, 3]`), and
          // derived `CounterToTotalNumber` (`[1, 1]`) so `ArtboardList` items
          // launch and disappear instead of staying frozen in `Idle`.
          if ((flags & 1) != 0) {
            if (enableNativeSkins &&
                (tk == RiveTypeKey.shape || tk == RiveTypeKey.pointsPath) &&
                propKey == 781) {
              // Target-to-source `prop 781` (pathLength) on a skinned path:
              // emit live runtime `DataBindTargetKind.vmPathLength` so runtime
              // bone/layout changes (e.g. Coin vs Gem target counters) update
              // ViewModel distances dynamically for hosted ArtboardList items.
              final List<int> pathObjs = tk == RiveTypeKey.shape
                  ? (pathsByShapeObj[objIdx] ?? const <int>[])
                  : <int>[objIdx];
              if (pathObjs.length == 1) {
                final int pObj = pathObjs.first;
                if (pObj > 0 &&
                    pObj < sceneEnd &&
                    abObjs[pObj].typeKey == RiveTypeKey.pointsPath &&
                    skinByPathObj.containsKey(pObj) &&
                    !keyedActualVertexPaths.contains(pObj)) {
                  final int pShapeObj = tk == RiveTypeKey.shape
                      ? objIdx
                      : abObjs[pObj].u32(RivePropKey.parentId, 0);
                  ensureSceneObjAncestors(pShapeObj);
                  final int? gid = geomIdByObjIdx[pObj] ??
                      buildGeometryForPathObj(pObj, allowHidden: true);
                  if (gid != null) {
                    doc.dataBindings.add(
                      IrDataBind(
                        compositionIndex: compIdx,
                        targetKind: DataBindTargetKind.vmPathLength,
                        targetId: (path[0] << 8) | (path[1] & 0xFF),
                        targetSubId: gid,
                        sourcePath: const <int>[],
                      ),
                    );
                  }
                }
              }
            } else if ((tk == RiveTypeKey.node ||
                    tk == RiveTypeKey.rootBone ||
                    tk == RiveTypeKey.shape) &&
                (propKey == RivePropKey.x || propKey == RivePropKey.y) &&
                path.length == 2) {
              final List<int>? nids = nodeIdsByObjIdx[objIdx];
              if (nids != null && nids.isNotEmpty) {
                doc.dataBindings.add(
                  IrDataBind(
                    compositionIndex: compIdx,
                    targetKind: propKey == RivePropKey.x
                        ? DataBindTargetKind.vmNodePosX
                        : DataBindTargetKind.vmNodePosY,
                    targetId: (path[0] << 8) | (path[1] & 0xFF),
                    targetSubId: nids.first,
                    sourcePath: const <int>[],
                  ),
                );
              }
            } else if (tk == RiveTypeKey.customPropertyNumber &&
                propKey == RivePropKey.customPropNumberValue) {
              if (convId < 0) {
                vmWriteBackByCustomPropObj[objIdx] = (path[0], path[1]);
              } else if (convId < converters.length) {
                final _RiveConverterInfo c = converters[convId];
                final int destPacked = (path[0] << 8) | (path[1] & 0xFF);
                if (c.typeKey == 536 &&
                    c.valuePath != null &&
                    c.valuePath!.length >= 2 &&
                    c.formulaOp == 1 &&
                    c.formulaConst != null) {
                  // Formula `source - const` (e.g. `ItemCount = NumberOfCoinsOrGems - 3`)
                  doc.dataBindings.add(
                    IrDataBind(
                      compositionIndex: compIdx,
                      targetKind: DataBindTargetKind.vmNumber,
                      targetId: destPacked,
                      sourcePath: c.valuePath!,
                      converterKind: DataBindConverterKind.subtractConst,
                      converterParam: c.formulaConst!,
                    ),
                  );
                } else if (c.typeKey == 499) {
                  // Group combining `Add` (`500`, sourcePath) + `RangeMapper` (`519`, maxIn -> maxOutPath)
                  List<int>? addPath;
                  double maxIn = 100.0;
                  List<int>? maxOutPath;
                  for (final int childCid in c.childConverterIds) {
                    if (childCid < 0 || childCid >= converters.length) continue;
                    final _RiveConverterInfo cc = converters[childCid];
                    if (cc.typeKey == 500 &&
                        cc.valuePath != null &&
                        cc.valuePath!.length >= 2) {
                      addPath = cc.valuePath;
                    } else if (cc.typeKey == 519 &&
                        cc.valuePath != null &&
                        cc.valuePath!.length >= 2) {
                      maxIn = cc.rangeMaxIn;
                      maxOutPath = cc.valuePath;
                    }
                  }
                  if (addPath != null && maxOutPath != null) {
                    derivedVmRangeBinds.add(
                      IrDataBind(
                        compositionIndex: compIdx,
                        targetKind: DataBindTargetKind.vmNumber,
                        targetId: destPacked,
                        targetSubId:
                            (maxOutPath[0] << 8) | (maxOutPath[1] & 0xFF),
                        sourcePath: addPath,
                        converterKind: DataBindConverterKind.rangeMapToVm,
                        converterParam: maxIn,
                      ),
                    );
                  }
                }
              }
            }
            continue;
          }
          final (
            DataBindConverterKind cKind,
            double cParam,
            List<DataConverterStepData> cChain,
          ) = resolveConverter(convId);

          if (tk == RiveTypeKey.textValueRun &&
              propKey == RivePropKey.textRunText) {
            final (int cfgId, int runIdx)? tr = textConfigRunByRunObj[objIdx];
            if (tr != null) {
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: DataBindTargetKind.textRun,
                  targetId: tr.$1,
                  targetSubId: tr.$2,
                  sourcePath: path,
                  converterKind: cKind,
                  converterParam: cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if (tk == RiveTypeKey.solidColor &&
              propKey == RivePropKey.colorValue) {
            final int? pid = paintIdByObjIdx[objIdx];
            if (pid != null) {
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: DataBindTargetKind.paintColor,
                  targetId: pid,
                  sourcePath: path,
                  converterKind: cKind,
                  converterParam: cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if ((tk == RiveTypeKey.fill ||
                  tk == RiveTypeKey.stroke ||
                  tk == RiveTypeKey.solidColor ||
                  tk == RiveTypeKey.linearGradient ||
                  tk == RiveTypeKey.radialGradient) &&
              (propKey == RivePropKey.paintOpacity ||
                  propKey == RivePropKey.opacity ||
                  propKey == RivePropKey.paintIsVisible)) {
            final int? pid = paintIdByObjIdx[objIdx];
            if (pid != null) {
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: DataBindTargetKind.paintOpacity,
                  targetId: pid,
                  sourcePath: path,
                  converterKind: propKey == RivePropKey.paintIsVisible &&
                          cKind == DataBindConverterKind.none &&
                          cChain.isEmpty
                      ? DataBindConverterKind.boolToNumber
                      : cKind,
                  converterParam: propKey == RivePropKey.paintIsVisible &&
                          cKind == DataBindConverterKind.none &&
                          cChain.isEmpty
                      ? 1.0
                      : cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if (tk == RiveTypeKey.stroke &&
              propKey == RivePropKey.thickness) {
            final int? pid = paintIdByObjIdx[objIdx];
            if (pid != null) {
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: DataBindTargetKind.strokeThickness,
                  targetId: pid,
                  sourcePath: path,
                  converterKind: cKind,
                  converterParam: cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if (tk == RiveTypeKey.trimPath &&
              (propKey == RivePropKey.trimStart ||
                  propKey == RivePropKey.trimEnd ||
                  propKey == RivePropKey.trimOffset)) {
            final int? fxId = effectIdByObjIdx[objIdx];
            if (fxId != null) {
              final DataBindTargetKind trimKind = switch (propKey) {
                RivePropKey.trimStart => DataBindTargetKind.trimStart,
                RivePropKey.trimEnd => DataBindTargetKind.trimEnd,
                _ => DataBindTargetKind.trimOffset,
              };
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: trimKind,
                  targetId: fxId,
                  sourcePath: path,
                  converterKind: cKind,
                  converterParam: cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if (tk == RiveTypeKey.gradientStop &&
              (propKey == RivePropKey.stopColor ||
                  propKey == RivePropKey.stopPosition)) {
            final (int sid, int stopIdx)? stopTarget =
                stopIndexByObjIdx[objIdx];
            if (stopTarget != null) {
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: propKey == RivePropKey.stopColor
                      ? DataBindTargetKind.gradientStopColor
                      : DataBindTargetKind.gradientStopPos,
                  targetId: stopTarget.$1,
                  targetSubId: stopTarget.$2,
                  sourcePath: path,
                  converterKind: cKind,
                  converterParam: cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if ((tk == RiveTypeKey.linearGradient ||
                  tk == RiveTypeKey.radialGradient) &&
              (propKey == RivePropKey.gradStartX ||
                  propKey == RivePropKey.gradStartY ||
                  propKey == RivePropKey.gradEndX ||
                  propKey == RivePropKey.gradEndY)) {
            final int? sid = shaderIdByObjIdx[objIdx];
            if (sid != null) {
              final DataBindTargetKind gKind = switch (propKey) {
                RivePropKey.gradStartX => DataBindTargetKind.shaderGradStartX,
                RivePropKey.gradStartY => DataBindTargetKind.shaderGradStartY,
                RivePropKey.gradEndX => DataBindTargetKind.shaderGradEndX,
                _ => DataBindTargetKind.shaderGradEndY,
              };
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: gKind,
                  targetId: sid,
                  sourcePath: path,
                  converterKind: cKind,
                  converterParam: cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if (tk == RiveTypeKey.layoutComponent &&
              propKey == RivePropKey.width) {
            final int? rectGid = layoutRectGeomIdByObjIdx[objIdx];
            if (rectGid != null) {
              final int pObj = o.u32(RivePropKey.parentId, 0);
              final double parentW = pObj > 0 && pObj < sceneEnd
                  ? abObjs[pObj].flt(RivePropKey.width, w)
                  : w;
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: DataBindTargetKind.layoutWidth,
                  targetId: rectGid,
                  targetSubId: parentW.round().clamp(1, 0xFFFE),
                  sourcePath: path,
                  converterKind: cKind,
                  converterParam: cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if (tk == RiveTypeKey.artboardList && propKey == 800) {
            final List<int>? nids = nodeIdsByObjIdx[objIdx];
            if (nids != null && nids.isNotEmpty) {
              int listVmIdx = 0;
              if (convId >= 0 &&
                  convId < converters.length &&
                  converters[convId].typeKey == 568) {
                listVmIdx = converters[convId].listVmIdx;
              } else {
                final IrViewModelProperty? leafProp =
                    _resolveLeafVmProperty(doc, path);
                if (leafProp != null &&
                    leafProp.kind == ViewModelPropertyKind.list &&
                    leafProp.refIndex < doc.viewModels.length) {
                  listVmIdx = leafProp.refIndex;
                }
              }
              int itemCompIdx = specializedListItemByHost[compIdx] ?? -1;
              if (itemCompIdx < 0) {
                for (int ai = 0; ai < artboardVmIds.length; ai++) {
                  if (ai != compIdx && artboardVmIds[ai] == listVmIdx) {
                    itemCompIdx = ai;
                    break;
                  }
                }
              }
              if (itemCompIdx >= 0) {
                hostedListItemComps.add(itemCompIdx);
                doc.artboardLists.add(
                  IrArtboardList(
                    compositionIndex: compIdx,
                    hostNodeId: nids.first,
                    itemCompositionIndex: itemCompIdx,
                    sourcePath: path,
                  ),
                );
              }
            }
          } else if (tk == RiveTypeKey.solo &&
              propKey == RivePropKey.soloActiveComponentId) {
            final List<int>? nids = nodeIdsByObjIdx[objIdx];
            if (nids != null) {
              for (final int nid in nids) {
                doc.dataBindings.add(
                  IrDataBind(
                    compositionIndex: compIdx,
                    targetKind: DataBindTargetKind.soloActiveChild,
                    targetId: nid,
                    sourcePath: path,
                    converterKind: cKind,
                    converterParam: cParam,
                    converterChain: cChain,
                  ),
                );
              }
            }
          } else if (tk == RiveTypeKey.followPathConstraint &&
              propKey == RivePropKey.followPathDistance) {
            final List<int>? fpIds = followPathIdsByObjIdx[objIdx];
            if (fpIds != null) {
              for (final int fpId in fpIds) {
                doc.dataBindings.add(
                  IrDataBind(
                    compositionIndex: compIdx,
                    targetKind: DataBindTargetKind.followPathDistance,
                    targetId: fpId,
                    sourcePath: path,
                    converterKind: cKind,
                    converterParam: cParam,
                    converterChain: cChain,
                  ),
                );
              }
            }
          } else if ((tk == RiveTypeKey.ikConstraint ||
                  tk == RiveTypeKey.distanceConstraint ||
                  tk == RiveTypeKey.transformConstraint ||
                  tk == RiveTypeKey.translationConstraint ||
                  tk == RiveTypeKey.scaleConstraint ||
                  tk == RiveTypeKey.rotationConstraint) &&
              propKey == RivePropKey.constraintStrength) {
            final List<int>? lcIds = liveConstraintIdsByObjIdx[objIdx];
            if (lcIds != null) {
              for (final int lcId in lcIds) {
                doc.dataBindings.add(
                  IrDataBind(
                    compositionIndex: compIdx,
                    targetKind: DataBindTargetKind.constraintStrength,
                    targetId: lcId,
                    sourcePath: path,
                    converterKind: cKind,
                    converterParam: cParam,
                    converterChain: cChain,
                  ),
                );
              }
            }
          } else if (tk == RiveTypeKey.nestedBool ||
              tk == RiveTypeKey.nestedNumber ||
              tk == RiveTypeKey.nestedTrigger) {
            final (int precompNid, int inpIdx, bool isBool)? niTarget =
                nestedInputByObjIdx[objIdx];
            if (niTarget != null) {
              doc.dataBindings.add(
                IrDataBind(
                  compositionIndex: compIdx,
                  targetKind: DataBindTargetKind.nestedInput,
                  targetId: niTarget.$1,
                  targetSubId: niTarget.$2,
                  sourcePath: path,
                  converterKind: cKind,
                  converterParam: cParam,
                  converterChain: cChain,
                ),
              );
            }
          } else if (tk == RiveTypeKey.node ||
              tk == RiveTypeKey.rootBone ||
              tk == RiveTypeKey.shape ||
              tk == RiveTypeKey.image ||
              tk == RiveTypeKey.text ||
              tk == RiveTypeKey.solo ||
              tk == RiveTypeKey.layoutComponent ||
              tk == RiveTypeKey.nestedArtboard ||
              tk == RiveTypeKey.nestedArtboardLeaf ||
              tk == RiveTypeKey.nestedArtboardLayout) {
            final List<int>? nids = nodeIdsByObjIdx[objIdx];
            final DataBindTargetKind? nKind = switch (propKey) {
              RivePropKey.scaleX => DataBindTargetKind.nodeScaleX,
              RivePropKey.scaleY => DataBindTargetKind.nodeScaleY,
              RivePropKey.x ||
              RivePropKey.rootBoneX =>
                DataBindTargetKind.nodePosX,
              RivePropKey.y ||
              RivePropKey.rootBoneY =>
                DataBindTargetKind.nodePosY,
              RivePropKey.opacity => DataBindTargetKind.nodeOpacity,
              RivePropKey.rotation => DataBindTargetKind.nodeRotation,
              RivePropKey.drawableFlags ||
              RivePropKey.paintIsVisible =>
                DataBindTargetKind.nodeVisible,
              _ => null,
            };
            if (nids != null && nKind != null) {
              for (final int nid in nids) {
                doc.dataBindings.add(
                  IrDataBind(
                    compositionIndex: compIdx,
                    targetKind: nKind,
                    targetId: nid,
                    sourcePath: path,
                    converterKind: cKind,
                    converterParam: cParam,
                    converterChain: cChain,
                  ),
                );
              }
            }
          }
        }
      }
      // Emit range-mapped VM bindings after direct/formula VM bindings so
      // `ItemCount` is computed before `CounterToTotalNumber` reads it.
      doc.dataBindings.addAll(derivedVmRangeBinds);
    }

    // Parse LinearAnimations & StateMachines from `abObjs[sceneEnd..]`
    final Map<(int, int), double> measuredPathLengths = <(int, int), double>{};
    _parseAnimationsAndStateMachines(
      abObjs: abObjs,
      sceneEnd: sceneEnd,
      compIdx: compIdx,
      doc: doc,
      converters: converters,
      nodeIdsByObjIdx: nodeIdsByObjIdx,
      staticWorld: staticWorld,
      clipSpaceNodes: clipSpaceNodes,
      clipBypassNodeIdsByClipObj: clipBypassNodeIdsByClipObj,
      paintIdByObjIdx: paintIdByObjIdx,
      strokeWidthScaleByPaintId: strokeWidthScaleByPaintId,
      shaderIdByObjIdx: shaderIdByObjIdx,
      stopsByGradObj: stopsByGradObj,
      geomIdByObjIdx: geomIdByObjIdx,
      allGeomIdsByObjIdx: allGeomIdsByObjIdx,
      effectIdByObjIdx: effectIdByObjIdx,
      soloChildIndexBySoloObj: soloChildIndexBySoloObj,
      soloGateNodesBySoloObj: soloGateNodesBySoloObj,
      drawRuleGateNodesByRuleObj: drawRuleGateNodesByRuleObj,
      vertexAnimByPathObj: vertexAnimByPathObj,
      skinByPathObj: skinByPathObj,
      tendonsBySkinObj: tendonsBySkinObj,
      weightByVertexObj: weightByVertexObj,
      constraintsByOwnerObj: constraintsByOwnerObj,
      joystickObjs: joystickObjs,
      nestedRemapToPrecompNode: nestedRemapToPrecompNode,
      nestedSimpleSpeedByPrecompNode: nestedSimpleSpeedByPrecompNode,
      nestedSimpleAnimObjToPrecompNode: nestedSimpleAnimObjToPrecompNode,
      nestedInputByObjIdx: nestedInputByObjIdx,
      nestedTriggerObjIds: nestedTriggerObjIds,
      artboardEventNames: artboardEventNames,
      artboardAnimDurationsSec: artboardAnimDurationsSec,
      fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
      vmWriteBackByCustomPropObj: vmWriteBackByCustomPropObj,
      textConfigRunByRunObj: textConfigRunByRunObj,
      layoutRectGeomIdByObjIdx: layoutRectGeomIdByObjIdx,
      listenerTargetHitboxObjIds: <int>{
        ...listenerTargetSubtreeObjIds,
        ...listenerTargetAncestorObjIds,
      },
      keyedObjIds: keyedObjIds,
      keyedTransformObjIds: keyedTransformObjIds,
      keyedRadiusVertexObjIds: keyedRadiusVertexObjIds,
      keyedActualVertexPaths: keyedActualVertexPaths,
      pathsByShapeObj: pathsByShapeObj,
      verticesByPathObj: verticesByPathObj,
      childrenOf: childrenOf,
      artboardWidth: w,
      artboardHeight: h,
      artboardSizes: artboardSizes,
      origLayoutProps: origLayoutProps,
      restFlexLayout: restFlexLayout,
      measuredPathLengthsOut: measuredPathLengths,
      liveFollowPathConstraintObjs: liveFollowPathConstraintObjs,
      liveFollowPathOwnerObjs: liveFollowPathOwnerObjs,
      liveConstraintOwnerObjs: liveConstraintOwnerObjs,
      liveConstraintIdsByObjIdx: liveConstraintIdsByObjIdx,
      nonScaledStrokePaints: nonScaledStrokePaints,
      paramPolyAnimByPathObj: paramPolyAnimByPathObj,
      dashesByEffectObj: dashesByEffectObj,
      dashPathLenByEffectObj: dashPathLenByEffectObj,
      enableNativeSkins: enableNativeSkins,
    );
    if (measuredPathLengths.isNotEmpty && hostedListItemComps.isNotEmpty) {
      for (final int itemCompIdx in hostedListItemComps) {
        layoutVmNumberOverridesByComp
            .putIfAbsent(itemCompIdx, () => <(int, int), double>{})
            .addAll(measuredPathLengths);
      }
    }
  }

  /// Builds a deformable UV triangle mesh geometry (`GeometryKind.uvMesh`) from
  /// a Rive `Mesh` (`109`) object and its `MeshVertex`/`ContourMeshVertex` children.
  int? _buildUvMeshGeometry({
    required int meshObjIdx,
    required List<_RivObject> abObjs,
    required Map<int, List<int>> meshVertsByMeshObj,
    required IrDocument doc,
    required Map<int, _VertexAnimBinding> vertexAnimByPathObj,
  }) {
    final List<int> vObjs = meshVertsByMeshObj[meshObjIdx] ?? const <int>[];
    if (vObjs.isEmpty) return null;
    final Object? rawIdxBytes =
        abObjs[meshObjIdx].props[RivePropKey.meshTriangleIndices];
    if (rawIdxBytes is! Uint8List || rawIdxBytes.isEmpty) return null;
    final _RivReader idxReader = _RivReader(rawIdxBytes);
    final List<int> triIndices = <int>[];
    while (idxReader.hasMore) {
      triIndices.add(idxReader.readVarUint());
    }
    if (triIndices.length < 3 || triIndices.length % 3 != 0) return null;
    for (final int idx in triIndices) {
      if (idx < 0 || idx >= vObjs.length) return null;
    }

    final List<double> coords = <double>[];
    final List<double> uvs = <double>[];
    for (final int vObjIdx in vObjs) {
      final _RivObject vo = abObjs[vObjIdx];
      coords
        ..add(vo.flt(RivePropKey.vertexX, 0.0))
        ..add(vo.flt(RivePropKey.vertexY, 0.0));
      uvs
        ..add(vo.flt(RivePropKey.meshVertexU, 0.0))
        ..add(vo.flt(RivePropKey.meshVertexV, 0.0));
    }

    final int gid = doc.geometries.length;
    doc.geometries.add(
      IrGeometry(
        kind: GeometryKind.uvMesh,
        coordinates: coords,
        params: uvs,
        indices: triIndices,
      ),
    );
    vertexAnimByPathObj[meshObjIdx] = _VertexAnimBinding(
      geometryId: gid,
      vertexObjIdxs: vObjs,
      closed: false,
      transform: Affine2D.identity,
    );
    return gid;
  }

  /// Reproduces `Artboard.buildDrawOrder` + `Artboard.sortDrawOrder` + reverse
  /// draw traversal from `rive-runtime`, returning `Shape` object indices in
  /// exact back-to-front draw order.
  List<int> _computeRiveBackToFrontDrawOrder({
    required List<_RivObject> abObjs,
    required int sceneEnd,
    required Map<int, List<int>> childrenOf,
    required Map<int, int> drawRulesByNodeObj,
    required Map<int, List<int>> drawTargetsByRulesObj,
    Map<int, int>? ruleTargetOverrides,
    Map<int, int?>? effectiveRuleByDrawableOut,
  }) {
    // 1. DFS pre-order walk collecting Drawables (Shapes) and their inherited
    //    active DrawTarget.
    final List<int> drawables = <int>[];
    final Map<int, int?> activeTargetOfDrawable = <int, int?>{};
    final List<int> allRuleObjs = <int>[];

    int? activeTargetForRule(int? ruleObjIdx) {
      if (ruleObjIdx == null) return null;
      final int targetId = ruleTargetOverrides != null &&
              ruleTargetOverrides.containsKey(ruleObjIdx)
          ? ruleTargetOverrides[ruleObjIdx]!
          : abObjs[ruleObjIdx].u32(RivePropKey.drawRulesTargetId, -1);
      if (targetId >= 0 &&
          targetId < sceneEnd &&
          abObjs[targetId].typeKey == RiveTypeKey.drawTarget) {
        return targetId;
      }
      return null;
    }

    void walk(int objIdx, int? inheritedRule) {
      final int? ownRule = drawRulesByNodeObj[objIdx];
      if (ownRule != null && !allRuleObjs.contains(ownRule)) {
        allRuleObjs.add(ownRule);
      }
      final int? effectiveRule = ownRule ?? inheritedRule;
      if (abObjs[objIdx].typeKey == RiveTypeKey.shape ||
          abObjs[objIdx].typeKey == RiveTypeKey.image ||
          abObjs[objIdx].typeKey == RiveTypeKey.text ||
          abObjs[objIdx].typeKey == RiveTypeKey.nestedArtboard ||
          abObjs[objIdx].typeKey == RiveTypeKey.nestedArtboardLeaf ||
          abObjs[objIdx].typeKey == RiveTypeKey.nestedArtboardLayout ||
          abObjs[objIdx].typeKey == RiveTypeKey.artboardList) {
        drawables.add(objIdx);
        activeTargetOfDrawable[objIdx] = activeTargetForRule(effectiveRule);
        effectiveRuleByDrawableOut?[objIdx] = effectiveRule;
      }
      for (final int child in childrenOf[objIdx] ?? const <int>[]) {
        final int ctk = abObjs[child].typeKey;
        if (ctk == RiveTypeKey.node ||
            ctk == RiveTypeKey.shape ||
            ctk == RiveTypeKey.bone ||
            ctk == RiveTypeKey.rootBone ||
            ctk == RiveTypeKey.solo ||
            ctk == RiveTypeKey.image ||
            ctk == RiveTypeKey.text ||
            ctk == RiveTypeKey.nSlicer ||
            ctk == RiveTypeKey.nestedArtboard ||
            ctk == RiveTypeKey.nestedArtboardLeaf ||
            ctk == RiveTypeKey.layoutComponent ||
            ctk == RiveTypeKey.nestedArtboardLayout ||
            ctk == RiveTypeKey.artboardList ||
            ctk == RiveTypeKey.scriptedNode) {
          walk(child, effectiveRule);
        }
      }
    }

    walk(0, null);

    // 2. Partition drawables into base linked list + per-DrawTarget buckets
    final List<int> baseOrder = <int>[];
    final Map<int, List<int>> bucketByTarget = <int, List<int>>{};
    for (final int d in drawables) {
      final int? tgt = activeTargetOfDrawable[d];
      if (tgt != null) {
        bucketByTarget.putIfAbsent(tgt, () => <int>[]).add(d);
      } else {
        baseOrder.add(d);
      }
    }

    // 3. Topologically order DrawTargets (target A depends on B if A's anchor
    //    drawable itself belongs to B) and splice buckets before/after anchor.
    final List<int> allTargets = <int>[];
    for (final int r in allRuleObjs) {
      allTargets.addAll(drawTargetsByRulesObj[r] ?? const <int>[]);
    }
    final List<int> ordered = List<int>.of(baseOrder);
    final Set<int> insertedTargets = <int>{};
    bool progress = true;
    while (progress) {
      progress = false;
      for (final int tgt in allTargets) {
        if (insertedTargets.contains(tgt)) continue;
        final List<int>? bucket = bucketByTarget[tgt];
        if (bucket == null || bucket.isEmpty) {
          insertedTargets.add(tgt);
          continue;
        }
        final int anchor =
            abObjs[tgt].u32(RivePropKey.drawTargetDrawableId, -1);
        final int anchorIdx = ordered.indexOf(anchor);
        if (anchorIdx == -1) continue;
        final int placement =
            abObjs[tgt].u32(RivePropKey.drawTargetPlacement, 0);
        // 0 = before (front of anchor), 1 = after (behind anchor)
        final int insertAt = placement == 0 ? anchorIdx : anchorIdx + 1;
        ordered.insertAll(insertAt, bucket);
        insertedTargets.add(tgt);
        progress = true;
      }
    }
    // Append any remaining buckets whose anchor wasn't found
    for (final int tgt in allTargets) {
      if (!insertedTargets.contains(tgt)) {
        final List<int>? bucket = bucketByTarget[tgt];
        if (bucket != null) ordered.addAll(bucket);
      }
    }

    // 4. Rive draws `firstDrawable (= lastDrawable)` backwards via `.prev`!
    return ordered.reversed.toList(growable: false);
  }

  void _parseAnimationsAndStateMachines({
    required List<_RivObject> abObjs,
    required int sceneEnd,
    required int compIdx,
    required IrDocument doc,
    required List<_RiveConverterInfo> converters,
    required Map<int, List<int>> nodeIdsByObjIdx,
    required List<Affine2D> staticWorld,
    required List<
            (
              int adjNodeId,
              int parentObjIdx,
              int lcaObjIdx,
              List<int> parentToLcaChain,
            )>
        clipSpaceNodes,
    required Map<int, List<int>> clipBypassNodeIdsByClipObj,
    required Map<int, int> paintIdByObjIdx,
    required Map<int, double> strokeWidthScaleByPaintId,
    required Map<int, int> shaderIdByObjIdx,
    required Map<int, List<int>> stopsByGradObj,
    required Map<int, int> geomIdByObjIdx,
    required Map<int, List<int>> allGeomIdsByObjIdx,
    required Map<int, int> effectIdByObjIdx,
    required Map<int, Map<int, int>> soloChildIndexBySoloObj,
    required Map<int, Map<int, List<int>>> soloGateNodesBySoloObj,
    required Map<int, Map<int, List<int>>> drawRuleGateNodesByRuleObj,
    required Map<int, _VertexAnimBinding> vertexAnimByPathObj,
    required Map<int, int> skinByPathObj,
    required Map<int, List<int>> tendonsBySkinObj,
    required Map<int, int> weightByVertexObj,
    required Map<int, List<int>> constraintsByOwnerObj,
    required List<int> joystickObjs,
    required Map<int, (int precompNodeId, int targetCompIdx, int localAnimIdx)>
        nestedRemapToPrecompNode,
    required Map<int, double> nestedSimpleSpeedByPrecompNode,
    required Map<int, int> nestedSimpleAnimObjToPrecompNode,
    required Map<int, (int precompNodeId, int inputIndex, bool isBool)>
        nestedInputByObjIdx,
    required Set<int> nestedTriggerObjIds,
    required List<Map<int, String>> artboardEventNames,
    required List<List<double>> artboardAnimDurationsSec,
    required Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
    required Map<int, (int vmIdx, int propIdx)> vmWriteBackByCustomPropObj,
    required Map<int, (int textConfigId, int runIdx)> textConfigRunByRunObj,
    required Map<int, int> layoutRectGeomIdByObjIdx,
    required Set<int> listenerTargetHitboxObjIds,
    required Set<int> keyedObjIds,
    required Set<int> keyedTransformObjIds,
    required Set<int> keyedRadiusVertexObjIds,
    required Set<int> keyedActualVertexPaths,
    required Map<int, List<int>> pathsByShapeObj,
    required Map<int, List<int>> verticesByPathObj,
    required Map<int, List<int>> childrenOf,
    required double artboardWidth,
    required double artboardHeight,
    required List<(double w, double h)> artboardSizes,
    required Map<int, Map<int, Object>> origLayoutProps,
    required Map<int, ({double x, double y, double w, double h, bool visible})>
        restFlexLayout,
    Map<(int, int), double>? measuredPathLengthsOut,
    Set<int> liveFollowPathConstraintObjs = const <int>{},
    Set<int> liveFollowPathOwnerObjs = const <int>{},
    Set<int> liveConstraintOwnerObjs = const <int>{},
    Map<int, List<int>> liveConstraintIdsByObjIdx = const <int, List<int>>{},
    List<(int paintId, int shapeObjIdx, double staticScale)>
        nonScaledStrokePaints = const <(int, int, double)>[],
    Map<int, (int geometryId, Affine2D transform, List<bool>? filletMask)>
        paramPolyAnimByPathObj = const <int, (int, Affine2D, List<bool>?)>{},
    Map<int, List<int>> dashesByEffectObj = const <int, List<int>>{},
    Map<int, double> dashPathLenByEffectObj = const <int, double>{},
    bool enableNativeSkins = true,
  }) {
    final int animBaseIdx = doc.animations.length;
    int smLayerCount = 0;
    for (int k = sceneEnd; k < abObjs.length; k++) {
      if (abObjs[k].typeKey == RiveTypeKey.stateMachineLayer) smLayerCount++;
    }
    final bool hasMultiLayerSm = smLayerCount >= 2;
    // Collect layout owners whose `layoutDisplay` is animated in any clip of
    // this artboard, plus their layout ancestors, so multi-layer clips that do
    // not control a container's `display` state never clobber its expanded size.
    final Set<int> artboardDisplayControlledOwners = <int>{};
    final Set<int> displayAnimatedLayoutObjs = <int>{};
    final Set<int> displayAnimatedStyleObjs = <int>{};
    final Set<int> gapAnimatedLayoutObjs = <int>{};
    final Set<int> unmodeledLayoutAnimatedOwners = <int>{};
    int displayControlledClips = 0;
    {
      int kObj = -1;
      bool clipHadDisplay = false;
      for (int k = sceneEnd; k < abObjs.length; k++) {
        final _RivObject ko = abObjs[k];
        if (ko.typeKey == RiveTypeKey.linearAnimation) {
          if (clipHadDisplay) displayControlledClips++;
          clipHadDisplay = false;
          kObj = -1;
        } else if (ko.typeKey == RiveTypeKey.keyedObject) {
          kObj = ko.u32(RivePropKey.keyedObjectId, -1);
        } else if (ko.typeKey == RiveTypeKey.keyedProperty &&
            kObj > 0 &&
            kObj < sceneEnd) {
          final int pk = ko.u32(RivePropKey.keyedPropertyKey, -1);
          if (hasMultiLayerSm && pk == RivePropKey.layoutDisplay) {
            clipHadDisplay = true;
            if (abObjs[kObj].typeKey == RiveTypeKey.layoutComponentStyle) {
              displayAnimatedStyleObjs.add(kObj);
            }
            int owner = abObjs[kObj].typeKey == RiveTypeKey.layoutComponentStyle
                ? abObjs[kObj].u32(RivePropKey.parentId, 0)
                : kObj;
            if (owner > 0 &&
                owner < sceneEnd &&
                abObjs[owner].typeKey == RiveTypeKey.layoutComponent) {
              displayAnimatedLayoutObjs.add(owner);
            }
            int guard = 0;
            while (owner > 0 && owner < sceneEnd && guard++ < 32) {
              if (abObjs[owner].typeKey == RiveTypeKey.layoutComponent) {
                artboardDisplayControlledOwners.add(owner);
              }
              owner = abObjs[owner].u32(RivePropKey.parentId, 0);
            }
          } else if (hasMultiLayerSm && (pk == 498 || pk == 499)) {
            final int owner =
                abObjs[kObj].typeKey == RiveTypeKey.layoutComponentStyle
                    ? abObjs[kObj].u32(RivePropKey.parentId, 0)
                    : kObj;
            if (owner > 0 &&
                owner < sceneEnd &&
                abObjs[owner].typeKey == RiveTypeKey.layoutComponent) {
              gapAnimatedLayoutObjs.add(owner);
            }
          } else if (abObjs[kObj].typeKey == RiveTypeKey.layoutComponentStyle &&
              (pk == 508 ||
                  pk == 509 ||
                  pk == 510 ||
                  pk == 511 ||
                  pk == RivePropKey.layoutPosLeft ||
                  pk == RivePropKey.layoutPosRight ||
                  pk == RivePropKey.layoutPosTop ||
                  pk == RivePropKey.layoutPosBottom ||
                  pk == RivePropKey.layoutWidthScaleType ||
                  pk == RivePropKey.layoutHeightScaleType ||
                  (!hasMultiLayerSm && pk == RivePropKey.layoutDisplay))) {
            final int owner = abObjs[kObj].u32(RivePropKey.parentId, 0);
            if (owner > 0 &&
                owner < sceneEnd &&
                abObjs[owner].typeKey == RiveTypeKey.layoutComponent) {
              unmodeledLayoutAnimatedOwners.add(owner);
            }
          }
        }
      }
      if (clipHadDisplay) displayControlledClips++;
    }

    // Build live runtime Flexbox layout tree (`doc.liveFlexNodes`) whenever:
    // (a) a multi-layer State Machine toggles `layoutDisplay` across multiple
    //     clips or inside a wrapping (`flexWrap != 0`) container, OR
    // (b) a `LayoutComponent` subtree contains a ViewModel-bound `TextValueRun`
    //     whose live runtime text dimensions drive `hug` sizing or wrapping.
    final Map<int, int> liveFlexIndexByObjIdx = <int, int>{};
    if (restFlexLayout.isNotEmpty) {
      int? styleIdOfOrig(int ownerObj) {
        final Map<int, Object>? op = origLayoutProps[ownerObj];
        final Object? rawSid = op?[RivePropKey.layoutStyleId];
        if (rawSid is int &&
            rawSid > 0 &&
            rawSid < sceneEnd &&
            abObjs[rawSid].typeKey == RiveTypeKey.layoutComponentStyle) {
          return rawSid;
        }
        for (final int c in childrenOf[ownerObj] ?? const <int>[]) {
          if (abObjs[c].typeKey == RiveTypeKey.layoutComponentStyle) return c;
        }
        return null;
      }

      int u32Orig(int objIdx, int propKey, int def) {
        final Object? v = origLayoutProps[objIdx]?[propKey];
        return v is int ? v : def;
      }

      double fltOrig(int objIdx, int propKey, double def) {
        final Object? v = origLayoutProps[objIdx]?[propKey];
        if (v is double) return v;
        if (v is int) return v.toDouble();
        return def;
      }

      bool hasOrigProp(int objIdx, int propKey) =>
          origLayoutProps[objIdx]?.containsKey(propKey) ?? false;

      // Detect `LayoutComponent` leaves directly owning a data-bound `Text`.
      final Map<int, int> dataBoundTextLeafByLayoutObj = <int, int>{};
      for (int o = 1; o < sceneEnd; o++) {
        if (abObjs[o].typeKey != RiveTypeKey.textValueRun) continue;
        final bool hasTextBind = abObjs[o].dataBinds.any(
              (_RivObject db) => db.u32(586, -1) == RivePropKey.textRunText,
            );
        if (!hasTextBind) continue;
        final int textObj = abObjs[o].u32(RivePropKey.parentId, 0);
        if (textObj <= 0 ||
            textObj >= sceneEnd ||
            abObjs[textObj].typeKey != RiveTypeKey.text) {
          continue;
        }
        final int layoutObj = abObjs[textObj].u32(RivePropKey.parentId, 0);
        if (layoutObj <= 0 ||
            layoutObj >= sceneEnd ||
            abObjs[layoutObj].typeKey != RiveTypeKey.layoutComponent) {
          continue;
        }
        // Only engage live Flexbox when this leaf or an ancestor hugs/wraps.
        bool anyHugOrWrap = false;
        int p = layoutObj;
        int guard = 0;
        while (p > 0 && p < sceneEnd && guard++ < 32) {
          if (abObjs[p].typeKey == RiveTypeKey.layoutComponent) {
            final int? sid = styleIdOfOrig(p);
            if (sid != null) {
              if (u32Orig(sid, RivePropKey.layoutWidthScaleType, 0) == 2 ||
                  u32Orig(sid, RivePropKey.layoutHeightScaleType, 0) == 2 ||
                  u32Orig(sid, 604, 0) != 0) {
                anyHugOrWrap = true;
                break;
              }
            }
          }
          p = abObjs[p].u32(RivePropKey.parentId, 0);
        }
        if (anyHugOrWrap) {
          dataBoundTextLeafByLayoutObj[layoutObj] = textObj;
        }
      }

      // Collect strict layout ancestors of display-animated nodes + gap-animated containers.
      final Set<int> dynamicContainerObjs = <int>{};
      bool anyWrapDynamic = false;
      if (hasMultiLayerSm && displayAnimatedLayoutObjs.isNotEmpty) {
        for (final int dObj in displayAnimatedLayoutObjs) {
          int p = abObjs[dObj].u32(RivePropKey.parentId, 0);
          int guard = 0;
          while (p > 0 && p < sceneEnd && guard++ < 32) {
            if (abObjs[p].typeKey == RiveTypeKey.layoutComponent) {
              dynamicContainerObjs.add(p);
              final int? sid = styleIdOfOrig(p);
              if (sid != null && u32Orig(sid, 604, 0) != 0) {
                anyWrapDynamic = true;
              }
            }
            p = abObjs[p].u32(RivePropKey.parentId, 0);
          }
        }
      }
      final bool enableDisplayFlex = hasMultiLayerSm &&
          displayAnimatedLayoutObjs.isNotEmpty &&
          (anyWrapDynamic || displayControlledClips >= 2);
      if (!enableDisplayFlex) {
        dynamicContainerObjs.clear();
      }

      // Collect top-level roots of data-bound text subtrees that do not conflict
      // with baked margin/position-inset/single-clip-display layout animations.
      final Set<int> dynamicTextRootObjs = <int>{};
      bool subtreeHasUnmodeledLayoutAnim(int rootObj) {
        if (unmodeledLayoutAnimatedOwners.contains(rootObj)) return true;
        if (!enableDisplayFlex && displayAnimatedLayoutObjs.contains(rootObj)) {
          return true;
        }
        for (final int c in childrenOf[rootObj] ?? const <int>[]) {
          if (abObjs[c].typeKey == RiveTypeKey.layoutComponent &&
              subtreeHasUnmodeledLayoutAnim(c)) {
            return true;
          }
        }
        return false;
      }

      for (final int leafObj in dataBoundTextLeafByLayoutObj.keys) {
        // Find top-most LayoutComponent ancestor of `leafObj`.
        int top = leafObj;
        int p = abObjs[leafObj].u32(RivePropKey.parentId, 0);
        int guard = 0;
        while (p > 0 &&
            p < sceneEnd &&
            abObjs[p].typeKey == RiveTypeKey.layoutComponent &&
            guard++ < 32) {
          top = p;
          p = abObjs[p].u32(RivePropKey.parentId, 0);
        }
        final bool alreadyInDisplayTree = dynamicContainerObjs.contains(top);
        if (!alreadyInDisplayTree && subtreeHasUnmodeledLayoutAnim(top)) {
          continue;
        }
        dynamicTextRootObjs.add(top);
        int cur = leafObj;
        guard = 0;
        while (cur > 0 && cur < sceneEnd && guard++ < 32) {
          if (abObjs[cur].typeKey == RiveTypeKey.layoutComponent) {
            dynamicContainerObjs.add(cur);
          }
          cur = abObjs[cur].u32(RivePropKey.parentId, 0);
        }
      }

      if (enableDisplayFlex || dynamicTextRootObjs.isNotEmpty) {
        for (final int gObj in gapAnimatedLayoutObjs) {
          if (dynamicContainerObjs.contains(gObj)) {
            int p = abObjs[gObj].u32(RivePropKey.parentId, 0);
            int guard = 0;
            while (p > 0 && p < sceneEnd && guard++ < 32) {
              if (abObjs[p].typeKey == RiveTypeKey.layoutComponent) {
                dynamicContainerObjs.add(p);
              }
              p = abObjs[p].u32(RivePropKey.parentId, 0);
            }
          }
        }
        // Solve layout once with all display-animated styles forced visible
        // (`layoutDisplay = 0`) so collapsed leaf items report exact visible sizes.
        final Map<int, Map<int, Object>> allVisOv = <int, Map<int, Object>>{
          for (final int sid in displayAnimatedStyleObjs)
            sid: <int, Object>{RivePropKey.layoutDisplay: 0},
        };
        final Map<int, ({double x, double y, double w, double h, bool visible})>
            allVisFlex = _resolveRiveFlexLayout(
          abObjs: abObjs,
          sceneEnd: sceneEnd,
          childrenOf: childrenOf,
          artboardWidth: artboardWidth,
          artboardHeight: artboardHeight,
          artboardSizes: artboardSizes,
          doc: doc,
          fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
          baseProps: origLayoutProps,
          propOverrides: allVisOv,
          writeBack: false,
        );

        int packPosEdgeUnits(int? sid) {
          if (sid == null) return 0;
          int uL = u32Orig(sid, 621, 0);
          int uR = u32Orig(sid, 622, 0);
          int uT = u32Orig(sid, 623, 0);
          int uB = u32Orig(sid, 624, 0);
          if (uL == 0 &&
              uR == 0 &&
              hasOrigProp(sid, RivePropKey.layoutPosLeft)) {
            uL = 1;
          }
          if (uL == 0 &&
              uR == 0 &&
              hasOrigProp(sid, RivePropKey.layoutPosRight)) {
            uR = 1;
          }
          if (uT == 0 &&
              uB == 0 &&
              hasOrigProp(sid, RivePropKey.layoutPosTop)) {
            uT = 1;
          }
          if (uT == 0 &&
              uB == 0 &&
              hasOrigProp(sid, RivePropKey.layoutPosBottom)) {
            uB = 1;
          }
          return (uL & 3) | ((uR & 3) << 2) | ((uT & 3) << 4) | ((uB & 3) << 6);
        }

        (int hAlign, int vAlign, int justifyMode) decodeAlignOrig(
          int alignType, {
          int? explicitJustify,
        }) {
          int h;
          int v;
          int jm = 0;
          if (alignType >= 9 && alignType <= 11) {
            h = v = alignType - 9;
            jm = 1;
          } else if (alignType >= 12 && alignType <= 14) {
            h = v = alignType - 12;
            jm = 2;
          } else if (alignType >= 15 && alignType <= 17) {
            h = v = alignType - 15;
            jm = 3;
          } else {
            final int a = alignType.clamp(0, 8);
            h = a % 3;
            v = a ~/ 3;
          }
          if (explicitJustify != null) {
            switch (explicitJustify) {
              case 3:
                jm = 1;
              case 4:
                jm = 2;
              case 5:
                jm = 3;
            }
          }
          return (h, v, jm);
        }

        void emitLiveFlexSubtree(
          int objIdx,
          int parentFlexIdx, {
          required bool isDynamicTextTree,
        }) {
          if (liveFlexIndexByObjIdx.containsKey(objIdx)) return;
          final List<int>? nids = nodeIdsByObjIdx[objIdx];
          if (nids == null || nids.isEmpty) return;
          final int nid = nids.first;
          final int? sid = styleIdOfOrig(objIdx);
          final bool isRoot = parentFlexIdx < 0;
          final int? boundTextObj = dataBoundTextLeafByLayoutObj[objIdx];
          final int textNodeIdx = (boundTextObj != null &&
                  nodeIdsByObjIdx[boundTextObj] != null &&
                  nodeIdsByObjIdx[boundTextObj]!.isNotEmpty)
              ? nodeIdsByObjIdx[boundTextObj]!.first
              : -1;
          final bool hasLayoutChildren = (childrenOf[objIdx] ?? const <int>[])
              .any((int c) => abObjs[c].typeKey == RiveTypeKey.layoutComponent);
          final bool isContainer =
              dynamicContainerObjs.contains(objIdx) && hasLayoutChildren;
          final bool isAbsolute = sid != null && u32Orig(sid, 597, 1) == 2;
          final int flexDir = sid != null ? u32Orig(sid, 598, 2) : 2;
          final int flexWrap = sid != null ? u32Orig(sid, 604, 0) : 0;
          final int alignType = sid != null ? u32Orig(sid, 632, 0) : 0;
          final int? expJust = (sid != null &&
                  hasOrigProp(sid, RivePropKey.layoutJustifyContent))
              ? u32Orig(sid, RivePropKey.layoutJustifyContent, 0)
              : null;
          final (int hAlign, int vAlign, int justifyMode) =
              decodeAlignOrig(alignType, explicitJustify: expJust);
          final int origWScale = sid != null
              ? u32Orig(sid, RivePropKey.layoutWidthScaleType, 0)
              : 0;
          final int origHScale = sid != null
              ? u32Orig(sid, RivePropKey.layoutHeightScaleType, 0)
              : 0;
          final int wUnit = sid != null ? u32Orig(sid, 607, 1) : 1;
          final int hUnit = sid != null ? u32Orig(sid, 608, 1) : 1;
          final int alignSelf =
              sid != null ? u32Orig(sid, RivePropKey.layoutAlignSelf, 0) : 0;
          final bool clip = u32Orig(objIdx, RivePropKey.layoutClip, 0) != 0;
          final double maxW = (sid != null && u32Orig(sid, 629, 0) == 1)
              ? fltOrig(sid, 500, 0.0)
              : 0.0;
          final double maxH = (sid != null && u32Orig(sid, 630, 0) == 1)
              ? fltOrig(sid, 501, 0.0)
              : 0.0;

          final ({
            double x,
            double y,
            double w,
            double h,
            bool visible
          })? visBox = allVisFlex[objIdx] ?? restFlexLayout[objIdx];
          final double origW = fltOrig(objIdx, RivePropKey.width, 0.0);
          final double origH = fltOrig(objIdx, RivePropKey.height, 0.0);

          final int wScale;
          final int hScale;
          final double baseW;
          final double baseH;
          if (isRoot) {
            if (isDynamicTextTree &&
                (origWScale == 2 || origHScale == 2 || textNodeIdx >= 0)) {
              wScale = origWScale;
              hScale = origHScale;
            } else {
              wScale = 0;
              hScale = 0;
            }
            baseW = restFlexLayout[objIdx]?.w ?? origW;
            baseH = restFlexLayout[objIdx]?.h ?? origH;
          } else if (isContainer || textNodeIdx >= 0) {
            wScale = origWScale;
            hScale = origHScale;
            baseW = (origWScale == 0 && visBox != null && visBox.w > 0.0)
                ? visBox.w
                : (visBox != null && visBox.w > 0.0 ? visBox.w : origW);
            baseH = (origHScale == 0 && visBox != null && visBox.h > 0.0)
                ? visBox.h
                : (visBox != null && visBox.h > 0.0 ? visBox.h : origH);
          } else {
            // Static leaf flex item: freeze intrinsic hug size to its visible
            // solved dimensions so runtime layout avoids unnecessary font work.
            wScale = origWScale == 1 ? 1 : 0;
            hScale = origHScale == 1 ? 1 : 0;
            baseW = visBox != null && visBox.w > 0.0 ? visBox.w : origW;
            baseH = visBox != null && visBox.h > 0.0 ? visBox.h : origH;
          }

          final bool emitPosInsets =
              isAbsolute && (isRoot ? isDynamicTextTree : true);
          final int posEdgeUnits = emitPosInsets ? packPosEdgeUnits(sid) : 0;
          final double posLeft = emitPosInsets
              ? fltOrig(sid, RivePropKey.layoutPosLeft, 0.0)
              : 0.0;
          final double posRight = emitPosInsets
              ? fltOrig(sid, RivePropKey.layoutPosRight, 0.0)
              : 0.0;
          final double posTop =
              emitPosInsets ? fltOrig(sid, RivePropKey.layoutPosTop, 0.0) : 0.0;
          final double posBottom = emitPosInsets
              ? fltOrig(sid, RivePropKey.layoutPosBottom, 0.0)
              : 0.0;

          final int myIdx = doc.liveFlexNodes.length;
          liveFlexIndexByObjIdx[objIdx] = myIdx;
          doc.liveFlexNodes.add(
            IrLiveFlexNode(
              compositionIndex: compIdx,
              nodeId: nid,
              parentFlexIndex: parentFlexIdx,
              rectGeometryId: layoutRectGeomIdByObjIdx[objIdx] ?? kNoResourceId,
              direction: flexDir,
              wrap: flexWrap,
              hAlign: hAlign,
              vAlign: vAlign,
              justifyMode: justifyMode,
              widthScaleType: wScale,
              heightScaleType: hScale,
              widthUnit: wUnit,
              heightUnit: hUnit,
              alignSelf: alignSelf,
              isAbsolute: emitPosInsets,
              clipToBounds: clip,
              baseWidth: baseW,
              baseHeight: baseH,
              maxWidth: maxW,
              maxHeight: maxH,
              padLeft: sid != null ? fltOrig(sid, 512, 0.0) : 0.0,
              padRight: sid != null ? fltOrig(sid, 513, 0.0) : 0.0,
              padTop: sid != null ? fltOrig(sid, 514, 0.0) : 0.0,
              padBottom: sid != null ? fltOrig(sid, 515, 0.0) : 0.0,
              marginLeft: sid != null ? fltOrig(sid, 508, 0.0) : 0.0,
              marginRight: sid != null ? fltOrig(sid, 509, 0.0) : 0.0,
              marginTop: sid != null ? fltOrig(sid, 510, 0.0) : 0.0,
              marginBottom: sid != null ? fltOrig(sid, 511, 0.0) : 0.0,
              gapH: sid != null ? fltOrig(sid, 498, 0.0) : 0.0,
              gapV: sid != null ? fltOrig(sid, 499, 0.0) : 0.0,
              flexGrow: sid != null
                  ? math.max(0.0, fltOrig(sid, RivePropKey.layoutFlexGrow, 0.0))
                  : 0.0,
              flexShrink: sid != null
                  ? math.max(
                      0.0, fltOrig(sid, RivePropKey.layoutFlexShrink, 0.0))
                  : 0.0,
              textNodeIndex: textNodeIdx,
              posEdgeUnits: posEdgeUnits,
              posLeft: posLeft,
              posRight: posRight,
              posTop: posTop,
              posBottom: posBottom,
            ),
          );

          if (isContainer) {
            for (final int child in childrenOf[objIdx] ?? const <int>[]) {
              if (abObjs[child].typeKey != RiveTypeKey.layoutComponent) {
                continue;
              }
              final int? csid = styleIdOfOrig(child);
              final bool cAbs = csid != null && u32Orig(csid, 597, 1) == 2;
              // Include `positionType == absolute` children only when they
              // participate in dynamic text layout; otherwise keep them static.
              if (cAbs && !dynamicContainerObjs.contains(child)) continue;
              emitLiveFlexSubtree(
                child,
                myIdx,
                isDynamicTextTree: isDynamicTextTree,
              );
            }
          }
        }

        // Emit from each top-most LayoutComponent root in `dynamicContainerObjs`.
        final List<int> rootCandidates = dynamicContainerObjs.where((int o) {
          final int p = abObjs[o].u32(RivePropKey.parentId, 0);
          return p <= 0 ||
              p >= sceneEnd ||
              abObjs[p].typeKey != RiveTypeKey.layoutComponent;
        }).toList()
          ..sort();
        for (final int rootObj in rootCandidates) {
          emitLiveFlexSubtree(
            rootObj,
            -1,
            isDynamicTextTree: dynamicTextRootObjs.contains(rootObj),
          );
        }
      }
    }
    IrAnimation? currentAnim;
    int currentKeyedObjId = -1;
    int currentKeyedPropKey = -1;
    final List<IrKeyframe> pendingKeyframes = <IrKeyframe>[];
    final List<_RivObject?> pendingElastic = <_RivObject?>[];
    final List<bool> pendingValueInterp = <bool>[];
    // For animated Dash (`507`) length (`692`) tracks per DashPathEffect (`506`)
    final Map<int, Map<int, List<IrKeyframe>>> pendingDashLengthTracks =
        <int, Map<int, List<IrKeyframe>>>{};
    // For gradient start/end scalar tracks that need combining into vec2
    final Map<int, Map<int, List<IrKeyframe>>> pendingGradTracks =
        <int, Map<int, List<IrKeyframe>>>{};
    // For GradientStop animated color/position tracks per gradient object
    final Map<int, Map<int, Map<int, List<IrKeyframe>>>> pendingGradStopTracks =
        <int, Map<int, Map<int, List<IrKeyframe>>>>{};
    // For keyframed Joystick.x / Joystick.y tracks per animation
    final Map<IrAnimation, Map<int, Map<int, List<IrKeyframe>>>>
        pendingJoystickTracksByAnim =
        <IrAnimation, Map<int, Map<int, List<IrKeyframe>>>>{};
    // For animated vertex properties per path object in current animation
    final Map<int, Map<int, Map<int, List<IrKeyframe>>>> pendingVertexTracks =
        <int, Map<int, Map<int, List<IrKeyframe>>>>{};
    // For animated Star/Polygon/Triangle parametric properties baked to morphPath
    final Map<int, Map<int, List<IrKeyframe>>> pendingParamPolyTracks =
        <int, Map<int, List<IrKeyframe>>>{};
    // Raw per-scene-object transform & boneLength keyframes for the current
    // animation, including non-drawable IK/constraint targets and bones that
    // were omitted from `nodeIdsByObjIdx` during flat DrawRules emission.
    final Map<(int, AnimatedProperty), List<IrKeyframe>> pendingObjTracks =
        <(int, AnimatedProperty), List<IrKeyframe>>{};
    final Map<(int, int), List<IrKeyframe>> pendingConstraintTracks =
        <(int, int), List<IrKeyframe>>{};
    // Animated LayoutComponent / LayoutComponentStyle tracks for flex re-solve.
    final Map<(int, int), List<IrKeyframe>> pendingLayoutTracks =
        <(int, int), List<IrKeyframe>>{};

    void flushTrack() {
      if (currentAnim == null || pendingKeyframes.isEmpty) {
        pendingKeyframes.clear();
        pendingElastic.clear();
        pendingValueInterp.clear();
        return;
      }
      final bool hasElastic = pendingElastic.any((_RivObject? e) => e != null);
      final bool hasValueInterp = pendingValueInterp.any((bool v) => v);
      if (hasElastic || hasValueInterp) {
        final List<(IrKeyframe, _RivObject?, bool)> zipped =
            <(IrKeyframe, _RivObject?, bool)>[
          for (int i = 0; i < pendingKeyframes.length; i++)
            (
              pendingKeyframes[i],
              i < pendingElastic.length ? pendingElastic[i] : null,
              i < pendingValueInterp.length ? pendingValueInterp[i] : false,
            ),
        ]..sort(
                (
                  (IrKeyframe, _RivObject?, bool) a,
                  (IrKeyframe, _RivObject?, bool) b,
                ) =>
                    a.$1.frame.compareTo(b.$1.frame),
              );
        final List<IrKeyframe> expanded = <IrKeyframe>[];
        for (int i = 0; i < zipped.length; i++) {
          final IrKeyframe a = zipped[i].$1;
          final _RivObject? el = zipped[i].$2;
          final bool isValInterp = zipped[i].$3;
          if (el != null && i + 1 < zipped.length) {
            final IrKeyframe b = zipped[i + 1].$1;
            final double span = b.frame - a.frame;
            if (span > 1e-4 &&
                (a.valueType == KeyframeValueType.scalar ||
                    a.valueType == KeyframeValueType.color)) {
              final int easing = el.u32(RivePropKey.elasticEasingValue, 1);
              final double amp = el.flt(RivePropKey.elasticAmplitude, 1.0);
              final double per = el.flt(RivePropKey.elasticPeriod, 1.0);
              final int sub = (span * 1.5).ceil().clamp(16, 48);
              for (int s = 0; s < sub; s++) {
                final double u = s / sub;
                final double f = a.frame + span * u;
                final double e =
                    s == 0 ? 0.0 : _evalRiveElastic(u, easing, amp, per);
                if (a.valueType == KeyframeValueType.scalar) {
                  expanded.add(
                    IrKeyframe(
                      frame: f,
                      valueType: KeyframeValueType.scalar,
                      interpolation: InterpolationMode.linear,
                      scalarValue:
                          a.scalarValue + (b.scalarValue - a.scalarValue) * e,
                    ),
                  );
                } else {
                  final int ca = a.colorValue;
                  final int cb = b.colorValue;
                  final int oa = (((ca >>> 24) & 0xFF) +
                          (((cb >>> 24) & 0xFF) - ((ca >>> 24) & 0xFF)) * e)
                      .round()
                      .clamp(0, 255);
                  final int or = (((ca >>> 16) & 0xFF) +
                          (((cb >>> 16) & 0xFF) - ((ca >>> 16) & 0xFF)) * e)
                      .round()
                      .clamp(0, 255);
                  final int og = (((ca >>> 8) & 0xFF) +
                          (((cb >>> 8) & 0xFF) - ((ca >>> 8) & 0xFF)) * e)
                      .round()
                      .clamp(0, 255);
                  final int ob = ((ca & 0xFF) + ((cb & 0xFF) - (ca & 0xFF)) * e)
                      .round()
                      .clamp(0, 255);
                  expanded.add(
                    IrKeyframe(
                      frame: f,
                      valueType: KeyframeValueType.color,
                      interpolation: InterpolationMode.linear,
                      colorValue: (oa << 24) | (or << 16) | (og << 8) | ob,
                    ),
                  );
                }
              }
              continue;
            }
          } else if (isValInterp &&
              a.valueType == KeyframeValueType.scalar &&
              a.interpolation == InterpolationMode.cubicBezier &&
              i + 1 < zipped.length) {
            // Rive `CubicValueInterpolator` (`typeKey = 138`) stores `y1`/`y2`
            // in absolute property value space between `v0` and `v1` rather than
            // normalized `[0, 1]` ease space! Convert to normalized `[0, 1]`
            // cubic easing when `v1 != v0`, or sample directly when endpoints match.
            final IrKeyframe b = zipped[i + 1].$1;
            final double v0 = a.scalarValue;
            final double v1 = b.scalarValue;
            final double dv = v1 - v0;
            final double x1 = a.easingX1;
            final double valY1 = a.easingY1;
            final double x2 = a.easingX2;
            final double valY2 = a.easingY2;
            if (dv.abs() > 1e-4 &&
                (valY1 - v0).abs() <= dv.abs() * 10.0 &&
                (valY2 - v0).abs() <= dv.abs() * 10.0) {
              expanded.add(
                IrKeyframe(
                  frame: a.frame,
                  valueType: KeyframeValueType.scalar,
                  interpolation: InterpolationMode.cubicBezier,
                  easingX1: x1,
                  easingY1: (valY1 - v0) / dv,
                  easingX2: x2,
                  easingY2: (valY2 - v0) / dv,
                  scalarValue: v0,
                ),
              );
              continue;
            } else if ((b.frame - a.frame) > 1e-4) {
              final double span = b.frame - a.frame;
              final bool nonFlat = (valY1 - v0).abs() > 1e-4 ||
                  (valY2 - v0).abs() > 1e-4 ||
                  dv.abs() > 1e-4;
              if (!nonFlat) {
                expanded.add(
                  IrKeyframe(
                    frame: a.frame,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.linear,
                    scalarValue: v0,
                  ),
                );
                continue;
              }
              final int sub = (span * 0.5).ceil().clamp(6, 20);
              for (int s = 0; s < sub; s++) {
                final double frac = s / sub;
                final double f = a.frame + span * frac;
                final double u = _solveCubicX(frac, x1, x2);
                final double om = 1.0 - u;
                final double val = s == 0
                    ? v0
                    : (om * om * om * v0 +
                        3.0 * om * om * u * valY1 +
                        3.0 * om * u * u * valY2 +
                        u * u * u * v1);
                expanded.add(
                  IrKeyframe(
                    frame: f,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.linear,
                    scalarValue: val,
                  ),
                );
              }
              continue;
            }
          }
          expanded.add(a);
        }
        pendingKeyframes
          ..clear()
          ..addAll(expanded);
        pendingElastic.clear();
        pendingValueInterp.clear();
      } else {
        pendingElastic.clear();
        pendingValueInterp.clear();
        pendingKeyframes
            .sort((IrKeyframe a, IrKeyframe b) => a.frame.compareTo(b.frame));
      }

      if (currentKeyedObjId >= 0 && currentKeyedObjId < sceneEnd) {
        final AnimatedProperty? rawProp = switch (currentKeyedPropKey) {
          RivePropKey.x || RivePropKey.rootBoneX => AnimatedProperty.positionX,
          RivePropKey.y || RivePropKey.rootBoneY => AnimatedProperty.positionY,
          RivePropKey.rotation => AnimatedProperty.rotation,
          RivePropKey.scaleX => AnimatedProperty.scaleX,
          RivePropKey.scaleY => AnimatedProperty.scaleY,
          RivePropKey.boneLength => AnimatedProperty.boneLength,
          _ => null,
        };
        if (rawProp != null) {
          pendingObjTracks[(currentKeyedObjId, rawProp)] =
              List<IrKeyframe>.of(pendingKeyframes);
        }
        if (currentKeyedPropKey == RivePropKey.constraintStrength ||
            currentKeyedPropKey == RivePropKey.followPathDistance ||
            currentKeyedPropKey == RivePropKey.followPathOrient ||
            currentKeyedPropKey == RivePropKey.ikInvertDirection) {
          pendingConstraintTracks[(currentKeyedObjId, currentKeyedPropKey)] =
              List<IrKeyframe>.of(pendingKeyframes);
          if (currentKeyedPropKey == RivePropKey.followPathDistance &&
              liveFollowPathConstraintObjs.contains(currentKeyedObjId)) {
            final int ownerObj =
                abObjs[currentKeyedObjId].u32(RivePropKey.parentId, 0);
            final List<int>? ownerNids = nodeIdsByObjIdx[ownerObj];
            if (ownerNids != null && ownerNids.isNotEmpty) {
              for (final int ownerNid in ownerNids) {
                currentAnim.tracks.add(
                  IrTrack(
                    targetKind: TrackTargetKind.node,
                    compositionIndex: compIdx,
                    targetId: ownerNid,
                    property: AnimatedProperty.motionPathProgress,
                    valueType: KeyframeValueType.scalar,
                    keyframes: List<IrKeyframe>.of(pendingKeyframes),
                  ),
                );
              }
            }
            pendingKeyframes.clear();
            return;
          }
        }
      }

      // Check if this targets a vertex of a vertex-animated PointsPath or Mesh
      if (currentKeyedObjId >= 0 && currentKeyedObjId < sceneEnd) {
        final int targetTk = abObjs[currentKeyedObjId].typeKey;
        if (targetTk == RiveTypeKey.straightVertex ||
            targetTk == RiveTypeKey.cubicDetachedVertex ||
            targetTk == RiveTypeKey.cubicMirroredVertex ||
            targetTk == RiveTypeKey.cubicAsymmetricVertex ||
            targetTk == RiveTypeKey.meshVertex ||
            targetTk == RiveTypeKey.contourMeshVertex) {
          final int pathObj =
              abObjs[currentKeyedObjId].u32(RivePropKey.parentId, 0);
          if (vertexAnimByPathObj.containsKey(pathObj)) {
            pendingVertexTracks
                .putIfAbsent(pathObj, () => <int, Map<int, List<IrKeyframe>>>{})
                .putIfAbsent(
                    currentKeyedObjId,
                    () =>
                        <int, List<IrKeyframe>>{})[currentKeyedPropKey] = List<
                IrKeyframe>.of(pendingKeyframes);
          }
          pendingKeyframes.clear();
          return;
        }
      }

      // Check if this targets a GradientStop color/position
      if (currentKeyedObjId >= 0 &&
          currentKeyedObjId < sceneEnd &&
          abObjs[currentKeyedObjId].typeKey == RiveTypeKey.gradientStop &&
          (currentKeyedPropKey == RivePropKey.stopColor ||
              currentKeyedPropKey == RivePropKey.stopPosition)) {
        final int gradObj =
            abObjs[currentKeyedObjId].u32(RivePropKey.parentId, 0);
        if (shaderIdByObjIdx.containsKey(gradObj)) {
          pendingGradStopTracks
                  .putIfAbsent(
                    gradObj,
                    () => <int, Map<int, List<IrKeyframe>>>{},
                  )
                  .putIfAbsent(currentKeyedObjId,
                      () => <int, List<IrKeyframe>>{})[currentKeyedPropKey] =
              List<IrKeyframe>.of(pendingKeyframes);
        }
        pendingKeyframes.clear();
        return;
      }

      // Check if this targets a Joystick x/y property (`299` / `300`)
      if (currentKeyedObjId >= 0 &&
          currentKeyedObjId < sceneEnd &&
          abObjs[currentKeyedObjId].typeKey == RiveTypeKey.joystick &&
          (currentKeyedPropKey == RivePropKey.joystickX ||
              currentKeyedPropKey == RivePropKey.joystickY)) {
        pendingJoystickTracksByAnim
            .putIfAbsent(currentAnim, () => <int, Map<int, List<IrKeyframe>>>{})
            .putIfAbsent(currentKeyedObjId,
                () => <int, List<IrKeyframe>>{})[currentKeyedPropKey] = List<
            IrKeyframe>.of(pendingKeyframes);
        pendingKeyframes.clear();
        return;
      }

      // Check if this targets a LinearGradient/RadialGradient start/end coord
      if (shaderIdByObjIdx.containsKey(currentKeyedObjId) &&
          (currentKeyedPropKey == RivePropKey.gradStartX ||
              currentKeyedPropKey == RivePropKey.gradStartY ||
              currentKeyedPropKey == RivePropKey.gradEndX ||
              currentKeyedPropKey == RivePropKey.gradEndY)) {
        pendingGradTracks.putIfAbsent(currentKeyedObjId,
                () => <int, List<IrKeyframe>>{})[currentKeyedPropKey] =
            List<IrKeyframe>.of(pendingKeyframes);
        pendingKeyframes.clear();
        return;
      }

      // Check NestedRemapAnimation time (`202`) -> precomp timeRemap track
      if (currentKeyedPropKey == RivePropKey.nestedRemapTime &&
          nestedRemapToPrecompNode.containsKey(currentKeyedObjId)) {
        final (int precompNid, int targetCompIdx, int localAnimIdx) =
            nestedRemapToPrecompNode[currentKeyedObjId]!;
        double durSec = currentAnim.fps > 0
            ? (currentAnim.outPoint - currentAnim.inPoint) / currentAnim.fps
            : 1.0;
        if (targetCompIdx >= 0 &&
            targetCompIdx < artboardAnimDurationsSec.length) {
          final List<double> childDurs =
              artboardAnimDurationsSec[targetCompIdx];
          if (childDurs.isNotEmpty) {
            final int clampedIdx = localAnimIdx.clamp(0, childDurs.length - 1);
            durSec = childDurs[clampedIdx];
          }
        }
        currentAnim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: compIdx,
            targetId: precompNid,
            property: AnimatedProperty.timeRemap,
            valueType: KeyframeValueType.scalar,
            keyframes: pendingKeyframes
                .map(
                  (IrKeyframe kf) => IrKeyframe(
                    frame: kf.frame,
                    valueType: KeyframeValueType.scalar,
                    interpolation: kf.interpolation,
                    easingX1: kf.easingX1,
                    easingY1: kf.easingY1,
                    easingX2: kf.easingX2,
                    easingY2: kf.easingY2,
                    scalarValue: kf.scalarValue * durSec,
                  ),
                )
                .toList(),
          ),
        );
        pendingKeyframes.clear();
        return;
      }

      // Lower keyed NestedSimpleAnimation `speed` (`199`) and `isPlaying`
      // (`201`) onto `TrackTargetKind.nestedInput` inputs `0` and `1` of the
      // synthesized `__nested_simple_*` runner.
      if ((currentKeyedPropKey == RivePropKey.nestedSimpleSpeed ||
              currentKeyedPropKey == 201) &&
          nestedSimpleAnimObjToPrecompNode.containsKey(currentKeyedObjId)) {
        final int precompNid =
            nestedSimpleAnimObjToPrecompNode[currentKeyedObjId]!;
        final bool isPlayingProp = currentKeyedPropKey == 201;
        final int inpIdx = isPlayingProp ? 1 : 0;
        final int packedTarget = (precompNid << 6) | (inpIdx & 0x3F);
        currentAnim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.nestedInput,
            compositionIndex: compIdx,
            targetId: packedTarget,
            property: AnimatedProperty.nestedInputValue,
            valueType: isPlayingProp
                ? KeyframeValueType.boolVal
                : KeyframeValueType.scalar,
            keyframes: List<IrKeyframe>.of(pendingKeyframes),
          ),
        );
        pendingKeyframes.clear();
        return;
      }

      // Task 2.4: Lower keyed NestedNumber (`239`) / NestedBool (`238`) inputs
      // onto live `TrackTargetKind.nestedInput` tracks so parent timelines can
      // drive nested state-machine inputs (e.g., `Item Value` `Idle` setting
      // `numScale = 100`, `Chest` `Items_Move`, `itemsList` `Animate`).
      if ((currentKeyedPropKey == 239 || currentKeyedPropKey == 238) &&
          nestedInputByObjIdx.containsKey(currentKeyedObjId)) {
        final (int precompNid, int inpIdx, bool isBool) =
            nestedInputByObjIdx[currentKeyedObjId]!;
        final int packedTarget = (precompNid << 6) | (inpIdx & 0x3F);
        currentAnim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.nestedInput,
            compositionIndex: compIdx,
            targetId: packedTarget,
            property: AnimatedProperty.nestedInputValue,
            valueType:
                isBool ? KeyframeValueType.boolVal : KeyframeValueType.scalar,
            keyframes: List<IrKeyframe>.of(pendingKeyframes),
          ),
        );
        pendingKeyframes.clear();
        return;
      }

      // Lower keyed `constraintStrength (172)` on live runtime constraints onto
      // `TrackTargetKind.liveConstraint` so StateMachine clips smoothly ramp
      // live cursor/IK/translation/rotation constraint strengths (e.g. Raivu
      // robot Aim <-> Idle).
      if (currentKeyedPropKey == RivePropKey.constraintStrength &&
          liveConstraintIdsByObjIdx.containsKey(currentKeyedObjId)) {
        for (final int lcIdx in liveConstraintIdsByObjIdx[currentKeyedObjId]!) {
          currentAnim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.liveConstraint,
              compositionIndex: compIdx,
              targetId: lcIdx,
              property: AnimatedProperty.constraintStrength,
              valueType: KeyframeValueType.scalar,
              keyframes: List<IrKeyframe>.of(pendingKeyframes),
            ),
          );
        }
        pendingKeyframes.clear();
        return;
      }

      // Check animated ClippingShape `isVisible` (`94`) -> toggle the alpha
      // matte's full-canvas bypass rect (`!isVisible`) so disabling a clip
      // renders content unclipped without hiding it.
      if (currentKeyedPropKey == RivePropKey.clippingIsVisible &&
          clipBypassNodeIdsByClipObj.containsKey(currentKeyedObjId)) {
        for (final int bypassNid
            in clipBypassNodeIdsByClipObj[currentKeyedObjId]!) {
          currentAnim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.node,
              compositionIndex: compIdx,
              targetId: bypassNid,
              property: AnimatedProperty.visible,
              valueType: KeyframeValueType.boolVal,
              keyframes: <IrKeyframe>[
                for (final IrKeyframe kf in pendingKeyframes)
                  IrKeyframe(
                    frame: kf.frame,
                    valueType: KeyframeValueType.boolVal,
                    interpolation: InterpolationMode.hold,
                    boolValue: !kf.boolValue,
                  ),
              ],
            ),
          );
        }
        pendingKeyframes.clear();
        return;
      }

      // Check DashPathEffect (`506`) `offset` (`690`) -> paint `dashOffset`
      if (currentKeyedObjId >= 0 &&
          currentKeyedObjId < sceneEnd &&
          abObjs[currentKeyedObjId].typeKey == 506 &&
          currentKeyedPropKey == 690) {
        final _RivObject de = abObjs[currentKeyedObjId];
        final int strokeObj = de.u32(RivePropKey.parentId, -1);
        final int? pid = paintIdByObjIdx[strokeObj];
        if (pid != null) {
          final bool offsetIsPct =
              de.u32(RivePropKey.dashOffsetIsPercentage, 0) != 0;
          final double pathLen =
              dashPathLenByEffectObj[currentKeyedObjId] ?? 0.0;
          final double scale =
              (offsetIsPct && pathLen > 1e-4) ? -pathLen : -1.0;
          currentAnim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              compositionIndex: compIdx,
              targetId: pid,
              property: AnimatedProperty.dashOffset,
              valueType: KeyframeValueType.scalar,
              keyframes: pendingKeyframes
                  .map(
                    (IrKeyframe kf) => IrKeyframe(
                      frame: kf.frame,
                      valueType: kf.valueType,
                      interpolation: kf.interpolation,
                      easingX1: kf.easingX1,
                      easingY1: kf.easingY1,
                      easingX2: kf.easingX2,
                      easingY2: kf.easingY2,
                      scalarValue: kf.scalarValue * scale,
                    ),
                  )
                  .toList(),
            ),
          );
        }
        pendingKeyframes.clear();
        return;
      }

      // Check Dash (`507`) `length` (`692`) -> collect per DashPathEffect (`506`)
      // and combine into a paint `AnimatedProperty.dashArray` track on flush.
      if (currentKeyedObjId >= 0 &&
          currentKeyedObjId < sceneEnd &&
          abObjs[currentKeyedObjId].typeKey == 507 &&
          currentKeyedPropKey == 692) {
        final int effObj =
            abObjs[currentKeyedObjId].u32(RivePropKey.parentId, -1);
        if (effObj >= 0 && effObj < sceneEnd && abObjs[effObj].typeKey == 506) {
          pendingDashLengthTracks.putIfAbsent(
                  effObj, () => <int, List<IrKeyframe>>{})[currentKeyedObjId] =
              List<IrKeyframe>.of(pendingKeyframes);
        }
        pendingKeyframes.clear();
        return;
      }

      // Check ShapePaint `isVisible` (`41`) -> paint opacity 0/base hold track
      if (currentKeyedPropKey == RivePropKey.paintIsVisible &&
          paintIdByObjIdx.containsKey(currentKeyedObjId)) {
        final int pid = paintIdByObjIdx[currentKeyedObjId]!;
        final double baseOp =
            doc.paints[pid].opacity > 1e-4 ? doc.paints[pid].opacity : 1.0;
        currentAnim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.paint,
            compositionIndex: compIdx,
            targetId: pid,
            property: AnimatedProperty.opacity,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              for (final IrKeyframe kf in pendingKeyframes)
                IrKeyframe(
                  frame: kf.frame,
                  valueType: KeyframeValueType.scalar,
                  interpolation: InterpolationMode.hold,
                  scalarValue: kf.boolValue ? baseOp : 0.0,
                ),
            ],
          ),
        );
        pendingKeyframes.clear();
        return;
      }

      // Check Drawable `drawableFlags` (`129`; bit 0 = hidden) -> node visible
      // (or opacity=0 on listener-target hitboxes/ancestors so pointer hit-testing
      // remains active while hidden, matching Rive C++ `Drawable::isHidden`).
      if (currentKeyedPropKey == RivePropKey.drawableFlags &&
          nodeIdsByObjIdx.containsKey(currentKeyedObjId)) {
        final List<int> nids = nodeIdsByObjIdx[currentKeyedObjId]!;
        final bool keepHitboxActive =
            listenerTargetHitboxObjIds.contains(currentKeyedObjId);
        final double baseOp =
            abObjs[currentKeyedObjId].flt(RivePropKey.opacity, 1.0);
        for (final int nid in nids) {
          if (keepHitboxActive) {
            currentAnim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: compIdx,
                targetId: nid,
                property: AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  for (final IrKeyframe kf in pendingKeyframes)
                    IrKeyframe(
                      frame: kf.frame,
                      valueType: KeyframeValueType.scalar,
                      interpolation: InterpolationMode.hold,
                      scalarValue: (kf.intValue & 1) == 0 ? baseOp : 0.0,
                    ),
                ],
              ),
            );
          } else {
            currentAnim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: compIdx,
                targetId: nid,
                property: AnimatedProperty.visible,
                valueType: KeyframeValueType.boolVal,
                keyframes: <IrKeyframe>[
                  for (final IrKeyframe kf in pendingKeyframes)
                    IrKeyframe(
                      frame: kf.frame,
                      valueType: KeyframeValueType.boolVal,
                      interpolation: InterpolationMode.hold,
                      boolValue: (kf.intValue & 1) == 0,
                    ),
                ],
              ),
            );
          }
        }
        pendingKeyframes.clear();
        return;
      }

      // Check animated LayoutComponent (`409`) width/height or
      // LayoutComponentStyle (`420`) display/scaleType/position tracks.
      if (currentKeyedObjId >= 0 && currentKeyedObjId < sceneEnd) {
        final int tk = abObjs[currentKeyedObjId].typeKey;
        final bool isLayoutProp = (tk == RiveTypeKey.layoutComponent &&
                (currentKeyedPropKey == RivePropKey.width ||
                    currentKeyedPropKey == RivePropKey.height)) ||
            (tk == RiveTypeKey.layoutComponentStyle &&
                (currentKeyedPropKey == RivePropKey.layoutDisplay ||
                    currentKeyedPropKey == RivePropKey.layoutWidthScaleType ||
                    currentKeyedPropKey == RivePropKey.layoutHeightScaleType ||
                    currentKeyedPropKey == RivePropKey.layoutPosLeft ||
                    currentKeyedPropKey == RivePropKey.layoutPosRight ||
                    currentKeyedPropKey == RivePropKey.layoutPosTop ||
                    currentKeyedPropKey == RivePropKey.layoutPosBottom ||
                    currentKeyedPropKey == 498 ||
                    currentKeyedPropKey == 499 ||
                    currentKeyedPropKey == 508 ||
                    currentKeyedPropKey == 509 ||
                    currentKeyedPropKey == 510 ||
                    currentKeyedPropKey == 511 ||
                    currentKeyedPropKey == RivePropKey.layoutCornerRadiusTL));
        if (isLayoutProp) {
          pendingLayoutTracks[(currentKeyedObjId, currentKeyedPropKey)] =
              List<IrKeyframe>.of(pendingKeyframes);
          pendingKeyframes.clear();
          return;
        }
        // Intercept keyed Star/Polygon/Triangle parametric properties so they
        // bake into `AnimatedProperty.pathVertices` on their `morphPath`.
        if (paramPolyAnimByPathObj.containsKey(currentKeyedObjId) &&
            (currentKeyedPropKey == RivePropKey.paramWidth ||
                currentKeyedPropKey == RivePropKey.paramHeight ||
                currentKeyedPropKey == RivePropKey.width ||
                currentKeyedPropKey == RivePropKey.height ||
                currentKeyedPropKey == RivePropKey.polygonCornerRadius ||
                currentKeyedPropKey == RivePropKey.starInnerRadius)) {
          pendingParamPolyTracks.putIfAbsent(
            currentKeyedObjId,
            () => <int, List<IrKeyframe>>{},
          )[currentKeyedPropKey] = List<IrKeyframe>.of(pendingKeyframes);
          pendingKeyframes.clear();
          return;
        }
        // Lower keyed CustomPropertyNumber (`127`, `prop 243`) with a
        // target-to-source VM DataBinding onto a `TrackTargetKind.viewModelProperty`
        // track (e.g., `Chest` `Items_Move` ramping `Rewards.Counter` 0 -> 100).
        if (tk == RiveTypeKey.customPropertyNumber &&
            currentKeyedPropKey == RivePropKey.customPropNumberValue &&
            vmWriteBackByCustomPropObj.containsKey(currentKeyedObjId)) {
          final (int vmIdx, int propIdx) =
              vmWriteBackByCustomPropObj[currentKeyedObjId]!;
          currentAnim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.viewModelProperty,
              compositionIndex: compIdx,
              targetId: (vmIdx << 8) | (propIdx & 0xFF),
              property: AnimatedProperty.vmNumberValue,
              valueType: KeyframeValueType.scalar,
              keyframes: List<IrKeyframe>.of(pendingKeyframes),
            ),
          );
          pendingKeyframes.clear();
          return;
        }
        // Lower KeyFrameString (`142`) on TextValueRun (`135`, prop `268`).
        if (tk == RiveTypeKey.textValueRun &&
            currentKeyedPropKey == RivePropKey.textRunText) {
          final (int cfgId, int runIdx)? hit =
              textConfigRunByRunObj[currentKeyedObjId];
          if (hit != null) {
            currentAnim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.textRun,
                compositionIndex: compIdx,
                targetId: (hit.$1 << 6) | (hit.$2 & 0x3F),
                property: AnimatedProperty.textValue,
                valueType: KeyframeValueType.intVal,
                keyframes: List<IrKeyframe>.of(pendingKeyframes),
              ),
            );
          }
          // When a keyed TextValueRun sits inside a constrained-width
          // (`widthScaleType != 2`) `LayoutComponent` with `hug` height (or a
          // `hug`-height ancestor, e.g. Treasure Valley `IconDescriptions`),
          // also record it in `pendingLayoutTracks` so `_resolveRiveFlexLayout`
          // re-solves wrapped line counts, container heights, and flex offsets
          // for every animation clip.
          if (restFlexLayout.isNotEmpty) {
            final int textObj =
                abObjs[currentKeyedObjId].u32(RivePropKey.parentId, 0);
            if (textObj > 0 &&
                textObj < sceneEnd &&
                abObjs[textObj].typeKey == RiveTypeKey.text) {
              final int layoutParent =
                  abObjs[textObj].u32(RivePropKey.parentId, 0);
              if (layoutParent > 0 &&
                  layoutParent < sceneEnd &&
                  abObjs[layoutParent].typeKey == RiveTypeKey.layoutComponent) {
                int pStyleId =
                    abObjs[layoutParent].u32(RivePropKey.layoutStyleId, 0);
                if (pStyleId <= 0 || pStyleId >= sceneEnd) {
                  for (final int c
                      in childrenOf[layoutParent] ?? const <int>[]) {
                    if (abObjs[c].typeKey == RiveTypeKey.layoutComponentStyle) {
                      pStyleId = c;
                      break;
                    }
                  }
                }
                final int pWMode = (pStyleId > 0 && pStyleId < sceneEnd)
                    ? abObjs[pStyleId].u32(RivePropKey.layoutWidthScaleType, 0)
                    : 0;
                final int pHMode = (pStyleId > 0 && pStyleId < sceneEnd)
                    ? abObjs[pStyleId].u32(RivePropKey.layoutHeightScaleType, 0)
                    : 0;
                if (pWMode != 2 && pHMode == 2) {
                  pendingLayoutTracks[(
                    currentKeyedObjId,
                    RivePropKey.textRunText
                  )] = List<IrKeyframe>.of(pendingKeyframes);
                }
              }
            }
          }
          pendingKeyframes.clear();
          return;
        }
        // Lower TextModifierGroup (`159`) transform/opacity keyframes:
        // when a child `TextModifierRange` (`158`) targets a specific run
        // (`prop 378 = runId`, e.g., `Button` bouncing ONLY `"15"` in
        // `"You win 15 Gems"`), emit `TrackTargetKind.textRun` so only that run
        // animates around its baseline center; otherwise apply to the whole Text node.
        if (tk == RiveTypeKey.textModifierGroup) {
          final AnimatedProperty? modProp = switch (currentKeyedPropKey) {
            RivePropKey.textModX => AnimatedProperty.positionX,
            RivePropKey.textModY => AnimatedProperty.positionY,
            RivePropKey.textModOpacity => AnimatedProperty.opacity,
            RivePropKey.textModRotation => AnimatedProperty.rotation,
            RivePropKey.textModScaleX => AnimatedProperty.scaleX,
            RivePropKey.textModScaleY => AnimatedProperty.scaleY,
            _ => null,
          };
          if (modProp != null) {
            final List<(int cfgId, int runIdx)> targetedRuns = <(int, int)>[];
            for (final int childIdx
                in childrenOf[currentKeyedObjId] ?? const <int>[]) {
              if (abObjs[childIdx].typeKey == RiveTypeKey.textModifierRange) {
                final int rObj =
                    abObjs[childIdx].u32(RivePropKey.textModRangeRunId, -1);
                final (int, int)? hit = textConfigRunByRunObj[rObj];
                if (hit != null && !targetedRuns.contains(hit)) {
                  targetedRuns.add(hit);
                }
              }
            }
            if (targetedRuns.isNotEmpty) {
              for (final (int cfgId, int runIdx) in targetedRuns) {
                currentAnim.tracks.add(
                  IrTrack(
                    targetKind: TrackTargetKind.textRun,
                    compositionIndex: compIdx,
                    targetId: (cfgId << 6) | (runIdx & 0x3F),
                    property: modProp,
                    valueType: KeyframeValueType.scalar,
                    keyframes: List<IrKeyframe>.of(pendingKeyframes),
                  ),
                );
              }
            } else {
              final int textObj =
                  abObjs[currentKeyedObjId].u32(RivePropKey.parentId, 0);
              final List<int>? textNids = nodeIdsByObjIdx[textObj];
              if (textNids != null && textNids.isNotEmpty) {
                final bool isPosOffset =
                    modProp == AnimatedProperty.positionX ||
                        modProp == AnimatedProperty.positionY;
                for (final int nid in textNids) {
                  final IrTransform baseTf =
                      doc.compositions[compIdx].nodes[nid].transform;
                  final double baseOffset = isPosOffset
                      ? (modProp == AnimatedProperty.positionX
                          ? baseTf.posX
                          : baseTf.posY)
                      : 0.0;
                  currentAnim.tracks.add(
                    IrTrack(
                      targetKind: TrackTargetKind.node,
                      compositionIndex: compIdx,
                      targetId: nid,
                      property: modProp,
                      valueType: KeyframeValueType.scalar,
                      keyframes: <IrKeyframe>[
                        for (final IrKeyframe kf in pendingKeyframes)
                          IrKeyframe(
                            frame: kf.frame,
                            valueType: KeyframeValueType.scalar,
                            interpolation: kf.interpolation,
                            easingX1: kf.easingX1,
                            easingY1: kf.easingY1,
                            easingX2: kf.easingX2,
                            easingY2: kf.easingY2,
                            scalarValue: kf.scalarValue + baseOffset,
                          ),
                      ],
                    ),
                  );
                }
              }
            }
          }
          pendingKeyframes.clear();
          return;
        }
      }

      // Check Feather `featherStrength` (`749`) -> gaussianBlur sigmaX/sigmaY
      if (currentKeyedPropKey == RivePropKey.featherStrength &&
          effectIdByObjIdx.containsKey(currentKeyedObjId)) {
        final int fxId = effectIdByObjIdx[currentKeyedObjId]!;
        final List<IrKeyframe> sigmaKfs = <IrKeyframe>[
          for (final IrKeyframe kf in pendingKeyframes)
            IrKeyframe(
              frame: kf.frame,
              valueType: KeyframeValueType.scalar,
              interpolation: kf.interpolation,
              easingX1: kf.easingX1,
              easingY1: kf.easingY1,
              easingX2: kf.easingX2,
              easingY2: kf.easingY2,
              scalarValue: kf.scalarValue * 0.5,
            ),
        ];
        currentAnim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.effect,
            compositionIndex: compIdx,
            targetId: fxId,
            property: AnimatedProperty.blurSigmaX,
            valueType: KeyframeValueType.scalar,
            keyframes: sigmaKfs,
          ),
        );
        currentAnim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.effect,
            compositionIndex: compIdx,
            targetId: fxId,
            property: AnimatedProperty.blurSigmaY,
            valueType: KeyframeValueType.scalar,
            keyframes: List<IrKeyframe>.of(sigmaKfs),
          ),
        );
        pendingKeyframes.clear();
        return;
      }

      // Check animated DrawRules `drawRulesTargetId` (`121`) -> mutually
      // exclusive visibility gates across each z-order slot.
      if (currentKeyedPropKey == RivePropKey.drawRulesTargetId &&
          drawRuleGateNodesByRuleObj.containsKey(currentKeyedObjId)) {
        final Map<int, List<int>> slots =
            drawRuleGateNodesByRuleObj[currentKeyedObjId]!;
        final int defaultTgt =
            abObjs[currentKeyedObjId].u32(RivePropKey.drawRulesTargetId, 0);
        for (final MapEntry<int, List<int>> slot in slots.entries) {
          final int slotTargetId = slot.key;
          final List<IrKeyframe> visKfs = <IrKeyframe>[
            for (final IrKeyframe kf in pendingKeyframes)
              IrKeyframe(
                frame: kf.frame,
                valueType: KeyframeValueType.boolVal,
                interpolation: InterpolationMode.hold,
                boolValue: (kf.intValue < 0
                        ? 0
                        : (slots.containsKey(kf.intValue)
                            ? kf.intValue
                            : defaultTgt)) ==
                    slotTargetId,
              ),
          ];
          for (final int gateNid in slot.value) {
            currentAnim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: compIdx,
                targetId: gateNid,
                property: AnimatedProperty.visible,
                valueType: KeyframeValueType.boolVal,
                keyframes: List<IrKeyframe>.of(visKfs),
              ),
            );
          }
        }
        pendingKeyframes.clear();
        return;
      }

      // Check Solo activeComponentId (`296`) -> map object IDs to child slots
      // (direct Solo node) or opacity-gated child groups (DrawOrder branch).
      if (currentKeyedPropKey == RivePropKey.soloActiveComponentId &&
          (soloChildIndexBySoloObj.containsKey(currentKeyedObjId) ||
              soloGateNodesBySoloObj.containsKey(currentKeyedObjId))) {
        if (soloChildIndexBySoloObj.containsKey(currentKeyedObjId)) {
          final Map<int, int> childMap =
              soloChildIndexBySoloObj[currentKeyedObjId]!;
          final List<int> nids =
              nodeIdsByObjIdx[currentKeyedObjId] ?? const <int>[];
          final List<IrKeyframe> mappedKfs = <IrKeyframe>[
            for (final IrKeyframe kf in pendingKeyframes)
              IrKeyframe(
                frame: kf.frame,
                valueType: KeyframeValueType.intVal,
                interpolation: InterpolationMode.hold,
                intValue: childMap[kf.intValue] ?? 0,
              ),
          ];
          for (final int nid in nids) {
            currentAnim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: compIdx,
                targetId: nid,
                property: AnimatedProperty.soloActiveChild,
                valueType: KeyframeValueType.intVal,
                keyframes: List<IrKeyframe>.of(mappedKfs),
              ),
            );
          }
        }
        if (soloGateNodesBySoloObj.containsKey(currentKeyedObjId)) {
          final Map<int, List<int>> gateMap =
              soloGateNodesBySoloObj[currentKeyedObjId]!;
          for (final MapEntry<int, List<int>> e in gateMap.entries) {
            final int childObjId = e.key;
            final List<IrKeyframe> visKfs = <IrKeyframe>[
              for (final IrKeyframe kf in pendingKeyframes)
                IrKeyframe(
                  frame: kf.frame,
                  valueType: KeyframeValueType.boolVal,
                  interpolation: InterpolationMode.hold,
                  boolValue: kf.intValue == childObjId,
                ),
            ];
            for (final int gateNid in e.value) {
              currentAnim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.node,
                  compositionIndex: compIdx,
                  targetId: gateNid,
                  property: AnimatedProperty.visible,
                  valueType: KeyframeValueType.boolVal,
                  keyframes: List<IrKeyframe>.of(visKfs),
                ),
              );
            }
          }
        }
        pendingKeyframes.clear();
        return;
      }

      final List<_RiveTrackTarget> targets = <_RiveTrackTarget>[
        ..._resolveTrackTargets(
          currentKeyedObjId,
          currentKeyedPropKey,
          nodeIdsByObjIdx,
          paintIdByObjIdx,
          allGeomIdsByObjIdx,
          effectIdByObjIdx,
        ),
      ];
      // In Rive, a child Bone's local X position equals its parent Bone's length.
      // Propagate animated `boneLength` onto every direct child Bone's `positionX`
      // so VANIM, Flutter GPU, and GLSL all follow animated bone lengths.
      if (currentKeyedPropKey == RivePropKey.boneLength) {
        for (int cObj = 0; cObj < sceneEnd; cObj++) {
          if (abObjs[cObj].typeKey == RiveTypeKey.bone &&
              abObjs[cObj].u32(RivePropKey.parentId, 0) == currentKeyedObjId) {
            final List<int>? cNids = nodeIdsByObjIdx[cObj];
            if (cNids != null) {
              for (final int cnid in cNids) {
                targets.add(
                  _RiveTrackTarget(
                    TrackTargetKind.node,
                    cnid,
                    AnimatedProperty.positionX,
                  ),
                );
              }
            }
          }
        }
      }
      for (final _RiveTrackTarget target in targets) {
        final double swScale = target.kind == TrackTargetKind.paint &&
                target.property == AnimatedProperty.strokeWidth
            ? (strokeWidthScaleByPaintId[target.id] ?? 1.0)
            : 1.0;
        // Static `GeometryKind.ellipse` stores half-size radii `[cx, cy, rx, ry]`,
        // whereas Rive `paramWidth`/`paramHeight` keyframes encode full diameters.
        final double geomScale = target.kind == TrackTargetKind.geometry &&
                (target.property == AnimatedProperty.sizeX ||
                    target.property == AnimatedProperty.sizeY) &&
                target.id >= 0 &&
                target.id < doc.geometries.length &&
                doc.geometries[target.id].kind == GeometryKind.ellipse
            ? 0.5
            : 1.0;
        final double kfScale = swScale * geomScale;
        final List<IrKeyframe> kfs = kfScale == 1.0
            ? List<IrKeyframe>.of(pendingKeyframes)
            : <IrKeyframe>[
                for (final IrKeyframe kf in pendingKeyframes)
                  IrKeyframe(
                    frame: kf.frame,
                    valueType: kf.valueType,
                    interpolation: kf.interpolation,
                    easingX1: kf.easingX1,
                    easingY1: kf.easingY1,
                    easingX2: kf.easingX2,
                    easingY2: kf.easingY2,
                    scalarValue: kf.scalarValue * kfScale,
                  ),
              ];
        currentAnim.tracks.add(
          IrTrack(
            targetKind: target.kind,
            compositionIndex: compIdx,
            targetId: target.id,
            property: target.property,
            valueType: pendingKeyframes.first.valueType,
            keyframes: kfs,
          ),
        );
      }
      pendingKeyframes.clear();
    }

    void flushAnimationExtras() {
      final IrAnimation? anim = currentAnim;
      if (anim == null) return;

      // Flush combined gradient start/end vec2 tracks
      for (final MapEntry<int, Map<int, List<IrKeyframe>>> entry
          in pendingGradTracks.entries) {
        final int gradObjIdx = entry.key;
        final int? shaderId = shaderIdByObjIdx[gradObjIdx];
        if (shaderId == null) continue;
        final _RivObject go = abObjs[gradObjIdx];
        final Map<int, List<IrKeyframe>> propTracks = entry.value;

        void emitVec2(
          int keyX,
          int keyY,
          double baseX,
          double baseY,
          AnimatedProperty prop,
        ) {
          final List<IrKeyframe>? tx = propTracks[keyX];
          final List<IrKeyframe>? ty = propTracks[keyY];
          if (tx == null && ty == null) return;
          final Set<double> frames = <double>{
            if (tx != null) ...tx.map((IrKeyframe k) => k.frame),
            if (ty != null) ...ty.map((IrKeyframe k) => k.frame),
          };
          final List<double> sortedFrames = frames.toList()..sort();
          final List<double> sampleFrames = <double>[];
          for (int fi = 0; fi < sortedFrames.length; fi++) {
            sampleFrames.add(sortedFrames[fi]);
            if (fi + 1 < sortedFrames.length) {
              final double f0 = sortedFrames[fi];
              final double f1 = sortedFrames[fi + 1];
              final int sub = ((f1 - f0) / 4.0).ceil().clamp(1, 8);
              for (int s = 1; s < sub; s++) {
                sampleFrames.add(f0 + (f1 - f0) * (s / sub));
              }
            }
          }
          final List<IrKeyframe> vecKfs = <IrKeyframe>[];
          for (final double f in sampleFrames) {
            final double vx = tx != null ? _evalScalarKfs(tx, f) : baseX;
            final double vy = ty != null ? _evalScalarKfs(ty, f) : baseY;
            vecKfs.add(
              IrKeyframe(
                frame: f,
                valueType: KeyframeValueType.vec2,
                interpolation: InterpolationMode.linear,
                vec2X: vx,
                vec2Y: vy,
              ),
            );
          }
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.shader,
              compositionIndex: compIdx,
              targetId: shaderId,
              property: prop,
              valueType: KeyframeValueType.vec2,
              keyframes: vecKfs,
            ),
          );
        }

        emitVec2(
          RivePropKey.gradStartX,
          RivePropKey.gradStartY,
          go.flt(RivePropKey.gradStartX, 0.0),
          go.flt(RivePropKey.gradStartY, 0.0),
          AnimatedProperty.gradientStart,
        );
        emitVec2(
          RivePropKey.gradEndX,
          RivePropKey.gradEndY,
          go.flt(RivePropKey.gradEndX, 0.0),
          go.flt(RivePropKey.gradEndY, 0.0),
          AnimatedProperty.gradientEnd,
        );
      }
      pendingGradTracks.clear();

      // Flush animated GradientStop color/position tracks into `gradientStops`
      for (final MapEntry<int, Map<int, Map<int, List<IrKeyframe>>>> entry
          in pendingGradStopTracks.entries) {
        final int gradObj = entry.key;
        final int? shaderId = shaderIdByObjIdx[gradObj];
        if (shaderId == null) continue;
        final List<int> stopObjs = stopsByGradObj[gradObj] ?? const <int>[];
        if (stopObjs.isEmpty) continue;
        final Map<int, Map<int, List<IrKeyframe>>> byStop = entry.value;

        final Set<double> rawFrames = <double>{};
        for (final Map<int, List<IrKeyframe>> perProp in byStop.values) {
          for (final List<IrKeyframe> kfs in perProp.values) {
            for (final IrKeyframe k in kfs) {
              rawFrames.add(k.frame);
            }
          }
        }
        if (rawFrames.isEmpty) continue;
        final List<double> sortedFrames = rawFrames.toList()..sort();
        bool isStopSpanAllHold(double f0) {
          bool sawAny = false;
          for (final Map<int, List<IrKeyframe>> perProp in byStop.values) {
            for (final List<IrKeyframe> kfs in perProp.values) {
              for (int ki = 0; ki + 1 < kfs.length; ki++) {
                if (f0 >= kfs[ki].frame && f0 < kfs[ki + 1].frame) {
                  sawAny = true;
                  if (kfs[ki].interpolation != InterpolationMode.hold) {
                    return false;
                  }
                }
              }
            }
          }
          return sawAny;
        }

        // Subdivide non-hold spans with cubic easing so gradient transitions match
        final List<double> sampleFrames = <double>[];
        for (int fi = 0; fi < sortedFrames.length; fi++) {
          final double f0 = sortedFrames[fi];
          sampleFrames.add(f0);
          if (fi + 1 < sortedFrames.length && !isStopSpanAllHold(f0)) {
            final double f1 = sortedFrames[fi + 1];
            final int sub = ((f1 - f0) / 4.0).ceil().clamp(1, 8);
            for (int s = 1; s < sub; s++) {
              sampleFrames.add(f0 + (f1 - f0) * (s / sub));
            }
          }
        }

        final List<IrKeyframe> stopKfs = <IrKeyframe>[];
        for (final double f in sampleFrames) {
          final List<(double pos, int argb)> evaluated = <(double, int)>[];
          for (final int sObj in stopObjs) {
            final _RivObject so = abObjs[sObj];
            final Map<int, List<IrKeyframe>>? stTracks = byStop[sObj];
            final List<IrKeyframe>? posKfs =
                stTracks?[RivePropKey.stopPosition];
            final List<IrKeyframe>? colKfs = stTracks?[RivePropKey.stopColor];
            final double pos = (posKfs != null && posKfs.isNotEmpty)
                ? _evalScalarKfs(posKfs, f).clamp(0.0, 1.0)
                : so.flt(RivePropKey.stopPosition, 0.0).clamp(0.0, 1.0);
            final int argb = (colKfs != null && colKfs.isNotEmpty)
                ? _evalColorKfs(colKfs, f)
                : so.u32(RivePropKey.stopColor, 0xFFFFFFFF);
            evaluated.add((pos, argb));
          }
          evaluated
              .sort(((double, int) a, (double, int) b) => a.$1.compareTo(b.$1));
          final List<double> packed = <double>[];
          for (final (double pos, int argb) in evaluated) {
            packed.add(pos);
            packed.add(((argb >>> 16) & 0xFF) / 255.0);
            packed.add(((argb >>> 8) & 0xFF) / 255.0);
            packed.add((argb & 0xFF) / 255.0);
            packed.add(((argb >>> 24) & 0xFF) / 255.0);
          }
          stopKfs.add(
            IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.floatList,
              interpolation: isStopSpanAllHold(f)
                  ? InterpolationMode.hold
                  : InterpolationMode.linear,
              floatListValue: packed,
            ),
          );
        }
        if (stopKfs.isNotEmpty) {
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.shader,
              compositionIndex: compIdx,
              targetId: shaderId,
              property: AnimatedProperty.gradientStops,
              valueType: KeyframeValueType.floatList,
              keyframes: stopKfs,
            ),
          );
        }
      }
      pendingGradStopTracks.clear();

      // Flush baked parametric Star/Polygon/Triangle morphPath tracks
      for (final MapEntry<int, Map<int, List<IrKeyframe>>> entry
          in pendingParamPolyTracks.entries) {
        final int pathObj = entry.key;
        final (int gid, Affine2D affine, List<bool>? filletMask)? binding =
            paramPolyAnimByPathObj[pathObj];
        if (binding == null) continue;
        final _RivObject po = abObjs[pathObj];
        final Map<int, List<IrKeyframe>> pTracks = entry.value;
        final Set<double> rawFrames = <double>{};
        for (final List<IrKeyframe> kfs in pTracks.values) {
          for (final IrKeyframe k in kfs) {
            rawFrames.add(k.frame);
          }
        }
        if (rawFrames.isEmpty) continue;
        final List<double> sortedFrames = rawFrames.toList()..sort();
        final List<double> bakedFrames = <double>[];
        for (int fi = 0; fi < sortedFrames.length; fi++) {
          bakedFrames.add(sortedFrames[fi]);
          if (fi + 1 < sortedFrames.length) {
            final double f0 = sortedFrames[fi];
            final double f1 = sortedFrames[fi + 1];
            if (f1 - f0 > 4.0) {
              final int steps = ((f1 - f0) / 4.0).ceil().clamp(1, 8);
              for (int s = 1; s < steps; s++) {
                bakedFrames.add(f0 + (f1 - f0) * (s / steps));
              }
            }
          }
        }
        double evalParam(int key, double f, double def) {
          final List<IrKeyframe>? kfs = pTracks[key];
          return (kfs != null && kfs.isNotEmpty) ? _evalScalarKfs(kfs, f) : def;
        }

        final List<IrKeyframe> morphKfs = <IrKeyframe>[];
        for (final double f in bakedFrames) {
          final double pw = evalParam(
            RivePropKey.paramWidth,
            f,
            evalParam(
              RivePropKey.width,
              f,
              po.flt(RivePropKey.paramWidth, po.flt(RivePropKey.width, 0.0)),
            ),
          );
          final double ph = evalParam(
            RivePropKey.paramHeight,
            f,
            evalParam(
              RivePropKey.height,
              f,
              po.flt(RivePropKey.paramHeight, po.flt(RivePropKey.height, 0.0)),
            ),
          );
          final double cr = evalParam(
            RivePropKey.polygonCornerRadius,
            f,
            po.flt(RivePropKey.polygonCornerRadius, 0.0),
          );
          final List<_RiveVertex> verts = <_RiveVertex>[];
          if (po.typeKey == RiveTypeKey.triangle) {
            final double ox = -po.flt(RivePropKey.paramOriginX, 0.5) * pw;
            final double oy = -po.flt(RivePropKey.paramOriginY, 0.5) * ph;
            verts.addAll(<_RiveVertex>[
              _RiveVertex.straight(ox + pw / 2.0, oy, 0.0),
              _RiveVertex.straight(ox + pw, oy + ph, 0.0),
              _RiveVertex.straight(ox, oy + ph, 0.0),
            ]);
          } else if (po.typeKey == RiveTypeKey.polygon) {
            final double hw = pw / 2.0;
            final double hh = ph / 2.0;
            final double ox = -po.flt(RivePropKey.paramOriginX, 0.5) * pw + hw;
            final double oy = -po.flt(RivePropKey.paramOriginY, 0.5) * ph + hh;
            final int pts = po.u32(RivePropKey.polygonPoints, 5).clamp(3, 64);
            double angle = -math.pi / 2.0;
            final double inc = 2.0 * math.pi / pts;
            for (int k = 0; k < pts; k++) {
              verts.add(
                _RiveVertex.straight(
                  ox + math.cos(angle) * hw,
                  oy + math.sin(angle) * hh,
                  cr,
                ),
              );
              angle += inc;
            }
          } else if (po.typeKey == RiveTypeKey.star) {
            final double hw = pw / 2.0;
            final double hh = ph / 2.0;
            final double ox = -po.flt(RivePropKey.paramOriginX, 0.5) * pw + hw;
            final double oy = -po.flt(RivePropKey.paramOriginY, 0.5) * ph + hh;
            final int pts = po.u32(RivePropKey.polygonPoints, 5).clamp(3, 64);
            final double innerRatio = evalParam(
              RivePropKey.starInnerRadius,
              f,
              po.flt(RivePropKey.starInnerRadius, 0.5),
            );
            final double ihw = hw * innerRatio;
            final double ihh = hh * innerRatio;
            double angle = -math.pi / 2.0;
            final double inc = math.pi / pts;
            for (int k = 0; k < pts; k++) {
              verts.add(
                _RiveVertex.straight(
                  ox + math.cos(angle) * hw,
                  oy + math.sin(angle) * hh,
                  cr,
                ),
              );
              angle += inc;
              verts.add(
                _RiveVertex.straight(
                  ox + math.cos(angle) * ihw,
                  oy + math.sin(angle) * ihh,
                  cr,
                ),
              );
              angle += inc;
            }
          }
          if (verts.isEmpty) continue;
          final (List<int> _, List<double> coords) =
              _buildUniformCubicVerticesPath(
            verts,
            true,
            filletMask: binding.$3,
          );
          if (!binding.$2.isIdentity) {
            binding.$2.applyToCoordinates(coords);
          }
          morphKfs.add(
            IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.floatList,
              interpolation: InterpolationMode.linear,
              floatListValue: coords,
            ),
          );
        }
        if (morphKfs.isNotEmpty) {
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              compositionIndex: compIdx,
              targetId: binding.$1,
              property: AnimatedProperty.pathVertices,
              valueType: KeyframeValueType.floatList,
              keyframes: morphKfs,
            ),
          );
        }
      }
      pendingParamPolyTracks.clear();

      // Flush baked vertex-animation morphPath tracks
      for (final MapEntry<int, Map<int, Map<int, List<IrKeyframe>>>> entry
          in pendingVertexTracks.entries) {
        final int pathObj = entry.key;
        final _VertexAnimBinding? binding = vertexAnimByPathObj[pathObj];
        if (binding == null) continue;
        final Map<int, Map<int, List<IrKeyframe>>> vTracks = entry.value;

        final Set<double> sampleFrames = <double>{};
        for (final Map<int, List<IrKeyframe>> perProp in vTracks.values) {
          for (final List<IrKeyframe> kfs in perProp.values) {
            for (final IrKeyframe k in kfs) {
              sampleFrames.add(k.frame);
            }
          }
        }
        if (sampleFrames.isEmpty) continue;
        final List<double> sortedFrames = sampleFrames.toList()..sort();

        // Determine whether a span `[f0, f1]` is pure HOLD across all keyed
        // vertex properties so step morphs stay crisp instead of linearly sliding.
        bool isSpanAllHold(double f0) {
          bool sawAny = false;
          for (final Map<int, List<IrKeyframe>> perProp in vTracks.values) {
            for (final List<IrKeyframe> kfs in perProp.values) {
              for (int ki = 0; ki + 1 < kfs.length; ki++) {
                if (f0 >= kfs[ki].frame && f0 < kfs[ki + 1].frame) {
                  sawAny = true;
                  if (kfs[ki].interpolation != InterpolationMode.hold) {
                    return false;
                  }
                }
              }
            }
          }
          return sawAny;
        }

        // Add intermediate samples for non-hold curved/eased spans so curved
        // vertex timing stays accurate.
        final List<double> bakedFrames = <double>[];
        for (int fi = 0; fi < sortedFrames.length; fi++) {
          bakedFrames.add(sortedFrames[fi]);
          if (fi + 1 < sortedFrames.length) {
            final double f0 = sortedFrames[fi];
            final double f1 = sortedFrames[fi + 1];
            if (!isSpanAllHold(f0) && f1 - f0 > 4.0) {
              final int steps = ((f1 - f0) / 4.0).ceil().clamp(1, 8);
              for (int s = 1; s < steps; s++) {
                bakedFrames.add(f0 + (f1 - f0) * (s / steps));
              }
            }
          }
        }

        final bool isUvMesh = abObjs[pathObj].typeKey == RiveTypeKey.mesh;
        final List<IrKeyframe> morphKfs = <IrKeyframe>[];
        for (int bi = 0; bi < bakedFrames.length; bi++) {
          final double f = bakedFrames[bi];
          final List<double> coords;
          if (isUvMesh) {
            coords = <double>[];
            for (final int vObjIdx in binding.vertexObjIdxs) {
              final _RiveVertex v =
                  _vertexFromObjAtFrame(abObjs[vObjIdx], vTracks[vObjIdx], f);
              coords
                ..add(v.x)
                ..add(v.y);
            }
          } else {
            final List<_RiveVertex> frameVerts = <_RiveVertex>[];
            for (final int vObjIdx in binding.vertexObjIdxs) {
              final Map<int, List<IrKeyframe>>? propMap = vTracks[vObjIdx];
              frameVerts.add(
                _vertexFromObjAtFrame(abObjs[vObjIdx], propMap, f),
              );
            }
            final (_, List<double> c) = _buildUniformCubicVerticesPath(
              frameVerts,
              binding.closed,
              filletMask: binding.filletMask,
            );
            if (!binding.transform.isIdentity) {
              binding.transform.applyToCoordinates(c);
            }
            coords = c;
          }
          morphKfs.add(
            IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.floatList,
              interpolation: isSpanAllHold(f)
                  ? InterpolationMode.hold
                  : InterpolationMode.linear,
              floatListValue: coords,
            ),
          );
        }
        if (morphKfs.isNotEmpty) {
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              compositionIndex: compIdx,
              targetId: binding.geometryId,
              property: AnimatedProperty.pathVertices,
              valueType: KeyframeValueType.floatList,
              keyframes: morphKfs,
            ),
          );
        }
      }

      // H-RIV-1: Apply NestedSimpleAnimation speed as a linear timeRemap track
      for (final MapEntry<int, double> e
          in nestedSimpleSpeedByPrecompNode.entries) {
        final bool hasExplicitRemap = anim.tracks.any(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.node &&
              t.compositionIndex == compIdx &&
              t.targetId == e.key &&
              t.property == AnimatedProperty.timeRemap,
        );
        if (!hasExplicitRemap && anim.fps > 0) {
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.node,
              compositionIndex: compIdx,
              targetId: e.key,
              property: AnimatedProperty.timeRemap,
              valueType: KeyframeValueType.scalar,
              keyframes: <IrKeyframe>[
                IrKeyframe(
                  frame: anim.inPoint,
                  valueType: KeyframeValueType.scalar,
                  interpolation: InterpolationMode.linear,
                  scalarValue: (anim.inPoint * e.value) / anim.fps,
                ),
                IrKeyframe(
                  frame: anim.outPoint,
                  valueType: KeyframeValueType.scalar,
                  interpolation: InterpolationMode.linear,
                  scalarValue: (anim.outPoint * e.value) / anim.fps,
                ),
              ],
            ),
          );
        }
      }

      // Emit combined `AnimatedProperty.dashArray` tracks for animated `Dash.length` (`692`).
      for (final MapEntry<int, Map<int, List<IrKeyframe>>> de
          in pendingDashLengthTracks.entries) {
        final int effObj = de.key;
        final Map<int, List<IrKeyframe>> byDashObj = de.value;
        final int strokeObj = abObjs[effObj].u32(RivePropKey.parentId, -1);
        final int? pid = paintIdByObjIdx[strokeObj];
        final List<int> dashObjs = dashesByEffectObj[effObj] ?? const <int>[];
        if (pid == null || dashObjs.isEmpty) continue;
        final double pathLen = dashPathLenByEffectObj[effObj] ?? 0.0;
        final Set<double> frames = <double>{};
        for (final List<IrKeyframe> kfs in byDashObj.values) {
          for (final IrKeyframe kf in kfs) {
            frames.add(kf.frame);
          }
        }
        final List<double> sortedF = frames.toList()..sort();
        if (sortedF.isEmpty) continue;
        final List<IrKeyframe> dashKfs = <IrKeyframe>[];
        for (final double f in sortedF) {
          final List<double> vals = <double>[];
          for (final int dObj in dashObjs) {
            final List<IrKeyframe>? kfs = byDashObj[dObj];
            final double rawLen = kfs != null
                ? _evalScalarKfs(kfs, f)
                : abObjs[dObj].flt(692, 0.0);
            final bool isPct =
                abObjs[dObj].u32(RivePropKey.dashLengthIsPercentage, 0) != 0;
            final double len =
                (isPct && pathLen > 1e-4) ? rawLen * pathLen : rawLen;
            vals.add(math.max(0.001, len));
          }
          if (vals.length == 1) {
            vals.add(vals.first);
          }
          dashKfs.add(
            IrKeyframe(
              frame: f,
              valueType: KeyframeValueType.floatList,
              interpolation: InterpolationMode.linear,
              floatListValue: vals,
            ),
          );
        }
        anim.tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.paint,
            compositionIndex: compIdx,
            targetId: pid,
            property: AnimatedProperty.dashArray,
            valueType: KeyframeValueType.floatList,
            keyframes: dashKfs,
          ),
        );
      }
      pendingDashLengthTracks.clear();

      // Bake animated Flexbox LayoutComponent / LayoutComponentStyle tracks
      // into node positionX/positionY/visible tracks by re-solving flex layout
      // at each sampled animation frame.
      if (pendingLayoutTracks.isNotEmpty) {
        final Set<double> rawFrames = <double>{};
        final Set<int> explicitlyVisControlledLayoutObjs = <int>{};
        final Set<int> explicitlyPosXControlledLayoutObjs = <int>{};
        final Set<int> explicitlyPosYControlledLayoutObjs = <int>{};
        for (final MapEntry<(int, int), List<IrKeyframe>> e
            in pendingLayoutTracks.entries) {
          for (final IrKeyframe kf in e.value) {
            rawFrames.add(kf.frame);
          }
          final int objIdx = e.key.$1;
          final int propKey = e.key.$2;
          if (abObjs[objIdx].typeKey == RiveTypeKey.layoutComponentStyle) {
            final int owner = abObjs[objIdx].u32(RivePropKey.parentId, 0);
            if (owner > 0 && owner < sceneEnd) {
              if (propKey == RivePropKey.layoutDisplay ||
                  propKey == RivePropKey.layoutHeightScaleType ||
                  propKey == RivePropKey.layoutWidthScaleType) {
                explicitlyVisControlledLayoutObjs.add(owner);
              }
              if (propKey == RivePropKey.layoutPosLeft ||
                  propKey == RivePropKey.layoutPosRight) {
                explicitlyPosXControlledLayoutObjs.add(owner);
              }
              if (propKey == RivePropKey.layoutPosTop ||
                  propKey == RivePropKey.layoutPosBottom) {
                explicitlyPosYControlledLayoutObjs.add(owner);
              }
              if (propKey == RivePropKey.layoutCornerRadiusTL) {
                final int? rectGid = layoutRectGeomIdByObjIdx[owner];
                if (rectGid != null) {
                  anim.tracks.add(
                    IrTrack(
                      targetKind: TrackTargetKind.geometry,
                      compositionIndex: compIdx,
                      targetId: rectGid,
                      property: AnimatedProperty.cornerRadius,
                      valueType: KeyframeValueType.scalar,
                      keyframes: List<IrKeyframe>.of(e.value),
                    ),
                  );
                }
              }
              final int? lfIdx = liveFlexIndexByObjIdx[owner];
              if (lfIdx != null && (propKey == 498 || propKey == 499)) {
                anim.tracks.add(
                  IrTrack(
                    targetKind: TrackTargetKind.liveFlex,
                    compositionIndex: compIdx,
                    targetId: lfIdx,
                    property: propKey == 498
                        ? AnimatedProperty.flexGapX
                        : AnimatedProperty.flexGapY,
                    valueType: KeyframeValueType.scalar,
                    keyframes: List<IrKeyframe>.of(e.value),
                  ),
                );
              }
            }
          } else if (abObjs[objIdx].typeKey == RiveTypeKey.layoutComponent) {
            final int? lfIdx = liveFlexIndexByObjIdx[objIdx];
            if (lfIdx != null &&
                (propKey == RivePropKey.width ||
                    propKey == RivePropKey.height)) {
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.liveFlex,
                  compositionIndex: compIdx,
                  targetId: lfIdx,
                  property: propKey == RivePropKey.width
                      ? AnimatedProperty.sizeX
                      : AnimatedProperty.sizeY,
                  valueType: KeyframeValueType.scalar,
                  keyframes: List<IrKeyframe>.of(e.value),
                ),
              );
            }
          }
        }
        final List<double> sortedFrames = rawFrames.toList()..sort();
        final List<double> sampleFrames = <double>[];
        for (int fi = 0; fi < sortedFrames.length; fi++) {
          sampleFrames.add(sortedFrames[fi]);
          if (fi + 1 < sortedFrames.length) {
            final double f0 = sortedFrames[fi];
            final double f1 = sortedFrames[fi + 1];
            bool anyNonHold = false;
            for (final List<IrKeyframe> kfs in pendingLayoutTracks.values) {
              for (int ki = 0; ki + 1 < kfs.length; ki++) {
                if (f0 >= kfs[ki].frame &&
                    f0 < kfs[ki + 1].frame &&
                    kfs[ki].interpolation != InterpolationMode.hold) {
                  anyNonHold = true;
                  break;
                }
              }
              if (anyNonHold) break;
            }
            if (anyNonHold && f1 - f0 > 1.5) {
              final int sub = ((f1 - f0) / 3.0).ceil().clamp(2, 10);
              for (int s = 1; s < sub; s++) {
                sampleFrames.add(f0 + (f1 - f0) * (s / sub));
              }
            }
          }
        }

        final Map<int, List<IrKeyframe>> xKfsByObj = <int, List<IrKeyframe>>{};
        final Map<int, List<IrKeyframe>> yKfsByObj = <int, List<IrKeyframe>>{};
        final Map<int, List<IrKeyframe>> wKfsByObj = <int, List<IrKeyframe>>{};
        final Map<int, List<IrKeyframe>> hKfsByObj = <int, List<IrKeyframe>>{};
        final Map<int, List<IrKeyframe>> visKfsByObj =
            <int, List<IrKeyframe>>{};

        final bool clipHasDiscreteLayout = pendingLayoutTracks.keys.any(
          ((int, int) k) =>
              k.$2 == RivePropKey.layoutDisplay ||
              k.$2 == RivePropKey.layoutWidthScaleType ||
              k.$2 == RivePropKey.layoutHeightScaleType,
        );
        List<IrKeyframe> finalizeLayoutKfs(
          List<IrKeyframe> src, {
          double offset = 0.0,
        }) {
          if (src.isEmpty) return const <IrKeyframe>[];
          final double firstVal = src.first.scalarValue;
          final bool isConst = src.every(
            (IrKeyframe k) => (k.scalarValue - firstVal).abs() <= 1e-3,
          );
          if (clipHasDiscreteLayout && isConst) {
            return <IrKeyframe>[
              IrKeyframe(
                frame: src.first.frame,
                valueType: KeyframeValueType.scalar,
                interpolation: InterpolationMode.hold,
                scalarValue: firstVal - offset,
              ),
            ];
          }
          if (offset == 0.0) return List<IrKeyframe>.of(src);
          return <IrKeyframe>[
            for (final IrKeyframe k in src)
              IrKeyframe(
                frame: k.frame,
                valueType: KeyframeValueType.scalar,
                interpolation: k.interpolation,
                scalarValue: k.scalarValue - offset,
              ),
          ];
        }

        final bool allLayoutDiscrete = pendingLayoutTracks.values.every(
          (List<IrKeyframe> kfs) =>
              kfs.isNotEmpty &&
              kfs.every(
                (IrKeyframe k) =>
                    k.valueType == KeyframeValueType.intVal ||
                    k.interpolation == InterpolationMode.hold,
              ),
        );
        final InterpolationMode layoutInterp = allLayoutDiscrete
            ? InterpolationMode.hold
            : InterpolationMode.linear;
        for (final double f in sampleFrames) {
          final Map<int, Map<int, Object>> ov = <int, Map<int, Object>>{};
          for (final MapEntry<(int, int), List<IrKeyframe>> e
              in pendingLayoutTracks.entries) {
            final int objIdx = e.key.$1;
            final int propKey = e.key.$2;
            final List<IrKeyframe> kfs = e.value;
            if (kfs.isEmpty) continue;
            final Map<int, Object> objOv =
                ov.putIfAbsent(objIdx, () => <int, Object>{});
            if (propKey == RivePropKey.textRunText) {
              String chosen = kfs.first.stringValue ?? '';
              for (final IrKeyframe kf in kfs) {
                if (kf.frame <= f + 1e-4) {
                  chosen = kf.stringValue ?? '';
                } else {
                  break;
                }
              }
              objOv[propKey] = chosen;
            } else if (kfs.first.valueType == KeyframeValueType.intVal) {
              int chosen = kfs.first.intValue;
              for (final IrKeyframe kf in kfs) {
                if (kf.frame <= f + 1e-4) {
                  chosen = kf.intValue;
                } else {
                  break;
                }
              }
              objOv[propKey] = chosen;
            } else {
              objOv[propKey] = _evalScalarKfs(kfs, f);
            }
          }
          final Map<int,
                  ({double x, double y, double w, double h, bool visible})>
              frameLayout = _resolveRiveFlexLayout(
            abObjs: abObjs,
            sceneEnd: sceneEnd,
            childrenOf: childrenOf,
            artboardWidth: artboardWidth,
            artboardHeight: artboardHeight,
            artboardSizes: artboardSizes,
            doc: doc,
            fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
            baseProps: origLayoutProps,
            propOverrides: ov,
            writeBack: false,
          );
          for (final MapEntry<int,
                  ({double x, double y, double w, double h, bool visible})> fe
              in frameLayout.entries) {
            final int objIdx = fe.key;
            final ({double x, double y, double w, double h, bool visible}) box =
                fe.value;
            xKfsByObj.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
                  IrKeyframe(
                    frame: f,
                    valueType: KeyframeValueType.scalar,
                    interpolation: layoutInterp,
                    scalarValue: box.x,
                  ),
                );
            yKfsByObj.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
                  IrKeyframe(
                    frame: f,
                    valueType: KeyframeValueType.scalar,
                    interpolation: layoutInterp,
                    scalarValue: box.y,
                  ),
                );
            wKfsByObj.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
                  IrKeyframe(
                    frame: f,
                    valueType: KeyframeValueType.scalar,
                    interpolation: layoutInterp,
                    scalarValue: box.w,
                  ),
                );
            hKfsByObj.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
                  IrKeyframe(
                    frame: f,
                    valueType: KeyframeValueType.scalar,
                    interpolation: layoutInterp,
                    scalarValue: box.h,
                  ),
                );
            visKfsByObj.putIfAbsent(objIdx, () => <IrKeyframe>[]).add(
                  IrKeyframe(
                    frame: f,
                    valueType: KeyframeValueType.boolVal,
                    interpolation: InterpolationMode.hold,
                    boolValue: box.visible,
                  ),
                );
          }
        }

        for (final int objIdx in xKfsByObj.keys) {
          final List<int>? nids = nodeIdsByObjIdx[objIdx];
          if (nids == null || nids.isEmpty) continue;
          final ({double x, double y, double w, double h, bool visible})? rest =
              restFlexLayout[objIdx];
          final double restX = rest?.x ?? 0.0;
          final double restY = rest?.y ?? 0.0;
          final double restW = rest?.w ?? 0.0;
          final double restH = rest?.h ?? 0.0;
          final bool restVis = rest?.visible ?? true;

          // Task 2.3: Do not emit sibling-induced layout position tracks for a
          // collapsed/invisible rest container when this clip does not control
          // its visibility (prevents `Button` Layer 4 `Pressed`/`Idle` spacer
          // motion from clobbering Layer 3 `State_2`'s `positionY`).
          if (!restVis && !explicitlyVisControlledLayoutObjs.contains(objIdx)) {
            continue;
          }

          final List<IrKeyframe> xKfs = xKfsByObj[objIdx]!;
          final List<IrKeyframe> yKfs = yKfsByObj[objIdx]!;
          final List<IrKeyframe> wKfs = wKfsByObj[objIdx]!;
          final List<IrKeyframe> hKfs = hKfsByObj[objIdx]!;
          final List<IrKeyframe> vKfs = visKfsByObj[objIdx]!;
          final bool xChanged = explicitlyPosXControlledLayoutObjs
                  .contains(objIdx) ||
              xKfs.any((IrKeyframe k) => (k.scalarValue - restX).abs() > 1e-3);
          final bool yChanged = explicitlyPosYControlledLayoutObjs
                  .contains(objIdx) ||
              yKfs.any((IrKeyframe k) => (k.scalarValue - restY).abs() > 1e-3);
          final int? rectGid = layoutRectGeomIdByObjIdx[objIdx];
          final List<double>? rectBaseParams =
              (rectGid != null && rectGid < doc.geometries.length)
                  ? doc.geometries[rectGid].params
                  : null;
          final double initRectW =
              (rectBaseParams != null && rectBaseParams.length >= 4)
                  ? rectBaseParams[2]
                  : restW;
          final double initRectH =
              (rectBaseParams != null && rectBaseParams.length >= 4)
                  ? rectBaseParams[3]
                  : restH;
          final bool wChanged = wKfs.any(
            (IrKeyframe k) =>
                (k.scalarValue - restW).abs() > 0.5 ||
                (k.scalarValue - initRectW).abs() > 0.5,
          );
          final bool hChanged = hKfs.any(
            (IrKeyframe k) =>
                (k.scalarValue - restH).abs() > 0.5 ||
                (k.scalarValue - initRectH).abs() > 0.5,
          );
          final bool vChanged =
              explicitlyVisControlledLayoutObjs.contains(objIdx) ||
                  vKfs.any((IrKeyframe k) => k.boolValue != restVis);

          // Nodes managed by the live runtime Flexbox solver (`doc.liveFlexNodes`)
          // compute their live `(posX, posY)` and `rectGid` `(sizeX, sizeY)`
          // directly from the combined active State Machine layers at runtime,
          // so only explicit `visible` (`layoutDisplay`) tracks are emitted here.
          if (liveFlexIndexByObjIdx.containsKey(objIdx)) {
            if (vChanged &&
                explicitlyVisControlledLayoutObjs.contains(objIdx)) {
              for (final int nid in nids) {
                anim.tracks.add(
                  IrTrack(
                    targetKind: TrackTargetKind.node,
                    compositionIndex: compIdx,
                    targetId: nid,
                    property: AnimatedProperty.visible,
                    valueType: KeyframeValueType.boolVal,
                    keyframes: List<IrKeyframe>.of(vKfs),
                  ),
                );
              }
            }
            continue;
          }

          final bool skipMultiLayerDisplaySize = hasMultiLayerSm &&
              artboardDisplayControlledOwners.contains(objIdx) &&
              !explicitlyVisControlledLayoutObjs.contains(objIdx);
          if (rectGid != null && !skipMultiLayerDisplaySize) {
            if (wChanged) {
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.geometry,
                  compositionIndex: compIdx,
                  targetId: rectGid,
                  property: AnimatedProperty.sizeX,
                  valueType: KeyframeValueType.scalar,
                  keyframes: finalizeLayoutKfs(wKfs),
                ),
              );
            }
            if (hChanged) {
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.geometry,
                  compositionIndex: compIdx,
                  targetId: rectGid,
                  property: AnimatedProperty.sizeY,
                  valueType: KeyframeValueType.scalar,
                  keyframes: finalizeLayoutKfs(hKfs),
                ),
              );
            }
          }

          if (xChanged) {
            pendingObjTracks[(objIdx, AnimatedProperty.positionX)] =
                List<IrKeyframe>.of(xKfs);
          }
          if (yChanged) {
            pendingObjTracks[(objIdx, AnimatedProperty.positionY)] =
                List<IrKeyframe>.of(yKfs);
          }

          final bool useAdditiveFlex =
              hasMultiLayerSm && !keyedTransformObjIds.contains(objIdx);
          for (final int nid in nids) {
            if (xChanged) {
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.node,
                  compositionIndex: compIdx,
                  targetId: nid,
                  property: useAdditiveFlex
                      ? AnimatedProperty.flexOffsetX
                      : AnimatedProperty.positionX,
                  valueType: KeyframeValueType.scalar,
                  keyframes: finalizeLayoutKfs(
                    xKfs,
                    offset: useAdditiveFlex ? restX : 0.0,
                  ),
                ),
              );
            }
            if (yChanged) {
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.node,
                  compositionIndex: compIdx,
                  targetId: nid,
                  property: useAdditiveFlex
                      ? AnimatedProperty.flexOffsetY
                      : AnimatedProperty.positionY,
                  valueType: KeyframeValueType.scalar,
                  keyframes: finalizeLayoutKfs(
                    yKfs,
                    offset: useAdditiveFlex ? restY : 0.0,
                  ),
                ),
              );
            }
            if (vChanged) {
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.node,
                  compositionIndex: compIdx,
                  targetId: nid,
                  property: AnimatedProperty.visible,
                  valueType: KeyframeValueType.boolVal,
                  keyframes: List<IrKeyframe>.of(vKfs),
                ),
              );
            }
          }
        }
        pendingLayoutTracks.clear();
      }

      // H-RIV-2: Compile-time skeletal rigging & constraint baking (2-bone IK,
      // Translation/Rotation/Scale/Transform/Distance/FollowPath constraints,
      // and LBS Skin/Tendon/Weight).
      final bool ranSkeletalSolver =
          skinByPathObj.isNotEmpty || constraintsByOwnerObj.isNotEmpty;
      if (ranSkeletalSolver) {
        _bakeSkeletalRigAndConstraints(
          abObjs: abObjs,
          sceneEnd: sceneEnd,
          compIdx: compIdx,
          doc: doc,
          anim: anim,
          isPrimaryAnim: doc.animations.length > animBaseIdx &&
              identical(anim, doc.animations[animBaseIdx]),
          nodeIdsByObjIdx: nodeIdsByObjIdx,
          geomIdByObjIdx: geomIdByObjIdx,
          vertexAnimByPathObj: vertexAnimByPathObj,
          pendingVertexTracks: pendingVertexTracks,
          skinByPathObj: skinByPathObj,
          tendonsBySkinObj: tendonsBySkinObj,
          weightByVertexObj: weightByVertexObj,
          constraintsByOwnerObj: constraintsByOwnerObj,
          rawObjTracks: pendingObjTracks,
          rawConstraintTracks: pendingConstraintTracks,
          keyedTransformObjIds: keyedTransformObjIds,
          keyedRadiusVertexObjIds: keyedRadiusVertexObjIds,
          keyedActualVertexPaths: keyedActualVertexPaths,
          pathsByShapeObj: pathsByShapeObj,
          verticesByPathObj: verticesByPathObj,
          clipSpaceNodes: clipSpaceNodes,
          measuredPathLengthsOut: measuredPathLengthsOut,
          liveFollowPathConstraintObjs: liveFollowPathConstraintObjs,
          liveFollowPathOwnerObjs: liveFollowPathOwnerObjs,
          liveConstraintOwnerObjs: liveConstraintOwnerObjs,
          nonScaledStrokePaints: nonScaledStrokePaints,
          enableNativeSkins: enableNativeSkins,
        );
      }
      pendingVertexTracks.clear();
      pendingObjTracks.clear();
      pendingConstraintTracks.clear();

      // Bake inverse transform tracks for animated clip-space compensation nodes
      // on non-skeletal artboards (skeletal/constrained artboards already solved
      // post-IK rest & dynamic compensation inside `_bakeSkeletalRigAndConstraints`).
      if (!ranSkeletalSolver) {
        for (final (int adjNodeId, int _, int _, List<int> chain)
            in clipSpaceNodes) {
          if (!chain.any(keyedObjIds.contains)) continue;
          final Map<int, List<IrTrack>> tracksByChainObj =
              <int, List<IrTrack>>{};
          final Set<double> sampleSet = <double>{};
          for (final int objIdx in chain) {
            final List<int> nids = nodeIdsByObjIdx[objIdx] ?? const <int>[];
            if (nids.isEmpty) continue;
            final int primaryNid = nids.first;
            final List<IrTrack> objTracks = <IrTrack>[];
            for (final IrTrack t in anim.tracks) {
              if (t.targetKind == TrackTargetKind.node &&
                  t.compositionIndex == compIdx &&
                  t.targetId == primaryNid &&
                  (t.property == AnimatedProperty.positionX ||
                      t.property == AnimatedProperty.positionY ||
                      t.property == AnimatedProperty.scaleX ||
                      t.property == AnimatedProperty.scaleY ||
                      t.property == AnimatedProperty.rotation ||
                      t.property == AnimatedProperty.affineMatrix)) {
                objTracks.add(t);
                for (final IrKeyframe kf in t.keyframes) {
                  sampleSet.add(kf.frame);
                }
              }
            }
            if (objTracks.isNotEmpty) {
              tracksByChainObj[objIdx] = objTracks;
            }
          }
          if (tracksByChainObj.isEmpty || sampleSet.isEmpty) continue;

          final List<double> sorted = sampleSet.toList()..sort();
          final List<double> frames = <double>[];
          for (int i = 0; i < sorted.length; i++) {
            frames.add(sorted[i]);
            if (i + 1 < sorted.length) {
              final double span = sorted[i + 1] - sorted[i];
              if (span > 1.5) {
                final int sub = (span / 3.0).ceil().clamp(2, 10);
                for (int s = 1; s < sub; s++) {
                  frames.add(sorted[i] + span * (s / sub));
                }
              }
            }
          }

          final List<IrKeyframe> invKfs = <IrKeyframe>[];
          for (final double f in frames) {
            Affine2D relLcaToParent = Affine2D.identity;
            for (int k = chain.length - 1; k >= 0; k--) {
              final int objIdx = chain[k];
              final IrTransform baseT =
                  _extractBoneOrNodeTransform(objIdx, abObjs);
              double px = baseT.posX;
              double py = baseT.posY;
              double sx = baseT.scaleX;
              double sy = baseT.scaleY;
              double rot = baseT.rotation;
              Affine2D? overrideAffine;
              for (final IrTrack t
                  in tracksByChainObj[objIdx] ?? const <IrTrack>[]) {
                switch (t.property) {
                  case AnimatedProperty.positionX:
                    px = _evalScalarKfs(t.keyframes, f);
                  case AnimatedProperty.positionY:
                    py = _evalScalarKfs(t.keyframes, f);
                  case AnimatedProperty.scaleX:
                    sx = _evalScalarKfs(t.keyframes, f);
                  case AnimatedProperty.scaleY:
                    sy = _evalScalarKfs(t.keyframes, f);
                  case AnimatedProperty.rotation:
                    rot = _evalScalarKfs(t.keyframes, f);
                  case AnimatedProperty.affineMatrix:
                    final List<double>? m = t.keyframes.isNotEmpty
                        ? t.keyframes.first.floatListValue
                        : null;
                    if (m != null && m.length == 6) {
                      overrideAffine =
                          Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]);
                    }
                  default:
                    break;
                }
              }
              final Affine2D localM = overrideAffine ??
                  Affine2D.fromTransform(
                    IrTransform(
                      posX: px,
                      posY: py,
                      scaleX: sx,
                      scaleY: sy,
                      rotation: rot,
                      skew: baseT.skew,
                    ),
                  );
              relLcaToParent = relLcaToParent.multiply(localM);
            }
            final Affine2D invM = relLcaToParent.invert() ?? Affine2D.identity;
            invKfs.add(
              IrKeyframe(
                frame: f,
                valueType: KeyframeValueType.floatList,
                interpolation: InterpolationMode.linear,
                floatListValue: <double>[
                  invM.a,
                  invM.b,
                  invM.c,
                  invM.d,
                  invM.tx,
                  invM.ty,
                ],
              ),
            );
          }
          if (invKfs.isNotEmpty) {
            anim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: compIdx,
                targetId: adjNodeId,
                property: AnimatedProperty.affineMatrix,
                valueType: KeyframeValueType.floatList,
                keyframes: invKfs,
              ),
            );
          }
        }
      }
    }

    IrStateMachine? currentSm;
    IrStateMachineLayer? currentLayer;
    IrState? currentState;
    IrStateTransition? currentTransition;
    List<int>? lastLayerBindableNumPath;
    List<int> currentListenerTargetNodeIds = const <int>[];
    PointerListenerEvent? currentListenerEvent;
    bool currentListenerIsEventListener = false;
    int currentListenerEventObjId = -1;
    String? currentListenerListenEventName;
    final Map<int, List<(int animIdx, double frame)>> eventFramesByEventObj =
        <int, List<(int, double)>>{};
    final List<
            (
              IrStateMachine sm,
              IrStateMachineLayer layer,
              IrStateTransition tr
            )> vmGatedTransitions =
        <(IrStateMachine, IrStateMachineLayer, IrStateTransition)>[];

    for (int i = sceneEnd; i < abObjs.length; i++) {
      final _RivObject o = abObjs[i];
      switch (o.typeKey) {
        case RiveTypeKey.linearAnimation:
          flushTrack();
          flushAnimationExtras();
          currentSm = null;
          final int fps = o.u32(RivePropKey.animFps, 60);
          final int dur = o.u32(RivePropKey.animDuration, 60);
          final bool useWork = o.u32(RivePropKey.animEnableWorkArea, 0) != 0;
          final int workStart = o.u32(RivePropKey.animWorkStart, 0);
          final int workEnd = o.u32(RivePropKey.animWorkEnd, dur);
          final int loopVal = o.u32(RivePropKey.animLoop, 0);
          currentAnim = IrAnimation(
            name: o.str(RivePropKey.animName) ??
                o.str(RivePropKey.name) ??
                'Animation_${doc.animations.length}',
            compositionIndex: compIdx,
            fps: fps.toDouble(),
            inPoint: useWork ? workStart.toDouble() : 0.0,
            outPoint: useWork ? workEnd.toDouble() : dur.toDouble(),
            speed: o.flt(RivePropKey.animSpeed, 1.0),
            loopMode: AnimationLoopMode.values[loopVal.clamp(0, 2)],
          );
          doc.animations.add(currentAnim);

        case RiveTypeKey.keyedObject:
          flushTrack();
          // Mirror C++ `LinearAnimation::onAddedDirty` + `InterpolatingKeyFrame::onAddedDirty`:
          // if any keyframe under this `KeyedObject` references a missing or
          // non-interpolator `interpolatorId`, C++ discards the entire `KeyedObject`.
          bool keyedObjValid = true;
          for (int k = i + 1; k < abObjs.length; k++) {
            final int ktk = abObjs[k].typeKey;
            if (ktk == RiveTypeKey.keyedObject ||
                ktk == RiveTypeKey.linearAnimation ||
                ktk == RiveTypeKey.stateMachine) {
              break;
            }
            if (ktk == RiveTypeKey.keyFrameDouble ||
                ktk == RiveTypeKey.keyFrameColor) {
              final int iid = abObjs[k].u32(RivePropKey.kfInterpolatorId, -1);
              if (iid >= 0) {
                final int itk =
                    (iid < abObjs.length) ? abObjs[iid].typeKey : -1;
                if (itk != RiveTypeKey.cubicInterpolator &&
                    itk != RiveTypeKey.cubicValueInterpolator &&
                    itk != RiveTypeKey.cubicInterpolatorV2 &&
                    itk != RiveTypeKey.elasticInterpolator) {
                  keyedObjValid = false;
                  break;
                }
              }
            }
          }
          currentKeyedObjId =
              keyedObjValid ? o.u32(RivePropKey.keyedObjectId, -1) : -1;

        case RiveTypeKey.keyedProperty:
          flushTrack();
          currentKeyedPropKey = o.u32(RivePropKey.keyedPropertyKey, -1);

        case RiveTypeKey.keyFrameDouble:
          final int frame = o.u32(RivePropKey.kfFrame, 0);
          // `InterpolatingKeyFrameBase.interpolationTypeInitialValue` is `0` (hold)!
          final int interpType = o.u32(RivePropKey.kfInterpolationType, 0);
          final int interpId = o.u32(RivePropKey.kfInterpolatorId, -1);
          final _RivObject? elasticObj = (interpType >= 2 &&
                  interpId >= 0 &&
                  interpId < abObjs.length &&
                  abObjs[interpId].typeKey == RiveTypeKey.elasticInterpolator)
              ? abObjs[interpId]
              : null;
          final (
            InterpolationMode mode,
            double x1,
            double y1,
            double x2,
            double y2,
          ) = _resolveRiveInterp(interpType, interpId, abObjs);
          final bool isValInterp = interpType >= 2 &&
              interpId >= 0 &&
              interpId < abObjs.length &&
              abObjs[interpId].typeKey == RiveTypeKey.cubicValueInterpolator;
          pendingKeyframes.add(
            IrKeyframe(
              frame: frame.toDouble(),
              valueType: KeyframeValueType.scalar,
              interpolation: mode,
              easingX1: x1,
              easingY1: y1,
              easingX2: x2,
              easingY2: y2,
              scalarValue: o.flt(RivePropKey.kfDoubleValue, 0.0),
            ),
          );
          pendingElastic.add(elasticObj);
          pendingValueInterp.add(isValInterp);

        case RiveTypeKey.keyFrameColor:
          final int frame = o.u32(RivePropKey.kfFrame, 0);
          final int interpType = o.u32(RivePropKey.kfInterpolationType, 0);
          final int interpId = o.u32(RivePropKey.kfInterpolatorId, -1);
          final _RivObject? elasticObj = (interpType >= 2 &&
                  interpId >= 0 &&
                  interpId < abObjs.length &&
                  abObjs[interpId].typeKey == RiveTypeKey.elasticInterpolator)
              ? abObjs[interpId]
              : null;
          final (
            InterpolationMode mode,
            double x1,
            double y1,
            double x2,
            double y2,
          ) = _resolveRiveInterp(interpType, interpId, abObjs);
          pendingKeyframes.add(
            IrKeyframe(
              frame: frame.toDouble(),
              valueType: KeyframeValueType.color,
              interpolation: mode,
              easingX1: x1,
              easingY1: y1,
              easingX2: x2,
              easingY2: y2,
              colorValue: o.u32(RivePropKey.kfColorValue, 0x00000000),
            ),
          );
          pendingElastic.add(elasticObj);
          pendingValueInterp.add(false);

        case RiveTypeKey.keyFrameBool:
          pendingKeyframes.add(
            IrKeyframe(
              frame: o.u32(RivePropKey.kfFrame, 0).toDouble(),
              valueType: KeyframeValueType.boolVal,
              interpolation: InterpolationMode.hold,
              boolValue: o.u32(RivePropKey.kfBoolValue, 0) != 0,
            ),
          );
          pendingElastic.add(null);
          pendingValueInterp.add(false);

        case RiveTypeKey.keyFrameId:
          pendingKeyframes.add(
            IrKeyframe(
              frame: o.u32(RivePropKey.kfFrame, 0).toDouble(),
              valueType: KeyframeValueType.intVal,
              interpolation: InterpolationMode.hold,
              intValue: o.u32(RivePropKey.kfIdValue, -1),
            ),
          );
          pendingElastic.add(null);
          pendingValueInterp.add(false);

        case RiveTypeKey.keyFrameUint:
          pendingKeyframes.add(
            IrKeyframe(
              frame: o.u32(RivePropKey.kfFrame, 0).toDouble(),
              valueType: KeyframeValueType.intVal,
              interpolation: InterpolationMode.hold,
              intValue: o.u32(RivePropKey.kfUintValue, 0),
            ),
          );
          pendingElastic.add(null);
          pendingValueInterp.add(false);

        case RiveTypeKey.keyFrameString:
          pendingKeyframes.add(
            IrKeyframe(
              frame: o.u32(RivePropKey.kfFrame, 0).toDouble(),
              valueType: KeyframeValueType.intVal,
              interpolation: InterpolationMode.hold,
              stringValue: o.str(RivePropKey.kfStringValue) ?? '',
            ),
          );
          pendingElastic.add(null);
          pendingValueInterp.add(false);

        case RiveTypeKey.keyFrameCallback:
          if (currentAnim != null &&
              currentKeyedObjId >= 0 &&
              currentKeyedObjId < sceneEnd) {
            final double cbFrame = o.u32(RivePropKey.kfFrame, 0).toDouble();
            eventFramesByEventObj
                .putIfAbsent(currentKeyedObjId, () => <(int, double)>[])
                .add((doc.animations.length - 1, cbFrame));
            final String? evName = compIdx < artboardEventNames.length
                ? artboardEventNames[compIdx][currentKeyedObjId]
                : null;
            if (evName != null && evName.isNotEmpty) {
              currentAnim.events.add(
                IrAnimationEvent(frame: cbFrame, name: evName),
              );
            }
            // Keyed `NestedTrigger` (`tk=122`) callback fires the child SM's
            // trigger input via a 1-frame rising-edge `nestedInput` pulse.
            if (nestedTriggerObjIds.contains(currentKeyedObjId) &&
                nestedInputByObjIdx.containsKey(currentKeyedObjId)) {
              final (int precompNid, int inpIdx, _) =
                  nestedInputByObjIdx[currentKeyedObjId]!;
              final int packedTarget = (precompNid << 6) | (inpIdx & 0x3F);
              currentAnim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.nestedInput,
                  compositionIndex: compIdx,
                  targetId: packedTarget,
                  property: AnimatedProperty.nestedInputValue,
                  valueType: KeyframeValueType.boolVal,
                  keyframes: <IrKeyframe>[
                    if (cbFrame > 0.0)
                      IrKeyframe(
                        frame: 0.0,
                        valueType: KeyframeValueType.boolVal,
                        interpolation: InterpolationMode.hold,
                        boolValue: false,
                      ),
                    IrKeyframe(
                      frame: cbFrame,
                      valueType: KeyframeValueType.boolVal,
                      interpolation: InterpolationMode.hold,
                      boolValue: true,
                    ),
                    IrKeyframe(
                      frame: cbFrame + 1.0,
                      valueType: KeyframeValueType.boolVal,
                      interpolation: InterpolationMode.hold,
                      boolValue: false,
                    ),
                  ],
                ),
              );
            }
          }

        case RiveTypeKey.stateMachine:
          flushTrack();
          flushAnimationExtras();
          currentAnim = null;
          currentLayer = null;
          currentState = null;
          currentTransition = null;
          currentListenerTargetNodeIds = const <int>[];
          currentListenerEvent = null;
          currentListenerIsEventListener = false;
          currentSm = IrStateMachine(
            name: o.str(RivePropKey.animName) ??
                o.str(RivePropKey.smName) ??
                o.str(RivePropKey.name) ??
                'StateMachine',
            compositionIndex: compIdx,
          );
          doc.stateMachines.add(currentSm);

        case RiveTypeKey.stateMachineBool:
          currentSm?.inputs.add(
            IrStateMachineInput(
              name: o.str(RivePropKey.smName) ??
                  o.str(RivePropKey.name) ??
                  'bool_${currentSm.inputs.length}',
              kind: StateMachineInputKind.boolean,
              defaultBool: o.u32(RivePropKey.smBoolValue, 0) != 0,
            ),
          );

        case RiveTypeKey.stateMachineNumber:
          currentSm?.inputs.add(
            IrStateMachineInput(
              name: o.str(RivePropKey.smName) ??
                  o.str(RivePropKey.name) ??
                  'num_${currentSm.inputs.length}',
              kind: StateMachineInputKind.number,
              defaultNumber: o.flt(RivePropKey.smNumberValue, 0.0),
            ),
          );

        case RiveTypeKey.stateMachineTrigger:
          currentSm?.inputs.add(
            IrStateMachineInput(
              name: o.str(RivePropKey.smName) ??
                  o.str(RivePropKey.name) ??
                  'trig_${currentSm.inputs.length}',
              kind: StateMachineInputKind.trigger,
            ),
          );

        case RiveTypeKey.stateMachineLayer:
          currentLayer = IrStateMachineLayer(
            name: o.str(RivePropKey.smName) ?? o.str(RivePropKey.name),
          );
          currentState = null;
          currentTransition = null;
          lastLayerBindableNumPath = null;
          currentSm?.layers.add(currentLayer);

        case RiveTypeKey.entryState:
          currentState = IrState(kind: StateKind.entry, name: 'Entry');
          currentTransition = null;
          currentLayer?.states.add(currentState);

        case RiveTypeKey.exitState:
          currentState = IrState(kind: StateKind.exit, name: 'Exit');
          currentTransition = null;
          currentLayer?.states.add(currentState);

        case RiveTypeKey.anyState:
          currentState = IrState(kind: StateKind.any, name: 'Any');
          currentTransition = null;
          currentLayer?.states.add(currentState);

        case RiveTypeKey.animationState:
          final int localAnimId = o.u32(RivePropKey.stateAnimationId, 0);
          final int resolvedAnimIdx = animBaseIdx + localAnimId;
          final String? animClipName =
              resolvedAnimIdx >= 0 && resolvedAnimIdx < doc.animations.length
                  ? doc.animations[resolvedAnimIdx].name
                  : null;
          currentState = IrState(
            kind: StateKind.animation,
            name: o.str(RivePropKey.name) ?? animClipName,
            animationIndex: resolvedAnimIdx,
            speed: o.flt(292, 1.0),
          );
          currentTransition = null;
          currentLayer?.states.add(currentState);

        case RiveTypeKey.blendState1D:
          currentState = IrState(
            kind: StateKind.blend1D,
            name: o.str(RivePropKey.name) ?? 'Blend1D',
            blendInputIndex: o.u32(RivePropKey.blendInputId, 0),
          );
          currentTransition = null;
          currentLayer?.states.add(currentState);

        case RiveTypeKey.blendState1DViewModel:
          List<int>? vmPath;
          for (final _RivObject db in o.dataBinds) {
            final List<int> p = db.pathIds(588);
            if (p.length >= 2) {
              vmPath = p;
              break;
            }
          }
          vmPath ??= lastLayerBindableNumPath;
          lastLayerBindableNumPath = null;
          currentState = IrState(
            kind: StateKind.blend1D,
            name: o.str(RivePropKey.name) ?? 'Blend1D',
            blendVmPath: vmPath,
          );
          currentTransition = null;
          currentLayer?.states.add(currentState);

        case RiveTypeKey.blendAnimation1D:
          if (currentState != null && currentState.kind == StateKind.blend1D) {
            currentState.blendChildren.add(
              IrBlend1DChild(
                animationIndex: animBaseIdx +
                    o.u32(
                      RivePropKey.blendAnimationId,
                      o.u32(RivePropKey.stateAnimationId, 0),
                    ),
                value: o.flt(RivePropKey.blendChildValue, 0.0),
              ),
            );
            currentState.blendChildren.sort(
              (IrBlend1DChild a, IrBlend1DChild b) =>
                  a.value.compareTo(b.value),
            );
          }

        case RiveTypeKey.blendStateDirect:
          final bool isAdditive =
              (o.u32(RivePropKey.layerStateFlags, 0) & 1) != 0;
          currentState = IrState(
            kind: StateKind.blendDirect,
            name: o.str(RivePropKey.name) ?? 'BlendDirect',
            blendAdditive: isAdditive,
          );
          currentTransition = null;
          currentLayer?.states.add(currentState);

        case RiveTypeKey.blendAnimationDirect:
          if (currentState != null &&
              currentState.kind == StateKind.blendDirect) {
            final int blendSource = o.u32(RivePropKey.blendDirectSource, 0);
            List<int>? mixVmPath;
            if (blendSource == 2) {
              for (final _RivObject db in o.dataBinds) {
                final List<int> p = db.pathIds(588);
                if (p.length >= 2) {
                  mixVmPath = p;
                  break;
                }
              }
            }
            final double encodedVal = (blendSource == 1 || blendSource == 2)
                ? -(o.flt(RivePropKey.blendDirectMixValue, 100.0) + 1.0)
                : o.u32(RivePropKey.blendDirectInputId, 0).toDouble();
            currentState.blendChildren.add(
              IrBlend1DChild(
                animationIndex: animBaseIdx +
                    o.u32(
                      RivePropKey.blendAnimationId,
                      o.u32(RivePropKey.stateAnimationId, 0),
                    ),
                value: encodedVal,
                mixVmPath: mixVmPath,
              ),
            );
          }

        case RiveTypeKey.stateMachineFireEvent:
          if (currentSm != null) {
            final int evObjId = o.u32(
              RivePropKey.stateMachineFireEventId,
              o.u32(389, -1),
            );
            final int occurs = o.u32(RivePropKey.fireActionOccurs, 0);
            final String? evName = compIdx < artboardEventNames.length
                ? artboardEventNames[compIdx][evObjId]
                : null;
            if (evName != null && evName.isNotEmpty) {
              if (currentTransition != null) {
                if (occurs == 1) {
                  currentTransition.endEvents.add(evName);
                } else {
                  currentTransition.startEvents.add(evName);
                }
              } else if (currentState != null) {
                if (occurs == 1) {
                  currentState.exitEvents.add(evName);
                } else {
                  currentState.enterEvents.add(evName);
                }
              }
            }
          }

        case RiveTypeKey.stateTransition:
        case RiveTypeKey.blendStateTransition:
          if (currentLayer != null && currentLayer.states.isNotEmpty) {
            final int flags = o.u32(RivePropKey.transitionFlags, 0);
            // Bit 0 (1): disabled transition — ignore completely.
            if ((flags & 1) != 0) {
              currentTransition = null;
              break;
            }
            final int fromIdx = currentLayer.states.length - 1;
            final IrState fromState = currentLayer.states[fromIdx];
            final int toIdx = o.u32(RivePropKey.transitionStateToId, 0);
            final int durRaw = o.u32(RivePropKey.transitionDuration, 0);
            final int exitRaw = o.u32(RivePropKey.transitionExitTime, 0);
            final bool durationIsPct = (flags & 2) != 0;
            final bool enableExitTime = (flags & 4) != 0;
            final bool exitTimeIsPct = (flags & 8) != 0;
            final bool enableEarlyExit = (flags & 32) != 0;

            double fromAnimDurSec = 0.0;
            int? exitAnimIdx;
            if (fromState.kind == StateKind.animation) {
              exitAnimIdx = fromState.animationIndex;
            } else if ((fromState.kind == StateKind.blendDirect ||
                    fromState.kind == StateKind.blend1D) &&
                fromState.blendChildren.isNotEmpty) {
              // Rive `BlendStateTransition.exitBlendAnimationId` (`171`)
              // identifies which child `BlendAnimation` drives `exitTime`.
              final int exitObjId = o.u32(RivePropKey.exitBlendAnimationId, -1);
              if (exitObjId >= 0 && exitObjId < abObjs.length) {
                final int localA = abObjs[exitObjId].u32(
                  RivePropKey.blendAnimationId,
                  abObjs[exitObjId].u32(RivePropKey.stateAnimationId, -1),
                );
                if (localA >= 0 &&
                    animBaseIdx + localA < doc.animations.length) {
                  exitAnimIdx = animBaseIdx + localA;
                }
              }
              exitAnimIdx ??= fromState.blendChildren.last.animationIndex;
              if (enableExitTime && fromState.animationIndex == null) {
                // Store exit-time animation index on the blend state in place
                // so `blendVmPath`, `blendAdditive`, and fire events are preserved.
                fromState.animationIndex = exitAnimIdx;
              }
            }
            if (exitAnimIdx != null &&
                exitAnimIdx >= 0 &&
                exitAnimIdx < doc.animations.length) {
              final IrAnimation a = doc.animations[exitAnimIdx];
              if (a.fps > 1e-4) {
                fromAnimDurSec = math.max(0.0, a.outPoint - a.inPoint) / a.fps;
              }
            }
            final double durSec = fromState.kind == StateKind.entry
                ? 0.0
                : (durationIsPct
                    ? (durRaw / 100.0) * fromAnimDurSec
                    : durRaw / 1000.0);
            final double exitNorm = !enableExitTime
                ? 0.0
                : (exitTimeIsPct
                    ? exitRaw / 100.0
                    : (fromAnimDurSec > 1e-6
                        ? (exitRaw / 1000.0) / fromAnimDurSec
                        : 0.0));
            final int trInterpType =
                o.u32(RivePropKey.transitionInterpolationType, 1);
            final int trInterpId =
                o.u32(RivePropKey.transitionInterpolatorId, -1);
            final bool trIsElastic = trInterpType == 4 &&
                trInterpId >= 0 &&
                trInterpId < abObjs.length &&
                abObjs[trInterpId].typeKey == RiveTypeKey.elasticInterpolator;
            bool trHasCubic = false;
            double ex1, ey1, ex2, ey2;
            if (trIsElastic) {
              final _RivObject el = abObjs[trInterpId];
              ex1 = el.u32(RivePropKey.elasticEasingValue, 1).toDouble();
              ey1 = el.flt(RivePropKey.elasticAmplitude, 1.0);
              ex2 = el.flt(RivePropKey.elasticPeriod, 1.0);
              ey2 = 0.0;
            } else {
              final (
                InterpolationMode trInterpMode,
                double cx1,
                double cy1,
                double cx2,
                double cy2,
              ) = _resolveRiveInterp(trInterpType, trInterpId, abObjs);
              trHasCubic = trInterpMode == InterpolationMode.cubicBezier;
              ex1 = cx1;
              ey1 = cy1;
              ex2 = cx2;
              ey2 = cy2;
            }
            currentTransition = IrStateTransition(
              fromStateIndex: fromIdx,
              toStateIndex: toIdx,
              durationSeconds: durSec,
              hasExitTime: enableExitTime,
              exitTimeNormalized: exitNorm,
              hasCubicEasing: trHasCubic,
              hasElasticEasing: trIsElastic,
              enableEarlyExit: enableEarlyExit,
              easingX1: ex1,
              easingY1: ey1,
              easingX2: ex2,
              easingY2: ey2,
            );
            currentLayer.transitions.add(currentTransition);
          }

        case RiveTypeKey.transitionCondition:
        case RiveTypeKey.transitionTriggerCondition:
        case RiveTypeKey.transitionValueCondition:
        case RiveTypeKey.transitionBoolCondition:
        case RiveTypeKey.transitionNumberCondition:
          if (currentTransition != null) {
            final int inputId = o.u32(RivePropKey.conditionInputId, 0);
            final int opRaw = o.u32(RivePropKey.conditionOp, 0);
            // Rive TransitionConditionOp enum ordering:
            // 0=equal, 1=notEqual, 2=lessThanOrEqual, 3=greaterThanOrEqual,
            // 4=lessThan, 5=greaterThan.
            final ConditionOp op = switch (opRaw) {
              0 => ConditionOp.equal,
              1 => ConditionOp.notEqual,
              2 => ConditionOp.lessThanOrEqual,
              3 => ConditionOp.greaterThanOrEqual,
              4 => ConditionOp.lessThan,
              5 => ConditionOp.greaterThan,
              _ => ConditionOp.equal,
            };
            if (o.typeKey == RiveTypeKey.transitionBoolCondition) {
              // Rive TransitionBoolCondition has no separate value field:
              // op==equal checks `input == true`; op==notEqual checks `input == false`.
              currentTransition.conditions.add(
                IrTransitionCondition(
                  inputIndex: inputId,
                  op: op,
                  boolValue: true,
                ),
              );
            } else {
              final double val = o.flt(RivePropKey.conditionValue, 0.0);
              currentTransition.conditions.add(
                IrTransitionCondition(
                  inputIndex: inputId,
                  op: op,
                  boolValue: val != 0.0,
                  numberValue: val,
                ),
              );
            }
          }

        case RiveTypeKey.viewModelTransitionCondition:
          if (currentSm != null &&
              currentLayer != null &&
              currentTransition != null) {
            final int smIdx = doc.stateMachines.length - 1;
            final int layerIdx = currentSm.layers.length - 1;
            final int trIdx = currentLayer.transitions.length - 1;
            final int opRaw = o.u32(650, 0);
            final ConditionOp mappedOp = switch (opRaw) {
              0 => ConditionOp.equal,
              1 => ConditionOp.notEqual,
              2 => ConditionOp.lessThanOrEqual,
              3 => ConditionOp.greaterThanOrEqual,
              4 => ConditionOp.lessThan,
              5 => ConditionOp.greaterThan,
              _ => ConditionOp.equal,
            };

            // Inspect comparator objects immediately following `tk=482`
            bool decodedVmCond = false;
            List<int>? lhsPath;
            int lhsTk = -1;
            List<int>? rhsPath;
            int? rhsEnumVal;
            double? rhsNumVal;
            bool? rhsBoolVal;
            String? rhsStrVal;
            int? rhsColorVal;
            bool rhsIsListIdx = false;

            for (int k = i + 1; k < abObjs.length; k++) {
              final _RivObject co = abObjs[k];
              final int ctk = co.typeKey;
              if (ctk == RiveTypeKey.viewModelTransitionCondition ||
                  ctk == RiveTypeKey.stateTransition ||
                  ctk == RiveTypeKey.blendStateTransition ||
                  ctk == RiveTypeKey.stateMachineLayer ||
                  ctk == RiveTypeKey.stateMachineListener ||
                  ctk == RiveTypeKey.animationState ||
                  ctk == RiveTypeKey.entryState ||
                  ctk == RiveTypeKey.exitState ||
                  ctk == RiveTypeKey.anyState ||
                  ctk == RiveTypeKey.blendState1D ||
                  ctk == RiveTypeKey.blendState1DViewModel ||
                  ctk == RiveTypeKey.blendStateDirect ||
                  ctk == RiveTypeKey.stateMachine ||
                  ctk == RiveTypeKey.linearAnimation) {
                break;
              }
              if (ctk == 471 ||
                  ctk == 472 ||
                  ctk == 473 ||
                  ctk == 474 ||
                  ctk == 475 ||
                  ctk == 479 ||
                  ctk == 503) {
                List<int> foundPath = const <int>[];
                for (final _RivObject db in co.dataBinds) {
                  final List<int> p = db.pathIds(588);
                  if (p.length >= 2) {
                    foundPath = p;
                    break;
                  }
                }
                if (lhsPath == null) {
                  lhsPath = foundPath;
                  if (ctk == 479 && _isValidVmPath(doc, foundPath)) {
                    final IrViewModelProperty? prop =
                        _resolveLeafVmProperty(doc, foundPath);
                    lhsTk = switch (prop?.kind) {
                      ViewModelPropertyKind.string => 471,
                      ViewModelPropertyKind.boolean => 472,
                      ViewModelPropertyKind.number => 473,
                      ViewModelPropertyKind.enumVal => 474,
                      ViewModelPropertyKind.color => 475,
                      ViewModelPropertyKind.trigger => 503,
                      _ => ctk,
                    };
                  } else {
                    lhsTk = ctk;
                  }
                } else if (foundPath.length >= 2) {
                  final IrViewModelProperty? rhsProp =
                      _resolveLeafVmProperty(doc, foundPath);
                  if (rhsProp != null &&
                      rhsProp.kind == ViewModelPropertyKind.list) {
                    rhsIsListIdx = true;
                  } else if (!_isValidVmPath(doc, foundPath)) {
                    // Unresolved / deleted ViewModel property reference
                    // evaluates to `0.0` in Canonical `rive_native`.
                    if (lhsTk == 473) {
                      rhsNumVal = 0.0;
                    }
                  } else {
                    // Live `A op B` comparison against a second VM property!
                    rhsPath = foundPath;
                  }
                }
              } else if (ctk == 485) {
                rhsEnumVal = co.u32(653, 0);
              } else if (ctk == 481) {
                rhsBoolVal = co.u32(647, 0) != 0;
              } else if (ctk == 484 || ctk == 486) {
                rhsNumVal = co.flt(652, 0.0);
              } else if (ctk == 487 || ctk == 483) {
                rhsStrVal = co.str(654) ?? co.str(635) ?? '';
              } else if (ctk == 488) {
                rhsColorVal = co.u32(651, 0);
              }
            }

            if (lhsPath != null &&
                _isValidVmPath(doc, lhsPath) &&
                doc.viewModels.isNotEmpty) {
              if (lhsTk == 474 && (rhsEnumVal != null || rhsPath != null)) {
                doc.vmTransitionConditions.add(
                  IrVmTransitionCondition(
                    stateMachineIndex: smIdx,
                    layerIndex: layerIdx,
                    transitionIndex: trIdx,
                    sourcePath: lhsPath,
                    kind: VmConditionKind.enumCompare,
                    op: mappedOp,
                    compareInt: rhsEnumVal ?? 0,
                    rhsSourcePath: rhsPath,
                  ),
                );
                decodedVmCond = true;
              } else if (lhsTk == 472 &&
                  (rhsBoolVal != null || rhsPath != null)) {
                doc.vmTransitionConditions.add(
                  IrVmTransitionCondition(
                    stateMachineIndex: smIdx,
                    layerIndex: layerIdx,
                    transitionIndex: trIdx,
                    sourcePath: lhsPath,
                    kind: VmConditionKind.boolCompare,
                    op: mappedOp,
                    compareInt: (rhsBoolVal ?? false) ? 1 : 0,
                    rhsSourcePath: rhsPath,
                  ),
                );
                decodedVmCond = true;
              } else if (lhsTk == 471 &&
                  (rhsStrVal != null || rhsPath != null)) {
                doc.vmTransitionConditions.add(
                  IrVmTransitionCondition(
                    stateMachineIndex: smIdx,
                    layerIndex: layerIdx,
                    transitionIndex: trIdx,
                    sourcePath: lhsPath,
                    kind: VmConditionKind.stringCompare,
                    op: mappedOp,
                    compareString: rhsStrVal,
                    rhsSourcePath: rhsPath,
                  ),
                );
                decodedVmCond = true;
              } else if (lhsTk == 475 &&
                  (rhsColorVal != null || rhsPath != null)) {
                doc.vmTransitionConditions.add(
                  IrVmTransitionCondition(
                    stateMachineIndex: smIdx,
                    layerIndex: layerIdx,
                    transitionIndex: trIdx,
                    sourcePath: lhsPath,
                    kind: VmConditionKind.colorCompare,
                    op: mappedOp,
                    compareInt: rhsColorVal ?? 0,
                    rhsSourcePath: rhsPath,
                  ),
                );
                decodedVmCond = true;
              } else if (lhsTk == 503) {
                doc.vmTransitionConditions.add(
                  IrVmTransitionCondition(
                    stateMachineIndex: smIdx,
                    layerIndex: layerIdx,
                    transitionIndex: trIdx,
                    sourcePath: lhsPath,
                    kind: VmConditionKind.triggerFired,
                    op: ConditionOp.equal,
                  ),
                );
                decodedVmCond = true;
              } else if (lhsTk == 473) {
                if (rhsPath != null) {
                  doc.vmTransitionConditions.add(
                    IrVmTransitionCondition(
                      stateMachineIndex: smIdx,
                      layerIndex: layerIdx,
                      transitionIndex: trIdx,
                      sourcePath: lhsPath,
                      kind: VmConditionKind.numberCompare,
                      op: mappedOp,
                      rhsSourcePath: rhsPath,
                    ),
                  );
                  decodedVmCond = true;
                } else if (rhsIsListIdx) {
                  doc.vmTransitionConditions.add(
                    IrVmTransitionCondition(
                      stateMachineIndex: smIdx,
                      layerIndex: layerIdx,
                      transitionIndex: trIdx,
                      sourcePath: lhsPath,
                      kind: VmConditionKind.numberCompare,
                      op: mappedOp,
                      compareToListIndex: true,
                    ),
                  );
                  decodedVmCond = true;
                } else if (rhsNumVal != null) {
                  doc.vmTransitionConditions.add(
                    IrVmTransitionCondition(
                      stateMachineIndex: smIdx,
                      layerIndex: layerIdx,
                      transitionIndex: trIdx,
                      sourcePath: lhsPath,
                      kind: VmConditionKind.numberCompare,
                      op: mappedOp,
                      compareValue: rhsNumVal,
                    ),
                  );
                  decodedVmCond = true;
                } else {
                  doc.vmTransitionConditions.add(
                    IrVmTransitionCondition(
                      stateMachineIndex: smIdx,
                      layerIndex: layerIdx,
                      transitionIndex: trIdx,
                      sourcePath: lhsPath,
                      kind: VmConditionKind.numberChanged,
                      op: mappedOp,
                    ),
                  );
                  decodedVmCond = true;
                }
              }
            }

            if (!decodedVmCond) {
              vmGatedTransitions
                  .add((currentSm, currentLayer, currentTransition));
            }
          }

        case RiveTypeKey.stateMachineListener:
          currentLayer = null;
          currentState = null;
          currentTransition = null;
          currentListenerListenEventName = null;
          if (currentSm != null) {
            final int targetObj = o.u32(RivePropKey.listenerTargetId, 0);
            final List<int>? rawNids = nodeIdsByObjIdx[targetObj];
            final List<IrNode> compNodes = doc.compositions[compIdx].nodes;
            bool isMatteSubtree(int nid) {
              int cur = nid;
              int guard = 0;
              while (cur >= 0 && cur < compNodes.length && guard++ < 64) {
                if (compNodes[cur].isMatteSource) return true;
                cur = compNodes[cur].parentId;
              }
              return false;
            }

            final List<int> nids = rawNids == null
                ? const <int>[]
                : rawNids.where((int id) => !isMatteSubtree(id)).toList();
            final List<int> resolvedNids = nids.isNotEmpty
                ? nids
                : (targetObj == 0 ? const <int>[0] : const <int>[]);
            final int lType = o.u32(RivePropKey.listenerTypeValue, 0);
            // `lType == 5` is ALWAYS a Rive Event Listener — never let an
            // unconfigured event listener (missing `listenerEventId` or empty
            // event name) fall through as a real `pointerUp` listener on root 0!
            final bool isEventL = lType == 5;
            currentListenerIsEventListener = isEventL;
            currentListenerEventObjId =
                (isEventL && o.props.containsKey(RivePropKey.listenerEventId))
                    ? o.u32(RivePropKey.listenerEventId, -1)
                    : -1;
            if (isEventL && currentListenerEventObjId >= 0) {
              String? resolvedEvName;
              if (targetObj == 0) {
                if (compIdx < artboardEventNames.length) {
                  resolvedEvName =
                      artboardEventNames[compIdx][currentListenerEventObjId];
                }
              } else if (targetObj > 0 &&
                  targetObj < sceneEnd &&
                  (abObjs[targetObj].typeKey == RiveTypeKey.nestedArtboard ||
                      abObjs[targetObj].typeKey ==
                          RiveTypeKey.nestedArtboardLeaf ||
                      abObjs[targetObj].typeKey ==
                          RiveTypeKey.nestedArtboardLayout)) {
                final int targetAb =
                    abObjs[targetObj].u32(RivePropKey.nestedArtboardId, 0);
                if (targetAb >= 0 && targetAb < artboardEventNames.length) {
                  resolvedEvName =
                      artboardEventNames[targetAb][currentListenerEventObjId];
                }
              }
              if (resolvedEvName != null && resolvedEvName.isNotEmpty) {
                currentListenerListenEventName = resolvedEvName;
              }
            }
            currentListenerTargetNodeIds = resolvedNids;
            currentListenerEvent = switch (lType) {
              0 => PointerListenerEvent.pointerEnter,
              1 => PointerListenerEvent.pointerExit,
              2 => PointerListenerEvent.pointerDown,
              3 => PointerListenerEvent.pointerUp,
              4 => PointerListenerEvent.pointerMove,
              5 => PointerListenerEvent.pointerUp,
              6 => PointerListenerEvent.click,
              _ => null,
            };
          }

        case RiveTypeKey.listenerAlignTarget:
          if (currentSm != null &&
              !currentListenerIsEventListener &&
              currentListenerTargetNodeIds.isNotEmpty &&
              currentListenerEvent != null) {
            final int alignObj = o.u32(240, -1);
            final List<int>? aNids = nodeIdsByObjIdx[alignObj];
            if (aNids != null && aNids.isNotEmpty) {
              for (final int tgtNid in currentListenerTargetNodeIds) {
                currentSm.listeners.add(
                  IrStateMachineListener(
                    targetNodeId: tgtNid,
                    event: currentListenerEvent,
                    inputIndex: kNoResourceId,
                    alignTargetNodeId: aNids.first,
                  ),
                );
              }
            }
          }

        case RiveTypeKey.listenerFireEvent:
          if (currentSm != null &&
              (!currentListenerIsEventListener ||
                  currentListenerListenEventName != null) &&
              currentListenerTargetNodeIds.isNotEmpty &&
              currentListenerEvent != null) {
            final int evObjId = o.u32(389, -1);
            final String? evName = compIdx < artboardEventNames.length
                ? artboardEventNames[compIdx][evObjId]
                : null;
            if (evName != null) {
              for (final int tgtNid in currentListenerTargetNodeIds) {
                currentSm.listeners.add(
                  IrStateMachineListener(
                    targetNodeId: tgtNid,
                    event: currentListenerEvent,
                    inputIndex: kNoResourceId,
                    fireEventName: evName,
                    listenEventName: currentListenerListenEventName,
                  ),
                );
              }
            }
          }

        case RiveTypeKey.listenerTriggerChange:
          if (currentSm != null &&
              (!currentListenerIsEventListener ||
                  currentListenerListenEventName != null) &&
              currentListenerTargetNodeIds.isNotEmpty &&
              currentListenerEvent != null) {
            final int nestedInpObj = o.u32(400, -1);
            if (nestedInpObj >= 0 &&
                nestedInputByObjIdx.containsKey(nestedInpObj)) {
              final (int precompNid, int nestedInpIdx, _) =
                  nestedInputByObjIdx[nestedInpObj]!;
              for (final int tgtNid in currentListenerTargetNodeIds) {
                currentSm.listeners.add(
                  IrStateMachineListener(
                    targetNodeId: tgtNid,
                    event: currentListenerEvent,
                    inputIndex: nestedInpIdx,
                    nestedPrecompNodeId: precompNid,
                    listenEventName: currentListenerListenEventName,
                  ),
                );
              }
            } else {
              final int inpId = o.u32(RivePropKey.listenerInputId, 0);
              if (inpId >= 0 && inpId < currentSm.inputs.length) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  currentSm.listeners.add(
                    IrStateMachineListener(
                      targetNodeId: tgtNid,
                      event: currentListenerEvent,
                      inputIndex: inpId,
                      listenEventName: currentListenerListenEventName,
                    ),
                  );
                }
              }
            }
          }

        case RiveTypeKey.listenerBoolChange:
          if (currentSm != null &&
              (!currentListenerIsEventListener ||
                  currentListenerListenEventName != null) &&
              currentListenerTargetNodeIds.isNotEmpty &&
              currentListenerEvent != null) {
            final int valRaw = o.u32(RivePropKey.listenerBoolValue, 1);
            final int nestedInpObj = o.u32(400, -1);
            if (nestedInpObj >= 0 &&
                nestedInputByObjIdx.containsKey(nestedInpObj)) {
              final (int precompNid, int nestedInpIdx, _) =
                  nestedInputByObjIdx[nestedInpObj]!;
              for (final int tgtNid in currentListenerTargetNodeIds) {
                currentSm.listeners.add(
                  IrStateMachineListener(
                    targetNodeId: tgtNid,
                    event: currentListenerEvent,
                    inputIndex: nestedInpIdx,
                    boolValue: valRaw == 1,
                    toggleBool: valRaw == 2,
                    nestedPrecompNodeId: precompNid,
                    listenEventName: currentListenerListenEventName,
                  ),
                );
              }
            } else {
              final int inpId = o.u32(RivePropKey.listenerInputId, 0);
              if (inpId >= 0 && inpId < currentSm.inputs.length) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  currentSm.listeners.add(
                    IrStateMachineListener(
                      targetNodeId: tgtNid,
                      event: currentListenerEvent,
                      inputIndex: inpId,
                      boolValue: valRaw == 1,
                      toggleBool: valRaw == 2,
                      listenEventName: currentListenerListenEventName,
                    ),
                  );
                }
              }
            }
          }

        case RiveTypeKey.listenerNumberChange:
          if (currentSm != null &&
              (!currentListenerIsEventListener ||
                  currentListenerListenEventName != null) &&
              currentListenerTargetNodeIds.isNotEmpty &&
              currentListenerEvent != null) {
            final double numVal = o.flt(RivePropKey.listenerNumberValue, 0.0);
            final int nestedInpObj = o.u32(400, -1);
            if (nestedInpObj >= 0 &&
                nestedInputByObjIdx.containsKey(nestedInpObj)) {
              final (int precompNid, int nestedInpIdx, _) =
                  nestedInputByObjIdx[nestedInpObj]!;
              for (final int tgtNid in currentListenerTargetNodeIds) {
                currentSm.listeners.add(
                  IrStateMachineListener(
                    targetNodeId: tgtNid,
                    event: currentListenerEvent,
                    inputIndex: nestedInpIdx,
                    numberValue: numVal,
                    nestedPrecompNodeId: precompNid,
                    listenEventName: currentListenerListenEventName,
                  ),
                );
              }
            } else {
              final int inpId = o.u32(RivePropKey.listenerInputId, 0);
              if (inpId >= 0 && inpId < currentSm.inputs.length) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  currentSm.listeners.add(
                    IrStateMachineListener(
                      targetNodeId: tgtNid,
                      event: currentListenerEvent,
                      inputIndex: inpId,
                      numberValue: numVal,
                      listenEventName: currentListenerListenEventName,
                    ),
                  );
                }
              }
            }
          }

        case RiveTypeKey.listenerVmStringChange:
          if (currentSm != null &&
              currentLayer == null &&
              doc.viewModels.isNotEmpty) {
            final String val = o.str(635) ?? '';
            List<int>? destPath;
            List<int>? copySrcPath;
            for (final _RivObject db in o.dataBinds) {
              final List<int> p = db.pathIds(588);
              if (!_isValidVmPath(doc, p)) continue;
              if ((db.u32(587, 0) & 1) != 0) {
                destPath = p;
              } else {
                copySrcPath = p;
              }
            }
            if (destPath != null) {
              final VmActionOp actOp = copySrcPath != null
                  ? VmActionOp.copyProperty
                  : VmActionOp.setString;
              if (currentListenerIsEventListener) {
                if (currentListenerListenEventName != null &&
                    currentListenerTargetNodeIds.isNotEmpty) {
                  for (final int tgtNid in currentListenerTargetNodeIds) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.nestedEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: copySrcPath,
                        stateMachineIndex: doc.stateMachines.length - 1,
                        targetNodeId: tgtNid,
                        eventName: currentListenerListenEventName,
                        stringValue: val,
                      ),
                    );
                  }
                } else {
                  for (final (int animIdx, double evF)
                      in eventFramesByEventObj[currentListenerEventObjId] ??
                          const <(int, double)>[]) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.animationEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: copySrcPath,
                        animationIndex: animIdx,
                        eventFrame: evF,
                        stringValue: val,
                      ),
                    );
                  }
                }
              } else if (currentListenerTargetNodeIds.isNotEmpty &&
                  currentListenerEvent != null) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  doc.vmListenerActions.add(
                    IrVmListenerAction(
                      triggerKind: VmActionTriggerKind.pointer,
                      op: actOp,
                      targetPath: destPath,
                      valuePath: copySrcPath,
                      stateMachineIndex: doc.stateMachines.length - 1,
                      targetNodeId: tgtNid,
                      pointerEvent: currentListenerEvent,
                      stringValue: val,
                    ),
                  );
                }
              }
            }
          }

        case RiveTypeKey.listenerVmBoolChange:
          if (currentSm != null &&
              currentLayer == null &&
              doc.viewModels.isNotEmpty) {
            List<int>? destPath;
            List<int>? copySrcPath;
            bool isToggle = false;
            for (final _RivObject db in o.dataBinds) {
              final int flags = db.u32(587, 0);
              final List<int> p = db.pathIds(588);
              if (!_isValidVmPath(doc, p)) continue;
              final int cid = db.u32(660, -1);
              final bool hasNegate = cid >= 0 &&
                  cid < converters.length &&
                  converters[cid].typeKey == 535;
              if ((flags & 1) != 0) {
                destPath = p;
                if (hasNegate) isToggle = true;
              } else {
                if (hasNegate) {
                  isToggle = true;
                } else {
                  copySrcPath = p;
                }
              }
            }
            if (destPath != null) {
              final VmActionOp actOp = isToggle
                  ? VmActionOp.toggleBool
                  : (copySrcPath != null
                      ? VmActionOp.copyProperty
                      : VmActionOp.setBool);
              final int litBool = o.u32(634, 0) != 0 ? 1 : 0;
              if (currentListenerIsEventListener) {
                if (currentListenerListenEventName != null &&
                    currentListenerTargetNodeIds.isNotEmpty) {
                  for (final int tgtNid in currentListenerTargetNodeIds) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.nestedEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: isToggle ? null : copySrcPath,
                        stateMachineIndex: doc.stateMachines.length - 1,
                        targetNodeId: tgtNid,
                        eventName: currentListenerListenEventName,
                        intValue: litBool,
                      ),
                    );
                  }
                } else {
                  for (final (int animIdx, double evF)
                      in eventFramesByEventObj[currentListenerEventObjId] ??
                          const <(int, double)>[]) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.animationEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: isToggle ? null : copySrcPath,
                        animationIndex: animIdx,
                        eventFrame: evF,
                        intValue: litBool,
                      ),
                    );
                  }
                }
              } else if (currentListenerTargetNodeIds.isNotEmpty &&
                  currentListenerEvent != null) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  doc.vmListenerActions.add(
                    IrVmListenerAction(
                      triggerKind: VmActionTriggerKind.pointer,
                      op: actOp,
                      targetPath: destPath,
                      valuePath: isToggle ? null : copySrcPath,
                      stateMachineIndex: doc.stateMachines.length - 1,
                      targetNodeId: tgtNid,
                      pointerEvent: currentListenerEvent,
                      intValue: litBool,
                    ),
                  );
                }
              }
            }
          }

        case RiveTypeKey.listenerVmNumberChange:
          if (currentSm != null && currentLayer != null) {
            for (final _RivObject db in o.dataBinds) {
              final List<int> p = db.pathIds(588);
              if (_isValidVmPath(doc, p)) {
                lastLayerBindableNumPath = p;
                break;
              }
            }
          }
          if (currentSm != null &&
              currentLayer == null &&
              doc.viewModels.isNotEmpty) {
            List<int>? destPath;
            List<int>? operandPath;
            VmActionOp actOp = VmActionOp.setNumber;
            double litNum = o.flt(636, 0.0);
            for (final _RivObject db in o.dataBinds) {
              final int flags = db.u32(587, 0);
              final List<int> p = db.pathIds(588);
              if (!_isValidVmPath(doc, p)) continue;
              if ((flags & 1) != 0) {
                destPath = p;
              } else {
                final int cid = db.u32(660, -1);
                if (cid >= 0 && cid < converters.length) {
                  final _RiveConverterInfo c = converters[cid];
                  if (c.typeKey == 500 ||
                      c.typeKey == 514 ||
                      c.typeKey == 515) {
                    final int opType = c.opType ?? (c.typeKey == 500 ? 0 : 2);
                    actOp = switch (opType) {
                      1 => VmActionOp.subNumberFromPath,
                      2 => VmActionOp.mulNumberFromPath,
                      _ => VmActionOp.addNumberFromPath,
                    };
                    if (c.valuePath != null &&
                        _isValidVmPath(doc, c.valuePath!)) {
                      operandPath = c.valuePath;
                    } else {
                      litNum = c.scaleParam;
                    }
                  } else if (c.typeKey == 536) {
                    actOp = switch (c.formulaOp) {
                      1 => VmActionOp.subNumberFromPath,
                      2 => VmActionOp.mulNumberFromPath,
                      _ => VmActionOp.addNumberFromPath,
                    };
                    if (c.valuePath != null &&
                        _isValidVmPath(doc, c.valuePath!)) {
                      operandPath = c.valuePath;
                    } else if (c.formulaConst != null) {
                      litNum = c.formulaConst!;
                    }
                  } else {
                    actOp = VmActionOp.copyProperty;
                    operandPath = p;
                  }
                } else {
                  actOp = VmActionOp.copyProperty;
                  operandPath = p;
                }
              }
            }
            if (destPath != null) {
              if (currentListenerIsEventListener) {
                if (currentListenerListenEventName != null &&
                    currentListenerTargetNodeIds.isNotEmpty) {
                  for (final int tgtNid in currentListenerTargetNodeIds) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.nestedEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: operandPath,
                        stateMachineIndex: doc.stateMachines.length - 1,
                        targetNodeId: tgtNid,
                        eventName: currentListenerListenEventName,
                        numberValue: litNum,
                      ),
                    );
                  }
                } else {
                  for (final (int animIdx, double evF)
                      in eventFramesByEventObj[currentListenerEventObjId] ??
                          const <(int, double)>[]) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.animationEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: operandPath,
                        animationIndex: animIdx,
                        eventFrame: evF,
                        numberValue: litNum,
                      ),
                    );
                  }
                }
              } else if (currentListenerTargetNodeIds.isNotEmpty &&
                  currentListenerEvent != null) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  doc.vmListenerActions.add(
                    IrVmListenerAction(
                      triggerKind: VmActionTriggerKind.pointer,
                      op: actOp,
                      targetPath: destPath,
                      valuePath: operandPath,
                      stateMachineIndex: doc.stateMachines.length - 1,
                      targetNodeId: tgtNid,
                      pointerEvent: currentListenerEvent,
                      numberValue: litNum,
                    ),
                  );
                }
              }
            }
          }

        case RiveTypeKey.listenerVmEnumChange:
          if (currentSm != null &&
              currentLayer == null &&
              doc.viewModels.isNotEmpty) {
            List<int>? destPath;
            List<int>? copySrcPath;
            for (final _RivObject db in o.dataBinds) {
              final List<int> p = db.pathIds(588);
              if (!_isValidVmPath(doc, p)) continue;
              if ((db.u32(587, 0) & 1) != 0) {
                destPath = p;
              } else {
                copySrcPath = p;
              }
            }
            if (destPath != null) {
              final VmActionOp actOp = copySrcPath != null
                  ? VmActionOp.copyProperty
                  : VmActionOp.setEnum;
              final int litEnum = o.u32(637, 0);
              if (currentListenerIsEventListener) {
                if (currentListenerListenEventName != null &&
                    currentListenerTargetNodeIds.isNotEmpty) {
                  for (final int tgtNid in currentListenerTargetNodeIds) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.nestedEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: copySrcPath,
                        stateMachineIndex: doc.stateMachines.length - 1,
                        targetNodeId: tgtNid,
                        eventName: currentListenerListenEventName,
                        intValue: litEnum,
                      ),
                    );
                  }
                } else {
                  for (final (int animIdx, double evF)
                      in eventFramesByEventObj[currentListenerEventObjId] ??
                          const <(int, double)>[]) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.animationEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: copySrcPath,
                        animationIndex: animIdx,
                        eventFrame: evF,
                        intValue: litEnum,
                      ),
                    );
                  }
                }
              } else if (currentListenerTargetNodeIds.isNotEmpty &&
                  currentListenerEvent != null) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  doc.vmListenerActions.add(
                    IrVmListenerAction(
                      triggerKind: VmActionTriggerKind.pointer,
                      op: actOp,
                      targetPath: destPath,
                      valuePath: copySrcPath,
                      stateMachineIndex: doc.stateMachines.length - 1,
                      targetNodeId: tgtNid,
                      pointerEvent: currentListenerEvent,
                      intValue: litEnum,
                    ),
                  );
                }
              }
            }
          }

        case RiveTypeKey.listenerVmColorChange:
          if (currentSm != null &&
              currentLayer == null &&
              doc.viewModels.isNotEmpty) {
            List<int>? destPath;
            List<int>? copySrcPath;
            for (final _RivObject db in o.dataBinds) {
              final List<int> p = db.pathIds(588);
              if (!_isValidVmPath(doc, p)) continue;
              if ((db.u32(587, 0) & 1) != 0) {
                destPath = p;
              } else {
                copySrcPath = p;
              }
            }
            if (destPath != null) {
              final VmActionOp actOp = copySrcPath != null
                  ? VmActionOp.copyProperty
                  : VmActionOp.setColor;
              final int litColor = o.u32(638, 0);
              if (currentListenerIsEventListener) {
                if (currentListenerListenEventName != null &&
                    currentListenerTargetNodeIds.isNotEmpty) {
                  for (final int tgtNid in currentListenerTargetNodeIds) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.nestedEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: copySrcPath,
                        stateMachineIndex: doc.stateMachines.length - 1,
                        targetNodeId: tgtNid,
                        eventName: currentListenerListenEventName,
                        intValue: litColor,
                      ),
                    );
                  }
                } else {
                  for (final (int animIdx, double evF)
                      in eventFramesByEventObj[currentListenerEventObjId] ??
                          const <(int, double)>[]) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.animationEvent,
                        op: actOp,
                        targetPath: destPath,
                        valuePath: copySrcPath,
                        animationIndex: animIdx,
                        eventFrame: evF,
                        intValue: litColor,
                      ),
                    );
                  }
                }
              } else if (currentListenerTargetNodeIds.isNotEmpty &&
                  currentListenerEvent != null) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  doc.vmListenerActions.add(
                    IrVmListenerAction(
                      triggerKind: VmActionTriggerKind.pointer,
                      op: actOp,
                      targetPath: destPath,
                      valuePath: copySrcPath,
                      stateMachineIndex: doc.stateMachines.length - 1,
                      targetNodeId: tgtNid,
                      pointerEvent: currentListenerEvent,
                      intValue: litColor,
                    ),
                  );
                }
              }
            }
          }

        case RiveTypeKey.listenerVmTriggerChange:
          if (currentSm != null &&
              currentLayer == null &&
              doc.viewModels.isNotEmpty) {
            List<int>? destPath;
            for (final _RivObject db in o.dataBinds) {
              final List<int> p = db.pathIds(588);
              if (!_isValidVmPath(doc, p)) continue;
              if ((db.u32(587, 0) & 1) != 0) {
                destPath = p;
                break;
              }
              destPath ??= p;
            }
            if (destPath != null) {
              if (currentListenerIsEventListener) {
                if (currentListenerListenEventName != null &&
                    currentListenerTargetNodeIds.isNotEmpty) {
                  for (final int tgtNid in currentListenerTargetNodeIds) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.nestedEvent,
                        op: VmActionOp.fireTrigger,
                        targetPath: destPath,
                        stateMachineIndex: doc.stateMachines.length - 1,
                        targetNodeId: tgtNid,
                        eventName: currentListenerListenEventName,
                      ),
                    );
                  }
                } else {
                  for (final (int animIdx, double evF)
                      in eventFramesByEventObj[currentListenerEventObjId] ??
                          const <(int, double)>[]) {
                    doc.vmListenerActions.add(
                      IrVmListenerAction(
                        triggerKind: VmActionTriggerKind.animationEvent,
                        op: VmActionOp.fireTrigger,
                        targetPath: destPath,
                        animationIndex: animIdx,
                        eventFrame: evF,
                      ),
                    );
                  }
                }
              } else if (currentListenerTargetNodeIds.isNotEmpty &&
                  currentListenerEvent != null) {
                for (final int tgtNid in currentListenerTargetNodeIds) {
                  doc.vmListenerActions.add(
                    IrVmListenerAction(
                      triggerKind: VmActionTriggerKind.pointer,
                      op: VmActionOp.fireTrigger,
                      targetPath: destPath,
                      stateMachineIndex: doc.stateMachines.length - 1,
                      targetNodeId: tgtNid,
                      pointerEvent: currentListenerEvent,
                    ),
                  );
                }
              }
            }
          }
      }
    }
    flushTrack();
    flushAnimationExtras();

    // Bake rest-pose constraints & skins even when an artboard defines no
    // LinearAnimation timelines so static constrained nodes receive their
    // solved rest transform.
    if (doc.animations.length == animBaseIdx &&
        (skinByPathObj.isNotEmpty || constraintsByOwnerObj.isNotEmpty)) {
      _bakeSkeletalRigAndConstraints(
        abObjs: abObjs,
        sceneEnd: sceneEnd,
        compIdx: compIdx,
        doc: doc,
        anim: IrAnimation(
          fps: 60.0,
          inPoint: 0.0,
          outPoint: 0.0,
          compositionIndex: compIdx,
        ),
        isPrimaryAnim: true,
        nodeIdsByObjIdx: nodeIdsByObjIdx,
        geomIdByObjIdx: geomIdByObjIdx,
        vertexAnimByPathObj: vertexAnimByPathObj,
        pendingVertexTracks: pendingVertexTracks,
        skinByPathObj: skinByPathObj,
        tendonsBySkinObj: tendonsBySkinObj,
        weightByVertexObj: weightByVertexObj,
        constraintsByOwnerObj: constraintsByOwnerObj,
        rawObjTracks: pendingObjTracks,
        rawConstraintTracks: pendingConstraintTracks,
        keyedTransformObjIds: keyedTransformObjIds,
        keyedRadiusVertexObjIds: keyedRadiusVertexObjIds,
        keyedActualVertexPaths: keyedActualVertexPaths,
        pathsByShapeObj: pathsByShapeObj,
        verticesByPathObj: verticesByPathObj,
        clipSpaceNodes: clipSpaceNodes,
        measuredPathLengthsOut: measuredPathLengthsOut,
        liveFollowPathConstraintObjs: liveFollowPathConstraintObjs,
        liveFollowPathOwnerObjs: liveFollowPathOwnerObjs,
        liveConstraintOwnerObjs: liveConstraintOwnerObjs,
        nonScaledStrokePaints: nonScaledStrokePaints,
        enableNativeSkins: enableNativeSkins,
      );
    }

    // Synthesize interactive StateMachine inputs for Rive Data-Binding
    // ViewModel-gated transitions (`tk=482`) so artboards authored with
    // ViewModels (e.g. `rf_rewards.riv` Chest/Button/Item Value) stay interactive
    // instead of firing every transition unconditionally on frame 0.
    if (vmGatedTransitions.isNotEmpty) {
      final Set<IrStateTransition> handled = <IrStateTransition>{};
      for (final (
            IrStateMachine sm,
            IrStateMachineLayer layer,
            IrStateTransition tr
          ) in vmGatedTransitions) {
        if (handled.contains(tr) || tr.conditions.isNotEmpty) continue;
        if (tr.fromStateIndex < 0 ||
            tr.fromStateIndex >= layer.states.length ||
            tr.toStateIndex < 0 ||
            tr.toStateIndex >= layer.states.length) {
          continue;
        }
        final IrState fromSt = layer.states[tr.fromStateIndex];
        final IrState toSt = layer.states[tr.toStateIndex];
        if (fromSt.kind == StateKind.entry) continue;
        final String targetName = (toSt.name != null && toSt.name!.isNotEmpty)
            ? toSt.name!
            : 'State_${tr.toStateIndex}';

        // Check for a reverse VM-gated transition (`to -> from`) in the same layer.
        IrStateTransition? reverseTr;
        for (final (
              IrStateMachine rsm,
              IrStateMachineLayer rlayer,
              IrStateTransition rtr
            ) in vmGatedTransitions) {
          if (identical(rsm, sm) &&
              identical(rlayer, layer) &&
              !handled.contains(rtr) &&
              rtr.conditions.isEmpty &&
              rtr.fromStateIndex == tr.toStateIndex &&
              rtr.toStateIndex == tr.fromStateIndex) {
            reverseTr = rtr;
            break;
          }
        }

        if (reverseTr != null) {
          int inpIdx = sm.inputs.indexWhere(
            (IrStateMachineInput i) =>
                i.name == targetName && i.kind == StateMachineInputKind.boolean,
          );
          if (inpIdx < 0) {
            inpIdx = sm.inputs.length;
            sm.inputs.add(
              IrStateMachineInput(
                name: targetName,
                kind: StateMachineInputKind.boolean,
                defaultBool: false,
              ),
            );
          }
          tr.conditions.add(
            IrTransitionCondition(
              inputIndex: inpIdx,
              op: ConditionOp.equal,
              boolValue: true,
            ),
          );
          reverseTr.conditions.add(
            IrTransitionCondition(
              inputIndex: inpIdx,
              op: ConditionOp.notEqual,
              boolValue: true,
            ),
          );
          handled.add(tr);
          handled.add(reverseTr);
        } else {
          int inpIdx = sm.inputs.indexWhere(
            (IrStateMachineInput i) =>
                i.name == targetName && i.kind == StateMachineInputKind.trigger,
          );
          if (inpIdx < 0) {
            inpIdx = sm.inputs.length;
            sm.inputs.add(
              IrStateMachineInput(
                name: targetName,
                kind: StateMachineInputKind.trigger,
              ),
            );
          }
          tr.conditions.add(
            IrTransitionCondition(
              inputIndex: inpIdx,
              op: ConditionOp.equal,
              boolValue: true,
            ),
          );
          handled.add(tr);
        }
      }
    }

    // Bake keyframed `Joystick.x` / `Joystick.y` tracks directly onto the
    // animations that keyframe them (e.g., `rive_joystick_coyote`'s `Default`),
    // sampling the joystick's `xAnim` and `yAnim` tracks so timeline and state
    // machine playback match Rive's `Joystick.apply()`!
    final Set<int> keyedJoystickObjs = <int>{};
    for (final MapEntry<IrAnimation, Map<int, Map<int, List<IrKeyframe>>>> ae
        in pendingJoystickTracksByAnim.entries) {
      final IrAnimation anim = ae.key;
      final double fStart = anim.inPoint;
      final double fEnd = anim.outPoint > fStart ? anim.outPoint : fStart;
      final int steps =
          fEnd > fStart ? (fEnd - fStart).ceil().clamp(16, 60) : 0;
      final List<double> sampleFrames = <double>[
        if (steps == 0)
          fStart
        else
          for (int s = 0; s <= steps; s++)
            fStart + (fEnd - fStart) * (s / steps),
      ];

      for (final MapEntry<int, Map<int, List<IrKeyframe>>> je
          in ae.value.entries) {
        final int jIdx = je.key;
        keyedJoystickObjs.add(jIdx);
        final _RivObject jo = abObjs[jIdx];
        final int flags = jo.u32(RivePropKey.joystickFlags, 0);
        final bool invertX = (flags & 1) != 0;
        final bool invertY = (flags & 2) != 0;
        final int xAnimLocal = jo.u32(RivePropKey.joystickXId, -1);
        final int yAnimLocal = jo.u32(RivePropKey.joystickYId, -1);
        final List<IrKeyframe>? txKfs = je.value[RivePropKey.joystickX];
        final List<IrKeyframe>? tyKfs = je.value[RivePropKey.joystickY];
        final bool hasX = txKfs != null && txKfs.isNotEmpty;
        final bool hasY = tyKfs != null && tyKfs.isNotEmpty;
        if (!hasX && !hasY) continue;

        final IrAnimation? xAnim = (hasX &&
                xAnimLocal >= 0 &&
                animBaseIdx + xAnimLocal < doc.animations.length)
            ? doc.animations[animBaseIdx + xAnimLocal]
            : null;
        final IrAnimation? yAnim = (hasY &&
                yAnimLocal >= 0 &&
                animBaseIdx + yAnimLocal < doc.animations.length)
            ? doc.animations[animBaseIdx + yAnimLocal]
            : null;

        // Collect every (targetKind, compositionIndex, targetId, property)
        // driven by keyed `xAnim` and/or `yAnim` axes ONLY (never baking an
        // unkeyed axis at rest pose and clobbering another SM layer!).
        final Map<(TrackTargetKind, int, int, AnimatedProperty), IrTrack> xMap =
            <(TrackTargetKind, int, int, AnimatedProperty), IrTrack>{};
        final Map<(TrackTargetKind, int, int, AnimatedProperty), IrTrack> yMap =
            <(TrackTargetKind, int, int, AnimatedProperty), IrTrack>{};
        if (xAnim != null) {
          for (final IrTrack tr in xAnim.tracks) {
            xMap[(
              tr.targetKind,
              tr.compositionIndex,
              tr.targetId,
              tr.property
            )] = tr;
          }
        }
        if (yAnim != null) {
          for (final IrTrack tr in yAnim.tracks) {
            yMap[(
              tr.targetKind,
              tr.compositionIndex,
              tr.targetId,
              tr.property
            )] = tr;
          }
        }
        final Set<(TrackTargetKind, int, int, AnimatedProperty)> allKeys =
            <(TrackTargetKind, int, int, AnimatedProperty)>{
          ...xMap.keys,
          ...yMap.keys,
        };

        for (final (
              TrackTargetKind kind,
              int ci,
              int tid,
              AnimatedProperty prop
            ) in allKeys) {
          final IrTrack? xTr = xMap[(kind, ci, tid, prop)];
          final IrTrack? yTr = yMap[(kind, ci, tid, prop)];
          final IrTrack template = yTr ?? xTr!;
          final List<IrKeyframe> bakedKfs = <IrKeyframe>[];
          final List<double>? baseGeomCoords =
              (kind == TrackTargetKind.geometry &&
                      prop == AnimatedProperty.pathVertices &&
                      tid < doc.geometries.length)
                  ? doc.geometries[tid].coordinates
                  : null;
          for (final double f in sampleFrames) {
            IrKeyframe? xSampled;
            IrKeyframe? ySampled;
            if (hasX && xTr != null && xAnim != null) {
              final double rawX = _evalScalarKfs(txKfs, f);
              final double vx = (invertX ? -rawX : rawX).clamp(-1.0, 1.0);
              final double xSpan =
                  math.max(0.0, xAnim.outPoint - xAnim.inPoint);
              final double fx = xAnim.inPoint + (vx + 1.0) * 0.5 * xSpan;
              xSampled = _sampleIrTrackAt(xTr, fx, f);
            }
            if (hasY && yTr != null && yAnim != null) {
              final double rawY = _evalScalarKfs(tyKfs, f);
              final double vy = (invertY ? -rawY : rawY).clamp(-1.0, 1.0);
              final double ySpan =
                  math.max(0.0, yAnim.outPoint - yAnim.inPoint);
              final double fy = yAnim.inPoint + (vy + 1.0) * 0.5 * ySpan;
              ySampled = _sampleIrTrackAt(yTr, fy, f);
            }
            IrKeyframe? sampled = ySampled ?? xSampled;
            if (xSampled != null &&
                ySampled != null &&
                baseGeomCoords != null &&
                xSampled.floatListValue != null &&
                ySampled.floatListValue != null &&
                xSampled.floatListValue!.length == baseGeomCoords.length &&
                ySampled.floatListValue!.length == baseGeomCoords.length) {
              // When X and Y joystick animations both deform the same path's
              // vertices (e.g. horizontal X + vertical Y deltas), combine
              // their displacements relative to the base path coordinates!
              final List<double> xv = xSampled.floatListValue!;
              final List<double> yv = ySampled.floatListValue!;
              sampled = IrKeyframe(
                frame: f,
                valueType: KeyframeValueType.floatList,
                interpolation: InterpolationMode.linear,
                floatListValue: <double>[
                  for (int k = 0; k < baseGeomCoords.length; k++)
                    baseGeomCoords[k] +
                        (xv[k] - baseGeomCoords[k]) +
                        (yv[k] - baseGeomCoords[k]),
                ],
              );
            }
            if (sampled != null) bakedKfs.add(sampled);
          }
          if (bakedKfs.isNotEmpty) {
            anim.tracks.removeWhere(
              (IrTrack t) =>
                  t.targetKind == kind &&
                  t.compositionIndex == ci &&
                  t.targetId == tid &&
                  t.property == prop,
            );
            anim.tracks.add(
              IrTrack(
                targetKind: kind,
                compositionIndex: ci,
                targetId: tid,
                property: prop,
                valueType: template.valueType,
                keyframes: bakedKfs,
              ),
            );
          }
        }
      }
    }

    // Detect `BlendState1D` states whose children all drive the exact same
    // Joystick axis (e.g. `Rewards: Item`'s `Horizontal` and `Vertical` layers)
    // and lower them directly to 2-child same-animation timeline scrubbing so
    // intermediate positions sample the joystick curve accurately (avoiding
    // endpoint-pose squashing like `scaleY = 0.86` at rest!).
    final Set<(int jIdx, int axis)> smBoundJoystickAxes = <(int, int)>{};
    {
      // Re-scan single-axis constant joystick clips across all animations of this artboard.
      final Map<int, (int jIdx, int axis, double joyVal)> singleAxisJoyMap =
          <int, (int, int, double)>{};
      for (final MapEntry<IrAnimation, Map<int, Map<int, List<IrKeyframe>>>> ae
          in pendingJoystickTracksByAnim.entries) {
        if (ae.value.length != 1) continue;
        final int animIdx = doc.animations.indexOf(ae.key);
        if (animIdx < animBaseIdx) continue;
        final MapEntry<int, Map<int, List<IrKeyframe>>> je =
            ae.value.entries.first;
        final List<IrKeyframe>? txKfs = je.value[RivePropKey.joystickX];
        final List<IrKeyframe>? tyKfs = je.value[RivePropKey.joystickY];
        final bool hasX = txKfs != null && txKfs.isNotEmpty;
        final bool hasY = tyKfs != null && tyKfs.isNotEmpty;
        if (hasX && !hasY) {
          final double v0 = txKfs.first.scalarValue;
          if (txKfs
              .every((IrKeyframe k) => (k.scalarValue - v0).abs() < 1e-4)) {
            singleAxisJoyMap[animIdx] = (je.key, 0, v0);
          }
        } else if (hasY && !hasX) {
          final double v0 = tyKfs.first.scalarValue;
          if (tyKfs
              .every((IrKeyframe k) => (k.scalarValue - v0).abs() < 1e-4)) {
            singleAxisJoyMap[animIdx] = (je.key, 1, v0);
          }
        }
      }
      if (singleAxisJoyMap.isNotEmpty) {
        for (int smIdx = 0; smIdx < doc.stateMachines.length; smIdx++) {
          final IrStateMachine sm = doc.stateMachines[smIdx];
          // Only inspect SMs belonging to this artboard (animations >= animBaseIdx).
          for (final IrStateMachineLayer layer in sm.layers) {
            for (int si = 0; si < layer.states.length; si++) {
              final IrState st = layer.states[si];
              if (st.kind != StateKind.blend1D ||
                  st.blendChildren.length != 2) {
                continue;
              }
              final (int, int, double)? c0Info =
                  singleAxisJoyMap[st.blendChildren[0].animationIndex];
              final (int, int, double)? c1Info =
                  singleAxisJoyMap[st.blendChildren[1].animationIndex];
              if (c0Info == null ||
                  c1Info == null ||
                  c0Info.$1 != c1Info.$1 ||
                  c0Info.$2 != c1Info.$2) {
                continue;
              }
              final int jIdx = c0Info.$1;
              final int axis = c0Info.$2;
              final _RivObject jo = abObjs[jIdx];
              final int flags = jo.u32(RivePropKey.joystickFlags, 0);
              final bool inv =
                  axis == 0 ? ((flags & 1) != 0) : ((flags & 2) != 0);
              final int localAxisAnim = axis == 0
                  ? jo.u32(RivePropKey.joystickXId, -1)
                  : jo.u32(RivePropKey.joystickYId, -1);
              if (localAxisAnim < 0 ||
                  animBaseIdx + localAxisAnim >= doc.animations.length) {
                continue;
              }
              final int axisAnimIdx = animBaseIdx + localAxisAnim;
              final double j0 = inv ? -c0Info.$3 : c0Info.$3;
              final double j1 = inv ? -c1Info.$3 : c1Info.$3;
              if ((j1 - j0).abs() < 1e-4) continue;
              // Map the joystick's [-1, +1] endpoints onto SM input values
              // `(vAtStart, vAtEnd)` so norm=0 samples `inPoint` (-1) and
              // norm=1 samples `outPoint` (+1).
              final double sm0 = st.blendChildren[0].value;
              final double sm1 = st.blendChildren[1].value;
              final double slope = (sm1 - sm0) / (j1 - j0);
              final double vAtStart = sm0 + (-1.0 - j0) * slope;
              final double vAtEnd = sm0 + (1.0 - j0) * slope;
              layer.states[si] = IrState(
                kind: StateKind.blend1D,
                name: st.name,
                animationIndex: st.animationIndex,
                speed: st.speed,
                blendInputIndex: st.blendInputIndex,
                blendVmPath: st.blendVmPath,
                blendAdditive: st.blendAdditive,
                enterEvents: List<String>.of(st.enterEvents),
                exitEvents: List<String>.of(st.exitEvents),
                blendChildren: <IrBlend1DChild>[
                  IrBlend1DChild(animationIndex: axisAnimIdx, value: vAtStart),
                  IrBlend1DChild(animationIndex: axisAnimIdx, value: vAtEnd),
                ],
              );
              smBoundJoystickAxes.add((jIdx, axis));
            }
          }
        }
      }
    }

    // H-RIV-4: Attach Joystick 2D timeline mixers (`Joystick` 148) to the
    // artboard's state machine (creating one if needed) so `setJoystick(name, x, y)`
    // drives X and Y joystick animations cleanly in VANIM!
    // When a joystick is already keyframed by an artboard animation (like
    // `rive_joystick_coyote`'s `Default`), insert the synthesized joystick
    // layers BEFORE Layer 0 so the animated clip takes precedence (matching
    // Canonical `Artboard.advance`), while unkeyed joysticks remain at the end.
    // Skip any axis already wired to an authored SM `BlendState1D` slider.
    if (joystickObjs.isNotEmpty) {
      IrStateMachine? sm =
          doc.stateMachines.isNotEmpty ? doc.stateMachines.last : null;
      if (sm == null) {
        sm = IrStateMachine(name: 'JoystickStateMachine');
        doc.stateMachines.add(sm);
      }
      final int smIdx = doc.stateMachines.indexOf(sm);
      int insertCursor = 0;
      void insertJoystickLayer(IrStateMachineLayer layer) {
        final int pos = insertCursor++;
        sm!.layers.insert(pos, layer);
        // Keep previously emitted ViewModel transition condition layer indices
        // synchronized when inserting synthesized joystick layers before them.
        for (final IrVmTransitionCondition vc in doc.vmTransitionConditions) {
          if (vc.stateMachineIndex == smIdx && vc.layerIndex >= pos) {
            vc.layerIndex++;
          }
        }
      }

      for (final int jIdx in joystickObjs) {
        final _RivObject jo = abObjs[jIdx];
        final String jName = jo.str(RivePropKey.name) ?? 'joystick_$jIdx';
        final int xAnimLocal = jo.u32(RivePropKey.joystickXId, -1);
        final int yAnimLocal = jo.u32(RivePropKey.joystickYId, -1);
        final double defX = jo.flt(RivePropKey.joystickX, 0.0);
        final double defY = jo.flt(RivePropKey.joystickY, 0.0);
        final bool isKeyed = keyedJoystickObjs.contains(jIdx);
        int xInpOut = 0xFF;
        int yInpOut = 0xFF;
        if (!smBoundJoystickAxes.contains((jIdx, 0)) &&
            xAnimLocal >= 0 &&
            animBaseIdx + xAnimLocal < doc.animations.length) {
          final int xInpIdx = sm.inputs.length;
          xInpOut = xInpIdx;
          sm.inputs.add(
            IrStateMachineInput(
              name: '${jName}_x',
              kind: StateMachineInputKind.number,
              defaultNumber: defX,
            ),
          );
          final IrStateMachineLayer layer = IrStateMachineLayer(
            name: '${jName}_x_layer',
            states: <IrState>[
              IrState(kind: StateKind.entry, name: 'Entry'),
              IrState(
                kind: StateKind.blendDirect,
                name: '${jName}_x_blend',
                blendChildren: <IrBlend1DChild>[
                  IrBlend1DChild(
                    animationIndex: animBaseIdx + xAnimLocal,
                    value: xInpIdx.toDouble(),
                  ),
                ],
              ),
            ],
            transitions: <IrStateTransition>[
              IrStateTransition(fromStateIndex: 0, toStateIndex: 1),
            ],
          );
          if (isKeyed) {
            insertJoystickLayer(layer);
          } else {
            sm.layers.add(layer);
          }
        }
        if (!smBoundJoystickAxes.contains((jIdx, 1)) &&
            yAnimLocal >= 0 &&
            animBaseIdx + yAnimLocal < doc.animations.length) {
          final int yInpIdx = sm.inputs.length;
          yInpOut = yInpIdx;
          sm.inputs.add(
            IrStateMachineInput(
              name: '${jName}_y',
              kind: StateMachineInputKind.number,
              defaultNumber: defY,
            ),
          );
          final IrStateMachineLayer layer = IrStateMachineLayer(
            name: '${jName}_y_layer',
            states: <IrState>[
              IrState(kind: StateKind.entry, name: 'Entry'),
              IrState(
                kind: StateKind.blendDirect,
                name: '${jName}_y_blend',
                blendChildren: <IrBlend1DChild>[
                  IrBlend1DChild(
                    animationIndex: animBaseIdx + yAnimLocal,
                    value: yInpIdx.toDouble(),
                  ),
                ],
              ),
            ],
            transitions: <IrStateTransition>[
              IrStateTransition(fromStateIndex: 0, toStateIndex: 1),
            ],
          );
          if (isKeyed) {
            insertJoystickLayer(layer);
          } else {
            sm.layers.add(layer);
          }
        }
        // Wire `Joystick.handleSourceId` (`prop 313`) to a live runtime
        // `LiveConstraintKind.joystickHandle` binding so moving the handle
        // node (e.g. via `ListenerAlignTarget`) drives the joystick axes live!
        final int handleObj = jo.u32(313, -1);
        if (handleObj > 0 &&
            handleObj < sceneEnd &&
            (xInpOut != 0xFF || yInpOut != 0xFF)) {
          final List<int>? hNids = nodeIdsByObjIdx[handleObj];
          if (hNids != null && hNids.isNotEmpty) {
            final double jw = jo.flt(305, 100.0);
            final double jh = jo.flt(306, 100.0);
            final double jpx = jo.flt(303, 0.0);
            final double jpy = jo.flt(304, 0.0);
            final double jox = jo.flt(307, 0.5);
            final double joy = jo.flt(308, 0.5);
            final double cx = jpx + (0.5 - jox) * jw;
            final double cy = jpy + (0.5 - joy) * jh;
            final int jParent = jo.u32(RivePropKey.parentId, 0);
            final Affine2D jWorld =
                (jParent >= 0 && jParent < staticWorld.length)
                    ? staticWorld[jParent]
                    : Affine2D.identity;
            final double wcx = jWorld.a * cx + jWorld.c * cy + jWorld.tx;
            final double wcy = jWorld.b * cx + jWorld.d * cy + jWorld.ty;
            final double jSx =
                math.sqrt(jWorld.a * jWorld.a + jWorld.b * jWorld.b);
            final double jSy =
                math.sqrt(jWorld.c * jWorld.c + jWorld.d * jWorld.d);
            final double whw = (jw * 0.5) * (jSx > 1e-4 ? jSx : 1.0);
            final double whh = (jh * 0.5) * (jSy > 1e-4 ? jSy : 1.0);
            final int jFlags = jo.u32(RivePropKey.joystickFlags, 0) & 3;
            doc.liveConstraints.add(
              IrLiveConstraint(
                kind: LiveConstraintKind.joystickHandle,
                compositionIndex: compIdx,
                ownerNodeId: hNids.first,
                secondaryNodeId: smIdx,
                targetNodeId: (xInpOut << 8) | yInpOut,
                flags: jFlags,
                param0: wcx,
                param1: wcy,
                param2: whw,
                param3: whh,
              ),
            );
          }
        }
      }
    }
  }

  static ({
    double x,
    double y,
    double scaleX,
    double scaleY,
    double rotation,
    double skew,
  }) _decomposeAffine(Affine2D m) {
    final double m0 = m.a, m1 = m.b, m2 = m.c, m3 = m.d;
    final double rotation = math.atan2(m1, m0);
    final double denom = m0 * m0 + m1 * m1;
    final double scaleX = math.sqrt(denom);
    final double scaleY = scaleX == 0.0 ? 0.0 : (m0 * m3 - m2 * m1) / scaleX;
    final double skew = math.atan2(m0 * m2 + m1 * m3, denom);
    return (
      x: m.tx,
      y: m.ty,
      scaleX: scaleX,
      scaleY: scaleY,
      rotation: rotation,
      skew: skew,
    );
  }

  static Affine2D _composeAffine({
    required double x,
    required double y,
    required double scaleX,
    required double scaleY,
    required double rotation,
    double skew = 0.0,
  }) {
    final double cs = rotation == 0.0 ? 1.0 : math.cos(rotation);
    final double sn = rotation == 0.0 ? 0.0 : math.sin(rotation);
    final double a = cs * scaleX;
    final double b = sn * scaleX;
    double c = -sn * scaleY;
    double d = cs * scaleY;
    if (skew != 0.0) {
      c = a * skew + c;
      d = b * skew + d;
    }
    return Affine2D(a, b, c, d, x, y);
  }

  static double _wrapAngleDiff(double fromAngle, double toAngle) {
    const double pi2 = math.pi * 2.0;
    double diff = (toAngle % pi2) - (fromAngle % pi2);
    if (diff > math.pi) diff -= pi2;
    if (diff < -math.pi) diff += pi2;
    return diff;
  }

  /// H-RIV-2: Evaluates analytic IK (`IKConstraint`),
  /// `TranslationConstraint`/`RotationConstraint`/`ScaleConstraint`,
  /// `TransformConstraint`/`DistanceConstraint`/`FollowPathConstraint`, and
  /// Linear Blend Skinning (`Skin`/`Tendon`/`Weight`/`CubicWeight`) across
  /// sampled timeline frames, baking deformed contours into `morphPath`
  /// (`pathVertices`) tracks and constrained transforms into node tracks so
  /// VANIM, GLSL, and Flutter GPU render rigged Rive characters accurately at
  /// zero runtime skeletal cost.
  void _bakeSkeletalRigAndConstraints({
    required List<_RivObject> abObjs,
    required int sceneEnd,
    required int compIdx,
    required IrDocument doc,
    required IrAnimation anim,
    required bool isPrimaryAnim,
    required Map<int, List<int>> nodeIdsByObjIdx,
    required Map<int, int> geomIdByObjIdx,
    required Map<int, _VertexAnimBinding> vertexAnimByPathObj,
    required Map<int, Map<int, Map<int, List<IrKeyframe>>>> pendingVertexTracks,
    required Map<int, int> skinByPathObj,
    required Map<int, List<int>> tendonsBySkinObj,
    required Map<int, int> weightByVertexObj,
    required Map<int, List<int>> constraintsByOwnerObj,
    required Map<(int, AnimatedProperty), List<IrKeyframe>> rawObjTracks,
    required Map<(int, int), List<IrKeyframe>> rawConstraintTracks,
    required Set<int> keyedTransformObjIds,
    required Set<int> keyedRadiusVertexObjIds,
    required Set<int> keyedActualVertexPaths,
    required Map<int, List<int>> pathsByShapeObj,
    required Map<int, List<int>> verticesByPathObj,
    List<(int adjNodeId, int parentObjIdx, int lcaObjIdx, List<int> chain)>
        clipSpaceNodes = const <(int, int, int, List<int>)>[],
    Map<(int, int), double>? measuredPathLengthsOut,
    Set<int> liveFollowPathConstraintObjs = const <int>{},
    Set<int> liveFollowPathOwnerObjs = const <int>{},
    Set<int> liveConstraintOwnerObjs = const <int>{},
    List<(int paintId, int shapeObjIdx, double staticScale)>
        nonScaledStrokePaints = const <(int, int, double)>[],
    bool enableNativeSkins = true,
  }) {
    // Index existing scalar tracks for fast per-frame evaluation by (nodeId, prop)
    final Map<(int, AnimatedProperty), IrTrack> nodeTracks =
        <(int, AnimatedProperty), IrTrack>{};
    for (final IrTrack tr in anim.tracks) {
      if (tr.targetKind == TrackTargetKind.node &&
          tr.compositionIndex == compIdx) {
        nodeTracks[(tr.targetId, tr.property)] = tr;
      }
    }

    double evalKfsScalar(List<IrKeyframe>? kfs, double f, double fallback) {
      if (kfs == null || kfs.isEmpty) return fallback;
      if (f <= kfs.first.frame) return kfs.first.scalarValue;
      if (f >= kfs.last.frame) return kfs.last.scalarValue;
      for (int i = 0; i + 1 < kfs.length; i++) {
        final IrKeyframe a = kfs[i], b = kfs[i + 1];
        if (f <= b.frame) {
          if (a.interpolation == InterpolationMode.hold) return a.scalarValue;
          final double span = b.frame - a.frame;
          double u = span > 1e-6 ? ((f - a.frame) / span).clamp(0.0, 1.0) : 0.0;
          if (a.interpolation == InterpolationMode.cubicBezier) {
            u = sampleCubicEasingCurve(
                u, a.easingX1, a.easingY1, a.easingX2, a.easingY2);
          }
          return a.scalarValue + (b.scalarValue - a.scalarValue) * u;
        }
      }
      return kfs.last.scalarValue;
    }

    double evalObjScalar(
      int objIdx,
      AnimatedProperty prop,
      double f,
      double fallback,
    ) {
      final List<IrKeyframe>? raw = rawObjTracks[(objIdx, prop)];
      if (raw != null && raw.isNotEmpty) {
        return evalKfsScalar(raw, f, fallback);
      }
      final List<int>? nids = nodeIdsByObjIdx[objIdx];
      if (nids != null && nids.isNotEmpty) {
        return evalKfsScalar(
            nodeTracks[(nids.first, prop)]?.keyframes, f, fallback);
      }
      return fallback;
    }

    double evalConstraintScalar(
      int cIdx,
      int propKey,
      double f,
      double fallback, {
      required bool ignoreTracks,
    }) {
      if (ignoreTracks) return fallback;
      final List<IrKeyframe>? kfs = rawConstraintTracks[(cIdx, propKey)];
      if (kfs != null && kfs.isNotEmpty) {
        return evalKfsScalar(kfs, f, fallback);
      }
      return fallback;
    }

    bool evalConstraintBool(
      int cIdx,
      int propKey,
      double f,
      bool fallback, {
      required bool ignoreTracks,
    }) {
      if (ignoreTracks) return fallback;
      final List<IrKeyframe>? kfs = rawConstraintTracks[(cIdx, propKey)];
      if (kfs == null || kfs.isEmpty) return fallback;
      if (f <= kfs.first.frame) return kfs.first.boolValue;
      for (int i = 0; i + 1 < kfs.length; i++) {
        if (f < kfs[i + 1].frame) return kfs[i].boolValue;
      }
      return kfs.last.boolValue;
    }

    // Build bounded sampled frame list, always including exact constraint
    // property keyframes (with a -0.01 pre-step for boolean hold flips such as
    // `IKConstraint.invertDirection`) and constraint-target/rig keyframe
    // timestamps so fast cubic-bezier curves and sharp reversals are never
    // clipped by uniform stepping even on large multi-track rigs.
    final Set<int> rigRelevantObjs = <int>{...constraintsByOwnerObj.keys};
    for (final MapEntry<int, List<int>> entry
        in constraintsByOwnerObj.entries) {
      for (final int cIdx in entry.value) {
        final _RivObject co = abObjs[cIdx];
        int tgt = co.u32(RivePropKey.constraintTargetId, -1);
        int guard = 0;
        while (tgt > 0 && tgt < sceneEnd && guard++ < 64) {
          if (!rigRelevantObjs.add(tgt)) break;
          tgt = abObjs[tgt].u32(RivePropKey.parentId, 0);
        }
      }
    }
    final List<double> sampleFrames = <double>[];
    final double fStart = anim.inPoint;
    final double fEnd = anim.outPoint > fStart ? anim.outPoint : fStart;
    bool hasDenseRigTrack =
        (fEnd - fStart) > 120.0 || rawConstraintTracks.isNotEmpty;
    if (!hasDenseRigTrack) {
      for (final MapEntry<(int, AnimatedProperty), List<IrKeyframe>> e
          in rawObjTracks.entries) {
        if (e.value.length > 12 ||
            (constraintsByOwnerObj.isNotEmpty &&
                rigRelevantObjs.contains(e.key.$1) &&
                e.value.length >= 2)) {
          hasDenseRigTrack = true;
          break;
        }
      }
    }
    if (fEnd - fStart < 1e-4) {
      sampleFrames.add(fStart);
    } else {
      final int steps = hasDenseRigTrack
          ? (fEnd - fStart).ceil().clamp(16, 96)
          : ((fEnd - fStart) / 3.0).ceil().clamp(8, 24);
      final List<double> rawSamples = <double>[
        for (int s = 0; s <= steps; s++) fStart + (fEnd - fStart) * (s / steps),
      ];
      // Always preserve constraint property keyframe timestamps (including
      // hold-step pre-frames for boolean flips like `ikInvertDirection`).
      for (final List<IrKeyframe> kfs in rawConstraintTracks.values) {
        for (final IrKeyframe kf in kfs) {
          if (kf.frame >= fStart && kf.frame <= fEnd) {
            rawSamples.add(kf.frame);
            if (kf.interpolation == InterpolationMode.hold &&
                kf.frame > fStart + 0.02) {
              rawSamples.add(kf.frame - 0.01);
            }
          }
        }
      }
      final Set<double> kfFrames = <double>{};
      if (rawObjTracks.length + rawConstraintTracks.length <= 32) {
        for (final List<IrKeyframe> kfs in rawObjTracks.values) {
          for (final IrKeyframe kf in kfs) {
            if (kf.frame >= fStart && kf.frame <= fEnd) kfFrames.add(kf.frame);
          }
        }
      } else {
        // Large rig: still preserve exact keyframe timestamps of constraint
        // targets and constrained owners so sharp ease-out bursts stay locked.
        for (final MapEntry<(int, AnimatedProperty), List<IrKeyframe>> e
            in rawObjTracks.entries) {
          if (!rigRelevantObjs.contains(e.key.$1)) continue;
          for (final IrKeyframe kf in e.value) {
            if (kf.frame >= fStart && kf.frame <= fEnd) kfFrames.add(kf.frame);
          }
        }
      }
      if (kfFrames.length <= 64) {
        rawSamples.addAll(kfFrames);
      }
      rawSamples.sort();
      for (final double f in rawSamples) {
        if (sampleFrames.isEmpty || (f - sampleFrames.last).abs() > 1e-3) {
          sampleFrames.add(f);
        }
      }
    }

    // Collect every bone chain for IKConstraints and topologically sort
    // constrained owners so ancestors & constraint targets evaluate first.
    List<int> buildIkChain(int tipIdx, int parentBoneCount) {
      final List<int> rev = <int>[tipIdx];
      int cur = tipIdx;
      int rem = parentBoneCount;
      bool hitRoot = abObjs[cur].typeKey == RiveTypeKey.rootBone;
      while (!hitRoot && rem > 0) {
        final int p = abObjs[cur].u32(RivePropKey.parentId, 0);
        if (p <= 0 || p >= sceneEnd) break;
        final int ptk = abObjs[p].typeKey;
        if (ptk != RiveTypeKey.bone && ptk != RiveTypeKey.rootBone) break;
        rem--;
        cur = p;
        rev.add(cur);
        hitRoot = ptk == RiveTypeKey.rootBone;
      }
      return rev.reversed.toList(growable: false);
    }

    final Set<int> affectedConstraintObjs = <int>{
      ...constraintsByOwnerObj.keys
    };
    final Map<int, List<int>> ikChainByConstraintObj = <int, List<int>>{};
    for (final MapEntry<int, List<int>> entry
        in constraintsByOwnerObj.entries) {
      for (final int cIdx in entry.value) {
        final _RivObject co = abObjs[cIdx];
        if (co.typeKey == RiveTypeKey.ikConstraint) {
          final List<int> chain = buildIkChain(
            entry.key,
            co.u32(RivePropKey.ikParentBoneCount, 0),
          );
          ikChainByConstraintObj[cIdx] = chain;
          affectedConstraintObjs.addAll(chain);
        }
      }
    }

    // Topological sort of constrained owners: if owner A has an ancestor or a
    // target (or ancestor of a target) that is constrained owner B, evaluate B
    // before A.
    final List<int> sortedConstraintOwners = <int>[];
    {
      final Set<int> ownerSet = constraintsByOwnerObj.keys.toSet();
      final Set<int> visited = <int>{};
      final Set<int> visiting = <int>{};
      void visitOwner(int owner) {
        if (!ownerSet.contains(owner) || visited.contains(owner)) return;
        if (!visiting.add(owner)) return;
        // Ancestors of `owner`
        int anc = abObjs[owner].u32(RivePropKey.parentId, 0);
        int guard = 0;
        while (anc > 0 && anc < sceneEnd && guard++ < 64) {
          if (ownerSet.contains(anc)) visitOwner(anc);
          anc = abObjs[anc].u32(RivePropKey.parentId, 0);
        }
        // Targets (and ancestors of targets) of `owner`'s constraints
        for (final int cIdx in constraintsByOwnerObj[owner] ?? const <int>[]) {
          int tgt = abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
          int tGuard = 0;
          while (tgt > 0 && tgt < sceneEnd && tGuard++ < 64) {
            if (tgt != owner && ownerSet.contains(tgt)) visitOwner(tgt);
            tgt = abObjs[tgt].u32(RivePropKey.parentId, 0);
          }
        }
        visiting.remove(owner);
        visited.add(owner);
        sortedConstraintOwners.add(owner);
      }

      for (final int owner in constraintsByOwnerObj.keys) {
        visitOwner(owner);
      }
    }

    final IrComposition comp = doc.compositions[compIdx];

    // Helper: evaluate local & world transforms for all scene objects at frame `f`
    List<Affine2D> evalWorldMatricesAt(double f, {bool ignoreTracks = false}) {
      final List<IrTransform> baseLocalTfs =
          List<IrTransform>.generate(sceneEnd, (int i) {
        final IrTransform base = _extractBoneOrNodeTransform(i, abObjs);
        if (!ignoreTracks) {
          if (abObjs[i].typeKey == RiveTypeKey.bone) {
            final int pObj = abObjs[i].u32(RivePropKey.parentId, 0);
            if (pObj > 0 && pObj < sceneEnd) {
              base.posX = evalObjScalar(
                pObj,
                AnimatedProperty.boneLength,
                f,
                base.posX,
              );
            }
          }
          base.posX =
              evalObjScalar(i, AnimatedProperty.positionX, f, base.posX);
          base.posY =
              evalObjScalar(i, AnimatedProperty.positionY, f, base.posY);
          base.rotation =
              evalObjScalar(i, AnimatedProperty.rotation, f, base.rotation);
          base.scaleX =
              evalObjScalar(i, AnimatedProperty.scaleX, f, base.scaleX);
          base.scaleY =
              evalObjScalar(i, AnimatedProperty.scaleY, f, base.scaleY);
        }
        return base;
      });
      final List<Affine2D> localAffines = List<Affine2D>.generate(
        sceneEnd,
        (int i) => i == 0
            ? Affine2D.identity
            : Affine2D.fromTransform(baseLocalTfs[i]),
      );

      final List<Affine2D> world =
          List<Affine2D>.filled(sceneEnd, Affine2D.identity);
      final List<bool> computed = List<bool>.filled(sceneEnd, false);
      final Set<int> visiting = <int>{};
      Affine2D resolveWorld(int idx) {
        if (idx <= 0 || idx >= sceneEnd) return Affine2D.identity;
        if (computed[idx]) return world[idx];
        if (!visiting.add(idx)) return Affine2D.identity;
        final int p = abObjs[idx].u32(RivePropKey.parentId, 0);
        final Affine2D pw =
            (p > 0 && p < sceneEnd) ? resolveWorld(p) : Affine2D.identity;
        final Affine2D res = pw.multiply(localAffines[idx]);
        visiting.remove(idx);
        computed[idx] = true;
        return world[idx] = res;
      }

      void recomputeAll() {
        computed.fillRange(0, sceneEnd, false);
        for (int i = 1; i < sceneEnd; i++) {
          resolveWorld(i);
        }
      }

      Affine2D parentWorldOf(int idx) {
        final int p = abObjs[idx].u32(RivePropKey.parentId, 0);
        return (p > 0 && p < sceneEnd) ? world[p] : Affine2D.identity;
      }

      void commitWorld(int idx, Affine2D newWorld) {
        final Affine2D pw = parentWorldOf(idx);
        final Affine2D invPw = pw.invert() ?? Affine2D.identity;
        localAffines[idx] = invPw.multiply(newWorld);
        recomputeAll();
      }

      recomputeAll();

      // Apply non-FollowPath constraints first in topological dependency order
      // (so bones & IK chains settle before skinned FollowPath guide paths).
      // When [movedTargets] is non-null (Pass 3), re-apply only constraints
      // whose target (or ancestor) was moved by Pass 2 `FollowPathConstraint`s.
      void applyNonFollowPathConstraints({Set<int>? movedTargets}) {
        bool targetMoved(int tIdx) {
          if (movedTargets == null) return true;
          int cur = tIdx;
          final Set<int> seen = <int>{};
          while (cur > 0 && cur < sceneEnd && seen.add(cur)) {
            if (movedTargets.contains(cur)) return true;
            cur = abObjs[cur].u32(RivePropKey.parentId, 0);
          }
          return false;
        }

        for (final int ownerIdx in sortedConstraintOwners) {
          if (ownerIdx <= 0 || ownerIdx >= sceneEnd) continue;
          for (final int cIdx
              in constraintsByOwnerObj[ownerIdx] ?? const <int>[]) {
            final _RivObject co = abObjs[cIdx];
            if (co.typeKey == RiveTypeKey.followPathConstraint) continue;
            final int targetIdx = co.u32(RivePropKey.constraintTargetId, -1);
            if (movedTargets != null && !targetMoved(targetIdx)) continue;
            final double rawStrength = evalConstraintScalar(
              cIdx,
              RivePropKey.constraintStrength,
              f,
              co.flt(RivePropKey.constraintStrength, 1.0),
              ignoreTracks: ignoreTracks,
            );
            final double strength = co.typeKey == RiveTypeKey.ikConstraint
                ? rawStrength.clamp(0.0, 1.0)
                : rawStrength;
            if (strength.abs() <= 1e-4) continue;

            switch (co.typeKey) {
              case RiveTypeKey.ikConstraint:
                if (targetIdx <= 0 || targetIdx >= sceneEnd) continue;
                // Exact Rive `IKConstraint.constrain` (`ik_constraint.dart:113-306`)
                final List<int> chain =
                    ikChainByConstraintObj[cIdx] ?? <int>[ownerIdx];
                if (chain.isEmpty) continue;
                final bool invert = evalConstraintBool(
                  cIdx,
                  RivePropKey.ikInvertDirection,
                  f,
                  co.u32(RivePropKey.ikInvertDirection, 0) != 0,
                  ignoreTracks: ignoreTracks,
                );
                final double targetWx = world[targetIdx].tx;
                final double targetWy = world[targetIdx].ty;

                final List<
                    ({
                      double x,
                      double y,
                      double scaleX,
                      double scaleY,
                      double rotation,
                      double skew,
                    })> chainComps = <({
                  double x,
                  double y,
                  double scaleX,
                  double scaleY,
                  double rotation,
                  double skew,
                })>[];
                final List<Affine2D> chainInvParent = <Affine2D>[];
                final List<double> solvedAngles =
                    List<double>.filled(chain.length, 0.0);

                for (int li = 0; li < chain.length; li++) {
                  final int bIdx = chain[li];
                  final Affine2D pw = parentWorldOf(bIdx);
                  final Affine2D invPw = pw.invert() ?? Affine2D.identity;
                  chainInvParent.add(invPw);
                  final Affine2D loc = invPw.multiply(world[bIdx]);
                  final dec = _decomposeAffine(loc);
                  chainComps.add(dec);
                  solvedAngles[li] = dec.rotation;
                }

                void setChainRot(int li, double rot) {
                  final int bIdx = chain[li];
                  final c = chainComps[li];
                  localAffines[bIdx] = _composeAffine(
                    x: c.x,
                    y: c.y,
                    scaleX: c.scaleX,
                    scaleY: c.scaleY,
                    rotation: rot,
                    skew: c.skew,
                  );
                  recomputeAll();
                }

                void solve2Link(int li1, int li2) {
                  final int b1 = chain[li1];
                  final int firstChildLi = li1 + 1;
                  final int firstChild = chain[firstChildLi];
                  final int b2 = chain[li2];
                  final Affine2D iworld = chainInvParent[li1];

                  final (double pAx, double pAy) =
                      iworld.apply(world[b1].tx, world[b1].ty);
                  final (double pCx, double pCy) =
                      iworld.apply(world[firstChild].tx, world[firstChild].ty);
                  final double b2Len = evalObjScalar(
                    b2,
                    AnimatedProperty.boneLength,
                    f,
                    abObjs[b2].flt(RivePropKey.boneLength, 0.0),
                  );
                  final (double tipWx, double tipWy) =
                      world[b2].apply(b2Len, 0.0);
                  final (double pBx, double pBy) = iworld.apply(tipWx, tipWy);
                  final (double pBTx, double pBTy) =
                      iworld.apply(targetWx, targetWy);

                  final double avx = pBx - pCx, avy = pBy - pCy;
                  final double a = math.sqrt(avx * avx + avy * avy);
                  final double bvx = pCx - pAx, bvy = pCy - pAy;
                  final double b = math.sqrt(bvx * bvx + bvy * bvy);
                  final double cvx = pBTx - pAx, cvy = pBTy - pAy;
                  final double c = math.sqrt(cvx * cvx + cvy * cvy);
                  if (b <= 1e-6 || c <= 1e-6) return;

                  final double cosA = ((-a * a + b * b + c * c) / (2.0 * b * c))
                      .clamp(-1.0, 1.0);
                  final double cosC = a > 1e-6
                      ? ((a * a + b * b - c * c) / (2.0 * a * b))
                          .clamp(-1.0, 1.0)
                      : 1.0;
                  final double angA = math.acos(cosA);
                  final double angC = math.acos(cosC);
                  final double cvAngle = math.atan2(cvy, cvx);

                  double r1, r2;
                  if (abObjs[b2].u32(RivePropKey.parentId, 0) != b1 &&
                      li1 + 2 < chain.length) {
                    final Affine2D secondInv = chainInvParent[li1 + 2];
                    final double dx = tipWx - world[firstChild].tx;
                    final double dy = tipWy - world[firstChild].ty;
                    final double lx = secondInv.a * dx + secondInv.c * dy;
                    final double ly = secondInv.b * dx + secondInv.d * dy;
                    final double angleCorrection = -math.atan2(ly, lx);
                    if (invert) {
                      r1 = cvAngle - angA;
                      r2 = -angC + math.pi + angleCorrection;
                    } else {
                      r1 = angA + cvAngle;
                      r2 = angC - math.pi + angleCorrection;
                    }
                  } else if (invert) {
                    r1 = cvAngle - angA;
                    r2 = -angC + math.pi;
                  } else {
                    r1 = angA + cvAngle;
                    r2 = angC - math.pi;
                  }
                  setChainRot(li1, r1);
                  setChainRot(firstChildLi, r2);
                  solvedAngles[li1] = r1;
                  solvedAngles[firstChildLi] = r2;
                }

                if (chain.length == 1) {
                  final int b0 = chain.first;
                  final Affine2D iworld = chainInvParent[0];
                  final double dx = targetWx - world[b0].tx;
                  final double dy = targetWy - world[b0].ty;
                  final double lx = iworld.a * dx + iworld.c * dy;
                  final double ly = iworld.b * dx + iworld.d * dy;
                  final double r = math.atan2(ly, lx);
                  setChainRot(0, r);
                  solvedAngles[0] = r;
                } else if (chain.length == 2) {
                  solve2Link(0, 1);
                } else {
                  final int last = chain.length - 1;
                  for (int li = 0; li < last; li++) {
                    solve2Link(li, last);
                    for (int j = li + 1; j < last; j++) {
                      chainInvParent[j] =
                          parentWorldOf(chain[j]).invert() ?? Affine2D.identity;
                    }
                  }
                }

                if (strength < 0.9999) {
                  for (int li = 0; li < chain.length; li++) {
                    final double fromA = chainComps[li].rotation;
                    final double diff = _wrapAngleDiff(fromA, solvedAngles[li]);
                    setChainRot(li, fromA + diff * strength);
                  }
                }

              case RiveTypeKey.translationConstraint:
                // Exact Rive `TranslationConstraint.constrain`
                final bool srcLocal =
                    co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
                final bool dstLocal =
                    co.u32(RivePropKey.constraintDestSpace, 0) == 1;
                final bool minMaxLocal =
                    co.u32(RivePropKey.constraintMinMaxSpace, 0) == 1;
                final bool doesCopyX =
                    co.u32(RivePropKey.constraintDoesCopy, 1) != 0;
                final bool doesCopyY =
                    co.u32(RivePropKey.constraintDoesCopyY, 1) != 0;
                final double copyFactorX =
                    co.flt(RivePropKey.constraintCopyFactor, 1.0);
                final double copyFactorY =
                    co.flt(RivePropKey.constraintCopyFactorY, 1.0);
                final bool offset =
                    co.u32(RivePropKey.constraintOffset, 0) != 0;
                final bool hasMinX = co.u32(RivePropKey.constraintMin, 0) != 0;
                final bool hasMaxX = co.u32(RivePropKey.constraintMax, 0) != 0;
                final bool hasMinY = co.u32(RivePropKey.constraintMinY, 0) != 0;
                final bool hasMaxY = co.u32(RivePropKey.constraintMaxY, 0) != 0;
                final double minValX =
                    co.flt(RivePropKey.constraintMinValue, 0.0);
                final double maxValX =
                    co.flt(RivePropKey.constraintMaxValue, 0.0);
                final double minValY =
                    co.flt(RivePropKey.constraintMinValueY, 0.0);
                final double maxValY =
                    co.flt(RivePropKey.constraintMaxValueY, 0.0);

                final Affine2D ow = world[ownerIdx];
                final double ax = ow.tx, ay = ow.ty;
                double bx = ax, by = ay;
                if (targetIdx > 0 && targetIdx < sceneEnd) {
                  Affine2D tb = world[targetIdx];
                  if (srcLocal) {
                    final Affine2D? invTp = parentWorldOf(targetIdx).invert();
                    if (invTp == null) continue;
                    tb = invTp.multiply(tb);
                  }
                  bx = tb.tx;
                  by = tb.ty;
                  if (!doesCopyX) {
                    bx = dstLocal ? 0.0 : ax;
                  } else {
                    bx *= copyFactorX;
                    if (offset) bx += baseLocalTfs[ownerIdx].posX;
                  }
                  if (!doesCopyY) {
                    by = dstLocal ? 0.0 : ay;
                  } else {
                    by *= copyFactorY;
                    if (offset) by += baseLocalTfs[ownerIdx].posY;
                  }
                  if (dstLocal) {
                    (bx, by) = parentWorldOf(ownerIdx).apply(bx, by);
                  }
                }
                if (minMaxLocal) {
                  final Affine2D? invOp = parentWorldOf(ownerIdx).invert();
                  if (invOp == null) continue;
                  (bx, by) = invOp.apply(bx, by);
                }
                if (hasMaxX && bx > maxValX) bx = maxValX;
                if (hasMinX && bx < minValX) bx = minValX;
                if (hasMaxY && by > maxValY) by = maxValY;
                if (hasMinY && by < minValY) by = minValY;
                if (minMaxLocal) {
                  (bx, by) = parentWorldOf(ownerIdx).apply(bx, by);
                }
                final double ti = 1.0 - strength;
                commitWorld(
                  ownerIdx,
                  Affine2D(
                    ow.a,
                    ow.b,
                    ow.c,
                    ow.d,
                    ax * ti + bx * strength,
                    ay * ti + by * strength,
                  ),
                );

              case RiveTypeKey.rotationConstraint:
                // Exact Rive `RotationConstraint.constrain`
                final bool srcLocal =
                    co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
                final bool dstLocal =
                    co.u32(RivePropKey.constraintDestSpace, 0) == 1;
                final bool minMaxLocal =
                    co.u32(RivePropKey.constraintMinMaxSpace, 0) == 1;
                final bool doesCopy =
                    co.u32(RivePropKey.constraintDoesCopy, 1) != 0;
                final double copyFactor =
                    co.flt(RivePropKey.constraintCopyFactor, 1.0);
                final bool offset =
                    co.u32(RivePropKey.constraintOffset, 0) != 0;
                final bool hasMin = co.u32(RivePropKey.constraintMin, 0) != 0;
                final bool hasMax = co.u32(RivePropKey.constraintMax, 0) != 0;
                final double minVal =
                    co.flt(RivePropKey.constraintMinValue, 0.0);
                final double maxVal =
                    co.flt(RivePropKey.constraintMaxValue, 0.0);

                final compA = _decomposeAffine(world[ownerIdx]);
                double rotB = compA.rotation;
                if (targetIdx > 0 && targetIdx < sceneEnd) {
                  Affine2D tb = world[targetIdx];
                  if (srcLocal) {
                    final Affine2D? invTp = parentWorldOf(targetIdx).invert();
                    if (invTp == null) continue;
                    tb = invTp.multiply(tb);
                  }
                  final compB0 = _decomposeAffine(tb);
                  rotB = compB0.rotation;
                  if (!doesCopy) {
                    rotB = dstLocal ? 0.0 : compA.rotation;
                  } else {
                    rotB *= copyFactor;
                    if (offset) rotB += baseLocalTfs[ownerIdx].rotation;
                  }
                  if (dstLocal) {
                    final Affine2D recomposed =
                        parentWorldOf(ownerIdx).multiply(
                      _composeAffine(
                        x: compB0.x,
                        y: compB0.y,
                        scaleX: compB0.scaleX,
                        scaleY: compB0.scaleY,
                        rotation: rotB,
                        skew: compB0.skew,
                      ),
                    );
                    rotB = _decomposeAffine(recomposed).rotation;
                  }
                }
                if (minMaxLocal) {
                  final Affine2D? invOp = parentWorldOf(ownerIdx).invert();
                  if (invOp == null) continue;
                  final Affine2D inLocal = invOp.multiply(
                    _composeAffine(
                      x: compA.x,
                      y: compA.y,
                      scaleX: compA.scaleX,
                      scaleY: compA.scaleY,
                      rotation: rotB,
                      skew: compA.skew,
                    ),
                  );
                  rotB = _decomposeAffine(inLocal).rotation;
                }
                if (hasMax && rotB > maxVal) rotB = maxVal;
                if (hasMin && rotB < minVal) rotB = minVal;
                if (minMaxLocal) {
                  final Affine2D backW = parentWorldOf(ownerIdx).multiply(
                    _composeAffine(
                      x: 0.0,
                      y: 0.0,
                      scaleX: 1.0,
                      scaleY: 1.0,
                      rotation: rotB,
                    ),
                  );
                  rotB = _decomposeAffine(backW).rotation;
                }
                final double diff = _wrapAngleDiff(compA.rotation, rotB);
                commitWorld(
                  ownerIdx,
                  _composeAffine(
                    x: compA.x,
                    y: compA.y,
                    scaleX: compA.scaleX,
                    scaleY: compA.scaleY,
                    rotation: compA.rotation + diff * strength,
                    skew: compA.skew,
                  ),
                );

              case RiveTypeKey.scaleConstraint:
                // Exact Rive `ScaleConstraint.constrain`
                final bool srcLocal =
                    co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
                final bool dstLocal =
                    co.u32(RivePropKey.constraintDestSpace, 0) == 1;
                final bool minMaxLocal =
                    co.u32(RivePropKey.constraintMinMaxSpace, 0) == 1;
                final bool doesCopyX =
                    co.u32(RivePropKey.constraintDoesCopy, 1) != 0;
                final bool doesCopyY =
                    co.u32(RivePropKey.constraintDoesCopyY, 1) != 0;
                final double copyFactorX =
                    co.flt(RivePropKey.constraintCopyFactor, 1.0);
                final double copyFactorY =
                    co.flt(RivePropKey.constraintCopyFactorY, 1.0);
                final bool offset =
                    co.u32(RivePropKey.constraintOffset, 0) != 0;
                final bool hasMinX = co.u32(RivePropKey.constraintMin, 0) != 0;
                final bool hasMaxX = co.u32(RivePropKey.constraintMax, 0) != 0;
                final bool hasMinY = co.u32(RivePropKey.constraintMinY, 0) != 0;
                final bool hasMaxY = co.u32(RivePropKey.constraintMaxY, 0) != 0;
                final double minValX =
                    co.flt(RivePropKey.constraintMinValue, 0.0);
                final double maxValX =
                    co.flt(RivePropKey.constraintMaxValue, 0.0);
                final double minValY =
                    co.flt(RivePropKey.constraintMinValueY, 0.0);
                final double maxValY =
                    co.flt(RivePropKey.constraintMaxValueY, 0.0);

                final compA = _decomposeAffine(world[ownerIdx]);
                double sxB = compA.scaleX, syB = compA.scaleY;
                if (targetIdx > 0 && targetIdx < sceneEnd) {
                  Affine2D tb = world[targetIdx];
                  if (srcLocal) {
                    final Affine2D? invTp = parentWorldOf(targetIdx).invert();
                    if (invTp == null) continue;
                    tb = invTp.multiply(tb);
                  }
                  final compB0 = _decomposeAffine(tb);
                  sxB = compB0.scaleX;
                  syB = compB0.scaleY;
                  if (!doesCopyX) {
                    sxB = dstLocal ? 1.0 : compA.scaleX;
                  } else {
                    sxB *= copyFactorX;
                    if (offset) sxB *= baseLocalTfs[ownerIdx].scaleX;
                  }
                  if (!doesCopyY) {
                    syB = dstLocal ? 1.0 : compA.scaleY;
                  } else {
                    syB *= copyFactorY;
                    if (offset) syB *= baseLocalTfs[ownerIdx].scaleY;
                  }
                  if (dstLocal) {
                    final compW = _decomposeAffine(
                      parentWorldOf(ownerIdx).multiply(
                        _composeAffine(
                          x: compB0.x,
                          y: compB0.y,
                          scaleX: sxB,
                          scaleY: syB,
                          rotation: compB0.rotation,
                          skew: compB0.skew,
                        ),
                      ),
                    );
                    sxB = compW.scaleX;
                    syB = compW.scaleY;
                  }
                }
                if (minMaxLocal) {
                  final Affine2D? invOp = parentWorldOf(ownerIdx).invert();
                  if (invOp == null) continue;
                  final compL = _decomposeAffine(
                    invOp.multiply(
                      _composeAffine(
                        x: compA.x,
                        y: compA.y,
                        scaleX: sxB,
                        scaleY: syB,
                        rotation: compA.rotation,
                        skew: compA.skew,
                      ),
                    ),
                  );
                  sxB = compL.scaleX;
                  syB = compL.scaleY;
                }
                if (hasMaxX && sxB > maxValX) sxB = maxValX;
                if (hasMinX && sxB < minValX) sxB = minValX;
                if (hasMaxY && syB > maxValY) syB = maxValY;
                if (hasMinY && syB < minValY) syB = minValY;
                if (minMaxLocal) {
                  final compW = _decomposeAffine(
                    parentWorldOf(ownerIdx).multiply(
                      _composeAffine(
                        x: 0.0,
                        y: 0.0,
                        scaleX: sxB,
                        scaleY: syB,
                        rotation: 0.0,
                      ),
                    ),
                  );
                  sxB = compW.scaleX;
                  syB = compW.scaleY;
                }
                final double ti = 1.0 - strength;
                commitWorld(
                  ownerIdx,
                  _composeAffine(
                    x: compA.x,
                    y: compA.y,
                    scaleX: compA.scaleX * ti + sxB * strength,
                    scaleY: compA.scaleY * ti + syB * strength,
                    rotation: compA.rotation,
                    skew: compA.skew,
                  ),
                );

              case RiveTypeKey.transformConstraint:
                if (targetIdx <= 0 || targetIdx >= sceneEnd) continue;
                final bool srcLocal =
                    co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
                final bool dstLocal =
                    co.u32(RivePropKey.constraintDestSpace, 0) == 1;
                final double originX =
                    co.flt(RivePropKey.constraintOriginX, 0.0);
                final double originY =
                    co.flt(RivePropKey.constraintOriginY, 0.0);
                // Per `package:rive` `TransformConstraint.targetTransform`,
                // `originX`/`originY` are normalized `[0, 1]` fractions of
                // `target.constraintBounds` (`LayoutComponent`, `Artboard`,
                // loaded `Text`; collapsed `0x0` for plain `Node`/`Bone`/`Shape`).
                final (double cbL, double cbT, double cbW, double cbH) =
                    _constraintTargetBounds(abObjs, targetIdx);
                final double oxPx = cbL + cbW * originX;
                final double oyPx = cbT + cbH * originY;
                Affine2D tb = world[targetIdx];
                if (oxPx != 0.0 || oyPx != 0.0) {
                  tb = Affine2D(
                    tb.a,
                    tb.b,
                    tb.c,
                    tb.d,
                    tb.tx + tb.a * oxPx + tb.c * oyPx,
                    tb.ty + tb.b * oxPx + tb.d * oyPx,
                  );
                }
                if (srcLocal) {
                  final Affine2D? invTp = parentWorldOf(targetIdx).invert();
                  if (invTp == null) continue;
                  tb = invTp.multiply(tb);
                }
                if (dstLocal) {
                  tb = parentWorldOf(ownerIdx).multiply(tb);
                }
                final compA = _decomposeAffine(world[ownerIdx]);
                final compB = _decomposeAffine(tb);
                final double ti = 1.0 - strength;
                final double rotDiff =
                    _wrapAngleDiff(compA.rotation, compB.rotation);
                commitWorld(
                  ownerIdx,
                  _composeAffine(
                    x: compA.x * ti + compB.x * strength,
                    y: compA.y * ti + compB.y * strength,
                    scaleX: compA.scaleX * ti + compB.scaleX * strength,
                    scaleY: compA.scaleY * ti + compB.scaleY * strength,
                    rotation: compA.rotation + rotDiff * strength,
                    skew: compA.skew * ti + compB.skew * strength,
                  ),
                );
              case RiveTypeKey.distanceConstraint:
                if (targetIdx <= 0 || targetIdx >= sceneEnd) continue;
                final double desiredD =
                    co.flt(RivePropKey.distanceConstraintDist, 100.0);
                final int mode = co.u32(RivePropKey.distanceConstraintMode, 0);
                final bool srcLocal =
                    co.u32(RivePropKey.constraintSourceSpace, 0) == 1;
                final bool dstLocal =
                    co.u32(RivePropKey.constraintDestSpace, 0) == 1;
                final Affine2D ow = world[ownerIdx];
                double ox = ow.tx, oy = ow.ty;
                if (dstLocal) {
                  final Affine2D? invOp = parentWorldOf(ownerIdx).invert();
                  if (invOp == null) continue;
                  final Affine2D ol = invOp.multiply(ow);
                  ox = ol.tx;
                  oy = ol.ty;
                }
                Affine2D tw = world[targetIdx];
                if (srcLocal) {
                  final Affine2D? invTp = parentWorldOf(targetIdx).invert();
                  if (invTp == null) continue;
                  tw = invTp.multiply(tw);
                }
                final double tx = tw.tx, ty = tw.ty;
                final double dx = ox - tx, dy = oy - ty;
                final double curD = math.sqrt(dx * dx + dy * dy);
                double nextD = curD;
                if (mode == 0 && curD > desiredD) nextD = desiredD; // limit
                if (mode == 1 && curD < desiredD) nextD = desiredD; // min
                if (mode == 2) nextD = desiredD; // exact
                if ((nextD - curD).abs() > 1e-4) {
                  final double ux = curD > 1e-5 ? dx / curD : 1.0;
                  final double uy = curD > 1e-5 ? dy / curD : 0.0;
                  double nx = ox + ((tx + ux * nextD) - ox) * strength;
                  double ny = oy + ((ty + uy * nextD) - oy) * strength;
                  if (dstLocal) {
                    (nx, ny) = parentWorldOf(ownerIdx).apply(nx, ny);
                  }
                  commitWorld(
                    ownerIdx,
                    Affine2D(ow.a, ow.b, ow.c, ow.d, nx, ny),
                  );
                }
              case RiveTypeKey.followPathConstraint:
                break;
            }
          }
        }
      }

      applyNonFollowPathConstraints();

      // Pass 2: Evaluate FollowPathConstraints after IK/constraints so
      // hidden or skinned guide paths (`Shape` -> child `PointsPath`s, even
      // with `pathFlags & 1 != 0`) are sampled using exact post-skinning
      // world-space arc-length parameterization.
      final Set<int> movedByFollowPath = <int>{};
      for (final int ownerIdx in sortedConstraintOwners) {
        if (ownerIdx <= 0 || ownerIdx >= sceneEnd) continue;
        for (final int cIdx
            in constraintsByOwnerObj[ownerIdx] ?? const <int>[]) {
          final _RivObject co = abObjs[cIdx];
          if (co.typeKey != RiveTypeKey.followPathConstraint) continue;
          if (liveFollowPathConstraintObjs.contains(cIdx)) continue;
          final double strength = evalConstraintScalar(
            cIdx,
            RivePropKey.constraintStrength,
            f,
            co.flt(RivePropKey.constraintStrength, 1.0),
            ignoreTracks: ignoreTracks,
          );
          if (strength.abs() <= 1e-4) continue;
          final int targetIdx = co.u32(RivePropKey.constraintTargetId, -1);
          if (targetIdx <= 0 || targetIdx >= sceneEnd) continue;

          // Resolve Shape -> child path(s), or direct Path target.
          final List<int> pathObjs =
              abObjs[targetIdx].typeKey == RiveTypeKey.shape
                  ? (pathsByShapeObj[targetIdx] ?? const <int>[])
                  : <int>[targetIdx];
          final List<(double, double)> worldPts = <(double, double)>[];
          for (final int pObj in pathObjs) {
            if (pObj <= 0 || pObj >= sceneEnd) continue;
            final _RivObject po = abObjs[pObj];
            final int pShapeObj = abObjs[targetIdx].typeKey == RiveTypeKey.shape
                ? targetIdx
                : po.u32(RivePropKey.parentId, 0);
            final int? skinObjIdx = skinByPathObj[pObj];
            if (po.typeKey == RiveTypeKey.pointsPath) {
              final bool closed = po.u32(RivePropKey.isClosed, 0) != 0;
              final List<int> vIdxs = verticesByPathObj[pObj] ?? const <int>[];
              if (vIdxs.isEmpty) continue;
              final List<_RiveVertex> verts = <_RiveVertex>[];
              if (skinObjIdx != null) {
                final _RivObject sk = abObjs[skinObjIdx];
                final Affine2D sMat = Affine2D(
                  sk.flt(RivePropKey.skinXx, 1.0),
                  sk.flt(RivePropKey.skinYx, 0.0),
                  sk.flt(RivePropKey.skinXy, 0.0),
                  sk.flt(RivePropKey.skinYy, 1.0),
                  sk.flt(RivePropKey.skinTx, 0.0),
                  sk.flt(RivePropKey.skinTy, 0.0),
                );
                final List<(int, Affine2D)> tList = <(int, Affine2D)>[];
                for (final int tObj
                    in tendonsBySkinObj[skinObjIdx] ?? const <int>[]) {
                  final _RivObject to = abObjs[tObj];
                  final int bObj = to.u32(RivePropKey.tendonBoneId, 0);
                  final Affine2D bindM = Affine2D(
                    to.flt(RivePropKey.tendonTx, 0.0) == 0.0 &&
                            to.flt(RivePropKey.tendonXx, 1.0) == 0.0
                        ? 1.0
                        : to.flt(RivePropKey.tendonXx, 1.0),
                    to.flt(RivePropKey.tendonYx, 0.0),
                    to.flt(RivePropKey.tendonXy, 0.0),
                    to.flt(RivePropKey.tendonYy, 1.0),
                    to.flt(RivePropKey.tendonTx, 0.0),
                    to.flt(RivePropKey.tendonTy, 0.0),
                  );
                  tList.add((bObj, bindM.invert() ?? Affine2D.identity));
                }
                final List<Affine2D> boneMats = <Affine2D>[
                  Affine2D.identity,
                  for (final (int bObj, Affine2D invB) in tList)
                    ((bObj > 0 && bObj < sceneEnd)
                            ? world[bObj]
                            : Affine2D.identity)
                        .multiply(invB),
                ];
                (double, double) deformToWorld(
                  double px,
                  double py,
                  int idxWord,
                  int valWord,
                ) {
                  final (double sx, double sy) = sMat.apply(px, py);
                  double wx = 0.0, wy = 0.0, wSum = 0.0;
                  for (int slot = 0; slot < 4; slot++) {
                    final int wByte = (valWord >>> (slot * 8)) & 0xFF;
                    if (wByte == 0) continue;
                    final int bIdx = (idxWord >>> (slot * 8)) & 0xFF;
                    final double wf = wByte / 255.0;
                    final Affine2D bm = (bIdx < boneMats.length)
                        ? boneMats[bIdx]
                        : Affine2D.identity;
                    final (double bx, double by) = bm.apply(sx, sy);
                    wx += bx * wf;
                    wy += by * wf;
                    wSum += wf;
                  }
                  if (wSum <= 1e-5) {
                    return world[pShapeObj].apply(px, py);
                  }
                  return (wx, wy);
                }

                for (final int vi in vIdxs) {
                  final _RiveVertex bv = _vertexFromObj(abObjs[vi]);
                  final int? wObj = weightByVertexObj[vi];
                  if (wObj == null) {
                    final (double wx, double wy) =
                        world[pShapeObj].apply(bv.x, bv.y);
                    verts.add(_RiveVertex.straight(wx, wy, bv.radius));
                    continue;
                  }
                  final _RivObject wo = abObjs[wObj];
                  final int wVals = wo.u32(RivePropKey.weightValues, 255);
                  final int wIdxs = wo.u32(RivePropKey.weightIndices, 1);
                  final (double wx, double wy) =
                      deformToWorld(bv.x, bv.y, wIdxs, wVals);
                  if (bv.isCubic) {
                    final int inV = wo.typeKey == RiveTypeKey.cubicWeight
                        ? wo.u32(RivePropKey.cubicWeightInValues, 255)
                        : wVals;
                    final int inI = wo.typeKey == RiveTypeKey.cubicWeight
                        ? wo.u32(RivePropKey.cubicWeightInIndices, 1)
                        : wIdxs;
                    final int outV = wo.typeKey == RiveTypeKey.cubicWeight
                        ? wo.u32(RivePropKey.cubicWeightOutValues, 255)
                        : wVals;
                    final int outI = wo.typeKey == RiveTypeKey.cubicWeight
                        ? wo.u32(RivePropKey.cubicWeightOutIndices, 1)
                        : wIdxs;
                    final (double inX, double inY) =
                        deformToWorld(bv.inX, bv.inY, inI, inV);
                    final (double outX, double outY) =
                        deformToWorld(bv.outX, bv.outY, outI, outV);
                    verts.add(_RiveVertex.cubic(wx, wy, inX, inY, outX, outY));
                  } else {
                    verts.add(_RiveVertex.straight(wx, wy, bv.radius));
                  }
                }
                final (List<int> verbs, List<double> coords) =
                    _buildExactRiveVerticesPath(verts, closed);
                final List<List<(double, double)>> polys =
                    flattenGeometryToPolygons(
                  IrGeometry(
                    kind: GeometryKind.staticPath,
                    verbs: verbs,
                    coordinates: coords,
                  ),
                );
                if (polys.isNotEmpty) worldPts.addAll(polys.first);
              } else {
                for (final int vi in vIdxs) {
                  verts.add(_vertexFromObj(abObjs[vi]));
                }
                final (List<int> verbs, List<double> coords) =
                    _buildExactRiveVerticesPath(verts, closed);
                world[pObj].applyToCoordinates(coords);
                final List<List<(double, double)>> polys =
                    flattenGeometryToPolygons(
                  IrGeometry(
                    kind: GeometryKind.staticPath,
                    verbs: verbs,
                    coordinates: coords,
                  ),
                );
                if (polys.isNotEmpty) worldPts.addAll(polys.first);
              }
            } else {
              final int? pathGid = geomIdByObjIdx[pObj];
              if (pathGid != null && pathGid < doc.geometries.length) {
                final List<List<(double, double)>> polys =
                    flattenGeometryToPolygons(doc.geometries[pathGid]);
                if (polys.isNotEmpty) {
                  for (final (double lx, double ly) in polys.first) {
                    worldPts.add(world[pShapeObj].apply(lx, ly));
                  }
                }
              }
            }
            final bool pathClosed =
                abObjs[pObj].typeKey != RiveTypeKey.pointsPath ||
                    abObjs[pObj].u32(RivePropKey.isClosed, 0) != 0;
            if (pathClosed && worldPts.length >= 2) {
              final double clDx = worldPts.last.$1 - worldPts.first.$1;
              final double clDy = worldPts.last.$2 - worldPts.first.$2;
              if (clDx * clDx + clDy * clDy > 1e-6) {
                worldPts.add(worldPts.first);
              }
            }
          }

          if (worldPts.length >= 2) {
            final List<double> cumLen =
                List<double>.filled(worldPts.length, 0.0);
            double totalLen = 0.0;
            for (int pi = 1; pi < worldPts.length; pi++) {
              final double dx = worldPts[pi].$1 - worldPts[pi - 1].$1;
              final double dy = worldPts[pi].$2 - worldPts[pi - 1].$2;
              totalLen += math.sqrt(dx * dx + dy * dy);
              cumLen[pi] = totalLen;
            }
            final double rawDist = evalConstraintScalar(
              cIdx,
              RivePropKey.followPathDistance,
              f,
              co.flt(RivePropKey.followPathDistance, 0.0),
              ignoreTracks: ignoreTracks,
            );
            // Rive wraps negative/overflow distance modulo 1.0 when > 1 or < 0,
            // keeping 1.0 exact at the end of an open path.
            final double frac = rawDist == 1.0
                ? 1.0
                : (rawDist < 0.0 || rawDist > 1.0)
                    ? ((rawDist % 1.0) + 1.0) % 1.0
                    : rawDist;
            final double targetDist = frac * totalLen;
            int seg = 0;
            while (
                seg + 1 < worldPts.length - 1 && cumLen[seg + 1] < targetDist) {
              seg++;
            }
            final double segLen = cumLen[seg + 1] - cumLen[seg];
            final double u = segLen > 1e-6
                ? ((targetDist - cumLen[seg]) / segLen).clamp(0.0, 1.0)
                : 0.0;
            final double wx = worldPts[seg].$1 +
                (worldPts[seg + 1].$1 - worldPts[seg].$1) * u;
            final double wy = worldPts[seg].$2 +
                (worldPts[seg + 1].$2 - worldPts[seg].$2) * u;
            final double tanX = worldPts[seg + 1].$1 - worldPts[seg].$1;
            final double tanY = worldPts[seg + 1].$2 - worldPts[seg].$2;
            final bool orient = evalConstraintBool(
              cIdx,
              RivePropKey.followPathOrient,
              f,
              co.u32(RivePropKey.followPathOrient, 1) != 0,
              ignoreTracks: ignoreTracks,
            );
            final bool offset = co.u32(RivePropKey.followPathOffset, 0) != 0;
            final double dstX = offset ? wx + baseLocalTfs[ownerIdx].posX : wx;
            final double dstY = offset ? wy + baseLocalTfs[ownerIdx].posY : wy;
            final Affine2D ow = world[ownerIdx];
            final double outX = ow.tx + (dstX - ow.tx) * strength;
            final double outY = ow.ty + (dstY - ow.ty) * strength;
            if (orient && (tanX * tanX + tanY * tanY) > 1e-8) {
              final compA = _decomposeAffine(ow);
              final double targetRot = math.atan2(tanY, tanX);
              final double rot = compA.rotation +
                  _wrapAngleDiff(compA.rotation, targetRot) * strength;
              commitWorld(
                ownerIdx,
                _composeAffine(
                  x: outX,
                  y: outY,
                  scaleX: compA.scaleX,
                  scaleY: compA.scaleY,
                  rotation: rot,
                  skew: compA.skew,
                ),
              );
              movedByFollowPath.add(ownerIdx);
            } else {
              commitWorld(
                ownerIdx,
                Affine2D(ow.a, ow.b, ow.c, ow.d, outX, outY),
              );
              movedByFollowPath.add(ownerIdx);
            }
          }
        }
      }
      if (movedByFollowPath.isNotEmpty) {
        applyNonFollowPathConstraints(movedTargets: movedByFollowPath);
      }
      return world;
    }

    // Precompute world matrices once across all sampled frames, plus the true
    // artboard rest pose (ignoring clip tracks) for base geometry/transforms
    // and shared-ancestor no-op detection.
    final List<List<Affine2D>> worldsByFrame = <List<Affine2D>>[
      for (final double f in sampleFrames) evalWorldMatricesAt(f),
    ];
    final List<Affine2D> restWorld =
        evalWorldMatricesAt(0.0, ignoreTracks: true);

    // Measure post-skinning world arc lengths for Shapes/Paths with
    // target-to-source `prop 781` (pathLength) DataBindings (e.g. `Chest`
    // measuring `BoneTopDistance` / `BoneBottomLeftDistance` /
    // `BoneTopLeftDistance` under responsive Flexbox layout for `itemsList`).
    if (isPrimaryAnim && measuredPathLengthsOut != null) {
      for (int objIdx = 0; objIdx < sceneEnd; objIdx++) {
        final _RivObject o = abObjs[objIdx];
        if (o.dataBinds.isEmpty) continue;
        final int tk = o.typeKey;
        if (tk != RiveTypeKey.shape && tk != RiveTypeKey.pointsPath) continue;
        for (final _RivObject db in o.dataBinds) {
          if ((db.u32(587, 0) & 1) == 0) continue; // target-to-source only
          if (db.u32(586, -1) != 781) continue; // path length
          final List<int> path = db.pathIds(588);
          if (!_isValidVmPath(doc, path)) continue;
          final List<int> pathObjs = tk == RiveTypeKey.shape
              ? (pathsByShapeObj[objIdx] ?? const <int>[])
              : <int>[objIdx];
          double totalLen = 0.0;
          for (final int pObj in pathObjs) {
            if (pObj <= 0 || pObj >= sceneEnd) continue;
            final _RivObject po = abObjs[pObj];
            if (po.typeKey != RiveTypeKey.pointsPath) continue;
            final int pShapeObj = tk == RiveTypeKey.shape
                ? objIdx
                : po.u32(RivePropKey.parentId, 0);
            final bool closed = po.u32(RivePropKey.isClosed, 0) != 0;
            final List<int> vIdxs = verticesByPathObj[pObj] ?? const <int>[];
            if (vIdxs.isEmpty) continue;
            final List<_RiveVertex> verts = <_RiveVertex>[];
            final int? skinObjIdx = skinByPathObj[pObj];
            if (skinObjIdx != null) {
              final _RivObject sk = abObjs[skinObjIdx];
              final Affine2D sMat = Affine2D(
                sk.flt(RivePropKey.skinXx, 1.0),
                sk.flt(RivePropKey.skinYx, 0.0),
                sk.flt(RivePropKey.skinXy, 0.0),
                sk.flt(RivePropKey.skinYy, 1.0),
                sk.flt(RivePropKey.skinTx, 0.0),
                sk.flt(RivePropKey.skinTy, 0.0),
              );
              final List<Affine2D> boneMats = <Affine2D>[Affine2D.identity];
              for (final int tObj
                  in tendonsBySkinObj[skinObjIdx] ?? const <int>[]) {
                final _RivObject to = abObjs[tObj];
                final int bObj = to.u32(RivePropKey.tendonBoneId, 0);
                final Affine2D bindM = Affine2D(
                  to.flt(RivePropKey.tendonTx, 0.0) == 0.0 &&
                          to.flt(RivePropKey.tendonXx, 1.0) == 0.0
                      ? 1.0
                      : to.flt(RivePropKey.tendonXx, 1.0),
                  to.flt(RivePropKey.tendonYx, 0.0),
                  to.flt(RivePropKey.tendonXy, 0.0),
                  to.flt(RivePropKey.tendonYy, 1.0),
                  to.flt(RivePropKey.tendonTx, 0.0),
                  to.flt(RivePropKey.tendonTy, 0.0),
                );
                final Affine2D invB = bindM.invert() ?? Affine2D.identity;
                boneMats.add(
                  ((bObj > 0 && bObj < sceneEnd)
                          ? restWorld[bObj]
                          : Affine2D.identity)
                      .multiply(invB),
                );
              }
              (double, double) deform(double px, double py, int iw, int vw) {
                final (double sx, double sy) = sMat.apply(px, py);
                double wx = 0.0, wy = 0.0, wSum = 0.0;
                for (int slot = 0; slot < 4; slot++) {
                  final int wb = (vw >>> (slot * 8)) & 0xFF;
                  if (wb == 0) continue;
                  final int bi = (iw >>> (slot * 8)) & 0xFF;
                  final double wf = wb / 255.0;
                  final Affine2D bm =
                      bi < boneMats.length ? boneMats[bi] : Affine2D.identity;
                  final (double bx, double by) = bm.apply(sx, sy);
                  wx += bx * wf;
                  wy += by * wf;
                  wSum += wf;
                }
                if (wSum <= 1e-5) return restWorld[pShapeObj].apply(px, py);
                return (wx, wy);
              }

              for (final int vi in vIdxs) {
                final _RiveVertex bv = _vertexFromObj(abObjs[vi]);
                final int? wObj = weightByVertexObj[vi];
                if (wObj == null) {
                  final (double wx, double wy) =
                      restWorld[pShapeObj].apply(bv.x, bv.y);
                  verts.add(_RiveVertex.straight(wx, wy, bv.radius));
                  continue;
                }
                final _RivObject wo = abObjs[wObj];
                final int wVals = wo.u32(RivePropKey.weightValues, 255);
                final int wIdxs = wo.u32(RivePropKey.weightIndices, 1);
                final (double wx, double wy) = deform(bv.x, bv.y, wIdxs, wVals);
                if (bv.isCubic) {
                  final int inV = wo.typeKey == RiveTypeKey.cubicWeight
                      ? wo.u32(RivePropKey.cubicWeightInValues, 255)
                      : wVals;
                  final int inI = wo.typeKey == RiveTypeKey.cubicWeight
                      ? wo.u32(RivePropKey.cubicWeightInIndices, 1)
                      : wIdxs;
                  final int outV = wo.typeKey == RiveTypeKey.cubicWeight
                      ? wo.u32(RivePropKey.cubicWeightOutValues, 255)
                      : wVals;
                  final int outI = wo.typeKey == RiveTypeKey.cubicWeight
                      ? wo.u32(RivePropKey.cubicWeightOutIndices, 1)
                      : wIdxs;
                  final (double inX, double inY) =
                      deform(bv.inX, bv.inY, inI, inV);
                  final (double outX, double outY) =
                      deform(bv.outX, bv.outY, outI, outV);
                  verts.add(_RiveVertex.cubic(wx, wy, inX, inY, outX, outY));
                } else {
                  verts.add(_RiveVertex.straight(wx, wy, bv.radius));
                }
              }
            } else {
              for (final int vi in vIdxs) {
                final _RiveVertex bv = _vertexFromObj(abObjs[vi]);
                final (double wx, double wy) =
                    restWorld[pObj].apply(bv.x, bv.y);
                verts.add(_RiveVertex.straight(wx, wy, bv.radius));
              }
            }
            final (List<int> verbs, List<double> coords) =
                _buildExactRiveVerticesPath(verts, closed);
            double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
            int ci = 0;
            for (final int v in verbs) {
              switch (v) {
                case PathVerb.moveTo:
                  if (ci + 2 <= coords.length) {
                    cx = sx = coords[ci];
                    cy = sy = coords[ci + 1];
                  }
                  ci += 2;
                case PathVerb.lineTo:
                  if (ci + 2 <= coords.length) {
                    final double nx = coords[ci], ny = coords[ci + 1];
                    totalLen += math
                        .sqrt((nx - cx) * (nx - cx) + (ny - cy) * (ny - cy));
                    cx = nx;
                    cy = ny;
                  }
                  ci += 2;
                case PathVerb.cubicTo:
                  if (ci + 6 <= coords.length) {
                    final double x1 = coords[ci], y1 = coords[ci + 1];
                    final double x2 = coords[ci + 2], y2 = coords[ci + 3];
                    final double x3 = coords[ci + 4], y3 = coords[ci + 5];
                    double px = cx, py = cy;
                    const int segs = 16;
                    for (int s = 1; s <= segs; s++) {
                      final double t = s / segs;
                      final double mt = 1.0 - t;
                      final double bx = mt * mt * mt * cx +
                          3.0 * mt * mt * t * x1 +
                          3.0 * mt * t * t * x2 +
                          t * t * t * x3;
                      final double by = mt * mt * mt * cy +
                          3.0 * mt * mt * t * y1 +
                          3.0 * mt * t * t * y2 +
                          t * t * t * y3;
                      totalLen += math
                          .sqrt((bx - px) * (bx - px) + (by - py) * (by - py));
                      px = bx;
                      py = by;
                    }
                    cx = x3;
                    cy = y3;
                  }
                  ci += 6;
                case PathVerb.close:
                  totalLen +=
                      math.sqrt((sx - cx) * (sx - cx) + (sy - cy) * (sy - cy));
                  cx = sx;
                  cy = sy;
              }
            }
          }
          if (totalLen > 1e-3) {
            measuredPathLengthsOut[(path[0], path[1])] = totalLen;
          }
        }
      }
    }

    // Helper: check whether `startObj`, any of its ancestors (optionally
    // stopping at a shared LCA `stopAnc`), or any constraint target
    // (transitively) has a transform track in `anim`. Ignoring non-transform
    // properties (like `opacity`/`visible`) and shared-ancestor no-op
    // transforms prevents unrelated state-machine layers (e.g. skin opacity or
    // root bounce layers) from clobbering active locomotion layers!
    bool isTransformProp(AnimatedProperty p) =>
        p == AnimatedProperty.positionX ||
        p == AnimatedProperty.positionY ||
        p == AnimatedProperty.rotation ||
        p == AnimatedProperty.scaleX ||
        p == AnimatedProperty.scaleY ||
        p == AnimatedProperty.boneLength ||
        p == AnimatedProperty.affineMatrix;

    final Set<int> animatedNodeIds = <int>{
      for (final (int nid, AnimatedProperty p) in nodeTracks.keys)
        if (isTransformProp(p)) nid,
    };
    final Set<int> rawAnimatedObjIds = <int>{
      for (final (int oid, AnimatedProperty _) in rawObjTracks.keys) oid,
    };

    List<int> ancestorChainOf(int objIdx) {
      final List<int> rev = <int>[];
      final Set<int> seen = <int>{};
      int cur = objIdx;
      while (cur >= 0 && cur < sceneEnd && seen.add(cur)) {
        rev.add(cur);
        if (cur == 0) break;
        cur = abObjs[cur].u32(RivePropKey.parentId, 0);
      }
      if (rev.isEmpty || rev.last != 0) rev.add(0);
      return rev.reversed.toList(growable: false);
    }

    int lcaOfObjs(Iterable<int> objs) {
      List<int>? common;
      for (final int o in objs) {
        if (o <= 0 || o >= sceneEnd) continue;
        final List<int> chain = ancestorChainOf(o);
        if (common == null) {
          common = List<int>.of(chain);
        } else {
          int k = 0;
          while (
              k < common.length && k < chain.length && common[k] == chain[k]) {
            k++;
          }
          common.length = k;
          if (common.isEmpty) return 0;
        }
      }
      return (common == null || common.isEmpty) ? 0 : common.last;
    }

    final Map<(int, int), bool> affectedMemo = <(int, int), bool>{};
    final Set<(int, int)> affectedVisiting = <(int, int)>{};
    bool isObjAffectedBelowLca(int startObj, int stopAnc) {
      if (startObj <= 0 || startObj >= sceneEnd || startObj == stopAnc) {
        return false;
      }
      final (int, int) key = (startObj, stopAnc);
      final bool? cached = affectedMemo[key];
      if (cached != null) return cached;
      if (!affectedVisiting.add(key)) return false;
      bool res = rawAnimatedObjIds.contains(startObj);
      if (!res) {
        final List<int>? nids = nodeIdsByObjIdx[startObj];
        if (nids != null && nids.any(animatedNodeIds.contains)) {
          res = true;
        }
      }
      if (!res) {
        final int p = abObjs[startObj].u32(RivePropKey.parentId, 0);
        if (p > 0 &&
            p < sceneEnd &&
            p != stopAnc &&
            isObjAffectedBelowLca(p, stopAnc)) {
          res = true;
        }
      }
      if (!res) {
        for (final int cIdx
            in constraintsByOwnerObj[startObj] ?? const <int>[]) {
          final int tgt = abObjs[cIdx].u32(RivePropKey.constraintTargetId, -1);
          if (tgt > 0 &&
              tgt < sceneEnd &&
              isObjAffectedBelowLca(tgt, stopAnc)) {
            res = true;
            break;
          }
          final List<int>? chain = ikChainByConstraintObj[cIdx];
          if (chain != null &&
              chain.any((int b) => isObjAffectedBelowLca(b, stopAnc))) {
            res = true;
            break;
          }
        }
      }
      if (!res) {
        // Also check if this bone is part of any IK chain whose tip has a
        // constrained target animated in `anim`.
        for (final MapEntry<int, List<int>> ce
            in ikChainByConstraintObj.entries) {
          if (ce.value.contains(startObj)) {
            final int tgt =
                abObjs[ce.key].u32(RivePropKey.constraintTargetId, -1);
            if (tgt > 0 &&
                tgt < sceneEnd &&
                isObjAffectedBelowLca(tgt, stopAnc)) {
              res = true;
              break;
            }
          }
        }
      }
      affectedVisiting.remove(key);
      return affectedMemo[key] = res;
    }

    // Bake LBS skinning for every skinned PointsPath
    for (final MapEntry<int, int> entry in skinByPathObj.entries) {
      final int pathObjIdx = entry.key;
      final int skinObjIdx = entry.value;
      final _VertexAnimBinding? binding = vertexAnimByPathObj[pathObjIdx];
      if (binding == null) continue;
      final _RivObject skinObj = abObjs[skinObjIdx];
      final Affine2D skinMat = Affine2D(
        skinObj.flt(RivePropKey.skinXx, 1.0),
        skinObj.flt(RivePropKey.skinXy, 0.0),
        skinObj.flt(RivePropKey.skinYx, 0.0),
        skinObj.flt(RivePropKey.skinYy, 1.0),
        skinObj.flt(RivePropKey.skinTx, 0.0),
        skinObj.flt(RivePropKey.skinTy, 0.0),
      );
      final List<int> tendonObjs =
          tendonsBySkinObj[skinObjIdx] ?? const <int>[];
      if (tendonObjs.isEmpty) continue;

      final List<(int boneObjIdx, Affine2D invBind)> tendons =
          <(int, Affine2D)>[
        for (final int tObj in tendonObjs)
          (
            abObjs[tObj].u32(RivePropKey.tendonBoneId, 0),
            Affine2D(
                  abObjs[tObj].flt(RivePropKey.tendonXx, 1.0),
                  abObjs[tObj].flt(RivePropKey.tendonXy, 0.0),
                  abObjs[tObj].flt(RivePropKey.tendonYx, 0.0),
                  abObjs[tObj].flt(RivePropKey.tendonYy, 1.0),
                  abObjs[tObj].flt(RivePropKey.tendonTx, 0.0),
                  abObjs[tObj].flt(RivePropKey.tendonTy, 0.0),
                ).invert() ??
                Affine2D.identity,
          ),
      ];

      final int shapeObjIdx = abObjs[pathObjIdx].u32(RivePropKey.parentId, 0);
      final bool isUvMesh = abObjs[pathObjIdx].typeKey == RiveTypeKey.mesh;
      final Map<int, Map<int, List<IrKeyframe>>>? vTracks =
          pendingVertexTracks[pathObjIdx];
      final List<IrKeyframe> morphKfs = <IrKeyframe>[];

      // Task 1.3: Detect single-bone rigid skinning (every vertex + cubic
      // handle has 100% weight on one bone and no per-vertex animation). When
      // the owning shape node is a simple unshared leaf without gradients or
      // own transform tracks, lower to a compact 6-float `affineMatrix` track
      // on the shape node and keep the geometry as `staticPath`!
      int? singleBoneIdx;
      if (!isUvMesh &&
          !keyedActualVertexPaths.contains(pathObjIdx) &&
          binding.vertexObjIdxs.isNotEmpty) {
        int? commonBone;
        bool allSingleBone = true;
        int? checkSingleBone(int packedIdxs, int packedVals) {
          int found = -1;
          for (int k = 0; k < 4; k++) {
            final int wByte = (packedVals >>> (k * 8)) & 0xFF;
            if (wByte == 0) continue;
            if (wByte != 255 || found != -1) return null;
            final int bIdx = (packedIdxs >>> (k * 8)) & 0xFF;
            if (bIdx <= 0 || bIdx > tendons.length) return null;
            found = bIdx;
          }
          return found > 0 ? found : null;
        }

        for (final int vObjIdx in binding.vertexObjIdxs) {
          final int? wObjIdx = weightByVertexObj[vObjIdx];
          if (wObjIdx == null) {
            allSingleBone = false;
            break;
          }
          final _RivObject wo = abObjs[wObjIdx];
          final int? bMain = checkSingleBone(
            wo.u32(RivePropKey.weightIndices, 1),
            wo.u32(RivePropKey.weightValues, 255),
          );
          if (bMain == null) {
            allSingleBone = false;
            break;
          }
          if (commonBone == null) {
            commonBone = bMain;
          } else if (commonBone != bMain) {
            allSingleBone = false;
            break;
          }
          if (wo.typeKey == RiveTypeKey.cubicWeight) {
            final int? bIn = checkSingleBone(
              wo.u32(RivePropKey.cubicWeightInIndices, 1),
              wo.u32(RivePropKey.cubicWeightInValues, 255),
            );
            final int? bOut = checkSingleBone(
              wo.u32(RivePropKey.cubicWeightOutIndices, 1),
              wo.u32(RivePropKey.cubicWeightOutValues, 255),
            );
            if (bIn != commonBone || bOut != commonBone) {
              allSingleBone = false;
              break;
            }
          }
        }
        if (allSingleBone && commonBone != null) {
          singleBoneIdx = commonBone;
        }
      }

      int? rigidShapeNid;
      if (singleBoneIdx != null &&
          !keyedTransformObjIds.contains(shapeObjIdx) &&
          !constraintsByOwnerObj.containsKey(shapeObjIdx)) {
        final List<int>? sNids = nodeIdsByObjIdx[shapeObjIdx];
        if (sNids != null && sNids.length == 1) {
          final int sNid = sNids.first;
          final IrComposition comp = doc.compositions[compIdx];
          if (sNid >= 0 && sNid < comp.nodes.length) {
            final IrNode sn = comp.nodes[sNid];
            final bool hasChildren =
                comp.nodes.any((IrNode c) => c.parentId == sNid);
            final bool hasGradient = sn.paintIds.any((int pid) {
              if (pid < 0 || pid >= doc.paints.length) return true;
              return doc.paints[pid].shaderId != null;
            });
            if (sn.kind == NodeKind.shape &&
                sn.geometryIds.length == 1 &&
                sn.geometryIds.first == binding.geometryId &&
                sn.masks.isEmpty &&
                !sn.isMatteSource &&
                !hasChildren &&
                !hasGradient) {
              rigidShapeNid = sNid;
            }
          }
        }
      }

      (double, double) deformPoint(
        double x,
        double y,
        int packedIndices,
        int packedValues,
        List<Affine2D> boneMats,
        Affine2D invShape,
      ) {
        final (double sx, double sy) = skinMat.apply(x, y);
        double xx = 0.0, xy = 0.0, yx = 0.0, yy = 0.0, tx = 0.0, ty = 0.0;
        double wSum = 0.0;
        for (int k = 0; k < 4; k++) {
          final int wByte = (packedValues >>> (k * 8)) & 0xFF;
          if (wByte == 0) continue;
          final int bIdx = (packedIndices >>> (k * 8)) & 0xFF;
          if (bIdx >= boneMats.length) continue;
          final double w = wByte / 255.0;
          final Affine2D bm = boneMats[bIdx];
          xx += bm.a * w;
          xy += bm.b * w;
          yx += bm.c * w;
          yy += bm.d * w;
          tx += bm.tx * w;
          ty += bm.ty * w;
          wSum += w;
        }
        if (wSum < 1e-4) return (x, y);
        final double wx = xx * sx + yx * sy + tx;
        final double wy = xy * sx + yy * sy + ty;
        return invShape.apply(wx, wy);
      }

      // When a multi-path Shape was split onto per-path child `NodeKind.shape`
      // nodes (e.g. Sobo's thumb `PointsPath` with non-zero local transform),
      // both `skinAtWorld` and `IrGeometrySkin.shapeNodeIndex` must invert the
      // actual owning path node's world transform rather than the parent Shape group.
      final List<int>? pathNids = nodeIdsByObjIdx[pathObjIdx];
      final int skinSpaceObjIdx =
          (pathNids != null && pathNids.isNotEmpty) ? pathObjIdx : shapeObjIdx;
      (List<int>, List<double>) skinAtWorld(
        List<Affine2D> world, {
        double? vertexFrame,
      }) {
        final Affine2D shapeWorld =
            (skinSpaceObjIdx > 0 && skinSpaceObjIdx < sceneEnd)
                ? world[skinSpaceObjIdx]
                : Affine2D.identity;
        final Affine2D invShape = shapeWorld.invert() ?? Affine2D.identity;
        // Per Rive `Skin.update`: index 0 is identity (skin root), tendons are 1-based!
        final List<Affine2D> boneMats = <Affine2D>[
          Affine2D.identity,
          for (final (int bObj, Affine2D invBind) in tendons)
            (bObj > 0 && bObj < sceneEnd ? world[bObj] : Affine2D.identity)
                .multiply(invBind),
        ];

        if (isUvMesh) {
          final List<double> meshCoords = <double>[];
          for (final int vObjIdx in binding.vertexObjIdxs) {
            final _RiveVertex baseV = (vertexFrame != null && vTracks != null)
                ? _vertexFromObjAtFrame(
                    abObjs[vObjIdx], vTracks[vObjIdx], vertexFrame)
                : _vertexFromObj(abObjs[vObjIdx]);
            final int? wObjIdx = weightByVertexObj[vObjIdx];
            if (wObjIdx == null) {
              meshCoords
                ..add(baseV.x)
                ..add(baseV.y);
              continue;
            }
            final _RivObject wo = abObjs[wObjIdx];
            final int wVals = wo.u32(RivePropKey.weightValues, 255);
            final int wIdxs = wo.u32(RivePropKey.weightIndices, 1);
            final (double nx, double ny) =
                deformPoint(baseV.x, baseV.y, wIdxs, wVals, boneMats, invShape);
            meshCoords
              ..add(nx)
              ..add(ny);
          }
          return (const <int>[], meshCoords);
        }

        final List<_RiveVertex> deformedVerts = <_RiveVertex>[];
        for (final int vObjIdx in binding.vertexObjIdxs) {
          final _RiveVertex baseV = (vertexFrame != null && vTracks != null)
              ? _vertexFromObjAtFrame(
                  abObjs[vObjIdx], vTracks[vObjIdx], vertexFrame)
              : _vertexFromObj(abObjs[vObjIdx]);
          final int? wObjIdx = weightByVertexObj[vObjIdx];
          if (wObjIdx == null) {
            deformedVerts.add(baseV);
            continue;
          }
          final _RivObject wo = abObjs[wObjIdx];
          final int wVals = wo.u32(RivePropKey.weightValues, 255);
          final int wIdxs = wo.u32(RivePropKey.weightIndices, 1);
          final (double nx, double ny) =
              deformPoint(baseV.x, baseV.y, wIdxs, wVals, boneMats, invShape);
          if (baseV.isCubic) {
            final int inVals = wo.typeKey == RiveTypeKey.cubicWeight
                ? wo.u32(RivePropKey.cubicWeightInValues, 255)
                : wVals;
            final int inIdxs = wo.typeKey == RiveTypeKey.cubicWeight
                ? wo.u32(RivePropKey.cubicWeightInIndices, 1)
                : wIdxs;
            final int outVals = wo.typeKey == RiveTypeKey.cubicWeight
                ? wo.u32(RivePropKey.cubicWeightOutValues, 255)
                : wVals;
            final int outIdxs = wo.typeKey == RiveTypeKey.cubicWeight
                ? wo.u32(RivePropKey.cubicWeightOutIndices, 1)
                : wIdxs;
            final (double inX, double inY) = deformPoint(
              baseV.inX,
              baseV.inY,
              inIdxs,
              inVals,
              boneMats,
              invShape,
            );
            final (double outX, double outY) = deformPoint(
              baseV.outX,
              baseV.outY,
              outIdxs,
              outVals,
              boneMats,
              invShape,
            );
            deformedVerts.add(
              _RiveVertex.cubic(nx, ny, inX, inY, outX, outY),
            );
          } else {
            deformedVerts.add(_RiveVertex.straight(nx, ny, baseV.radius));
          }
        }
        return _buildUniformCubicVerticesPath(
          deformedVerts,
          binding.closed,
          filletMask: binding.filletMask,
        );
      }

      final (List<int> restVerbs, List<double> restCoords) =
          skinAtWorld(restWorld);
      if (isPrimaryAnim && binding.geometryId < doc.geometries.length) {
        if (!isUvMesh) {
          doc.geometries[binding.geometryId].verbs = restVerbs;
        }
        doc.geometries[binding.geometryId].coordinates = restCoords;
      }

      // Task 2.2: Emit native runtime `IrGeometrySkin` instead of baking
      // per-frame vertex morph tracks whenever the skinned path/mesh has no
      // per-vertex keyframe tracks, no animated corner-fillet radii, and no
      // filleted StraightVertex whose adjacent vertices are weighted to
      // different bones (Rive computes corner fillets post-skinning, so
      // deforming corners like Centaur's bowstring or Electrified Button's
      // resized pill must bake post-skinning fillets per frame).
      bool hasDeformingFillet = false;
      if (!isUvMesh) {
        final List<int> vIdxs = binding.vertexObjIdxs;
        final int vn = vIdxs.length;
        int wIdxOf(int vObj) {
          final int? wObj = weightByVertexObj[vObj];
          return wObj == null
              ? 0
              : abObjs[wObj].u32(RivePropKey.weightIndices, 1);
        }

        int wValOf(int vObj) {
          final int? wObj = weightByVertexObj[vObj];
          return wObj == null
              ? 0
              : abObjs[wObj].u32(RivePropKey.weightValues, 255);
        }

        for (int i = 0; i < vn; i++) {
          final int vObj = vIdxs[i];
          final _RiveVertex v = _vertexFromObj(abObjs[vObj]);
          final bool isFillet = !v.isCubic &&
              (binding.closed || (i > 0 && i < vn - 1)) &&
              (v.radius > 0.0 || keyedRadiusVertexObjIds.contains(vObj));
          if (!isFillet) continue;
          if (keyedRadiusVertexObjIds.contains(vObj)) {
            hasDeformingFillet = true;
            break;
          }
          final int prevObj = vIdxs[(i - 1 + vn) % vn];
          final int nextObj = vIdxs[(i + 1) % vn];
          if (wIdxOf(vObj) != wIdxOf(prevObj) ||
              wValOf(vObj) != wValOf(prevObj) ||
              wIdxOf(vObj) != wIdxOf(nextObj) ||
              wValOf(vObj) != wValOf(nextObj)) {
            hasDeformingFillet = true;
            break;
          }
        }
      }
      if (enableNativeSkins &&
          !keyedActualVertexPaths.contains(pathObjIdx) &&
          !hasDeformingFillet &&
          binding.vertexObjIdxs.isNotEmpty) {
        final List<int>? shapeNids = nodeIdsByObjIdx[shapeObjIdx];
        final bool allTendonsHaveNodes = tendons.every(
          ((int, Affine2D) t) =>
              t.$1 > 0 &&
              t.$1 < sceneEnd &&
              (nodeIdsByObjIdx[t.$1]?.isNotEmpty ?? false),
        );
        if (shapeNids != null &&
            shapeNids.isNotEmpty &&
            allTendonsHaveNodes &&
            binding.geometryId < doc.geometries.length) {
          final bool alreadyEmitted = doc.skins.any(
            (IrGeometrySkin s) => s.geometryId == binding.geometryId,
          );
          if (!alreadyEmitted) {
            final List<int> tendonNodes = <int>[
              0, // Artboard root (slot 0 = identity skin root in artboard space)
              for (final (int bObj, Affine2D _) in tendons)
                nodeIdsByObjIdx[bObj]!.first,
            ];
            final List<double> tendonMats = <double>[
              skinMat.a,
              skinMat.b,
              skinMat.c,
              skinMat.d,
              skinMat.tx,
              skinMat.ty,
              for (final (int _, Affine2D invBind) in tendons) ...<double>[
                invBind.multiply(skinMat).a,
                invBind.multiply(skinMat).b,
                invBind.multiply(skinMat).c,
                invBind.multiply(skinMat).d,
                invBind.multiply(skinMat).tx,
                invBind.multiply(skinMat).ty,
              ],
            ];
            final List<double> baseCoords = <double>[];
            final List<int> packedIdxs = <int>[];
            final List<int> packedVals = <int>[];

            void addPoint(
              double x,
              double y,
              int vObjIdx, {
              bool isIn = false,
              bool isOut = false,
            }) {
              baseCoords
                ..add(x)
                ..add(y);
              final int? wObjIdx = weightByVertexObj[vObjIdx];
              if (wObjIdx == null) {
                packedIdxs.add(0);
                packedVals.add(0);
                return;
              }
              final _RivObject wo = abObjs[wObjIdx];
              if (isIn && wo.typeKey == RiveTypeKey.cubicWeight) {
                packedIdxs.add(wo.u32(RivePropKey.cubicWeightInIndices, 1));
                packedVals.add(wo.u32(RivePropKey.cubicWeightInValues, 255));
              } else if (isOut && wo.typeKey == RiveTypeKey.cubicWeight) {
                packedIdxs.add(wo.u32(RivePropKey.cubicWeightOutIndices, 1));
                packedVals.add(wo.u32(RivePropKey.cubicWeightOutValues, 255));
              } else {
                packedIdxs.add(wo.u32(RivePropKey.weightIndices, 1));
                packedVals.add(wo.u32(RivePropKey.weightValues, 255));
              }
            }

            if (isUvMesh) {
              for (final int vObjIdx in binding.vertexObjIdxs) {
                final _RiveVertex bv = _vertexFromObj(abObjs[vObjIdx]);
                addPoint(bv.x, bv.y, vObjIdx);
              }
            } else {
              final List<int> vIdxs = binding.vertexObjIdxs;
              final List<_RiveVertex> bVerts = <_RiveVertex>[
                for (final int vObjIdx in vIdxs)
                  _vertexFromObj(abObjs[vObjIdx]),
              ];
              final int n = bVerts.length;
              if (n >= 2) {
                final List<bool> useFillet = (binding.filletMask != null &&
                        binding.filletMask!.length == n)
                    ? binding.filletMask!
                    : List<bool>.generate(
                        n,
                        (int i) =>
                            !bVerts[i].isCubic &&
                            bVerts[i].radius > 0 &&
                            (binding.closed || (i > 0 && i < n - 1)),
                        growable: false,
                      );
                final List<double> enX = List<double>.filled(n, 0.0);
                final List<double> enY = List<double>.filled(n, 0.0);
                final List<double> exX = List<double>.filled(n, 0.0);
                final List<double> exY = List<double>.filled(n, 0.0);
                final List<double> fc1X = List<double>.filled(n, 0.0);
                final List<double> fc1Y = List<double>.filled(n, 0.0);
                final List<double> fc2X = List<double>.filled(n, 0.0);
                final List<double> fc2Y = List<double>.filled(n, 0.0);
                final List<double> inHX = List<double>.filled(n, 0.0);
                final List<double> inHY = List<double>.filled(n, 0.0);
                final List<double> outHX = List<double>.filled(n, 0.0);
                final List<double> outHY = List<double>.filled(n, 0.0);
                for (int i = 0; i < n; i++) {
                  final _RiveVertex v = bVerts[i];
                  if (useFillet[i] &&
                      !v.isCubic &&
                      v.radius > 0 &&
                      (binding.closed || (i > 0 && i < n - 1))) {
                    final _RiveVertex prev = bVerts[(i - 1 + n) % n];
                    final _RiveVertex next = bVerts[(i + 1) % n];
                    double toPrevX = (prev.isCubic ? prev.outX : prev.x) - v.x;
                    double toPrevY = (prev.isCubic ? prev.outY : prev.y) - v.y;
                    final double toPrevLen =
                        math.sqrt(toPrevX * toPrevX + toPrevY * toPrevY);
                    double toNextX = (next.isCubic ? next.inX : next.x) - v.x;
                    double toNextY = (next.isCubic ? next.inY : next.y) - v.y;
                    final double toNextLen =
                        math.sqrt(toNextX * toNextX + toNextY * toNextY);
                    if (toPrevLen > 1e-6 && toNextLen > 1e-6) {
                      toPrevX /= toPrevLen;
                      toPrevY /= toPrevLen;
                      toNextX /= toNextLen;
                      toNextY /= toNextLen;
                      final double r = math.min(
                        toPrevLen / 2.0,
                        math.min(toNextLen / 2.0, v.radius),
                      );
                      final double ideal = _computeIdealControlPointDistance(
                        toPrevX,
                        toPrevY,
                        toNextX,
                        toNextY,
                        r,
                      );
                      enX[i] = inHX[i] = v.x + toPrevX * r;
                      enY[i] = inHY[i] = v.y + toPrevY * r;
                      fc1X[i] = v.x + toPrevX * (r - ideal);
                      fc1Y[i] = v.y + toPrevY * (r - ideal);
                      fc2X[i] = v.x + toNextX * (r - ideal);
                      fc2Y[i] = v.y + toNextY * (r - ideal);
                      exX[i] = outHX[i] = v.x + toNextX * r;
                      exY[i] = outHY[i] = v.y + toNextY * r;
                      continue;
                    }
                  }
                  enX[i] = exX[i] = fc1X[i] = fc2X[i] = v.x;
                  enY[i] = exY[i] = fc1Y[i] = fc2Y[i] = v.y;
                  inHX[i] = v.isCubic ? v.inX : v.x;
                  inHY[i] = v.isCubic ? v.inY : v.y;
                  outHX[i] = v.isCubic ? v.outX : v.x;
                  outHY[i] = v.isCubic ? v.outY : v.y;
                }

                addPoint(enX[0], enY[0], vIdxs[0]);
                if (useFillet[0]) {
                  addPoint(fc1X[0], fc1Y[0], vIdxs[0]);
                  addPoint(fc2X[0], fc2Y[0], vIdxs[0]);
                  addPoint(exX[0], exY[0], vIdxs[0]);
                }
                for (int i = 1; i < n; i++) {
                  if (bVerts[i - 1].isCubic || bVerts[i].isCubic) {
                    addPoint(
                      outHX[i - 1],
                      outHY[i - 1],
                      vIdxs[i - 1],
                      isOut: bVerts[i - 1].isCubic,
                    );
                    addPoint(
                      inHX[i],
                      inHY[i],
                      vIdxs[i],
                      isIn: bVerts[i].isCubic,
                    );
                    addPoint(enX[i], enY[i], vIdxs[i]);
                  } else {
                    addPoint(enX[i], enY[i], vIdxs[i]);
                  }
                  if (useFillet[i]) {
                    addPoint(fc1X[i], fc1Y[i], vIdxs[i]);
                    addPoint(fc2X[i], fc2Y[i], vIdxs[i]);
                    addPoint(exX[i], exY[i], vIdxs[i]);
                  }
                }
                if (binding.closed) {
                  if (bVerts[n - 1].isCubic || bVerts[0].isCubic) {
                    addPoint(
                      outHX[n - 1],
                      outHY[n - 1],
                      vIdxs[n - 1],
                      isOut: bVerts[n - 1].isCubic,
                    );
                    addPoint(
                      inHX[0],
                      inHY[0],
                      vIdxs[0],
                      isIn: bVerts[0].isCubic,
                    );
                    addPoint(enX[0], enY[0], vIdxs[0]);
                  } else {
                    addPoint(enX[0], enY[0], vIdxs[0]);
                  }
                }
              }
            }

            if (baseCoords.length == restCoords.length &&
                baseCoords.isNotEmpty) {
              if (!isUvMesh) {
                doc.geometries[binding.geometryId].kind =
                    GeometryKind.morphPath;
              }
              final int skinShapeNodeIndex =
                  (pathNids != null && pathNids.isNotEmpty)
                      ? pathNids.first
                      : shapeNids.first;
              doc.skins.add(
                IrGeometrySkin(
                  compositionIndex: compIdx,
                  shapeNodeIndex: skinShapeNodeIndex,
                  geometryId: binding.geometryId,
                  tendonBoneNodeIndices: tendonNodes,
                  tendonInvBindMatrices: tendonMats,
                  baseCoords: baseCoords,
                  packedBoneIndices: packedIdxs,
                  packedWeights: packedVals,
                ),
              );
            }
          }
          // Skip baking morph keyframes when handled by native skinning!
          if (doc.skins.any(
            (IrGeometrySkin s) => s.geometryId == binding.geometryId,
          )) {
            continue;
          }
        }
      }

      if (rigidShapeNid != null && singleBoneIdx != null) {
        final (int bObj, Affine2D invBind) = tendons[singleBoneIdx - 1];
        Affine2D deformAt(List<Affine2D> world) {
          final Affine2D shapeW = (shapeObjIdx > 0 && shapeObjIdx < sceneEnd)
              ? world[shapeObjIdx]
              : Affine2D.identity;
          final Affine2D invShape = shapeW.invert() ?? Affine2D.identity;
          final Affine2D boneW =
              (bObj > 0 && bObj < sceneEnd) ? world[bObj] : Affine2D.identity;
          return invShape.multiply(boneW.multiply(invBind)).multiply(skinMat);
        }

        final Affine2D restDeform = deformAt(restWorld);
        final Affine2D? invRestDeform = restDeform.invert();
        final IrNode sn = doc.compositions[compIdx].nodes[rigidShapeNid];
        final bool hasStroke = sn.paintIds.any(
          (int pid) =>
              pid >= 0 &&
              pid < doc.paints.length &&
              doc.paints[pid].style == CodecPaintStyle.stroke,
        );
        if (invRestDeform != null) {
          final Affine2D shapeRestLocal = Affine2D.fromTransform(sn.transform);
          final List<IrKeyframe> matKfs = <IrKeyframe>[];
          bool differsFromRest = false;
          bool allRigid = true;
          for (int fi = 0; fi < sampleFrames.length; fi++) {
            final Affine2D relM =
                deformAt(worldsByFrame[fi]).multiply(invRestDeform);
            if (hasStroke) {
              final double sx2 = relM.a * relM.a + relM.b * relM.b;
              final double sy2 = relM.c * relM.c + relM.d * relM.d;
              final double dot = relM.a * relM.c + relM.b * relM.d;
              if ((sx2 - 1.0).abs() > 1e-2 ||
                  (sy2 - 1.0).abs() > 1e-2 ||
                  dot.abs() > 1e-2) {
                allRigid = false;
                break;
              }
            }
            if (!differsFromRest &&
                ((relM.a - 1.0).abs() > 1e-4 ||
                    relM.b.abs() > 1e-4 ||
                    relM.c.abs() > 1e-4 ||
                    (relM.d - 1.0).abs() > 1e-4 ||
                    relM.tx.abs() > 1e-3 ||
                    relM.ty.abs() > 1e-3)) {
              differsFromRest = true;
            }
            final Affine2D localM = shapeRestLocal.multiply(relM);
            matKfs.add(
              IrKeyframe(
                frame: sampleFrames[fi],
                valueType: KeyframeValueType.floatList,
                interpolation: InterpolationMode.linear,
                floatListValue: <double>[
                  localM.a,
                  localM.b,
                  localM.c,
                  localM.d,
                  localM.tx,
                  localM.ty,
                ],
              ),
            );
          }
          if (allRigid) {
            if (isPrimaryAnim && binding.geometryId < doc.geometries.length) {
              doc.geometries[binding.geometryId].kind = GeometryKind.staticPath;
            }
            final int skinLca = lcaOfObjs(<int>[shapeObjIdx, bObj]);
            final bool skinAffected = differsFromRest ||
                isObjAffectedBelowLca(shapeObjIdx, skinLca) ||
                isObjAffectedBelowLca(bObj, skinLca);
            if (matKfs.length > 1 && skinAffected) {
              anim.tracks.removeWhere(
                (IrTrack t) =>
                    t.targetKind == TrackTargetKind.node &&
                    t.compositionIndex == compIdx &&
                    t.targetId == rigidShapeNid &&
                    t.property == AnimatedProperty.affineMatrix,
              );
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.node,
                  compositionIndex: compIdx,
                  targetId: rigidShapeNid,
                  property: AnimatedProperty.affineMatrix,
                  valueType: KeyframeValueType.floatList,
                  keyframes: matKfs,
                ),
              );
            }
            continue;
          }
        }
      }

      bool morphDiffersFromRest = false;
      for (int fi = 0; fi < sampleFrames.length; fi++) {
        final double f = sampleFrames[fi];
        final (List<int> _, List<double> coords) =
            skinAtWorld(worldsByFrame[fi], vertexFrame: f);
        if (!morphDiffersFromRest) {
          if (coords.length != restCoords.length) {
            morphDiffersFromRest = true;
          } else {
            for (int ci = 0; ci < coords.length; ci++) {
              if ((coords[ci] - restCoords[ci]).abs() > 1e-3) {
                morphDiffersFromRest = true;
                break;
              }
            }
          }
        }
        morphKfs.add(
          IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.floatList,
            interpolation: InterpolationMode.linear,
            floatListValue: coords,
          ),
        );
      }

      if (morphKfs.isNotEmpty) {
        if (!isUvMesh &&
            binding.geometryId < doc.geometries.length &&
            morphKfs.length > 1) {
          doc.geometries[binding.geometryId].kind = GeometryKind.morphPath;
        }
        // Only emit a baked morph track when vertices actually animate or
        // deform away from rest pose (preventing static rest-pose tracks from
        // clobbering lower state-machine layers like `Vehicles` wipers over
        // `bouncing`).
        final bool skinAffected = vTracks != null || morphDiffersFromRest;
        if (morphKfs.length > 1 && skinAffected) {
          anim.tracks.removeWhere(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.geometry &&
                t.targetId == binding.geometryId &&
                t.property == AnimatedProperty.pathVertices,
          );
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              compositionIndex: compIdx,
              targetId: binding.geometryId,
              property: AnimatedProperty.pathVertices,
              valueType: KeyframeValueType.floatList,
              keyframes: morphKfs,
            ),
          );
        }
      }
    }

    // Adjust `transformAffectsStroke == 0` stroke widths against post-constraint
    // `restWorld` so shapes scaled by a `ScaleConstraint` (e.g. `27_Mail`) keep
    // exact authored screen-space stroke thickness.
    if (isPrimaryAnim && nonScaledStrokePaints.isNotEmpty) {
      for (final (int pid, int shapeObjIdx, double staticScale)
          in nonScaledStrokePaints) {
        if (pid < 0 ||
            pid >= doc.paints.length ||
            shapeObjIdx <= 0 ||
            shapeObjIdx >= restWorld.length) {
          continue;
        }
        final Affine2D rw = restWorld[shapeObjIdx];
        final double rsx = math.sqrt(rw.a * rw.a + rw.b * rw.b);
        final double rsy = math.sqrt(rw.c * rw.c + rw.d * rw.d);
        final double restScale = (rsx + rsy) * 0.5;
        if (restScale > 1e-4 && (restScale - staticScale).abs() > 1e-4) {
          final double ratio = staticScale / restScale;
          doc.paints[pid].strokeWidth *= ratio;
        }
      }
    }

    // Bake constrained node & IK-chain bone transforms into node tracks
    for (final int ownerIdx in affectedConstraintObjs) {
      if (liveFollowPathOwnerObjs.contains(ownerIdx) ||
          liveConstraintOwnerObjs.contains(ownerIdx)) {
        continue;
      }
      final List<int>? nids = nodeIdsByObjIdx[ownerIdx];
      if (nids == null || nids.isEmpty) continue;
      final int parentObj = abObjs[ownerIdx].u32(RivePropKey.parentId, 0);
      final ({
        double x,
        double y,
        double scaleX,
        double scaleY,
        double rotation,
        double skew,
      }) restDec = _decomposeAffine(
        (((parentObj > 0 && parentObj < sceneEnd)
                        ? restWorld[parentObj]
                        : Affine2D.identity)
                    .invert() ??
                Affine2D.identity)
            .multiply(restWorld[ownerIdx]),
      );
      final List<IrKeyframe> pxKfs = <IrKeyframe>[];
      final List<IrKeyframe> pyKfs = <IrKeyframe>[];
      final List<IrKeyframe> rotKfs = <IrKeyframe>[];
      final List<IrKeyframe> sxKfs = <IrKeyframe>[];
      final List<IrKeyframe> syKfs = <IrKeyframe>[];
      double prevRot = restDec.rotation;
      for (int fi = 0; fi < sampleFrames.length; fi++) {
        final double f = sampleFrames[fi];
        final List<Affine2D> world = worldsByFrame[fi];
        final Affine2D pw = (parentObj > 0 && parentObj < sceneEnd)
            ? world[parentObj]
            : Affine2D.identity;
        final Affine2D local =
            (pw.invert() ?? Affine2D.identity).multiply(world[ownerIdx]);
        final dec = _decomposeAffine(local);
        // Anchor frame 0 to `restDec.rotation` so every clip in a Blend1D
        // shares the exact same `2π` branch (eliminating 180° leg flips).
        final double unwrappedRot = fi == 0
            ? restDec.rotation + _wrapAngleDiff(restDec.rotation, dec.rotation)
            : prevRot + _wrapAngleDiff(prevRot, dec.rotation);
        prevRot = unwrappedRot;
        pxKfs.add(IrKeyframe(
            frame: f, valueType: KeyframeValueType.scalar, scalarValue: dec.x));
        pyKfs.add(IrKeyframe(
            frame: f, valueType: KeyframeValueType.scalar, scalarValue: dec.y));
        rotKfs.add(IrKeyframe(
          frame: f,
          valueType: KeyframeValueType.scalar,
          scalarValue: unwrappedRot,
        ));
        sxKfs.add(IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.scalar,
            scalarValue: dec.scaleX));
        syKfs.add(IrKeyframe(
            frame: f,
            valueType: KeyframeValueType.scalar,
            scalarValue: dec.scaleY));
      }
      if (pxKfs.isNotEmpty) {
        bool pxDiff = false;
        bool pyDiff = false;
        bool rotDiff = false;
        bool sxDiff = false;
        bool syDiff = false;
        for (int fi = 0; fi < pxKfs.length; fi++) {
          if ((pxKfs[fi].scalarValue - restDec.x).abs() > 1e-3) pxDiff = true;
          if ((pyKfs[fi].scalarValue - restDec.y).abs() > 1e-3) pyDiff = true;
          if (_wrapAngleDiff(restDec.rotation, rotKfs[fi].scalarValue).abs() >
              1e-3) {
            rotDiff = true;
          }
          if ((sxKfs[fi].scalarValue - restDec.scaleX).abs() > 1e-3) {
            sxDiff = true;
          }
          if ((syKfs[fi].scalarValue - restDec.scaleY).abs() > 1e-3) {
            syDiff = true;
          }
        }
        final bool localDiffersFromRest =
            pxDiff || pyDiff || rotDiff || sxDiff || syDiff;
        final List<int> ownerGroupObjs = <int>[ownerIdx, parentObj];
        bool hasLocalSpaceOrTargetless = false;
        bool hasAnimatedConstraintProp = false;
        bool affectsTrans = false;
        bool affectsRot = false;
        bool affectsScale = false;
        bool targetTransKeyed = false;
        bool targetRotKeyed = false;
        bool targetScaleKeyed = false;
        bool objHasAnyTrack(int oIdx, Iterable<AnimatedProperty> props) {
          for (final AnimatedProperty p in props) {
            if (rawObjTracks.containsKey((oIdx, p))) return true;
          }
          return false;
        }

        const List<AnimatedProperty> transProps = <AnimatedProperty>[
          AnimatedProperty.positionX,
          AnimatedProperty.positionY,
        ];
        const List<AnimatedProperty> rotProps = <AnimatedProperty>[
          AnimatedProperty.rotation,
        ];
        const List<AnimatedProperty> scaleProps = <AnimatedProperty>[
          AnimatedProperty.scaleX,
          AnimatedProperty.scaleY,
        ];
        const List<AnimatedProperty> allTfProps = <AnimatedProperty>[
          AnimatedProperty.positionX,
          AnimatedProperty.positionY,
          AnimatedProperty.rotation,
          AnimatedProperty.scaleX,
          AnimatedProperty.scaleY,
        ];
        for (final int cIdx
            in constraintsByOwnerObj[ownerIdx] ?? const <int>[]) {
          final _RivObject co = abObjs[cIdx];
          final int tgt = co.u32(RivePropKey.constraintTargetId, -1);
          final bool validTgt = tgt > 0 && tgt < sceneEnd;
          switch (co.typeKey) {
            case RiveTypeKey.translationConstraint:
            case RiveTypeKey.distanceConstraint:
              affectsTrans = true;
              if (validTgt && objHasAnyTrack(tgt, transProps)) {
                targetTransKeyed = true;
              }
            case RiveTypeKey.rotationConstraint:
              affectsRot = true;
              if (validTgt && objHasAnyTrack(tgt, rotProps)) {
                targetRotKeyed = true;
              }
            case RiveTypeKey.ikConstraint:
              affectsRot = true;
              if (validTgt && objHasAnyTrack(tgt, allTfProps)) {
                targetRotKeyed = true;
              }
            case RiveTypeKey.scaleConstraint:
              affectsScale = true;
              if (validTgt && objHasAnyTrack(tgt, scaleProps)) {
                targetScaleKeyed = true;
              }
            case RiveTypeKey.followPathConstraint:
              affectsTrans = true;
              affectsRot = true;
            case RiveTypeKey.transformConstraint:
              affectsTrans = true;
              affectsRot = true;
              affectsScale = true;
              if (validTgt) {
                if (objHasAnyTrack(tgt, transProps)) targetTransKeyed = true;
                if (objHasAnyTrack(tgt, rotProps)) targetRotKeyed = true;
                if (objHasAnyTrack(tgt, scaleProps)) targetScaleKeyed = true;
              }
          }
          if (rawConstraintTracks
                  .containsKey((cIdx, RivePropKey.constraintStrength)) ||
              rawConstraintTracks
                  .containsKey((cIdx, RivePropKey.followPathDistance)) ||
              rawConstraintTracks
                  .containsKey((cIdx, RivePropKey.followPathOrient)) ||
              rawConstraintTracks
                  .containsKey((cIdx, RivePropKey.ikInvertDirection))) {
            hasAnimatedConstraintProp = true;
          }
          if (!validTgt ||
              co.u32(RivePropKey.constraintSourceSpace, 0) != 0 ||
              co.u32(RivePropKey.constraintDestSpace, 0) != 0) {
            hasLocalSpaceOrTargetless = true;
          } else {
            ownerGroupObjs.add(tgt);
          }
          final List<int>? chain = ikChainByConstraintObj[cIdx];
          if (chain != null) ownerGroupObjs.addAll(chain);
        }
        for (final MapEntry<int, List<int>> ce
            in ikChainByConstraintObj.entries) {
          if (ce.value.contains(ownerIdx)) {
            affectsRot = true;
            ownerGroupObjs.addAll(ce.value);
            if (rawConstraintTracks
                    .containsKey((ce.key, RivePropKey.constraintStrength)) ||
                rawConstraintTracks
                    .containsKey((ce.key, RivePropKey.ikInvertDirection))) {
              hasAnimatedConstraintProp = true;
            }
            final int tgt =
                abObjs[ce.key].u32(RivePropKey.constraintTargetId, -1);
            if (tgt > 0 && tgt < sceneEnd) {
              ownerGroupObjs.add(tgt);
              if (objHasAnyTrack(tgt, allTfProps)) targetRotKeyed = true;
            }
          }
        }
        final int ownerLca =
            hasLocalSpaceOrTargetless ? 0 : lcaOfObjs(ownerGroupObjs);
        final bool parentBoneLenKeyed = abObjs[ownerIdx].typeKey ==
                RiveTypeKey.bone &&
            parentObj > 0 &&
            rawObjTracks.containsKey((parentObj, AnimatedProperty.boneLength));
        final bool ownerHasOwnTransformTrack = rawObjTracks
                .containsKey((ownerIdx, AnimatedProperty.positionX)) ||
            rawObjTracks.containsKey((ownerIdx, AnimatedProperty.positionY)) ||
            rawObjTracks.containsKey((ownerIdx, AnimatedProperty.rotation)) ||
            rawObjTracks.containsKey((ownerIdx, AnimatedProperty.scaleX)) ||
            rawObjTracks.containsKey((ownerIdx, AnimatedProperty.scaleY));
        final bool targetHasResetTrack =
            targetTransKeyed || targetRotKeyed || targetScaleKeyed;
        final bool ownerAffected = localDiffersFromRest ||
            parentBoneLenKeyed ||
            targetHasResetTrack ||
            (ownerHasOwnTransformTrack &&
                (hasAnimatedConstraintProp ||
                    isObjAffectedBelowLca(
                      ownerIdx,
                      ownerLca == ownerIdx ? 0 : ownerLca,
                    )));
        final bool emitPx = pxDiff ||
            parentBoneLenKeyed ||
            (affectsTrans &&
                (targetTransKeyed ||
                    rawObjTracks
                        .containsKey((ownerIdx, AnimatedProperty.positionX))));
        final bool emitPy = pyDiff ||
            (affectsTrans &&
                (targetTransKeyed ||
                    rawObjTracks
                        .containsKey((ownerIdx, AnimatedProperty.positionY))));
        final bool emitRot = rotDiff ||
            (affectsRot &&
                (targetRotKeyed ||
                    rawObjTracks
                        .containsKey((ownerIdx, AnimatedProperty.rotation))));
        final bool emitSx = sxDiff ||
            (affectsScale &&
                (targetScaleKeyed ||
                    rawObjTracks
                        .containsKey((ownerIdx, AnimatedProperty.scaleX))));
        final bool emitSy = syDiff ||
            (affectsScale &&
                (targetScaleKeyed ||
                    rawObjTracks
                        .containsKey((ownerIdx, AnimatedProperty.scaleY))));
        for (final int nid in nids) {
          if (isPrimaryAnim && nid < comp.nodes.length) {
            comp.nodes[nid].transform.posX = restDec.x;
            comp.nodes[nid].transform.posY = restDec.y;
            comp.nodes[nid].transform.rotation = restDec.rotation;
            comp.nodes[nid].transform.scaleX = restDec.scaleX;
            comp.nodes[nid].transform.scaleY = restDec.scaleY;
          }
          if (pxKfs.isNotEmpty &&
              (pxKfs.length > 1 || targetHasResetTrack) &&
              ownerAffected) {
            void replaceProp(AnimatedProperty prop, List<IrKeyframe> kfs) {
              anim.tracks.removeWhere(
                (IrTrack t) =>
                    t.targetKind == TrackTargetKind.node &&
                    t.compositionIndex == compIdx &&
                    t.targetId == nid &&
                    t.property == prop,
              );
              anim.tracks.add(
                IrTrack(
                  targetKind: TrackTargetKind.node,
                  compositionIndex: compIdx,
                  targetId: nid,
                  property: prop,
                  valueType: KeyframeValueType.scalar,
                  keyframes: kfs,
                ),
              );
            }

            if (emitPx) {
              replaceProp(
                AnimatedProperty.positionX,
                pxDiff ? pxKfs : <IrKeyframe>[pxKfs.first],
              );
            }
            if (emitPy) {
              replaceProp(
                AnimatedProperty.positionY,
                pyDiff ? pyKfs : <IrKeyframe>[pyKfs.first],
              );
            }
            if (emitRot) {
              replaceProp(
                AnimatedProperty.rotation,
                rotDiff ? rotKfs : <IrKeyframe>[rotKfs.first],
              );
            }
            if (emitSx) {
              replaceProp(
                AnimatedProperty.scaleX,
                sxDiff ? sxKfs : <IrKeyframe>[sxKfs.first],
              );
            }
            if (emitSy) {
              replaceProp(
                AnimatedProperty.scaleY,
                syDiff ? syKfs : <IrKeyframe>[syKfs.first],
              );
            }
          }
        }
      }
    }

    // Update rest pose and emit dynamic inverse compensation tracks for all
    // `__clip_matte_space_*` nodes using the post-IK/post-constraint world
    // matrices so clipped shapes under IK/constrained bones (e.g. Centaur
    // belly clip mattes) stay locked to their clip source across every clip.
    for (final (
          int adjNodeId,
          int parentObjIdx,
          int lcaObjIdx,
          List<int> _,
        ) in clipSpaceNodes) {
      if (adjNodeId < 0 || adjNodeId >= comp.nodes.length) continue;
      if (parentObjIdx < 0 ||
          parentObjIdx >= sceneEnd ||
          lcaObjIdx < 0 ||
          lcaObjIdx >= sceneEnd) {
        continue;
      }
      final Affine2D restRel =
          (restWorld[parentObjIdx].invert() ?? Affine2D.identity)
              .multiply(restWorld[lcaObjIdx]);
      if (isPrimaryAnim) {
        final dec = _decomposeAffine(restRel);
        comp.nodes[adjNodeId].transform
          ..posX = dec.x
          ..posY = dec.y
          ..rotation = dec.rotation
          ..scaleX = dec.scaleX
          ..scaleY = dec.scaleY
          ..skew = dec.skew;
      }

      final List<IrKeyframe> invKfs = <IrKeyframe>[];
      final List<IrKeyframe> txKfs = <IrKeyframe>[];
      final List<IrKeyframe> tyKfs = <IrKeyframe>[];
      bool differsFromRest = false;
      bool txDiffers = false;
      bool tyDiffers = false;
      bool pureTranslation = (restRel.a - 1.0).abs() < 1e-4 &&
          restRel.b.abs() < 1e-4 &&
          restRel.c.abs() < 1e-4 &&
          (restRel.d - 1.0).abs() < 1e-4;
      for (int fi = 0; fi < sampleFrames.length; fi++) {
        final List<Affine2D> world = worldsByFrame[fi];
        final Affine2D rel = (world[parentObjIdx].invert() ?? Affine2D.identity)
            .multiply(world[lcaObjIdx]);
        if (pureTranslation &&
            ((rel.a - 1.0).abs() >= 1e-4 ||
                rel.b.abs() >= 1e-4 ||
                rel.c.abs() >= 1e-4 ||
                (rel.d - 1.0).abs() >= 1e-4)) {
          pureTranslation = false;
        }
        if ((rel.tx - restRel.tx).abs() > 1e-3) txDiffers = true;
        if ((rel.ty - restRel.ty).abs() > 1e-3) tyDiffers = true;
        if (!differsFromRest &&
            ((rel.a - restRel.a).abs() > 1e-4 ||
                (rel.b - restRel.b).abs() > 1e-4 ||
                (rel.c - restRel.c).abs() > 1e-4 ||
                (rel.d - restRel.d).abs() > 1e-4 ||
                (rel.tx - restRel.tx).abs() > 1e-3 ||
                (rel.ty - restRel.ty).abs() > 1e-3)) {
          differsFromRest = true;
        }
        txKfs.add(
          IrKeyframe(
            frame: sampleFrames[fi],
            valueType: KeyframeValueType.scalar,
            interpolation: InterpolationMode.linear,
            scalarValue: rel.tx,
          ),
        );
        tyKfs.add(
          IrKeyframe(
            frame: sampleFrames[fi],
            valueType: KeyframeValueType.scalar,
            interpolation: InterpolationMode.linear,
            scalarValue: rel.ty,
          ),
        );
        invKfs.add(
          IrKeyframe(
            frame: sampleFrames[fi],
            valueType: KeyframeValueType.floatList,
            interpolation: InterpolationMode.linear,
            floatListValue: <double>[
              rel.a,
              rel.b,
              rel.c,
              rel.d,
              rel.tx,
              rel.ty,
            ],
          ),
        );
      }
      if (differsFromRest && invKfs.isNotEmpty) {
        if (pureTranslation) {
          if (txDiffers) {
            anim.tracks.removeWhere(
              (IrTrack t) =>
                  t.targetKind == TrackTargetKind.node &&
                  t.compositionIndex == compIdx &&
                  t.targetId == adjNodeId &&
                  t.property == AnimatedProperty.positionX,
            );
            anim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: compIdx,
                targetId: adjNodeId,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: txKfs,
              ),
            );
          }
          if (tyDiffers) {
            anim.tracks.removeWhere(
              (IrTrack t) =>
                  t.targetKind == TrackTargetKind.node &&
                  t.compositionIndex == compIdx &&
                  t.targetId == adjNodeId &&
                  t.property == AnimatedProperty.positionY,
            );
            anim.tracks.add(
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: compIdx,
                targetId: adjNodeId,
                property: AnimatedProperty.positionY,
                valueType: KeyframeValueType.scalar,
                keyframes: tyKfs,
              ),
            );
          }
        } else {
          anim.tracks.removeWhere(
            (IrTrack t) =>
                t.targetKind == TrackTargetKind.node &&
                t.compositionIndex == compIdx &&
                t.targetId == adjNodeId &&
                t.property == AnimatedProperty.affineMatrix,
          );
          anim.tracks.add(
            IrTrack(
              targetKind: TrackTargetKind.node,
              compositionIndex: compIdx,
              targetId: adjNodeId,
              property: AnimatedProperty.affineMatrix,
              valueType: KeyframeValueType.floatList,
              keyframes: invKfs,
            ),
          );
        }
      }
    }
  }

  List<_RiveTrackTarget> _resolveTrackTargets(
    int objIdx,
    int propKey,
    Map<int, List<int>> nodeIdsByObjIdx,
    Map<int, int> paints,
    Map<int, List<int>> geoms,
    Map<int, int> effects,
  ) {
    if (objIdx == 0 && (propKey == RivePropKey.x || propKey == RivePropKey.y)) {
      return const <_RiveTrackTarget>[];
    }
    final List<int>? nids = nodeIdsByObjIdx[objIdx];
    if (nids != null && nids.isNotEmpty) {
      final AnimatedProperty? prop = switch (propKey) {
        RivePropKey.x || RivePropKey.rootBoneX => AnimatedProperty.positionX,
        RivePropKey.y || RivePropKey.rootBoneY => AnimatedProperty.positionY,
        RivePropKey.rotation => AnimatedProperty.rotation,
        RivePropKey.scaleX => AnimatedProperty.scaleX,
        RivePropKey.scaleY => AnimatedProperty.scaleY,
        RivePropKey.opacity => AnimatedProperty.opacity,
        RivePropKey.boneLength => AnimatedProperty.boneLength,
        _ => null,
      };
      if (prop != null) {
        return <_RiveTrackTarget>[
          for (final int nid in nids)
            _RiveTrackTarget(TrackTargetKind.node, nid, prop),
        ];
      }
    }
    if (paints.containsKey(objIdx)) {
      final int pid = paints[objIdx]!;
      final AnimatedProperty? prop = switch (propKey) {
        RivePropKey.colorValue => AnimatedProperty.color,
        RivePropKey.thickness => AnimatedProperty.strokeWidth,
        RivePropKey.opacity ||
        RivePropKey.paintOpacity =>
          AnimatedProperty.opacity,
        _ => null,
      };
      if (prop != null) {
        return <_RiveTrackTarget>[
          _RiveTrackTarget(TrackTargetKind.paint, pid, prop),
        ];
      }
    }
    final List<int>? gids = geoms[objIdx];
    if (gids != null && gids.isNotEmpty) {
      final AnimatedProperty? prop = switch (propKey) {
        RivePropKey.width || RivePropKey.paramWidth => AnimatedProperty.sizeX,
        RivePropKey.height || RivePropKey.paramHeight => AnimatedProperty.sizeY,
        RivePropKey.cornerRadius => AnimatedProperty.cornerRadius,
        _ => null,
      };
      if (prop != null) {
        return <_RiveTrackTarget>[
          for (final int gid in gids)
            _RiveTrackTarget(TrackTargetKind.geometry, gid, prop),
        ];
      }
    }
    if (effects.containsKey(objIdx)) {
      final int fxId = effects[objIdx]!;
      final AnimatedProperty? prop = switch (propKey) {
        RivePropKey.trimStart => AnimatedProperty.trimStart,
        RivePropKey.trimEnd => AnimatedProperty.trimEnd,
        RivePropKey.trimOffset => AnimatedProperty.trimOffset,
        _ => null,
      };
      if (prop != null) {
        return <_RiveTrackTarget>[
          _RiveTrackTarget(TrackTargetKind.effect, fxId, prop),
        ];
      }
    }
    return const <_RiveTrackTarget>[];
  }

  (InterpolationMode, double, double, double, double) _resolveRiveInterp(
    int type,
    int interpId,
    List<_RivObject> abObjs,
  ) {
    if (type == 0) return (InterpolationMode.hold, 0, 0, 1, 1);
    if ((type == 2 || type == 3) && interpId >= 0 && interpId < abObjs.length) {
      final _RivObject c = abObjs[interpId];
      if (c.typeKey == RiveTypeKey.cubicInterpolator ||
          c.typeKey == RiveTypeKey.cubicValueInterpolator ||
          c.typeKey == RiveTypeKey.cubicInterpolatorV2) {
        return (
          InterpolationMode.cubicBezier,
          c.flt(RivePropKey.interpX1, 0.42),
          c.flt(RivePropKey.interpY1, 0.0),
          c.flt(RivePropKey.interpX2, 0.58),
          c.flt(RivePropKey.interpY2, 1.0),
        );
      }
    }
    if (type == 4 && interpId >= 0 && interpId < abObjs.length) {
      final _RivObject e = abObjs[interpId];
      if (e.typeKey == RiveTypeKey.elasticInterpolator) {
        // Approximate Rive ElasticInterpolator (0=easeIn, 1=easeOut, 2=easeInOut)
        // for StateMachine transition mix curves.
        final int easing = e.u32(405, 1);
        return switch (easing) {
          0 => (InterpolationMode.cubicBezier, 0.80, 0.0, 0.95, 0.05),
          2 => (InterpolationMode.cubicBezier, 0.45, 0.0, 0.55, 1.0),
          _ => (InterpolationMode.cubicBezier, 0.05, 0.95, 0.20, 1.0),
        };
      }
    }
    return (InterpolationMode.linear, 0, 0, 1, 1);
  }

  double _solveCubicX(double x, double x1, double x2) {
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;
    final double cx = 3.0 * x1;
    final double bx = 3.0 * (x2 - x1) - cx;
    final double ax = 1.0 - cx - bx;
    double sampleX(double t) => ((ax * t + bx) * t + cx) * t;
    double sampleDX(double t) => (3.0 * ax * t + 2.0 * bx) * t + cx;
    double t = x;
    for (int i = 0; i < 6; i++) {
      final double err = sampleX(t) - x;
      if (err.abs() < 1e-5) return t;
      final double d = sampleDX(t);
      if (d.abs() < 1e-6) break;
      t = (t - err / d).clamp(0.0, 1.0);
    }
    double lo = 0.0, hi = 1.0;
    for (int i = 0; i < 12; i++) {
      final double mid = 0.5 * (lo + hi);
      if (sampleX(mid) < x) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return 0.5 * (lo + hi);
  }

  /// Evaluates Rive's `ElasticInterpolator` (`typeKey = 174`) easing curve,
  /// matching `rive-runtime`'s `ElasticEase` (`0`=easeIn, `1`=easeOut, `2`=easeInOut).
  double _evalRiveElastic(
    double value,
    int easing,
    double amplitude,
    double period,
  ) {
    final double p = period == 0.0 ? 0.5 : period;
    final double s = amplitude < 1.0
        ? p / 4.0
        : p / (2.0 * math.pi) * math.asin(1.0 / amplitude);
    double actualAmp(double time) {
      if (amplitude < 1.0) {
        final double t = s.abs();
        if (time.abs() < t) {
          final double l = time.abs() / t;
          return (amplitude * l) + (1.0 - l);
        }
      }
      return amplitude;
    }

    switch (easing) {
      case 0: // easeIn
        final double time = value - 1.0;
        final double a = actualAmp(time);
        return -(a *
            math.pow(2.0, 10.0 * time) *
            math.sin((-time - s) * (2.0 * math.pi) / p));
      case 2: // easeInOut
        final double time = value * 2.0 - 1.0;
        final double a = actualAmp(time);
        if (time < 0.0) {
          return -0.5 *
              a *
              math.pow(2.0, 10.0 * time) *
              math.sin((-time - s) * (2.0 * math.pi) / p);
        } else {
          return 0.5 *
                  (a *
                      math.pow(2.0, 10.0 * -time) *
                      math.sin((time - s) * (2.0 * math.pi) / p)) +
              1.0;
        }
      case 1: // easeOut (default)
      default:
        final double time = value;
        final double a = actualAmp(time);
        return (a *
                math.pow(2.0, 10.0 * -time) *
                math.sin((time - s) * (2.0 * math.pi) / p)) +
            1.0;
    }
  }

  int _evalColorKfs(List<IrKeyframe> kfs, double frame) {
    if (kfs.isEmpty) return 0xFFFFFFFF;
    if (frame <= kfs.first.frame) return kfs.first.colorValue;
    if (frame >= kfs.last.frame) return kfs.last.colorValue;
    for (int i = 0; i + 1 < kfs.length; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (frame >= a.frame && frame < b.frame) {
        if (a.interpolation == InterpolationMode.hold) return a.colorValue;
        final double span = b.frame - a.frame;
        final double rawT = span > 1e-6 ? ((frame - a.frame) / span) : 0.0;
        final double t = a.interpolation == InterpolationMode.cubicBezier
            ? _sampleCubicBezierY(
                rawT, a.easingX1, a.easingY1, a.easingX2, a.easingY2)
            : rawT;
        final int ca = a.colorValue, cb = b.colorValue;
        final int oa = (((ca >>> 24) & 0xFF) +
                (((cb >>> 24) & 0xFF) - ((ca >>> 24) & 0xFF)) * t)
            .round()
            .clamp(0, 255);
        final int or = (((ca >>> 16) & 0xFF) +
                (((cb >>> 16) & 0xFF) - ((ca >>> 16) & 0xFF)) * t)
            .round()
            .clamp(0, 255);
        final int og = (((ca >>> 8) & 0xFF) +
                (((cb >>> 8) & 0xFF) - ((ca >>> 8) & 0xFF)) * t)
            .round()
            .clamp(0, 255);
        final int ob = ((ca & 0xFF) + ((cb & 0xFF) - (ca & 0xFF)) * t)
            .round()
            .clamp(0, 255);
        return (oa << 24) | (or << 16) | (og << 8) | ob;
      }
    }
    return kfs.last.colorValue;
  }

  IrKeyframe? _sampleIrTrackAt(IrTrack tr, double srcFrame, double dstFrame) {
    final List<IrKeyframe> kfs = tr.keyframes;
    if (kfs.isEmpty) return null;
    IrKeyframe a = kfs.first;
    IrKeyframe b = kfs.first;
    double t = 0.0;
    if (srcFrame <= kfs.first.frame) {
      a = b = kfs.first;
    } else if (srcFrame >= kfs.last.frame) {
      a = b = kfs.last;
    } else {
      for (int i = 0; i + 1 < kfs.length; i++) {
        if (srcFrame >= kfs[i].frame && srcFrame < kfs[i + 1].frame) {
          a = kfs[i];
          b = kfs[i + 1];
          if (a.interpolation != InterpolationMode.hold) {
            final double span = b.frame - a.frame;
            final double rawT =
                span > 1e-6 ? ((srcFrame - a.frame) / span) : 0.0;
            t = a.interpolation == InterpolationMode.cubicBezier
                ? _sampleCubicBezierY(
                    rawT, a.easingX1, a.easingY1, a.easingX2, a.easingY2)
                : rawT;
          }
          break;
        }
      }
    }
    switch (tr.valueType) {
      case KeyframeValueType.scalar:
        return IrKeyframe(
          frame: dstFrame,
          valueType: KeyframeValueType.scalar,
          interpolation: InterpolationMode.linear,
          scalarValue: a.scalarValue + (b.scalarValue - a.scalarValue) * t,
        );
      case KeyframeValueType.vec2:
        return IrKeyframe(
          frame: dstFrame,
          valueType: KeyframeValueType.vec2,
          interpolation: InterpolationMode.linear,
          vec2X: a.vec2X + (b.vec2X - a.vec2X) * t,
          vec2Y: a.vec2Y + (b.vec2Y - a.vec2Y) * t,
        );
      case KeyframeValueType.color:
        return IrKeyframe(
          frame: dstFrame,
          valueType: KeyframeValueType.color,
          interpolation: InterpolationMode.linear,
          colorValue: _evalColorKfs(kfs, srcFrame),
        );
      case KeyframeValueType.floatList:
        final List<double>? av = a.floatListValue;
        final List<double>? bv = b.floatListValue;
        if (av == null || bv == null || av.length != bv.length) return null;
        return IrKeyframe(
          frame: dstFrame,
          valueType: KeyframeValueType.floatList,
          interpolation: InterpolationMode.linear,
          floatListValue: <double>[
            for (int i = 0; i < av.length; i++) av[i] + (bv[i] - av[i]) * t,
          ],
        );
      case KeyframeValueType.boolVal:
        return IrKeyframe(
          frame: dstFrame,
          valueType: KeyframeValueType.boolVal,
          interpolation: InterpolationMode.hold,
          boolValue: t < 1.0 ? a.boolValue : b.boolValue,
        );
      case KeyframeValueType.intVal:
        return IrKeyframe(
          frame: dstFrame,
          valueType: KeyframeValueType.intVal,
          interpolation: InterpolationMode.hold,
          intValue: t < 1.0 ? a.intValue : b.intValue,
        );
    }
  }

  double _evalScalarKfs(List<IrKeyframe> kfs, double frame) {
    if (kfs.isEmpty) return 0.0;
    if (frame <= kfs.first.frame) return kfs.first.scalarValue;
    if (frame >= kfs.last.frame) return kfs.last.scalarValue;
    for (int i = 0; i + 1 < kfs.length; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (frame >= a.frame && frame < b.frame) {
        if (a.interpolation == InterpolationMode.hold) return a.scalarValue;
        final double span = b.frame - a.frame;
        final double rawT = span > 1e-6 ? ((frame - a.frame) / span) : 0.0;
        final double t = a.interpolation == InterpolationMode.cubicBezier
            ? _sampleCubicBezierY(
                rawT, a.easingX1, a.easingY1, a.easingX2, a.easingY2)
            : rawT;
        return a.scalarValue + (b.scalarValue - a.scalarValue) * t;
      }
    }
    return kfs.last.scalarValue;
  }

  double _sampleCubicBezierY(
    double x,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;
    double lo = 0.0, hi = 1.0;
    double t = x;
    for (int i = 0; i < 12; i++) {
      final double mt = 1.0 - t;
      final double bx = 3 * mt * mt * t * x1 + 3 * mt * t * t * x2 + t * t * t;
      if ((bx - x).abs() < 1e-5) break;
      if (bx < x) {
        lo = t;
      } else {
        hi = t;
      }
      t = (lo + hi) * 0.5;
    }
    final double mt = 1.0 - t;
    return 3 * mt * mt * t * y1 + 3 * mt * t * t * y2 + t * t * t;
  }

  _RiveVertex _vertexFromObj(_RivObject v) => _vertexFromObjAtFrame(v, null, 0);

  _RiveVertex _vertexFromObjAtFrame(
    _RivObject v,
    Map<int, List<IrKeyframe>>? propMap,
    double frame,
  ) {
    double prop(int key, double fallback) {
      final List<IrKeyframe>? kfs = propMap?[key];
      if (kfs != null && kfs.isNotEmpty) return _evalScalarKfs(kfs, frame);
      return v.flt(key, fallback);
    }

    final double x = prop(RivePropKey.vertexX, v.flt(RivePropKey.x, 0.0));
    final double y = prop(RivePropKey.vertexY, v.flt(RivePropKey.y, 0.0));

    if (v.typeKey == RiveTypeKey.cubicDetachedVertex) {
      final double inR = prop(RivePropKey.inRotation, 0.0);
      final double inD = prop(RivePropKey.inDistance, 0.0);
      final double outR = prop(RivePropKey.outRotation, 0.0);
      final double outD = prop(RivePropKey.outDistance, 0.0);
      return _RiveVertex.cubic(
        x,
        y,
        x + math.cos(inR) * inD,
        y + math.sin(inR) * inD,
        x + math.cos(outR) * outD,
        y + math.sin(outR) * outD,
      );
    }
    if (v.typeKey == RiveTypeKey.cubicAsymmetricVertex) {
      final double r = prop(RivePropKey.asymRotation, 0.0);
      final double inD = prop(RivePropKey.asymInDistance, 0.0);
      final double outD = prop(RivePropKey.asymOutDistance, 0.0);
      return _RiveVertex.cubic(
        x,
        y,
        x - math.cos(r) * inD,
        y - math.sin(r) * inD,
        x + math.cos(r) * outD,
        y + math.sin(r) * outD,
      );
    }
    if (v.typeKey == RiveTypeKey.cubicMirroredVertex) {
      final double r = prop(RivePropKey.mirrorRotation, 0.0);
      final double d = prop(RivePropKey.mirrorDistance, 0.0);
      return _RiveVertex.cubic(
        x,
        y,
        x - math.cos(r) * d,
        y - math.sin(r) * d,
        x + math.cos(r) * d,
        y + math.sin(r) * d,
      );
    }
    final double radius = prop(RivePropKey.vertexRadius, 0.0);
    return _RiveVertex.straight(x, y, radius);
  }

  /// Exact port of `rive-runtime`'s `Path.buildPath` (`shapes/path.dart:130-290`),
  /// including `StraightVertex.radius` rounded-corner fillets.
  (List<int>, List<double>) _buildExactRiveVerticesPath(
    List<_RiveVertex> vertices,
    bool isClosed,
  ) {
    final List<int> verbs = <int>[];
    final List<double> coords = <double>[];
    final int length = vertices.length;
    if (length < 2) return (verbs, coords);

    double outX = 0, outY = 0;
    double startX = 0, startY = 0;
    double startInX = 0, startInY = 0;
    bool startIsCubic = false;
    bool prevIsCubic = false;

    final _RiveVertex first = vertices[0];
    if (first.isCubic) {
      startIsCubic = prevIsCubic = true;
      startInX = first.inX;
      startInY = first.inY;
      outX = first.outX;
      outY = first.outY;
      startX = first.x;
      startY = first.y;
      verbs.add(PathVerb.moveTo);
      coords.addAll(<double>[startX, startY]);
    } else if (first.radius > 0 && isClosed) {
      startIsCubic = prevIsCubic = false;
      final _RiveVertex prev = vertices[length - 1];
      final _RiveVertex next = vertices[1];
      double toPrevX = (prev.isCubic ? prev.outX : prev.x) - first.x;
      double toPrevY = (prev.isCubic ? prev.outY : prev.y) - first.y;
      final double toPrevLen = math.sqrt(toPrevX * toPrevX + toPrevY * toPrevY);
      double toNextX = (next.isCubic ? next.inX : next.x) - first.x;
      double toNextY = (next.isCubic ? next.inY : next.y) - first.y;
      final double toNextLen = math.sqrt(toNextX * toNextX + toNextY * toNextY);
      if (toPrevLen > 1e-6 && toNextLen > 1e-6) {
        toPrevX /= toPrevLen;
        toPrevY /= toPrevLen;
        toNextX /= toNextLen;
        toNextY /= toNextLen;
        final double renderRadius =
            math.min(toPrevLen / 2.0, math.min(toNextLen / 2.0, first.radius));
        final double idealDist = _computeIdealControlPointDistance(
          toPrevX,
          toPrevY,
          toNextX,
          toNextY,
          renderRadius,
        );
        startInX = startX = first.x + toPrevX * renderRadius;
        startInY = startY = first.y + toPrevY * renderRadius;
        verbs.add(PathVerb.moveTo);
        coords.addAll(<double>[startX, startY]);

        final double c1x = first.x + toPrevX * (renderRadius - idealDist);
        final double c1y = first.y + toPrevY * (renderRadius - idealDist);
        final double c2x = first.x + toNextX * (renderRadius - idealDist);
        final double c2y = first.y + toNextY * (renderRadius - idealDist);
        outX = first.x + toNextX * renderRadius;
        outY = first.y + toNextY * renderRadius;
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[c1x, c1y, c2x, c2y, outX, outY]);
      } else {
        startInX = startX = outX = first.x;
        startInY = startY = outY = first.y;
        verbs.add(PathVerb.moveTo);
        coords.addAll(<double>[startX, startY]);
      }
    } else {
      startIsCubic = prevIsCubic = false;
      startInX = startX = outX = first.x;
      startInY = startY = outY = first.y;
      verbs.add(PathVerb.moveTo);
      coords.addAll(<double>[startX, startY]);
    }

    for (int i = 1; i < length; i++) {
      final _RiveVertex v = vertices[i];
      if (v.isCubic) {
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[outX, outY, v.inX, v.inY, v.x, v.y]);
        prevIsCubic = true;
        outX = v.outX;
        outY = v.outY;
      } else if (v.radius > 0 && (isClosed || i < length - 1)) {
        final _RiveVertex prev = vertices[i - 1];
        final _RiveVertex next = vertices[(i + 1) % length];
        double toPrevX = (prev.isCubic ? prev.outX : prev.x) - v.x;
        double toPrevY = (prev.isCubic ? prev.outY : prev.y) - v.y;
        final double toPrevLen =
            math.sqrt(toPrevX * toPrevX + toPrevY * toPrevY);
        double toNextX = (next.isCubic ? next.inX : next.x) - v.x;
        double toNextY = (next.isCubic ? next.inY : next.y) - v.y;
        final double toNextLen =
            math.sqrt(toNextX * toNextX + toNextY * toNextY);
        if (toPrevLen > 1e-6 && toNextLen > 1e-6) {
          toPrevX /= toPrevLen;
          toPrevY /= toPrevLen;
          toNextX /= toNextLen;
          toNextY /= toNextLen;
          final double renderRadius =
              math.min(toPrevLen / 2.0, math.min(toNextLen / 2.0, v.radius));
          final double idealDist = _computeIdealControlPointDistance(
            toPrevX,
            toPrevY,
            toNextX,
            toNextY,
            renderRadius,
          );
          final double tx = v.x + toPrevX * renderRadius;
          final double ty = v.y + toPrevY * renderRadius;
          if (prevIsCubic) {
            verbs.add(PathVerb.cubicTo);
            coords.addAll(<double>[outX, outY, tx, ty, tx, ty]);
          } else {
            verbs.add(PathVerb.lineTo);
            coords.addAll(<double>[tx, ty]);
          }
          final double c1x = v.x + toPrevX * (renderRadius - idealDist);
          final double c1y = v.y + toPrevY * (renderRadius - idealDist);
          final double c2x = v.x + toNextX * (renderRadius - idealDist);
          final double c2y = v.y + toNextY * (renderRadius - idealDist);
          outX = v.x + toNextX * renderRadius;
          outY = v.y + toNextY * renderRadius;
          verbs.add(PathVerb.cubicTo);
          coords.addAll(<double>[c1x, c1y, c2x, c2y, outX, outY]);
          prevIsCubic = false;
        } else if (prevIsCubic) {
          verbs.add(PathVerb.cubicTo);
          coords.addAll(<double>[outX, outY, v.x, v.y, v.x, v.y]);
          prevIsCubic = false;
          outX = v.x;
          outY = v.y;
        } else {
          outX = v.x;
          outY = v.y;
          verbs.add(PathVerb.lineTo);
          coords.addAll(<double>[outX, outY]);
        }
      } else if (prevIsCubic) {
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[outX, outY, v.x, v.y, v.x, v.y]);
        prevIsCubic = false;
        outX = v.x;
        outY = v.y;
      } else {
        outX = v.x;
        outY = v.y;
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[outX, outY]);
      }
    }

    if (isClosed) {
      if (prevIsCubic || startIsCubic) {
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[outX, outY, startInX, startInY, startX, startY]);
      }
      verbs.add(PathVerb.close);
    }
    return (verbs, coords);
  }

  /// Uniform morphable path representation with stable verb topology across
  /// all keyframes: emits `PathVerb.lineTo` (2 floats) for straight-to-straight
  /// edges and only emits corner-fillet `PathVerb.cubicTo` verbs on vertices
  /// enabled in [filletMask] (those with non-zero or animated corner radius).
  (List<int>, List<double>) _buildUniformCubicVerticesPath(
    List<_RiveVertex> vertices,
    bool isClosed, {
    List<bool>? filletMask,
  }) {
    final List<int> verbs = <int>[];
    final List<double> coords = <double>[];
    final int n = vertices.length;
    if (n < 2) return (verbs, coords);

    final List<bool> useFillet = (filletMask != null && filletMask.length == n)
        ? filletMask
        : List<bool>.generate(
            n,
            (int i) =>
                !vertices[i].isCubic &&
                vertices[i].radius > 0 &&
                (isClosed || (i > 0 && i < n - 1)),
            growable: false,
          );

    // For each vertex `i`, compute entry point `(enX, enY)`, corner fillet
    // control points `(fc1X, fc1Y, fc2X, fc2Y)`, exit point `(exX, exY)`, and
    // outgoing/incoming Bezier handles `(inX, inY)` / `(outX, outY)`.
    final List<double> enX = List<double>.filled(n, 0.0);
    final List<double> enY = List<double>.filled(n, 0.0);
    final List<double> exX = List<double>.filled(n, 0.0);
    final List<double> exY = List<double>.filled(n, 0.0);
    final List<double> fc1X = List<double>.filled(n, 0.0);
    final List<double> fc1Y = List<double>.filled(n, 0.0);
    final List<double> fc2X = List<double>.filled(n, 0.0);
    final List<double> fc2Y = List<double>.filled(n, 0.0);
    final List<double> inHX = List<double>.filled(n, 0.0);
    final List<double> inHY = List<double>.filled(n, 0.0);
    final List<double> outHX = List<double>.filled(n, 0.0);
    final List<double> outHY = List<double>.filled(n, 0.0);

    for (int i = 0; i < n; i++) {
      final _RiveVertex v = vertices[i];
      if (useFillet[i] &&
          !v.isCubic &&
          v.radius > 0 &&
          (isClosed || (i > 0 && i < n - 1))) {
        final _RiveVertex prev = vertices[(i - 1 + n) % n];
        final _RiveVertex next = vertices[(i + 1) % n];
        double toPrevX = (prev.isCubic ? prev.outX : prev.x) - v.x;
        double toPrevY = (prev.isCubic ? prev.outY : prev.y) - v.y;
        final double toPrevLen =
            math.sqrt(toPrevX * toPrevX + toPrevY * toPrevY);
        double toNextX = (next.isCubic ? next.inX : next.x) - v.x;
        double toNextY = (next.isCubic ? next.inY : next.y) - v.y;
        final double toNextLen =
            math.sqrt(toNextX * toNextX + toNextY * toNextY);
        if (toPrevLen > 1e-6 && toNextLen > 1e-6) {
          toPrevX /= toPrevLen;
          toPrevY /= toPrevLen;
          toNextX /= toNextLen;
          toNextY /= toNextLen;
          final double r =
              math.min(toPrevLen / 2.0, math.min(toNextLen / 2.0, v.radius));
          final double ideal = _computeIdealControlPointDistance(
            toPrevX,
            toPrevY,
            toNextX,
            toNextY,
            r,
          );
          enX[i] = inHX[i] = v.x + toPrevX * r;
          enY[i] = inHY[i] = v.y + toPrevY * r;
          fc1X[i] = v.x + toPrevX * (r - ideal);
          fc1Y[i] = v.y + toPrevY * (r - ideal);
          fc2X[i] = v.x + toNextX * (r - ideal);
          fc2Y[i] = v.y + toNextY * (r - ideal);
          exX[i] = outHX[i] = v.x + toNextX * r;
          exY[i] = outHY[i] = v.y + toNextY * r;
          continue;
        }
      }
      enX[i] = exX[i] = fc1X[i] = fc2X[i] = v.x;
      enY[i] = exY[i] = fc1Y[i] = fc2Y[i] = v.y;
      inHX[i] = v.isCubic ? v.inX : v.x;
      inHY[i] = v.isCubic ? v.inY : v.y;
      outHX[i] = v.isCubic ? v.outX : v.x;
      outHY[i] = v.isCubic ? v.outY : v.y;
    }

    verbs.add(PathVerb.moveTo);
    coords.addAll(<double>[enX[0], enY[0]]);
    if (useFillet[0]) {
      verbs.add(PathVerb.cubicTo);
      coords
          .addAll(<double>[fc1X[0], fc1Y[0], fc2X[0], fc2Y[0], exX[0], exY[0]]);
    }

    for (int i = 1; i < n; i++) {
      if (vertices[i - 1].isCubic || vertices[i].isCubic) {
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[
          outHX[i - 1],
          outHY[i - 1],
          inHX[i],
          inHY[i],
          enX[i],
          enY[i],
        ]);
      } else {
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[enX[i], enY[i]]);
      }
      if (useFillet[i]) {
        verbs.add(PathVerb.cubicTo);
        coords.addAll(
            <double>[fc1X[i], fc1Y[i], fc2X[i], fc2Y[i], exX[i], exY[i]]);
      }
    }

    if (isClosed) {
      if (vertices[n - 1].isCubic || vertices[0].isCubic) {
        verbs.add(PathVerb.cubicTo);
        coords.addAll(<double>[
          outHX[n - 1],
          outHY[n - 1],
          inHX[0],
          inHY[0],
          enX[0],
          enY[0],
        ]);
      } else {
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[enX[0], enY[0]]);
      }
      verbs.add(PathVerb.close);
    }
    return (verbs, coords);
  }

  static double _computeIdealControlPointDistance(
    double toPrevX,
    double toPrevY,
    double toNextX,
    double toNextY,
    double radius,
  ) {
    final double angle = math
        .atan2(
          toPrevX * toNextY - toPrevY * toNextX,
          toPrevX * toNextX + toPrevY * toNextY,
        )
        .abs();
    if (angle < 1e-6 || (math.pi - angle).abs() < 1e-6) return 0.0;
    return math.min(
      radius,
      (4.0 / 3.0) *
          math.tan(math.pi / (2.0 * ((2.0 * math.pi) / angle))) *
          radius *
          (angle < math.pi / 2.0
              ? 1.0 + math.cos(angle)
              : 2.0 - math.sin(angle)),
    );
  }

  IrTransform _extractTransform(_RivObject o) => IrTransform(
        posX: o.flt(RivePropKey.x, 0.0),
        posY: o.flt(RivePropKey.y, 0.0),
        rotation: o.flt(RivePropKey.rotation, 0.0),
        scaleX: o.flt(RivePropKey.scaleX, 1.0),
        scaleY: o.flt(RivePropKey.scaleY, 1.0),
      );

  IrTransform _extractBoneOrNodeTransform(int objIdx, List<_RivObject> abObjs) {
    final _RivObject o = abObjs[objIdx];
    if (o.typeKey == RiveTypeKey.rootBone) {
      return IrTransform(
        posX: o.flt(RivePropKey.rootBoneX, o.flt(RivePropKey.x, 0.0)),
        posY: o.flt(RivePropKey.rootBoneY, o.flt(RivePropKey.y, 0.0)),
        rotation: o.flt(RivePropKey.rotation, 0.0),
        scaleX: o.flt(RivePropKey.scaleX, 1.0),
        scaleY: o.flt(RivePropKey.scaleY, 1.0),
      );
    }
    if (o.typeKey == RiveTypeKey.bone) {
      final int parentObj = o.u32(RivePropKey.parentId, 0);
      final double parentLen = (parentObj >= 0 && parentObj < abObjs.length)
          ? abObjs[parentObj].flt(RivePropKey.boneLength, 0.0)
          : 0.0;
      return IrTransform(
        posX: parentLen,
        posY: 0.0,
        rotation: o.flt(RivePropKey.rotation, 0.0),
        scaleX: o.flt(RivePropKey.scaleX, 1.0),
        scaleY: o.flt(RivePropKey.scaleY, 1.0),
      );
    }
    return _extractTransform(o);
  }

  Affine2D _objectLocalAffine(int objIdx, List<_RivObject> abObjs) {
    final int tk = abObjs[objIdx].typeKey;
    if (tk == RiveTypeKey.node ||
        tk == RiveTypeKey.shape ||
        tk == RiveTypeKey.bone ||
        tk == RiveTypeKey.rootBone ||
        tk == RiveTypeKey.solo ||
        tk == RiveTypeKey.image ||
        tk == RiveTypeKey.text ||
        tk == RiveTypeKey.nSlicer ||
        tk == RiveTypeKey.layoutComponent ||
        tk == RiveTypeKey.nestedArtboard ||
        tk == RiveTypeKey.nestedArtboardLeaf ||
        tk == RiveTypeKey.nestedArtboardLayout ||
        tk == RiveTypeKey.scriptedNode ||
        tk == RiveTypeKey.pointsPath ||
        tk == RiveTypeKey.rectangle ||
        tk == RiveTypeKey.ellipse ||
        tk == RiveTypeKey.triangle ||
        tk == RiveTypeKey.polygon ||
        tk == RiveTypeKey.star) {
      return Affine2D.fromTransform(
          _extractBoneOrNodeTransform(objIdx, abObjs));
    }
    return Affine2D.identity;
  }

  /// Propagates Entry-state animation tracks of `NestedStateMachine` (95)
  /// children into their host artboard's animations so nested precomps render
  /// in their active initial state (e.g. `Chest` Idle, `Button` State_1/Idle).
  void _propagateNestedStateMachineEntryPoses({
    required IrDocument doc,
    required List<(int parentCompIdx, int targetCompIdx, int nestedSmIdx)>
        nestedStateMachines,
    required Map<int, (int start, int end)> animRangeByComp,
    required Map<int, List<int>> smIndicesByComp,
  }) {
    if (nestedStateMachines.isEmpty) return;

    // Resolve each target composition's unconditional Entry-state animation(s)
    List<int> entryAnimIndicesFor(int targetCompIdx, int nestedSmLocalIdx) {
      final List<int> sms = smIndicesByComp[targetCompIdx] ?? const <int>[];
      if (sms.isEmpty) return const <int>[];
      final int smDocIdx =
          nestedSmLocalIdx >= 0 && nestedSmLocalIdx < sms.length
              ? sms[nestedSmLocalIdx]
              : sms.first;
      final IrStateMachine sm = doc.stateMachines[smDocIdx];
      final List<int> animIdxs = <int>[];
      for (final IrStateMachineLayer layer in sm.layers) {
        final int entryIdx =
            layer.states.indexWhere((IrState s) => s.kind == StateKind.entry);
        if (entryIdx < 0) continue;
        for (final IrStateTransition tr in layer.transitions) {
          if (tr.fromStateIndex != entryIdx || tr.conditions.isNotEmpty) {
            continue;
          }
          if (tr.toStateIndex >= 0 && tr.toStateIndex < layer.states.length) {
            final IrState dst = layer.states[tr.toStateIndex];
            final int? animIdx = dst.animationIndex;
            if (dst.kind == StateKind.animation &&
                animIdx != null &&
                animIdx >= 0 &&
                animIdx < doc.animations.length &&
                !animIdxs.contains(animIdx)) {
              animIdxs.add(animIdx);
            }
          }
          break;
        }
      }
      return animIdxs;
    }

    // Deduplicate `(parentCompIdx, targetCompIdx)` pairs (e.g., Main embeds
    // `Item Value` twice; both share `compIdx = 4`).
    final Set<(int, int)> seenPairs = <(int, int)>{};
    for (final (int parentCompIdx, int targetCompIdx, int nestedSmIdx)
        in nestedStateMachines) {
      if (!seenPairs.add((parentCompIdx, targetCompIdx))) continue;
      final List<int> entryAnims =
          entryAnimIndicesFor(targetCompIdx, nestedSmIdx);
      if (entryAnims.isEmpty) continue;

      final (int pStart, int pEnd) = animRangeByComp[parentCompIdx] ?? (0, 0);
      for (int pAi = pStart; pAi < pEnd; pAi++) {
        final IrAnimation parentAnim = doc.animations[pAi];
        final bool parentHadTargetTracks = parentAnim.tracks.any(
          (IrTrack t) => t.compositionIndex == targetCompIdx,
        );
        if (parentHadTargetTracks) continue;

        final Set<(TrackTargetKind, int, AnimatedProperty)> covered =
            <(TrackTargetKind, int, AnimatedProperty)>{};
        // Later layers override earlier layers (iterate in reverse so the
        // highest-priority layer's track wins for any duplicate target).
        for (int ei = entryAnims.length - 1; ei >= 0; ei--) {
          final IrAnimation srcAnim = doc.animations[entryAnims[ei]];
          for (final IrTrack tr in srcAnim.tracks) {
            if (tr.compositionIndex != targetCompIdx) continue;
            final (TrackTargetKind, int, AnimatedProperty) key =
                (tr.targetKind, tr.targetId, tr.property);
            if (!covered.add(key)) continue;
            // Clone `IrTrack` so later optimizer passes that mutate `targetId`
            // in-place (node/geometry/paint remapping) never double-remap a
            // shared track instance!
            parentAnim.tracks.add(
              IrTrack(
                targetKind: tr.targetKind,
                compositionIndex: tr.compositionIndex,
                targetId: tr.targetId,
                property: tr.property,
                valueType: tr.valueType,
                keyframes: List<IrKeyframe>.of(tr.keyframes),
              ),
            );
          }
        }
      }
    }
  }

  /// Resolves Flexbox box transforms for Rive `LayoutComponent` (`409`)
  /// and `NestedArtboardLayout` (`452`) objects using `LayoutComponentStyle`
  /// (`420`) properties. When [writeBack] is true (default), populates `x`/`y`
  /// (and `scaleX`/`scaleY` for fitted nested artboards) in-place on [abObjs].
  /// Optional [propOverrides] allows re-solving layout at animated frames.
  Map<int, ({double x, double y, double w, double h, bool visible})>
      _resolveRiveFlexLayout({
    required List<_RivObject> abObjs,
    required int sceneEnd,
    required Map<int, List<int>> childrenOf,
    required double artboardWidth,
    required double artboardHeight,
    required List<(double w, double h)> artboardSizes,
    IrDocument? doc,
    Map<int, _TtfMetrics> fontMetricsByRiveAssetId = const <int, _TtfMetrics>{},
    Map<int, Map<int, Object>>? baseProps,
    Map<int, Map<int, Object>>? propOverrides,
    bool writeBack = true,
  }) {
    final Map<int, ({double x, double y, double w, double h, bool visible})>
        solved =
        <int, ({double x, double y, double w, double h, bool visible})>{};
    bool hasAnyLayout = false;
    final Map<int, int> styleIdByOwner = <int, int>{};
    for (int i = 1; i < sceneEnd; i++) {
      final _RivObject o = abObjs[i];
      if (o.typeKey == RiveTypeKey.layoutComponent ||
          o.typeKey == RiveTypeKey.nestedArtboardLayout ||
          o.typeKey == RiveTypeKey.nestedArtboardLeaf) {
        hasAnyLayout = true;
      } else if (o.typeKey == RiveTypeKey.layoutComponentStyle) {
        final int p = o.u32(RivePropKey.parentId, 0);
        styleIdByOwner.putIfAbsent(p, () => i);
      }
    }
    if (!hasAnyLayout) return solved;

    Object? propOf(int objIdx, int key) {
      final Map<int, Object>? ov = propOverrides?[objIdx];
      if (ov != null && ov.containsKey(key)) return ov[key];
      final Map<int, Object>? bp = baseProps?[objIdx];
      if (bp != null) return bp[key];
      return abObjs[objIdx].props[key];
    }

    int u32Of(int objIdx, int key, int def) {
      final Object? v = propOf(objIdx, key);
      return v is int ? v : def;
    }

    double fltOf(int objIdx, int key, double def) {
      final Object? v = propOf(objIdx, key);
      return v is double ? v : (v is int ? v.toDouble() : def);
    }

    bool hasPropOf(int objIdx, int key) {
      final Map<int, Object>? ov = propOverrides?[objIdx];
      if (ov != null && ov.containsKey(key)) return true;
      final Map<int, Object>? bp = baseProps?[objIdx];
      if (bp != null) return bp.containsKey(key);
      return abObjs[objIdx].props.containsKey(key);
    }

    int? styleIdFor(int objIdx) {
      final int styleId = u32Of(objIdx, RivePropKey.layoutStyleId, -1);
      if (styleId > 0 &&
          styleId < sceneEnd &&
          abObjs[styleId].typeKey == RiveTypeKey.layoutComponentStyle) {
        return styleId;
      }
      return styleIdByOwner[objIdx];
    }

    // Returns `(hAlign, vAlign, justifyMode)` where `justifyMode` is:
    // `0 = normal`, `1 = spaceBetween`, `2 = spaceAround`, `3 = spaceEvenly`.
    (int hAlign, int vAlign, int justifyMode) decodeAlign(
      int alignType, {
      int? explicitJustify,
    }) {
      // LayoutAlignmentType: 0..2 top(L/C/R), 3..5 center(L/C/R),
      // 6..8 bottom(L/C/R), 9..11 spaceBetween(Start/Center/End),
      // 12..14 spaceAround(Start/Center/End), 15..17 spaceEvenly(Start/Center/End).
      int h;
      int v;
      int jm = 0;
      if (alignType >= 9 && alignType <= 11) {
        final int cross = alignType - 9;
        h = cross;
        v = cross;
        jm = 1;
      } else if (alignType >= 12 && alignType <= 14) {
        final int cross = alignType - 12;
        h = cross;
        v = cross;
        jm = 2;
      } else if (alignType >= 15 && alignType <= 17) {
        final int cross = alignType - 15;
        h = cross;
        v = cross;
        jm = 3;
      } else {
        final int a = alignType.clamp(0, 8);
        h = a % 3;
        v = a ~/ 3;
      }
      if (explicitJustify != null) {
        switch (explicitJustify) {
          case 3:
            jm = 1;
          case 4:
            jm = 2;
          case 5:
            jm = 3;
        }
      }
      return (h, v, jm);
    }

    void resizeMatchingChildRects(
      int layoutObj,
      double origW,
      double origH,
      double mw,
      double mh,
    ) {
      if (origW <= 1e-3 || origH <= 1e-3) return;
      if ((mw - origW).abs() <= 0.5 && (mh - origH).abs() <= 0.5) return;
      for (final int child in childrenOf[layoutObj] ?? const <int>[]) {
        if (abObjs[child].typeKey != RiveTypeKey.shape) continue;
        final double sx = abObjs[child].flt(RivePropKey.x, 0.0);
        final double sy = abObjs[child].flt(RivePropKey.y, 0.0);
        if (sx.abs() > 0.5 || sy.abs() > 0.5) continue;
        for (final int sub in childrenOf[child] ?? const <int>[]) {
          if (abObjs[sub].typeKey != RiveTypeKey.rectangle) continue;
          final double ox = abObjs[sub].flt(RivePropKey.paramOriginX, 0.5);
          final double oy = abObjs[sub].flt(RivePropKey.paramOriginY, 0.5);
          if (ox.abs() > 0.01 || oy.abs() > 0.01) continue;
          final double rw = abObjs[sub].flt(RivePropKey.paramWidth, 0.0);
          final double rh = abObjs[sub].flt(RivePropKey.paramHeight, 0.0);
          if ((rw - origW).abs() <= 0.5 && (rh - origH).abs() <= 0.5) {
            abObjs[sub].props[RivePropKey.paramWidth] = mw;
            abObjs[sub].props[RivePropKey.paramHeight] = mh;
          }
        }
      }
    }

    void layoutContainer(int ownerObj, double cw, double ch) {
      final int? stId = styleIdFor(ownerObj);
      // 0=column, 1=columnReverse, 2=row (default), 3=rowReverse
      final int flexDir = stId != null ? u32Of(stId, 598, 2) : 2;
      final bool isCol = flexDir == 0 || flexDir == 1;
      final bool isReverse = flexDir == 1 || flexDir == 3;
      final int alignType = stId != null ? u32Of(stId, 632, 0) : 0;
      final int? explicitJustify =
          (stId != null && hasPropOf(stId, RivePropKey.layoutJustifyContent))
              ? u32Of(stId, RivePropKey.layoutJustifyContent, 0)
              : null;
      final (int hAlign, int vAlign, int justifyMode) =
          decodeAlign(alignType, explicitJustify: explicitJustify);
      final double padL = stId != null ? fltOf(stId, 512, 0.0) : 0.0;
      final double padR = stId != null ? fltOf(stId, 513, 0.0) : 0.0;
      final double padT = stId != null ? fltOf(stId, 514, 0.0) : 0.0;
      final double padB = stId != null ? fltOf(stId, 515, 0.0) : 0.0;
      final double gapH = stId != null ? fltOf(stId, 498, 0.0) : 0.0;
      final double gapV = stId != null ? fltOf(stId, 499, 0.0) : 0.0;
      final double innerW = math.max(0.0, cw - padL - padR);
      final double innerH = math.max(0.0, ch - padT - padB);

      final List<int> kids = childrenOf[ownerObj] ?? const <int>[];
      final List<int> relLayoutKids = <int>[];
      final List<int> absLayoutKids = <int>[];
      final List<int> hiddenLayoutKids = <int>[];

      for (final int c in kids) {
        final int ctk = abObjs[c].typeKey;
        if (ctk == RiveTypeKey.layoutComponent) {
          final int? cstId = styleIdFor(c);
          final int disp =
              cstId != null ? u32Of(cstId, RivePropKey.layoutDisplay, 0) : 0;
          if (disp != 0) {
            hiddenLayoutKids.add(c);
            continue;
          }
          final int posType = cstId != null ? u32Of(cstId, 597, 1) : 1; // 2=abs
          if (posType == 2) {
            absLayoutKids.add(c);
          } else {
            relLayoutKids.add(c);
          }
        } else if (ctk == RiveTypeKey.nSlicer) {
          final double sw = fltOf(c, 697, 0.0);
          final double sh = fltOf(c, 698, 0.0);
          if (writeBack &&
              sw > 1e-3 &&
              sh > 1e-3 &&
              innerW > 1e-3 &&
              innerH > 1e-3) {
            abObjs[c].props[RivePropKey.scaleX] = innerW / sw;
            abObjs[c].props[RivePropKey.scaleY] = innerH / sh;
          }
        } else if (ctk == RiveTypeKey.nestedArtboardLayout ||
            ctk == RiveTypeKey.nestedArtboardLeaf) {
          final int targetAb = u32Of(c, RivePropKey.nestedArtboardId, 0);
          if (targetAb >= 0 && targetAb < artboardSizes.length) {
            final (double tw, double th) = artboardSizes[targetAb];
            if (tw > 1e-3 && th > 1e-3 && innerW > 1e-3 && innerH > 1e-3) {
              double sx = 1.0;
              double sy = 1.0;
              if (ctk == RiveTypeKey.nestedArtboardLeaf) {
                // Rive Fit enum (`prop 538`): 0=fill, 1=contain, 2=cover,
                // 3=fitWidth, 4=fitHeight, 5=none, 6=scaleDown, 7=layout.
                final int fit = u32Of(c, RivePropKey.nestedLeafFit, 1);
                switch (fit) {
                  case 0:
                    sx = innerW / tw;
                    sy = innerH / th;
                  case 1:
                    sx = sy = math.min(innerW / tw, innerH / th);
                  case 2:
                    sx = sy = math.max(innerW / tw, innerH / th);
                  case 3:
                    sx = sy = innerW / tw;
                  case 4:
                    sx = sy = innerH / th;
                  case 6:
                    sx = sy = math.min(1.0, math.min(innerW / tw, innerH / th));
                  default:
                    sx = sy = 1.0;
                }
              } else {
                // Rive NestedArtboardLayout fit (`prop 667`):
                // `0` = contain (default), `1` = Fit.layout (1:1 scale),
                // `2` = cover, `3` = fitWidth, `4` = fitHeight, `5` = none,
                // `6` = scaleDown, `7` = fill.
                final int fit = u32Of(c, RivePropKey.nestedLayoutFit, 0);
                switch (fit) {
                  case 1:
                  case 5:
                    sx = sy = 1.0;
                  case 2:
                    sx = sy = math.max(innerW / tw, innerH / th);
                  case 3:
                    sx = sy = innerW / tw;
                  case 4:
                    sx = sy = innerH / th;
                  case 6:
                    sx = sy = math.min(1.0, math.min(innerW / tw, innerH / th));
                  case 7:
                    sx = innerW / tw;
                    sy = innerH / th;
                  default:
                    sx = sy = math.min(innerW / tw, innerH / th);
                }
              }
              final double dw = tw * sx;
              final double dh = th * sy;
              final double baseX = ctk == RiveTypeKey.nestedArtboardLeaf
                  ? fltOf(c, RivePropKey.x, 0.0)
                  : 0.0;
              final double baseY = ctk == RiveTypeKey.nestedArtboardLeaf
                  ? fltOf(c, RivePropKey.y, 0.0)
                  : 0.0;
              final int effH;
              final int effV;
              if (ctk == RiveTypeKey.nestedArtboardLeaf) {
                // Honor authored `NestedArtboardLeaf` alignment (`prop 539`:
                // 0..8 3x3 grid, default `4` = center).
                final int leafAlign =
                    u32Of(c, RivePropKey.nestedLeafAlignment, 4).clamp(0, 8);
                effH = leafAlign % 3;
                effV = leafAlign ~/ 3;
              } else if (hasPropOf(c, RivePropKey.nestedLayoutAlignment)) {
                // Honor authored `NestedArtboardLayout` alignment (`prop 668`:
                // 0..8 3x3 grid) when explicitly specified.
                final int layoutAlign =
                    u32Of(c, RivePropKey.nestedLayoutAlignment, 4).clamp(0, 8);
                effH = layoutAlign % 3;
                effV = layoutAlign ~/ 3;
              } else {
                effH = hAlign;
                effV = vAlign;
              }
              final double tx = baseX +
                  padL +
                  switch (effH) {
                    1 => (innerW - dw) * 0.5,
                    2 => innerW - dw,
                    _ => 0.0,
                  };
              final double ty = baseY +
                  padT +
                  switch (effV) {
                    1 => (innerH - dh) * 0.5,
                    2 => innerH - dh,
                    _ => 0.0,
                  };
              solved[c] = (x: tx, y: ty, w: dw, h: dh, visible: true);
              if (writeBack) {
                abObjs[c].props[RivePropKey.x] = tx;
                abObjs[c].props[RivePropKey.y] = ty;
                abObjs[c].props[RivePropKey.scaleX] = sx;
                abObjs[c].props[RivePropKey.scaleY] = sy;
              }
            }
          }
        }
      }

      // `widthScaleType` (655) / `heightScaleType` (656): 0=fixed, 1=fill, 2=hug
      bool isFillW(int c) {
        final int? sid = styleIdFor(c);
        return (sid != null
                ? u32Of(sid, RivePropKey.layoutWidthScaleType, 0)
                : 0) ==
            1;
      }

      bool isFillH(int c) {
        final int? sid = styleIdFor(c);
        return (sid != null
                ? u32Of(sid, RivePropKey.layoutHeightScaleType, 0)
                : 0) ==
            1;
      }

      bool isHugW(int c) {
        final int? sid = styleIdFor(c);
        return (sid != null
                ? u32Of(sid, RivePropKey.layoutWidthScaleType, 0)
                : 0) ==
            2;
      }

      bool isHugH(int c) {
        final int? sid = styleIdFor(c);
        return (sid != null
                ? u32Of(sid, RivePropKey.layoutHeightScaleType, 0)
                : 0) ==
            2;
      }

      double estimateTextLineWidth(
        String line,
        double fs,
        double ls, {
        int fontWeight = 400,
      }) {
        if (line.isEmpty) return 0.0;
        double w = 0.0;
        for (int i = 0; i < line.length; i++) {
          final int cu = line.codeUnitAt(i);
          if (cu == 32) {
            w += fs * 0.28;
          } else if (cu == 105 ||
              cu == 108 ||
              cu == 73 ||
              cu == 106 ||
              cu == 116 ||
              cu == 102 ||
              cu == 114 ||
              cu == 49 ||
              cu == 46 ||
              cu == 44 ||
              cu == 58 ||
              cu == 59 ||
              cu == 33 ||
              cu == 124 ||
              cu == 39) {
            w += fs * 0.36;
          } else if (cu == 87 ||
              cu == 77 ||
              cu == 37 ||
              cu == 64 ||
              cu == 109 ||
              cu == 119) {
            w += fs * 0.90;
          } else if (cu >= 65 && cu <= 90) {
            w += fs * 0.72;
          } else if (cu >= 48 && cu <= 57) {
            w += fs * 0.62;
          } else {
            w += fs * 0.59;
          }
        }
        if (fontWeight >= 600) {
          w *= 1.07;
        }
        if (line.length > 1) {
          w += (line.length - 1) * ls;
        }
        return math.max(0.0, w);
      }

      (double w, double h, bool isDataBound, double fontSize, int lineCount)
          intrinsicTextSize(int containerObj, {double? wrapWidth}) {
        double maxW = 0.0;
        double maxH = 0.0;
        bool anyDataBound = false;
        double outFs = 16.0;
        int outLines = 1;
        for (final int child in childrenOf[containerObj] ?? const <int>[]) {
          if (abObjs[child].typeKey != RiveTypeKey.text) continue;
          final _RivObject to = abObjs[child];
          double fs = 16.0;
          double ls = 0.0;
          double lhPx = -1.0;
          int fw = 400;
          Map<int, double>? axisValues;
          int fontAssetId = -1;
          bool hasStyle = false;
          bool isDataBound = false;
          final StringBuffer sb = StringBuffer();
          for (final int sc in childrenOf[child] ?? const <int>[]) {
            final int stk = abObjs[sc].typeKey;
            if (stk == RiveTypeKey.textStyle && !hasStyle) {
              hasStyle = true;
              fs = abObjs[sc].flt(RivePropKey.textStyleFontSize, 16.0);
              ls = abObjs[sc].flt(RivePropKey.textStyleLetterSpacing, 0.0);
              lhPx = abObjs[sc].flt(RivePropKey.textStyleLineHeight, -1.0);
              fontAssetId =
                  abObjs[sc].u32(RivePropKey.textStyleFontAssetId, -1);
              for (final int ax in childrenOf[sc] ?? const <int>[]) {
                if (abObjs[ax].typeKey == RiveTypeKey.textStyleAxis) {
                  final int axTag =
                      abObjs[ax].u32(RivePropKey.textStyleAxisTag, 0);
                  final double axVal =
                      abObjs[ax].flt(RivePropKey.textStyleAxisValue, 0.0);
                  if (axTag != 0) {
                    (axisValues ??= <int, double>{})[axTag] = axVal;
                    if (axTag == 0x77676874) {
                      fw = axVal.round();
                    }
                  }
                }
              }
            } else if (stk == RiveTypeKey.textValueRun) {
              String? resolvedVmText;
              if (abObjs[sc].dataBinds.isNotEmpty) {
                isDataBound = true;
                anyDataBound = true;
                if (doc != null && doc.viewModels.isNotEmpty) {
                  for (final _RivObject db in abObjs[sc].dataBinds) {
                    if (db.u32(586, -1) != RivePropKey.textRunText) continue;
                    final List<int> path = db.pathIds(588);
                    if (path.length >= 2 && path[0] < doc.viewModels.length) {
                      final int vmIdx = path[0];
                      final int propIdx = path[1];
                      final IrViewModelDef vm = doc.viewModels[vmIdx];
                      if (propIdx >= 0 && propIdx < vm.properties.length) {
                        final IrViewModelProperty pDef = vm.properties[propIdx];
                        IrViewModelInstance? inst;
                        for (final IrViewModelInstance cand
                            in doc.viewModelInstances) {
                          if (cand.viewModelIndex == vmIdx) {
                            inst = cand;
                            break;
                          }
                        }
                        if (inst != null) {
                          for (final IrViewModelInstanceValue val
                              in inst.values) {
                            if (val.propertyIndex != propIdx) continue;
                            if (pDef.kind == ViewModelPropertyKind.string &&
                                val.stringValue != null) {
                              resolvedVmText = val.stringValue;
                            } else if (pDef.kind ==
                                ViewModelPropertyKind.number) {
                              resolvedVmText =
                                  val.numberValue.round().toString();
                            } else if (pDef.kind ==
                                    ViewModelPropertyKind.enumVal &&
                                pDef.refIndex < doc.viewModelEnums.length) {
                              final List<String> opts =
                                  doc.viewModelEnums[pDef.refIndex].values;
                              if (val.intValue >= 0 &&
                                  val.intValue < opts.length) {
                                resolvedVmText = opts[val.intValue];
                              }
                            }
                            break;
                          }
                        }
                      }
                    }
                    if (resolvedVmText != null) break;
                  }
                }
              }
              final Object? ovStr =
                  propOverrides?[sc]?[RivePropKey.textRunText];
              final String? s = (ovStr is String ? ovStr : null) ??
                  resolvedVmText ??
                  abObjs[sc].str(RivePropKey.textRunText);
              if (s != null) sb.write(s);
            }
          }
          String rawText = sb.toString();
          while (rawText.endsWith('\n') || rawText.endsWith('\r')) {
            rawText = rawText.substring(0, rawText.length - 1);
          }
          final int sizing = to.u32(RivePropKey.textSizing, 0);
          final double fixedW = (sizing == 1 || sizing == 2)
              ? to.flt(RivePropKey.textWidth, 0.0)
              : 0.0;
          final double fixedH =
              sizing == 2 ? to.flt(RivePropKey.textHeight, 0.0) : 0.0;
          final List<String> lines =
              rawText.isEmpty ? const <String>[''] : rawText.split('\n');
          final _TtfMetrics? ttf = fontAssetId >= 0
              ? fontMetricsByRiveAssetId[fontAssetId]
              : (fontMetricsByRiveAssetId.isNotEmpty
                  ? fontMetricsByRiveAssetId.values.first
                  : null);
          double measureStr(String line) => ttf != null
              ? ttf.measureLineWidth(
                  line,
                  fs,
                  ls,
                  fontWeight: fw,
                  axisValues: axisValues,
                )
              : estimateTextLineWidth(line, fs, ls, fontWeight: fw);

          final double effWrapW = fixedW > 0.0
              ? fixedW
              : ((wrapWidth != null && wrapWidth > 0.0) ? wrapWidth : 0.0);
          double tw = effWrapW;
          int wrappedLineCount = lines.length;
          if (effWrapW > 0.0) {
            wrappedLineCount = 0;
            for (final String para in lines) {
              if (para.isEmpty) {
                wrappedLineCount++;
                continue;
              }
              // Rive's line_breaker wraps on whitespace boundaries (not ASCII
              // hyphens), matching `AnimationRenderer`'s `-\u2060` guard.
              final List<String> spaceWords = para.split(' ');
              String curLine = '';
              for (int wi = 0; wi < spaceWords.length; wi++) {
                final String w = spaceWords[wi];
                if (curLine.isEmpty) {
                  curLine = w;
                } else {
                  final String cand = '$curLine $w';
                  if (measureStr(cand) <= effWrapW + 0.05) {
                    curLine = cand;
                  } else {
                    wrappedLineCount++;
                    curLine = w;
                  }
                }
              }
              wrappedLineCount++;
            }
            if (wrappedLineCount < 1) wrappedLineCount = 1;
          } else {
            for (final String line in lines) {
              final double lw = measureStr(line);
              if (lw > tw) tw = lw;
            }
            if (isDataBound &&
                doc == null &&
                rawText.length <= 2 &&
                int.tryParse(rawText) != null) {
              tw = math.max(tw, 2.4 * 0.58 * fs);
            }
          }
          final double th;
          if (fixedH > 0.0) {
            th = fixedH;
          } else if (effWrapW > 0.0 &&
              lhPx > 0.0 &&
              ttf != null &&
              ttf.ascentRatio > 0.0 &&
              ttf.descentRatio > 0.0) {
            final double rawAsc = ttf.ascentRatio * fs;
            final double baseline0 = rawAsc > lhPx ? lhPx : rawAsc;
            final double descRatio =
                ttf.descentRatio / (ttf.ascentRatio + ttf.descentRatio);
            th = baseline0 + (wrappedLineCount - 1) * lhPx + lhPx * descRatio;
          } else {
            final double lineH = lhPx > 0.0 ? lhPx : fs * 1.25;
            th = wrappedLineCount * lineH;
          }
          if (tw > maxW) maxW = tw;
          if (th > maxH) maxH = th;
          outFs = fs;
          outLines = wrappedLineCount;
        }
        return (maxW, maxH, anyDataBound, outFs, outLines);
      }

      final Set<int> hugVisiting = <int>{};
      (double w, double h) measureHugSize(
        int c, {
        double? availW,
        double? availH,
      }) {
        final double rawW = fltOf(c, RivePropKey.width, 0.0);
        final double rawH = fltOf(c, RivePropKey.height, 0.0);
        if (!hugVisiting.add(c)) return (rawW, rawH);
        try {
          final int? cStId = styleIdFor(c);
          final int cFlexDir = cStId != null ? u32Of(cStId, 598, 2) : 2;
          final bool cIsCol = cFlexDir == 0 || cFlexDir == 1;
          final int cFlexWrap = cStId != null ? u32Of(cStId, 604, 0) : 0;
          final double cPadL = cStId != null ? fltOf(cStId, 512, 0.0) : 0.0;
          final double cPadR = cStId != null ? fltOf(cStId, 513, 0.0) : 0.0;
          final double cPadT = cStId != null ? fltOf(cStId, 514, 0.0) : 0.0;
          final double cPadB = cStId != null ? fltOf(cStId, 515, 0.0) : 0.0;
          final double cGapH = cStId != null ? fltOf(cStId, 498, 0.0) : 0.0;
          final double cGapV = cStId != null ? fltOf(cStId, 499, 0.0) : 0.0;

          final List<int> cRelKids = <int>[];
          double nestedW = 0.0;
          double nestedH = 0.0;
          for (final int k in childrenOf[c] ?? const <int>[]) {
            final int ktk = abObjs[k].typeKey;
            if (ktk == RiveTypeKey.layoutComponent) {
              final int? kst = styleIdFor(k);
              if (kst != null &&
                  u32Of(kst, RivePropKey.layoutDisplay, 0) != 0) {
                continue;
              }
              if (kst != null && u32Of(kst, 597, 1) == 2) continue;
              cRelKids.add(k);
            } else if (ktk == RiveTypeKey.nestedArtboardLayout) {
              final int tab = u32Of(k, RivePropKey.nestedArtboardId, 0);
              if (tab >= 0 && tab < artboardSizes.length) {
                if (artboardSizes[tab].$1 > nestedW) {
                  nestedW = artboardSizes[tab].$1;
                }
                if (artboardSizes[tab].$2 > nestedH) {
                  nestedH = artboardSizes[tab].$2;
                }
              }
            }
          }

          double hw;
          double hh;
          if (cRelKids.isEmpty) {
            final double? wrapW = !isHugW(c)
                ? math.max(
                    0.0,
                    (isFillW(c) && availW != null ? availW : rawW) -
                        cPadL -
                        cPadR,
                  )
                : null;
            final (
              double tw,
              double th,
              bool isDataBound,
              double textFs,
              int lineCount,
            ) = intrinsicTextSize(c, wrapWidth: wrapW);
            if (tw > 0.0 || th > 0.0) {
              hw = cPadL + cPadR + tw;
              // For single-line non-data-bound text hug boxes, preserve Rive's
              // editor-measured HarfBuzz line height when present (`rawH`),
              // while always computing `hw` from true glyph advances so
              // duplicated pill templates never retain stale `rawW`.
              final bool validRawH = !isDataBound &&
                  (wrapW == null || wrapW <= 0.0) &&
                  lineCount == 1 &&
                  rawH >= textFs * 0.8 &&
                  rawH <= textFs * 2.0;
              hh = validRawH ? rawH : (cPadT + cPadB + th);
            } else if (nestedW > 0.0 || nestedH > 0.0) {
              hw = cPadL + cPadR + nestedW;
              hh = cPadT + cPadB + nestedH;
            } else {
              hw = rawW;
              hh = rawH;
            }
          } else {
            final double? cInnerMaxW =
                availW != null ? math.max(0.0, availW - cPadL - cPadR) : null;
            final double? cInnerMaxH =
                availH != null ? math.max(0.0, availH - cPadT - cPadB) : null;
            final List<double> kws = <double>[];
            final List<double> khs = <double>[];
            final List<double> kmls = <double>[];
            final List<double> kmrs = <double>[];
            final List<double> kmts = <double>[];
            final List<double> kmbs = <double>[];
            for (final int k in cRelKids) {
              final int? kst = styleIdFor(k);
              final double kml = kst != null ? fltOf(kst, 508, 0.0) : 0.0;
              final double kmr = kst != null ? fltOf(kst, 509, 0.0) : 0.0;
              final double kmt = kst != null ? fltOf(kst, 510, 0.0) : 0.0;
              final double kmb = kst != null ? fltOf(kst, 511, 0.0) : 0.0;
              final double krawW = fltOf(k, RivePropKey.width, 0.0);
              final double krawH = fltOf(k, RivePropKey.height, 0.0);
              final bool khugW = isHugW(k);
              final bool khugH = isHugH(k);
              final bool kfillW = isFillW(k);
              final bool kfillH = isFillH(k);
              double kw = krawW;
              double kh = krawH;
              if (khugW || khugH || kfillW || kfillH) {
                final (double subW, double subH) = measureHugSize(
                  k,
                  availW: (kfillW && cInnerMaxW != null)
                      ? math.max(0.0, cInnerMaxW - kml - kmr)
                      : null,
                  availH: (kfillH && cInnerMaxH != null)
                      ? math.max(0.0, cInnerMaxH - kmt - kmb)
                      : null,
                );
                if (khugW) {
                  kw = subW;
                } else if (kfillW) {
                  kw = subW > 0.0 ? subW : kw;
                }
                if (khugH) {
                  kh = subH;
                } else if (kfillH) {
                  kh = subH > 0.0 ? subH : kh;
                }
              }
              kws.add(kw);
              khs.add(kh);
              kmls.add(kml);
              kmrs.add(kmr);
              kmts.add(kmt);
              kmbs.add(kmb);
            }

            final double mainGap = cIsCol ? cGapV : cGapH;
            final double crossGap = cIsCol ? cGapH : cGapV;
            final double? maxMain = cIsCol ? cInnerMaxH : cInnerMaxW;
            if (cFlexWrap != 0 &&
                maxMain != null &&
                maxMain > 1e-3 &&
                cRelKids.length > 1) {
              double curMain = 0.0;
              double curCross = 0.0;
              double maxLineMain = 0.0;
              double totalCross = 0.0;
              int lineCount = 0;
              int lineItems = 0;
              for (int ki = 0; ki < cRelKids.length; ki++) {
                final double im = cIsCol
                    ? (khs[ki] + kmts[ki] + kmbs[ki])
                    : (kws[ki] + kmls[ki] + kmrs[ki]);
                final double ic = cIsCol
                    ? (kws[ki] + kmls[ki] + kmrs[ki])
                    : (khs[ki] + kmts[ki] + kmbs[ki]);
                final double addMain = lineItems == 0 ? im : (mainGap + im);
                if (lineItems > 0 && curMain + addMain > maxMain + 0.5) {
                  if (curMain > maxLineMain) maxLineMain = curMain;
                  totalCross += curCross + (lineCount > 0 ? crossGap : 0.0);
                  lineCount++;
                  curMain = im;
                  curCross = ic;
                  lineItems = 1;
                } else {
                  curMain += addMain;
                  if (ic > curCross) curCross = ic;
                  lineItems++;
                }
              }
              if (lineItems > 0) {
                if (curMain > maxLineMain) maxLineMain = curMain;
                totalCross += curCross + (lineCount > 0 ? crossGap : 0.0);
              }
              hw = cPadL + cPadR + (cIsCol ? totalCross : maxLineMain);
              hh = cPadT + cPadB + (cIsCol ? maxLineMain : totalCross);
            } else {
              double sumW = 0.0;
              double maxW = 0.0;
              double sumH = 0.0;
              double maxH = 0.0;
              for (int ki = 0; ki < cRelKids.length; ki++) {
                final double ow = kws[ki] + kmls[ki] + kmrs[ki];
                final double oh = khs[ki] + kmts[ki] + kmbs[ki];
                sumW += ow;
                if (ow > maxW) maxW = ow;
                sumH += oh;
                if (oh > maxH) maxH = oh;
              }
              if (cIsCol) {
                hw = cPadL + cPadR + maxW;
                hh = cPadT + cPadB + sumH + cGapV * (cRelKids.length - 1);
              } else {
                hw = cPadL + cPadR + sumW + cGapH * (cRelKids.length - 1);
                hh = cPadT + cPadB + maxH;
              }
            }
          }

          // Respect explicit maxWidth (`500`, unit `629 == 1`) & maxHeight (`501`, unit `630 == 1`).
          if (cStId != null && u32Of(cStId, 629, 0) == 1) {
            final double maxWLim = fltOf(cStId, 500, 0.0);
            if (maxWLim > 0.0 && hw > maxWLim) hw = maxWLim;
          }
          if (cStId != null && u32Of(cStId, 630, 0) == 1) {
            final double maxHLim = fltOf(cStId, 501, 0.0);
            if (maxHLim > 0.0 && hh > maxHLim) hh = maxHLim;
          }
          return (hw, hh);
        } finally {
          hugVisiting.remove(c);
        }
      }

      (double w, double h) measureChild(
        int c, {
        required double ml,
        required double mr,
        required double mt,
        required double mb,
      }) {
        final int? cstId = styleIdFor(c);
        final int wu = cstId != null ? u32Of(cstId, 607, 1) : 1;
        final int hu = cstId != null ? u32Of(cstId, 608, 1) : 1;
        final double rawW = fltOf(c, RivePropKey.width, 0.0);
        final double rawH = fltOf(c, RivePropKey.height, 0.0);
        final double availW = math.max(0.0, innerW - ml - mr);
        final double availH = math.max(0.0, innerH - mt - mb);
        final bool hugW = isHugW(c);
        final bool hugH = isHugH(c);
        double mw;
        if (isFillW(c)) {
          mw = availW;
        } else if (wu == 2) {
          mw = rawW > 0 ? innerW * (rawW / 100.0) : 0.0;
        } else if (hugW) {
          final (double hw, double _) = measureHugSize(
            c,
            availW: availW > 0.0 ? availW : null,
          );
          mw = hw > 0.0 ? hw : (rawW > 0.0 ? rawW : availW);
        } else {
          mw = rawW;
        }
        double mh;
        if (isFillH(c)) {
          mh = availH;
        } else if (hu == 2) {
          mh = rawH > 0 ? innerH * (rawH / 100.0) : 0.0;
        } else if (hugH) {
          final (double _, double hh) = measureHugSize(
            c,
            availW: mw > 0.0 ? mw : (availW > 0.0 ? availW : null),
            availH: availH > 0.0 ? availH : null,
          );
          mh = hh > 0.0 ? hh : rawH;
        } else {
          mh = rawH;
        }
        return (mw, mh);
      }

      // 1. Lay out relative flex children along main axis, distributing
      //    remaining space across `fill` (`655/656 == 1`) & `flexGrow` (`521`)
      //    children, shrinking via `flexShrink` (`522`) on overflow, and
      //    honoring `rowReverse`/`columnReverse`, `alignSelf` (`602`), and
      //    `spaceBetween`/`spaceAround`/`spaceEvenly`!
      if (relLayoutKids.isNotEmpty) {
        final List<double> mws = <double>[];
        final List<double> mhs = <double>[];
        final List<double> mls = <double>[];
        final List<double> mrs = <double>[];
        final List<double> mts = <double>[];
        final List<double> mbs = <double>[];
        final List<bool> mainFills = <bool>[];
        final List<double> flexGrows = <double>[];
        final List<double> flexShrinks = <double>[];
        final List<int> alignSelfs = <int>[];

        final double gap = isCol ? gapV : gapH;
        final double totalGap = gap * math.max(0, relLayoutKids.length - 1);
        final double availMain = isCol ? innerH : innerW;
        double baseMainSum = 0.0;
        double totalGrow = 0.0;

        for (final int c in relLayoutKids) {
          final int? cstId = styleIdFor(c);
          final double ml = cstId != null ? fltOf(cstId, 508, 0.0) : 0.0;
          final double mr = cstId != null ? fltOf(cstId, 509, 0.0) : 0.0;
          final double mt = cstId != null ? fltOf(cstId, 510, 0.0) : 0.0;
          final double mb = cstId != null ? fltOf(cstId, 511, 0.0) : 0.0;
          final (double mw, double mh) =
              measureChild(c, ml: ml, mr: mr, mt: mt, mb: mb);
          final bool mainFill = isCol ? isFillH(c) : isFillW(c);
          final double authoredGrow = cstId != null
              ? math.max(0.0, fltOf(cstId, RivePropKey.layoutFlexGrow, 0.0))
              : 0.0;
          final double effGrow = mainFill
              ? (authoredGrow > 0.0 ? authoredGrow : 1.0)
              : authoredGrow;
          final double authoredShrink = cstId != null
              ? math.max(0.0, fltOf(cstId, RivePropKey.layoutFlexShrink, 0.0))
              : 0.0;
          final int alignSelf =
              cstId != null ? u32Of(cstId, RivePropKey.layoutAlignSelf, 0) : 0;
          mws.add(mainFill && !isCol ? 0.0 : mw);
          mhs.add(mainFill && isCol ? 0.0 : mh);
          mls.add(ml);
          mrs.add(mr);
          mts.add(mt);
          mbs.add(mb);
          mainFills.add(mainFill);
          flexGrows.add(effGrow);
          flexShrinks.add(authoredShrink);
          alignSelfs.add(alignSelf);
          totalGrow += effGrow;
          if (mainFill) {
            baseMainSum += isCol ? (mt + mb) : (ml + mr);
          } else {
            baseMainSum += isCol ? (mh + mt + mb) : (mw + ml + mr);
          }
        }

        final int flexWrap = stId != null ? u32Of(stId, 604, 0) : 0;

        // Distribute positive free space across `fill` / `flexGrow` items.
        if (totalGrow > 1e-6) {
          final double freeMain =
              math.max(0.0, availMain - totalGap - baseMainSum);
          for (int idx = 0; idx < relLayoutKids.length; idx++) {
            final double g = flexGrows[idx];
            if (g <= 1e-6) continue;
            final double add = freeMain * (g / totalGrow);
            if (isCol) {
              mhs[idx] += add;
            } else {
              mws[idx] += add;
            }
          }
        }

        // Apply `flexShrink` when single-line children overflow `availMain`.
        if (flexWrap == 0 && availMain > 1e-3) {
          double curMainTotal = totalGap;
          double weightedShrink = 0.0;
          for (int idx = 0; idx < relLayoutKids.length; idx++) {
            final double sz = isCol ? mhs[idx] : mws[idx];
            final double marg =
                isCol ? (mts[idx] + mbs[idx]) : (mls[idx] + mrs[idx]);
            curMainTotal += sz + marg;
            if (flexShrinks[idx] > 1e-6 && sz > 1e-6) {
              weightedShrink += flexShrinks[idx] * sz;
            }
          }
          final double overflow = curMainTotal - availMain;
          if (overflow > 1e-3 && weightedShrink > 1e-6) {
            for (int idx = 0; idx < relLayoutKids.length; idx++) {
              final double sh = flexShrinks[idx];
              if (sh <= 1e-6) continue;
              final double sz = isCol ? mhs[idx] : mws[idx];
              if (sz <= 1e-6) continue;
              final double delta = overflow * (sh * sz / weightedShrink);
              final double shrunk = math.max(0.0, sz - delta);
              if (isCol) {
                mhs[idx] = shrunk;
              } else {
                mws[idx] = shrunk;
              }
            }
          }
        }

        final double crossGap = isCol ? gapH : gapV;
        final double availCross = isCol ? innerW : innerH;

        (double cursor, double stepGap) computeLineJustify(
          int count,
          double rawMainSum,
          double totalMainWithGap,
          int mainAlign,
        ) {
          if (justifyMode == 1 && count > 1 && availMain > rawMainSum) {
            // spaceBetween
            return (0.0, (availMain - rawMainSum) / (count - 1));
          }
          if (justifyMode == 2 && count >= 1 && availMain > rawMainSum) {
            // spaceAround
            final double slot = (availMain - rawMainSum) / count;
            return (slot * 0.5, slot);
          }
          if (justifyMode == 3 && count >= 1 && availMain > rawMainSum) {
            // spaceEvenly
            final double slot = (availMain - rawMainSum) / (count + 1);
            return (slot, slot);
          }
          final double cur = switch (mainAlign) {
            1 => (availMain - totalMainWithGap) * 0.5,
            2 => availMain - totalMainWithGap,
            _ => 0.0,
          };
          return (cur, gap);
        }

        int resolveCrossAlign(int idx, int defaultCrossAlign) {
          return switch (alignSelfs[idx]) {
            1 => 0, // flexStart
            2 => 1, // center
            3 => 2, // flexEnd
            4 => 0, // stretch (size stretched below)
            _ => defaultCrossAlign,
          };
        }

        if (flexWrap != 0 && relLayoutKids.length > 1 && availMain > 1e-3) {
          // Partition relative children into wrapped flex lines along main axis.
          final List<List<int>> lines = <List<int>>[];
          final List<double> lineMainSums = <double>[];
          final List<double> lineCrossMaxes = <double>[];
          List<int> curLine = <int>[];
          double curMain = 0.0;
          double curCross = 0.0;
          for (int idx = 0; idx < relLayoutKids.length; idx++) {
            final double im = isCol
                ? (mhs[idx] + mts[idx] + mbs[idx])
                : (mws[idx] + mls[idx] + mrs[idx]);
            final double ic = isCol
                ? (mws[idx] + mls[idx] + mrs[idx])
                : (mhs[idx] + mts[idx] + mbs[idx]);
            final double addMain = curLine.isEmpty ? im : (gap + im);
            if (curLine.isNotEmpty && curMain + addMain > availMain + 0.5) {
              lines.add(curLine);
              lineMainSums.add(curMain);
              lineCrossMaxes.add(curCross);
              curLine = <int>[idx];
              curMain = im;
              curCross = ic;
            } else {
              curLine.add(idx);
              curMain += addMain;
              if (ic > curCross) curCross = ic;
            }
          }
          if (curLine.isNotEmpty) {
            lines.add(curLine);
            lineMainSums.add(curMain);
            lineCrossMaxes.add(curCross);
          }

          double totalCross = 0.0;
          for (int li = 0; li < lines.length; li++) {
            totalCross += lineCrossMaxes[li];
            if (li > 0) totalCross += crossGap;
          }
          final int crossAlign = isCol ? hAlign : vAlign;
          double crossCursor = switch (crossAlign) {
            1 => (availCross - totalCross) * 0.5,
            2 => availCross - totalCross,
            _ => 0.0,
          };

          for (int li = 0; li < lines.length; li++) {
            final List<int> line = lines[li];
            final double lineCross = lineCrossMaxes[li];
            double rawItemMainSum = 0.0;
            for (final int idx in line) {
              rawItemMainSum += isCol
                  ? (mhs[idx] + mts[idx] + mbs[idx])
                  : (mws[idx] + mls[idx] + mrs[idx]);
            }
            final int mainAlign = isCol ? vAlign : hAlign;
            double lineCursor;
            final double lineStepGap;
            (lineCursor, lineStepGap) = computeLineJustify(
              line.length,
              rawItemMainSum,
              lineMainSums[li],
              mainAlign,
            );
            for (final int idx in line) {
              final int c = relLayoutKids[idx];
              double mw = mws[idx];
              double mh = mhs[idx];
              final double ml = mls[idx];
              final double mr = mrs[idx];
              final double mt = mts[idx];
              final double mb = mbs[idx];
              final bool stretchCross = alignSelfs[idx] == 4;
              if (stretchCross) {
                if (isCol) {
                  mw = math.max(0.0, lineCross - ml - mr);
                } else {
                  mh = math.max(0.0, lineCross - mt - mb);
                }
              }
              final double cx;
              final double cy;
              if (isCol) {
                cy = isReverse
                    ? padT + (availMain - lineCursor - mb - mh)
                    : padT + lineCursor + mt;
                final int effHAlign = resolveCrossAlign(idx, hAlign);
                cx = padL +
                    crossCursor +
                    ml +
                    switch (effHAlign) {
                      1 => (lineCross - ml - mr - mw) * 0.5,
                      2 => lineCross - ml - mr - mw,
                      _ => 0.0,
                    };
                lineCursor += mh + mt + mb + lineStepGap;
              } else {
                cx = isReverse
                    ? padL + (availMain - lineCursor - mr - mw)
                    : padL + lineCursor + ml;
                final int effVAlign = resolveCrossAlign(idx, vAlign);
                cy = padT +
                    crossCursor +
                    mt +
                    switch (effVAlign) {
                      1 => (lineCross - mt - mb - mh) * 0.5,
                      2 => lineCross - mt - mb - mh,
                      _ => 0.0,
                    };
                lineCursor += mw + ml + mr + lineStepGap;
              }
              final bool clipEmpty = u32Of(c, RivePropKey.layoutClip, 0) != 0 &&
                  (mw <= 1e-3 || mh <= 1e-3);
              solved[c] = (x: cx, y: cy, w: mw, h: mh, visible: !clipEmpty);
              if (writeBack) {
                final double origW = abObjs[c].flt(RivePropKey.width, 0.0);
                final double origH = abObjs[c].flt(RivePropKey.height, 0.0);
                abObjs[c].props[RivePropKey.x] = cx;
                abObjs[c].props[RivePropKey.y] = cy;
                abObjs[c].props[RivePropKey.width] = mw;
                abObjs[c].props[RivePropKey.height] = mh;
                resizeMatchingChildRects(c, origW, origH, mw, mh);
              }
              layoutContainer(c, mw, mh);
            }
            crossCursor += lineCross + crossGap;
          }
        } else {
          double mainSum = 0.0;
          for (int idx = 0; idx < relLayoutKids.length; idx++) {
            mainSum += isCol
                ? (mhs[idx] + mts[idx] + mbs[idx])
                : (mws[idx] + mls[idx] + mrs[idx]);
          }
          final double totalMain = mainSum + totalGap;
          final int mainAlign = isCol ? vAlign : hAlign;
          double cursor;
          final double stepGap;
          (cursor, stepGap) = computeLineJustify(
            relLayoutKids.length,
            mainSum,
            totalMain,
            mainAlign,
          );

          for (int idx = 0; idx < relLayoutKids.length; idx++) {
            final int c = relLayoutKids[idx];
            double mw = mws[idx];
            double mh = mhs[idx];
            final double ml = mls[idx];
            final double mr = mrs[idx];
            final double mt = mts[idx];
            final double mb = mbs[idx];
            final bool stretchCross = alignSelfs[idx] == 4;
            if (stretchCross) {
              if (isCol) {
                mw = math.max(0.0, innerW - ml - mr);
              } else {
                mh = math.max(0.0, innerH - mt - mb);
              }
            }
            final double cx;
            final double cy;
            if (isCol) {
              cy = isReverse
                  ? padT + (availMain - cursor - mb - mh)
                  : padT + cursor + mt;
              final int effHAlign = resolveCrossAlign(idx, hAlign);
              cx = padL +
                  ml +
                  switch (effHAlign) {
                    1 => (innerW - ml - mr - mw) * 0.5,
                    2 => innerW - ml - mr - mw,
                    _ => 0.0,
                  };
              cursor += mh + mt + mb + stepGap;
            } else {
              cx = isReverse
                  ? padL + (availMain - cursor - mr - mw)
                  : padL + cursor + ml;
              final int effVAlign = resolveCrossAlign(idx, vAlign);
              cy = padT +
                  mt +
                  switch (effVAlign) {
                    1 => (innerH - mt - mb - mh) * 0.5,
                    2 => innerH - mt - mb - mh,
                    _ => 0.0,
                  };
              cursor += mw + ml + mr + stepGap;
            }
            final bool clipEmpty = u32Of(c, RivePropKey.layoutClip, 0) != 0 &&
                (mw <= 1e-3 || mh <= 1e-3);
            solved[c] = (x: cx, y: cy, w: mw, h: mh, visible: !clipEmpty);
            if (writeBack) {
              final double origW = abObjs[c].flt(RivePropKey.width, 0.0);
              final double origH = abObjs[c].flt(RivePropKey.height, 0.0);
              abObjs[c].props[RivePropKey.x] = cx;
              abObjs[c].props[RivePropKey.y] = cy;
              abObjs[c].props[RivePropKey.width] = mw;
              abObjs[c].props[RivePropKey.height] = mh;
              resizeMatchingChildRects(c, origW, origH, mw, mh);
            }
            layoutContainer(c, mw, mh);
          }
        }
      }

      // 2. Lay out absolute children inside `(cw, ch)`
      for (final int c in absLayoutKids) {
        final int? cstId = styleIdFor(c);
        final double ml = cstId != null ? fltOf(cstId, 508, 0.0) : 0.0;
        final double mr = cstId != null ? fltOf(cstId, 509, 0.0) : 0.0;
        final double mt = cstId != null ? fltOf(cstId, 510, 0.0) : 0.0;
        final double mb = cstId != null ? fltOf(cstId, 511, 0.0) : 0.0;
        final (double rawMw, double rawMh) =
            measureChild(c, ml: ml, mr: mr, mt: mt, mb: mb);
        // Yoga position edge units (`621..624`): 0=undefined, 1=points, 2=percent, 3=auto.
        final int uL = cstId != null ? u32Of(cstId, 621, 0) : 0;
        final int uR = cstId != null ? u32Of(cstId, 622, 0) : 0;
        final int uT = cstId != null ? u32Of(cstId, 623, 0) : 0;
        final int uB = cstId != null ? u32Of(cstId, 624, 0) : 0;
        final bool hasPL = cstId != null &&
            (uL == 1 ||
                uL == 2 ||
                (uL == 0 &&
                    uR == 0 &&
                    hasPropOf(cstId, RivePropKey.layoutPosLeft)));
        final bool hasPR = cstId != null &&
            (uR == 1 ||
                uR == 2 ||
                (uL == 0 &&
                    uR == 0 &&
                    hasPropOf(cstId, RivePropKey.layoutPosRight)));
        final bool hasPT = cstId != null &&
            (uT == 1 ||
                uT == 2 ||
                (uT == 0 &&
                    uB == 0 &&
                    hasPropOf(cstId, RivePropKey.layoutPosTop)));
        final bool hasPB = cstId != null &&
            (uB == 1 ||
                uB == 2 ||
                (uT == 0 &&
                    uB == 0 &&
                    hasPropOf(cstId, RivePropKey.layoutPosBottom)));
        final double rawPL =
            cstId != null ? fltOf(cstId, RivePropKey.layoutPosLeft, 0.0) : 0.0;
        final double rawPR =
            cstId != null ? fltOf(cstId, RivePropKey.layoutPosRight, 0.0) : 0.0;
        final double rawPT =
            cstId != null ? fltOf(cstId, RivePropKey.layoutPosTop, 0.0) : 0.0;
        final double rawPB = cstId != null
            ? fltOf(cstId, RivePropKey.layoutPosBottom, 0.0)
            : 0.0;
        final double pL = uL == 2 ? cw * (rawPL / 100.0) : rawPL;
        final double pR = uR == 2 ? cw * (rawPR / 100.0) : rawPR;
        final double pT = uT == 2 ? ch * (rawPT / 100.0) : rawPT;
        final double pB = uB == 2 ? ch * (rawPB / 100.0) : rawPB;
        // Task 2.1: Yoga absolute stretch — when width/height is `YGUnitAuto`
        // (`3`) or `fill` AND both opposite edge insets (`left+right` or
        // `top+bottom`) are defined, stretch to span `(cw - pL - pR)` / `(ch - pT - pB)`.
        final int wu = cstId != null ? u32Of(cstId, 607, 1) : 1;
        final int hu = cstId != null ? u32Of(cstId, 608, 1) : 1;
        final double mw = (hasPL && hasPR && (wu == 3 || isFillW(c)))
            ? math.max(0.0, cw - pL - pR - ml - mr)
            : rawMw;
        final double mh = (hasPT && hasPB && (hu == 3 || isFillH(c)))
            ? math.max(0.0, ch - pT - pB - mt - mb)
            : rawMh;
        final int cAlign =
            cstId != null ? u32Of(cstId, 632, alignType) : alignType;
        final (int chA, int cvA, int _) = decodeAlign(cAlign);
        // Yoga anchors `position: absolute` edge insets (`left`, `right`,
        // `top`, `bottom`) against the parent's border box `(0..cw, 0..ch)`
        // (ignoring parent padding) and applies `- mr` / `- mb` on right/bottom.
        final double cx = (hasPR && !hasPL)
            ? cw - pR - mw - mr
            : (hasPL
                ? pL + ml
                : padL +
                    ml +
                    switch (chA) {
                      1 => (innerW - ml - mr - mw) * 0.5,
                      2 => innerW - ml - mr - mw,
                      _ => 0.0,
                    });
        final double cy = (hasPB && !hasPT)
            ? ch - pB - mh - mb
            : (hasPT
                ? pT + mt
                : padT +
                    mt +
                    switch (cvA) {
                      1 => (innerH - mt - mb - mh) * 0.5,
                      2 => innerH - mt - mb - mh,
                      _ => 0.0,
                    });
        final bool clipEmpty = u32Of(c, RivePropKey.layoutClip, 0) != 0 &&
            (mw <= 1e-3 || mh <= 1e-3);
        solved[c] = (x: cx, y: cy, w: mw, h: mh, visible: !clipEmpty);
        if (writeBack) {
          final double origW = abObjs[c].flt(RivePropKey.width, 0.0);
          final double origH = abObjs[c].flt(RivePropKey.height, 0.0);
          abObjs[c].props[RivePropKey.x] = cx;
          abObjs[c].props[RivePropKey.y] = cy;
          abObjs[c].props[RivePropKey.width] = mw;
          abObjs[c].props[RivePropKey.height] = mh;
          resizeMatchingChildRects(c, origW, origH, mw, mh);
        }
        layoutContainer(c, mw, mh);
      }

      for (final int c in hiddenLayoutKids) {
        // Still lay out descendants of a `display: none` container at its
        // intrinsic size so children with static margins/offsets (e.g. hidden
        // sub-pills parked at `marginTop: 50` before reveal) receive their true
        // rest positions when the container later switches to `display: flex`.
        final double hidRawW = fltOf(c, RivePropKey.width, 0.0);
        final double hidRawH = fltOf(c, RivePropKey.height, 0.0);
        final (double hidHugW, double hidHugH) =
            (isHugW(c) || isHugH(c)) ? measureHugSize(c) : (hidRawW, hidRawH);
        final double hidW = isHugW(c) ? hidHugW : hidRawW;
        final double hidH = isHugH(c) ? hidHugH : hidRawH;
        layoutContainer(c, hidW, hidH);
        solved[c] = (x: 0.0, y: 0.0, w: 0.0, h: 0.0, visible: false);
        if (writeBack) {
          abObjs[c].props[RivePropKey.width] = 0.0;
          abObjs[c].props[RivePropKey.height] = 0.0;
        }
      }
    }

    layoutContainer(0, artboardWidth, artboardHeight);
    return solved;
  }

  /// Validates a Rive `[vmIdx, propIdx, ...]` path against `doc.viewModels`
  /// schema bounds (eliminating hardcoded deleted-property sentinels).
  static bool _isValidVmPath(IrDocument doc, List<int> path) {
    if (path.length < 2) return false;
    int vmIdx = path[0];
    if (vmIdx < 0 || vmIdx >= doc.viewModels.length) return false;
    for (int i = 1; i < path.length; i++) {
      final int pi = path[i];
      final List<IrViewModelProperty> props = doc.viewModels[vmIdx].properties;
      if (pi < 0 || pi >= props.length) return false;
      if (i < path.length - 1) {
        final IrViewModelProperty p = props[pi];
        if (p.kind != ViewModelPropertyKind.viewModel ||
            p.refIndex >= doc.viewModels.length) {
          return false;
        }
        vmIdx = p.refIndex;
      }
    }
    return true;
  }

  /// Resolves the leaf [IrViewModelProperty] for a valid [path], or `null`.
  static IrViewModelProperty? _resolveLeafVmProperty(
    IrDocument doc,
    List<int> path,
  ) {
    if (!_isValidVmPath(doc, path)) return null;
    int vmIdx = path[0];
    for (int i = 1; i < path.length - 1; i++) {
      vmIdx = doc.viewModels[vmIdx].properties[path[i]].refIndex;
    }
    return doc.viewModels[vmIdx].properties[path.last];
  }

  /// Builds an exact rounded-rectangle `staticPath` geometry for a
  /// `LayoutComponent` with distinct per-corner radii (`TL`, `TR`, `BR`, `BL`).
  static IrGeometry _buildIndividualCornerRectGeometry(
    double w,
    double h, {
    required double tl,
    required double tr,
    required double br,
    required double bl,
  }) {
    double rTL = math.max(0.0, tl);
    double rTR = math.max(0.0, tr);
    double rBR = math.max(0.0, br);
    double rBL = math.max(0.0, bl);
    double scale = 1.0;
    if (rTL + rTR > w && rTL + rTR > 1e-6) {
      scale = math.min(scale, w / (rTL + rTR));
    }
    if (rBL + rBR > w && rBL + rBR > 1e-6) {
      scale = math.min(scale, w / (rBL + rBR));
    }
    if (rTL + rBL > h && rTL + rBL > 1e-6) {
      scale = math.min(scale, h / (rTL + rBL));
    }
    if (rTR + rBR > h && rTR + rBR > 1e-6) {
      scale = math.min(scale, h / (rTR + rBR));
    }
    rTL *= scale;
    rTR *= scale;
    rBR *= scale;
    rBL *= scale;
    const double k = 0.5522847498;
    final List<int> verbs = <int>[PathVerb.moveTo];
    final List<double> coords = <double>[rTL, 0.0];
    // Top edge + TR corner
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[w - rTR, 0.0]);
    if (rTR > 1e-4) {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(
          <double>[w - rTR * (1.0 - k), 0.0, w, rTR * (1.0 - k), w, rTR]);
    }
    // Right edge + BR corner
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[w, h - rBR]);
    if (rBR > 1e-4) {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(
          <double>[w, h - rBR * (1.0 - k), w - rBR * (1.0 - k), h, w - rBR, h]);
    }
    // Bottom edge + BL corner
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[rBL, h]);
    if (rBL > 1e-4) {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(
          <double>[rBL * (1.0 - k), h, 0.0, h - rBL * (1.0 - k), 0.0, h - rBL]);
    }
    // Left edge + TL corner
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[0.0, rTL]);
    if (rTL > 1e-4) {
      verbs.add(PathVerb.cubicTo);
      coords.addAll(
          <double>[0.0, rTL * (1.0 - k), rTL * (1.0 - k), 0.0, rTL, 0.0]);
    }
    verbs.add(PathVerb.close);
    return IrGeometry(
      kind: GeometryKind.staticPath,
      verbs: verbs,
      coordinates: coords,
    );
  }

  /// Estimates total arc length of [geomIds] in [doc] for Rive percentage
  /// `Dash.length` / `DashPathEffect.offset` conversion.
  static double _estimateGeometriesArcLength(
    IrDocument doc,
    List<int> geomIds,
  ) {
    double total = 0.0;
    for (final int gid in geomIds) {
      if (gid < 0 || gid >= doc.geometries.length) continue;
      final IrGeometry g = doc.geometries[gid];
      switch (g.kind) {
        case GeometryKind.rect:
          final List<double> p = g.params;
          if (p.length >= 4) {
            final double rw = p[2].abs();
            final double rh = p[3].abs();
            final double r = p.length >= 5
                ? p[4].abs().clamp(0.0, math.min(rw, rh) * 0.5)
                : 0.0;
            total += 2.0 * (rw + rh) - 8.0 * r + 2.0 * math.pi * r;
          }
        case GeometryKind.ellipse:
          final List<double> p = g.params;
          if (p.length >= 4) {
            final double a = p[2].abs();
            final double b = p[3].abs();
            if (a + b > 1e-6) {
              total += math.pi *
                  (3.0 * (a + b) - math.sqrt((3.0 * a + b) * (a + 3.0 * b)));
            }
          }
        case GeometryKind.staticPath:
        case GeometryKind.morphPath:
          final List<int> verbs = g.verbs;
          final List<double> coords = g.coordinates;
          if (verbs.isEmpty || coords.isEmpty) continue;
          double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
          int ci = 0;
          for (final int v in verbs) {
            switch (v) {
              case PathVerb.moveTo:
                if (ci + 2 > coords.length) break;
                sx = cx = coords[ci];
                sy = cy = coords[ci + 1];
                ci += 2;
              case PathVerb.lineTo:
                if (ci + 2 > coords.length) break;
                final double nx = coords[ci];
                final double ny = coords[ci + 1];
                total +=
                    math.sqrt((nx - cx) * (nx - cx) + (ny - cy) * (ny - cy));
                cx = nx;
                cy = ny;
                ci += 2;
              case PathVerb.quadTo:
                if (ci + 4 > coords.length) break;
                final double qx = coords[ci];
                final double qy = coords[ci + 1];
                final double nx = coords[ci + 2];
                final double ny = coords[ci + 3];
                double px = cx, py = cy;
                for (int s = 1; s <= 12; s++) {
                  final double t = s / 12.0;
                  final double inv = 1.0 - t;
                  final double ex =
                      inv * inv * cx + 2 * inv * t * qx + t * t * nx;
                  final double ey =
                      inv * inv * cy + 2 * inv * t * qy + t * t * ny;
                  total +=
                      math.sqrt((ex - px) * (ex - px) + (ey - py) * (ey - py));
                  px = ex;
                  py = ey;
                }
                cx = nx;
                cy = ny;
                ci += 4;
              case PathVerb.cubicTo:
                if (ci + 6 > coords.length) break;
                final double c1x = coords[ci];
                final double c1y = coords[ci + 1];
                final double c2x = coords[ci + 2];
                final double c2y = coords[ci + 3];
                final double nx = coords[ci + 4];
                final double ny = coords[ci + 5];
                double px = cx, py = cy;
                for (int s = 1; s <= 16; s++) {
                  final double t = s / 16.0;
                  final double inv = 1.0 - t;
                  final double ex = inv * inv * inv * cx +
                      3 * inv * inv * t * c1x +
                      3 * inv * t * t * c2x +
                      t * t * t * nx;
                  final double ey = inv * inv * inv * cy +
                      3 * inv * inv * t * c1y +
                      3 * inv * t * t * c2y +
                      t * t * t * ny;
                  total +=
                      math.sqrt((ex - px) * (ex - px) + (ey - py) * (ey - py));
                  px = ex;
                  py = ey;
                }
                cx = nx;
                cy = ny;
                ci += 6;
              case PathVerb.close:
                total +=
                    math.sqrt((sx - cx) * (sx - cx) + (sy - cy) * (sy - cy));
                cx = sx;
                cy = sy;
            }
          }
        case GeometryKind.polystar:
        case GeometryKind.uvMesh:
          break;
      }
    }
    return total;
  }

  /// Maps Rive `blendModeValue` (matching Flutter `ui.BlendMode.values` index)
  /// to [CodecBlendMode].
  static CodecBlendMode _mapRiveBlendMode(int v) => switch (v) {
        12 => CodecBlendMode.plus,
        14 => CodecBlendMode.screen,
        15 => CodecBlendMode.overlay,
        16 => CodecBlendMode.darken,
        17 => CodecBlendMode.lighten,
        18 => CodecBlendMode.colorDodge,
        19 => CodecBlendMode.colorBurn,
        20 => CodecBlendMode.hardLight,
        21 => CodecBlendMode.softLight,
        22 => CodecBlendMode.difference,
        23 => CodecBlendMode.exclusion,
        24 => CodecBlendMode.multiply,
        25 => CodecBlendMode.hue,
        26 => CodecBlendMode.saturation,
        27 => CodecBlendMode.color,
        28 => CodecBlendMode.luminosity,
        _ => CodecBlendMode.srcOver,
      };

  /// Identifies modern Rive out-of-band objects (Data-Binding / ViewModel
  /// `433..455` excluding `KeyFrameUint` `450`, `NestedArtboardLeaf` `451`,
  /// `NestedArtboardLayout` `452`, Feather `533`, etc.) that do not occupy a
  /// slot in `artboard.objects`.
  static bool _isNonArtboardRuntimeObject(_RivObject obj) =>
      (((obj.typeKey >= 433 && obj.typeKey <= 455) &&
              obj.typeKey != RiveTypeKey.keyFrameUint &&
              obj.typeKey != RiveTypeKey.nestedArtboardLeaf &&
              obj.typeKey != RiveTypeKey.nestedArtboardLayout) ||
          obj.typeKey == RiveTypeKey.feather) &&
      !obj.props.containsKey(RivePropKey.parentId);

  /// Complete Rive v7 schema property backing-type table matching
  /// `RiveCoreContext.coreType` (`rive-0.13.20`).
  static int? _knownBackingType(int propKey) => switch (propKey) {
        // Zero-byte callback properties
        395 || 401 => RiveBackingType.callback,
        // Length-prefixed string & byte buffer properties
        4 ||
        55 ||
        138 ||
        203 ||
        212 ||
        223 ||
        246 ||
        248 ||
        268 ||
        280 ||
        359 ||
        362 ||
        557 ||
        561 ||
        578 ||
        579 ||
        582 ||
        588 ||
        635 ||
        654 ||
        662 ||
        674 =>
          RiveBackingType.string,
        // 32-bit ARGB color properties
        37 || 38 || 88 || 555 || 638 || 651 => RiveBackingType.color,
        // 32-bit IEEE 754 float properties
        7 ||
        8 ||
        9 ||
        10 ||
        11 ||
        12 ||
        13 ||
        14 ||
        15 ||
        16 ||
        17 ||
        18 ||
        20 ||
        21 ||
        24 ||
        25 ||
        26 ||
        31 ||
        33 ||
        34 ||
        35 ||
        39 ||
        42 ||
        46 ||
        47 ||
        58 ||
        63 ||
        64 ||
        65 ||
        66 ||
        70 ||
        79 ||
        80 ||
        81 ||
        82 ||
        83 ||
        84 ||
        85 ||
        86 ||
        87 ||
        89 ||
        90 ||
        91 ||
        96 ||
        97 ||
        98 ||
        99 ||
        100 ||
        101 ||
        104 ||
        105 ||
        106 ||
        107 ||
        108 ||
        109 ||
        114 ||
        115 ||
        116 ||
        123 ||
        124 ||
        126 ||
        127 ||
        140 ||
        157 ||
        161 ||
        162 ||
        163 ||
        166 ||
        172 ||
        177 ||
        182 ||
        183 ||
        184 ||
        185 ||
        186 ||
        187 ||
        199 ||
        200 ||
        202 ||
        207 ||
        208 ||
        215 ||
        216 ||
        229 ||
        239 ||
        243 ||
        274 ||
        285 ||
        286 ||
        288 ||
        292 ||
        297 ||
        299 ||
        300 ||
        303 ||
        304 ||
        305 ||
        306 ||
        307 ||
        308 ||
        317 ||
        318 ||
        319 ||
        321 ||
        322 ||
        323 ||
        324 ||
        327 ||
        328 ||
        329 ||
        330 ||
        331 ||
        332 ||
        334 ||
        336 ||
        337 ||
        338 ||
        339 ||
        340 ||
        363 ||
        366 ||
        367 ||
        370 ||
        371 ||
        372 ||
        373 ||
        380 ||
        381 ||
        390 ||
        406 ||
        407 ||
        498 ||
        499 ||
        500 ||
        501 ||
        502 ||
        503 ||
        504 ||
        505 ||
        506 ||
        507 ||
        508 ||
        509 ||
        510 ||
        511 ||
        512 ||
        513 ||
        514 ||
        515 ||
        516 ||
        517 ||
        518 ||
        519 ||
        520 ||
        521 ||
        522 ||
        523 ||
        524 ||
        530 ||
        575 ||
        592 ||
        636 ||
        640 ||
        641 ||
        642 ||
        643 ||
        652 ||
        681 ||
        690 ||
        692 ||
        697 ||
        698 ||
        699 ||
        700 ||
        716 ||
        717 ||
        718 ||
        719 ||
        749 ||
        750 ||
        751 ||
        756 ||
        777 ||
        907 =>
          RiveBackingType.float32,
        // Unsigned LEB128 varuint & bool properties
        5 ||
        23 ||
        32 ||
        40 ||
        41 ||
        48 ||
        49 ||
        50 ||
        51 ||
        53 ||
        56 ||
        57 ||
        59 ||
        60 ||
        61 ||
        62 ||
        67 ||
        68 ||
        69 ||
        92 ||
        93 ||
        94 ||
        95 ||
        102 ||
        103 ||
        110 ||
        111 ||
        112 ||
        113 ||
        117 ||
        119 ||
        120 ||
        121 ||
        122 ||
        125 ||
        128 ||
        129 ||
        141 ||
        149 ||
        151 ||
        152 ||
        155 ||
        156 ||
        158 ||
        160 ||
        164 ||
        165 ||
        167 ||
        168 ||
        171 ||
        173 ||
        174 ||
        175 ||
        178 ||
        179 ||
        180 ||
        181 ||
        188 ||
        189 ||
        190 ||
        191 ||
        192 ||
        193 ||
        194 ||
        195 ||
        196 ||
        197 ||
        198 ||
        201 ||
        204 ||
        206 ||
        224 ||
        225 ||
        227 ||
        228 ||
        236 ||
        237 ||
        238 ||
        240 ||
        245 ||
        249 ||
        272 ||
        279 ||
        281 ||
        284 ||
        287 ||
        289 ||
        296 ||
        298 ||
        301 ||
        302 ||
        312 ||
        313 ||
        316 ||
        320 ||
        325 ||
        326 ||
        333 ||
        335 ||
        349 ||
        350 ||
        356 ||
        357 ||
        364 ||
        365 ||
        376 ||
        377 ||
        378 ||
        389 ||
        392 ||
        393 ||
        399 ||
        400 ||
        405 ||
        408 ||
        494 ||
        536 ||
        537 ||
        538 ||
        539 ||
        541 ||
        546 ||
        547 ||
        549 ||
        550 ||
        551 ||
        552 ||
        553 ||
        554 ||
        560 ||
        564 ||
        565 ||
        566 ||
        567 ||
        574 ||
        577 ||
        583 ||
        586 ||
        587 ||
        589 ||
        590 ||
        591 ||
        593 ||
        596 ||
        597 ||
        598 ||
        599 ||
        600 ||
        601 ||
        602 ||
        603 ||
        604 ||
        605 ||
        606 ||
        607 ||
        608 ||
        609 ||
        610 ||
        611 ||
        612 ||
        613 ||
        614 ||
        615 ||
        616 ||
        617 ||
        618 ||
        619 ||
        620 ||
        621 ||
        622 ||
        623 ||
        624 ||
        625 ||
        626 ||
        627 ||
        628 ||
        629 ||
        630 ||
        631 ||
        632 ||
        634 ||
        637 ||
        644 ||
        647 ||
        648 ||
        649 ||
        650 ||
        653 ||
        655 ||
        656 ||
        660 ||
        667 ||
        668 ||
        672 ||
        673 ||
        679 ||
        683 ||
        685 ||
        691 ||
        693 ||
        703 ||
        720 ||
        721 ||
        747 ||
        748 ||
        752 ||
        757 ||
        775 ||
        816 =>
          RiveBackingType.uint,
        _ => null,
      };
}

/// Spec-compliant Rive v7 `.riv` binary stream writer for constructing test
/// fixtures and benchmark inputs.
final class RiveBinaryWriter {
  /// Creates a new [RiveBinaryWriter].
  RiveBinaryWriter({this.fileId = 1});

  /// File ID written to the header.
  final int fileId;

  final List<(int, Map<int, Object>)> _objects = <(int, Map<int, Object>)>[];
  final Map<int, int> _propTypes = <int, int>{};

  /// Appends a core object of [typeKey] with typed [properties].
  ///
  /// Property values must be `int` (uint or color via [RiveColor]), `double`
  /// (float32), `String` (utf-8 string), or `Uint8List` (raw bytes).
  int addObject(int typeKey, Map<int, Object> properties) {
    final int idx = _objects.length;
    for (final MapEntry<int, Object> entry in properties.entries) {
      final Object v = entry.value;
      final int backing = switch (v) {
        RiveColor _ => RiveBackingType.color,
        String _ => RiveBackingType.string,
        Uint8List _ => RiveBackingType.string,
        double _ => RiveBackingType.float32,
        int _ => RiveBackingType.uint,
        _ => throw ArgumentError('Unsupported Rive property value: $v'),
      };
      _propTypes[entry.key] = backing;
    }
    _objects.add((typeKey, properties));
    return idx;
  }

  /// Finalizes and returns the complete `.riv` binary bytes.
  Uint8List toBytes() {
    final AnimationWriteBuffer buf = AnimationWriteBuffer()
      ..putBytes(Uint8List.fromList(<int>[0x52, 0x49, 0x56, 0x45])) // "RIVE"
      ..putVarUint(7) // majorVersion
      ..putVarUint(0) // minorVersion
      ..putVarUint(fileId);

    // Emit ToC property keys + 0 terminator
    final List<int> keys = _propTypes.keys.toList()..sort();
    for (final int k in keys) {
      buf.putVarUint(k);
    }
    buf.putVarUint(0);

    // Emit packed 2-bit backing types, 4 keys per uint32 (matching Rive v7 spec)
    int packed = 0;
    for (int i = 0; i < keys.length; i++) {
      final int shift = (i % 4) * 2;
      packed |= (_propTypes[keys[i]]! & 0x03) << shift;
      if (shift == 6 || i == keys.length - 1) {
        buf.putUint32(packed);
        packed = 0;
      }
    }

    // Emit core objects
    for (final (int typeKey, Map<int, Object> props) in _objects) {
      buf.putVarUint(typeKey);
      for (final MapEntry<int, Object> e in props.entries) {
        buf.putVarUint(e.key);
        final Object v = e.value;
        switch (v) {
          case final RiveColor c:
            buf.putUint32(c.argb);
          case final String s:
            buf.putString(s);
          case final Uint8List raw:
            buf.putLengthPrefixedBytes(raw);
          case final double d:
            buf.putFloat32(d);
          case final int u:
            buf.putVarUint(u);
        }
      }
      buf.putVarUint(0);
    }

    return buf.takeBytes();
  }
}

/// Wrapper distinguishing a 32-bit ARGB color from an unsigned varuint when
/// writing Rive properties via [RiveBinaryWriter].
final class RiveColor {
  /// Wraps an ARGB32 color integer.
  const RiveColor(this.argb);

  /// 32-bit ARGB color value.
  final int argb;
}

final class _RiveVertex {
  const _RiveVertex.straight(this.x, this.y, this.radius)
      : isCubic = false,
        inX = x,
        inY = y,
        outX = x,
        outY = y;

  const _RiveVertex.cubic(
    this.x,
    this.y,
    this.inX,
    this.inY,
    this.outX,
    this.outY,
  )   : isCubic = true,
        radius = 0.0;

  final bool isCubic;
  final double x;
  final double y;
  final double inX;
  final double inY;
  final double outX;
  final double outY;
  final double radius;
}

final class _VertexAnimBinding {
  const _VertexAnimBinding({
    required this.geometryId,
    required this.vertexObjIdxs,
    required this.closed,
    required this.transform,
    this.filletMask,
  });
  final int geometryId;
  final List<int> vertexObjIdxs;
  final bool closed;
  final Affine2D transform;
  final List<bool>? filletMask;
}

final class _RiveTrackTarget {
  const _RiveTrackTarget(this.kind, this.id, this.property);
  final TrackTargetKind kind;
  final int id;
  final AnimatedProperty property;
}

final class _RiveConverterInfo {
  _RiveConverterInfo({
    required this.typeKey,
    this.name,
    this.scaleParam = 1.0,
    this.opType,
    this.listVmIdx = 0,
    this.rangeMinIn = 0.0,
    this.rangeMaxIn = 100.0,
    this.hasExplicitRangeMaxIn = false,
    this.rangeMinOut = 0.0,
    this.rangeMaxOut = 1.0,
    this.rangeFlags = 0,
    this.toStringFlags = 0,
    this.toStringDecimals = 0,
    this.toStringColorFormat,
    this.interpDuration = 0.0,
    this.interpId = -1,
    this.interpEasing = DataConverterEasing.linear,
    this.interpElasticDir = 1,
    this.interpP1 = 0.0,
    this.interpP2 = 0.0,
    this.interpP3 = 1.0,
    this.interpP4 = 1.0,
    this.childConverterIds = const <int>[],
    this.valuePath,
  });
  final int typeKey;
  final String? name;
  final double scaleParam;
  final int? opType;
  final int listVmIdx;
  final double rangeMinIn;
  final double rangeMaxIn;
  final bool hasExplicitRangeMaxIn;
  final double rangeMinOut;
  final double rangeMaxOut;
  final int rangeFlags;
  final int toStringFlags;
  final int toStringDecimals;
  final String? toStringColorFormat;
  final double interpDuration;
  final int interpId;
  DataConverterEasing interpEasing;
  int interpElasticDir;
  double interpP1;
  double interpP2;
  double interpP3;
  double interpP4;
  final List<int> childConverterIds;
  List<int>? valuePath;
  int? formulaOp;
  double? formulaConst;
}

/// Returns `(left, top, width, height)` matching `package:rive`'s
/// `TransformComponent.constraintBounds` (`LayoutComponent` / `Artboard`;
/// collapsed `(0, 0, 0, 0)` for plain `Node`, `Bone`, `Shape`, or unloaded `Text`).
(double, double, double, double) _constraintTargetBounds(
  List<_RivObject> abObjs,
  int targetIdx,
) {
  if (targetIdx < 0 || targetIdx >= abObjs.length) {
    return (0.0, 0.0, 0.0, 0.0);
  }
  final _RivObject to = abObjs[targetIdx];
  if (to.typeKey == RiveTypeKey.layoutComponent) {
    final double w = to.flt(RivePropKey.width, 0.0);
    final double h = to.flt(RivePropKey.height, 0.0);
    return (0.0, 0.0, w, h);
  }
  if (to.typeKey == RiveTypeKey.artboard) {
    final double w = to.flt(RivePropKey.width, 0.0);
    final double h = to.flt(RivePropKey.height, 0.0);
    final double ox = to.flt(RivePropKey.artboardOriginX, 0.0);
    final double oy = to.flt(RivePropKey.artboardOriginY, 0.0);
    return (-w * ox, -h * oy, w, h);
  }
  return (0.0, 0.0, 0.0, 0.0);
}

final class _RivObject {
  _RivObject(this.typeKey, this.props);
  final int typeKey;
  final Map<int, Object> props;

  /// Out-of-band `DataBindContext` (`447`) objects immediately following this
  /// object in the Rive binary stream.
  final List<_RivObject> dataBinds = <_RivObject>[];

  String? str(int key) {
    final Object? v = props[key];
    if (v is String) return v;
    if (v is Uint8List) {
      return utf8.decode(v, allowMalformed: true);
    }
    return null;
  }

  Uint8List? bytes(int key) {
    final Object? v = props[key];
    if (v is Uint8List) return v;
    if (v is String) return Uint8List.fromList(utf8.encode(v));
    return null;
  }

  int u32(int key, int fallback) {
    final Object? v = props[key];
    return v is int ? v : fallback;
  }

  double flt(int key, double fallback) {
    final Object? v = props[key];
    if (v is double) return v;
    if (v is int) return v.toDouble();
    return fallback;
  }

  /// Decodes a LEB128 varuint byte sequence (`prop 582` / `prop 588`) into an
  /// integer path list `[vmIdx, propIdx, ...]`.
  List<int> pathIds(int key) {
    final Object? v = props[key];
    final Uint8List? raw = v is Uint8List
        ? v
        : (v is String ? Uint8List.fromList(utf8.encode(v)) : null);
    if (raw == null || raw.isEmpty) return const <int>[];
    final List<int> out = <int>[];
    int pos = 0;
    while (pos < raw.length) {
      int result = 0;
      int shift = 0;
      while (pos < raw.length) {
        final int b = raw[pos++];
        result |= (b & 0x7F) << shift;
        if ((b & 0x80) == 0) break;
        shift += 7;
      }
      out.add(result);
    }
    return out;
  }
}

final class _RivReader {
  _RivReader(this._bytes) : _data = ByteData.sublistView(_bytes);
  final Uint8List _bytes;
  final ByteData _data;
  int _pos = 0;

  bool get hasMore => _pos < _bytes.length;

  void skip(int n) => _pos = (_pos + n).clamp(0, _bytes.length);

  int readUint32() {
    if (_pos + 4 > _bytes.length) {
      throw const FormatException(
        'Truncated Rive stream while reading uint32.',
      );
    }
    final int v = _data.getUint32(_pos, Endian.little);
    _pos += 4;
    return v;
  }

  double readFloat32() {
    if (_pos + 4 > _bytes.length) {
      throw const FormatException(
        'Truncated Rive stream while reading float32.',
      );
    }
    final double v = _data.getFloat32(_pos, Endian.little);
    _pos += 4;
    return v;
  }

  int readVarUint() {
    if (_pos >= _bytes.length) {
      throw const FormatException(
        'Truncated Rive stream while reading varuint.',
      );
    }
    int result = 0;
    int shift = 0;
    while (_pos < _bytes.length) {
      final int b = _bytes[_pos++];
      if (shift >= 63) {
        throw const FormatException(
          'Malformed Rive varuint exceeds 64-bit bounds.',
        );
      }
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) return result;
      shift += 7;
    }
    throw const FormatException(
      'Truncated Rive stream inside varuint.',
    );
  }

  Uint8List readBytes() {
    final int len = readVarUint();
    if (len < 0 || len > _bytes.length - _pos) {
      throw FormatException(
        'Truncated Rive stream: length-prefixed payload of $len bytes exceeds '
        'remaining ${_bytes.length - _pos} bytes.',
      );
    }
    final int end = _pos + len;
    final Uint8List out = Uint8List.fromList(_bytes.sublist(_pos, end));
    _pos = end;
    return out;
  }

  String readString() {
    final Uint8List raw = readBytes();
    return utf8.decode(raw, allowMalformed: true);
  }
}

/// Lightweight OpenType/TrueType horizontal advance-width reader (`head`,
/// `hhea`, `hmtx`, `cmap` format 4 & 12) for exact compile-time Flexbox text
/// measurement from embedded Rive font assets across the full Unicode range
/// (ASCII, Latin, Greek, Cyrillic, Arabic, CJK, Korean, and typographic
/// punctuation).
final class _TtfMetrics {
  _TtfMetrics._fmt12(
    this._unitsPerEm,
    this.ascentRatio,
    this.descentRatio,
    this._advances,
    this._f12Starts,
    this._f12Ends,
    this._f12StartGlyphs,
    this._hvar,
    this._gposKern,
  )   : _f4Starts = null,
        _f4Ends = null,
        _f4Deltas = null,
        _f4RangeOffsets = null,
        _f4RangeOffBase = 0,
        _f4Bytes = null;

  _TtfMetrics._fmt4(
    this._unitsPerEm,
    this.ascentRatio,
    this.descentRatio,
    this._advances,
    this._f4Starts,
    this._f4Ends,
    this._f4Deltas,
    this._f4RangeOffsets,
    this._f4RangeOffBase,
    this._f4Bytes,
    this._hvar,
    this._gposKern,
  )   : _f12Starts = null,
        _f12Ends = null,
        _f12StartGlyphs = null;

  final int _unitsPerEm;
  final double ascentRatio;
  final double descentRatio;
  final Uint16List _advances;
  final _TtfHvar? _hvar;
  final _TtfGposKern? _gposKern;

  // Format 12 sorted sequential map groups (full Unicode 0..0x10FFFF)
  final Uint32List? _f12Starts;
  final Uint32List? _f12Ends;
  final Uint32List? _f12StartGlyphs;

  // Format 4 sorted BMP segments (full BMP 0..0xFFFF)
  final Uint16List? _f4Starts;
  final Uint16List? _f4Ends;
  final Int16List? _f4Deltas;
  final Uint16List? _f4RangeOffsets;
  final int _f4RangeOffBase;
  final ByteData? _f4Bytes;

  static _TtfMetrics? tryParse(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final ByteData bd = ByteData.sublistView(bytes);
    final int sfnt = bd.getUint32(0, Endian.big);
    if (sfnt != 0x00010000 && sfnt != 0x4F54544F && sfnt != 0x74727565) {
      return null;
    }
    final int numTables = bd.getUint16(4, Endian.big);
    if (12 + numTables * 16 > bytes.length) return null;
    int headOff = -1, hheaOff = -1, hmtxOff = -1, hmtxLen = 0, cmapOff = -1;
    int fvarOff = -1, fvarLen = 0, avarOff = -1, avarLen = 0;
    int hvarOff = -1, hvarLen = 0, gposOff = -1, gposLen = 0;
    for (int i = 0; i < numTables; i++) {
      final int rec = 12 + i * 16;
      final int tag = bd.getUint32(rec, Endian.big);
      final int off = bd.getUint32(rec + 8, Endian.big);
      final int len = bd.getUint32(rec + 12, Endian.big);
      if (off + len > bytes.length) continue;
      if (tag == 0x68656164) headOff = off; // 'head'
      if (tag == 0x68686561) hheaOff = off; // 'hhea'
      if (tag == 0x686D7478) {
        hmtxOff = off; // 'hmtx'
        hmtxLen = len;
      }
      if (tag == 0x636D6170) cmapOff = off; // 'cmap'
      if (tag == 0x66766172) {
        fvarOff = off; // 'fvar'
        fvarLen = len;
      }
      if (tag == 0x61766172) {
        avarOff = off; // 'avar'
        avarLen = len;
      }
      if (tag == 0x48564152) {
        hvarOff = off; // 'HVAR'
        hvarLen = len;
      }
      if (tag == 0x47504F53) {
        gposOff = off; // 'GPOS'
        gposLen = len;
      }
    }
    if (headOff < 0 || hheaOff < 0 || hmtxOff < 0 || cmapOff < 0) return null;
    final _TtfHvar? hvar = (fvarOff >= 0 && hvarOff >= 0)
        ? _TtfHvar.tryParse(
            bd,
            fvarOff: fvarOff,
            fvarLen: fvarLen,
            avarOff: avarOff,
            avarLen: avarLen,
            hvarOff: hvarOff,
            hvarLen: hvarLen,
          )
        : null;
    final _TtfGposKern? gposKern = gposOff >= 0
        ? _TtfGposKern.tryParse(bd, gposOff: gposOff, gposLen: gposLen)
        : null;
    if (headOff + 20 > bytes.length || hheaOff + 36 > bytes.length) return null;
    final int upem = bd.getUint16(headOff + 18, Endian.big);
    final int hheaAsc = bd.getInt16(hheaOff + 4, Endian.big);
    final int hheaDesc = bd.getInt16(hheaOff + 6, Endian.big);
    final int numHMetrics = bd.getUint16(hheaOff + 34, Endian.big);
    if (upem <= 0 || numHMetrics <= 0 || numHMetrics * 4 > hmtxLen) {
      return null;
    }
    final double ascRatio = hheaAsc > 0 ? hheaAsc / upem : 0.0;
    final double descRatio = hheaDesc < 0 ? (-hheaDesc) / upem : 0.0;
    final Uint16List advances = Uint16List(numHMetrics);
    for (int i = 0; i < numHMetrics; i++) {
      advances[i] = bd.getUint16(hmtxOff + i * 4, Endian.big);
    }

    // Parse cmap subtable (prefer format 12, then format 4).
    if (cmapOff + 4 > bytes.length) return null;
    final int subCount = bd.getUint16(cmapOff + 2, Endian.big);
    int bestSub = -1;
    int bestFmt = -1;
    for (int i = 0; i < subCount; i++) {
      final int rec = cmapOff + 4 + i * 8;
      if (rec + 8 > bytes.length) break;
      final int plat = bd.getUint16(rec, Endian.big);
      final int enc = bd.getUint16(rec + 2, Endian.big);
      final int subOff = cmapOff + bd.getUint32(rec + 4, Endian.big);
      if (subOff + 4 > bytes.length) continue;
      final int fmt = bd.getUint16(subOff, Endian.big);
      if ((plat == 3 && enc == 10 && fmt == 12) || (plat == 0 && fmt == 12)) {
        bestSub = subOff;
        bestFmt = 12;
        break;
      }
      if ((plat == 3 && enc == 1 || plat == 0) && fmt == 4 && bestFmt < 4) {
        bestSub = subOff;
        bestFmt = 4;
      }
    }
    if (bestSub < 0) return null;

    if (bestFmt == 12 && bestSub + 16 <= bytes.length) {
      final int nGroups = bd.getUint32(bestSub + 12, Endian.big);
      final int maxGroups = (bytes.length - (bestSub + 16)) ~/ 12;
      final int count = nGroups < maxGroups ? nGroups : maxGroups;
      if (count <= 0) return null;
      final Uint32List starts = Uint32List(count);
      final Uint32List ends = Uint32List(count);
      final Uint32List glyphs = Uint32List(count);
      for (int g = 0; g < count; g++) {
        final int go = bestSub + 16 + g * 12;
        starts[g] = bd.getUint32(go, Endian.big);
        ends[g] = bd.getUint32(go + 4, Endian.big);
        glyphs[g] = bd.getUint32(go + 8, Endian.big);
      }
      return _TtfMetrics._fmt12(
        upem,
        ascRatio,
        descRatio,
        advances,
        starts,
        ends,
        glyphs,
        hvar,
        gposKern,
      );
    } else if (bestFmt == 4 && bestSub + 14 <= bytes.length) {
      final int segCount = bd.getUint16(bestSub + 6, Endian.big) >> 1;
      final int endOff = bestSub + 14;
      final int startOff = endOff + segCount * 2 + 2;
      final int deltaOff = startOff + segCount * 2;
      final int rangeOff = deltaOff + segCount * 2;
      if (segCount <= 0 || rangeOff + segCount * 2 > bytes.length) return null;
      final Uint16List starts = Uint16List(segCount);
      final Uint16List ends = Uint16List(segCount);
      final Int16List deltas = Int16List(segCount);
      final Uint16List rangeOffsets = Uint16List(segCount);
      for (int s = 0; s < segCount; s++) {
        ends[s] = bd.getUint16(endOff + s * 2, Endian.big);
        starts[s] = bd.getUint16(startOff + s * 2, Endian.big);
        deltas[s] = bd.getInt16(deltaOff + s * 2, Endian.big);
        rangeOffsets[s] = bd.getUint16(rangeOff + s * 2, Endian.big);
      }
      return _TtfMetrics._fmt4(
        upem,
        ascRatio,
        descRatio,
        advances,
        starts,
        ends,
        deltas,
        rangeOffsets,
        rangeOff,
        bd,
        hvar,
        gposKern,
      );
    }
    return null;
  }

  /// Resolves the glyph ID for Unicode code point [cp] via O(log N) binary search.
  int glyphIdForCodePoint(int cp) {
    final Uint32List? f12Ends = _f12Ends;
    if (f12Ends != null) {
      final Uint32List starts = _f12Starts!;
      final Uint32List glyphs = _f12StartGlyphs!;
      int lo = 0;
      int hi = f12Ends.length - 1;
      while (lo <= hi) {
        final int mid = (lo + hi) >> 1;
        if (cp < starts[mid]) {
          hi = mid - 1;
        } else if (cp > f12Ends[mid]) {
          lo = mid + 1;
        } else {
          return glyphs[mid] + (cp - starts[mid]);
        }
      }
      return 0;
    }
    final Uint16List? f4Ends = _f4Ends;
    if (f4Ends != null && cp >= 0 && cp <= 0xFFFF) {
      final Uint16List starts = _f4Starts!;
      final Int16List deltas = _f4Deltas!;
      final Uint16List rangeOffsets = _f4RangeOffsets!;
      int lo = 0;
      int hi = f4Ends.length - 1;
      while (lo <= hi) {
        final int mid = (lo + hi) >> 1;
        if (cp < starts[mid]) {
          hi = mid - 1;
        } else if (cp > f4Ends[mid]) {
          lo = mid + 1;
        } else {
          if (starts[mid] == 0xFFFF && f4Ends[mid] == 0xFFFF) return 0;
          final int ro = rangeOffsets[mid];
          if (ro == 0) {
            return (cp + deltas[mid]) & 0xFFFF;
          }
          final int idxOff =
              _f4RangeOffBase + mid * 2 + ro + (cp - starts[mid]) * 2;
          final ByteData bd = _f4Bytes!;
          if (idxOff < 0 || idxOff + 2 > bd.lengthInBytes) return 0;
          final int rawGid = bd.getUint16(idxOff, Endian.big);
          return rawGid == 0 ? 0 : (rawGid + deltas[mid]) & 0xFFFF;
        }
      }
    }
    return 0;
  }

  double measureLineWidth(
    String line,
    double fontSize,
    double letterSpacing, {
    int fontWeight = 400,
    Map<int, double>? axisValues,
  }) {
    if (line.isEmpty) return 0.0;
    final double scale = fontSize / _unitsPerEm;
    final _TtfHvar? hvar = _hvar;
    final Float64List? regionScalars = hvar?.computeRegionScalars(
      wght: fontWeight.toDouble(),
      axisValues: axisValues,
    );
    final double weightBoost = (hvar == null && fontWeight > 400)
        ? (1.0 + ((fontWeight - 400).clamp(0, 500) / 500.0) * 0.085)
        : 1.0;
    final _TtfGposKern? gposKern = _gposKern;
    double total = 0.0;
    int count = 0;
    int prevGid = -1;
    for (final int cp in line.runes) {
      final int gid = glyphIdForCodePoint(cp);
      double adv =
          (gid < _advances.length ? _advances[gid] : _advances.last).toDouble();
      if (hvar != null && regionScalars != null) {
        adv += hvar.advanceDelta(gid, regionScalars);
      }
      if (prevGid >= 0 && gposKern != null) {
        total += gposKern.kernPair(prevGid, gid) * scale;
      }
      total += adv * scale * weightBoost;
      prevGid = gid;
      count++;
    }
    if (count > 1) {
      total += (count - 1) * letterSpacing;
    }
    return math.max(0.0, total);
  }
}

/// OpenType `fvar` + `avar` + `HVAR` reader for exact variable-font horizontal
/// advance deltas (e.g. `Inter` `wght=600` matching HarfBuzz / `package:rive`).
final class _TtfHvar {
  _TtfHvar._(
    this._bd,
    this._axisTags,
    this._axisMin,
    this._axisDef,
    this._axisMax,
    this._avarFrom,
    this._avarTo,
    this._ivsOff,
    this._advMapOff,
    this._regionAxisCount,
    this._regionCount,
    this._regionListOff,
    this._subtableOffs,
  );

  final ByteData _bd;
  final List<int> _axisTags;
  final List<double> _axisMin;
  final List<double> _axisDef;
  final List<double> _axisMax;
  final List<List<double>?> _avarFrom;
  final List<List<double>?> _avarTo;
  final int _ivsOff;
  final int _advMapOff;
  final int _regionAxisCount;
  final int _regionCount;
  final int _regionListOff;
  final List<int> _subtableOffs;

  static _TtfHvar? tryParse(
    ByteData bd, {
    required int fvarOff,
    required int fvarLen,
    required int avarOff,
    required int avarLen,
    required int hvarOff,
    required int hvarLen,
  }) {
    if (fvarLen < 16 || hvarLen < 20) return null;
    final int axesRel = bd.getUint16(fvarOff + 4, Endian.big);
    final int axisCount = bd.getUint16(fvarOff + 8, Endian.big);
    final int axisSize = bd.getUint16(fvarOff + 10, Endian.big);
    if (axisCount == 0 || axisSize < 20) return null;
    if (fvarOff + axesRel + axisCount * axisSize > bd.lengthInBytes) {
      return null;
    }
    final List<int> tags = <int>[];
    final List<double> mins = <double>[];
    final List<double> defs = <double>[];
    final List<double> maxs = <double>[];
    for (int i = 0; i < axisCount; i++) {
      final int a = fvarOff + axesRel + i * axisSize;
      tags.add(bd.getUint32(a, Endian.big));
      mins.add(bd.getInt32(a + 4, Endian.big) / 65536.0);
      defs.add(bd.getInt32(a + 8, Endian.big) / 65536.0);
      maxs.add(bd.getInt32(a + 12, Endian.big) / 65536.0);
    }

    final List<List<double>?> avarFrom =
        List<List<double>?>.filled(axisCount, null);
    final List<List<double>?> avarTo =
        List<List<double>?>.filled(axisCount, null);
    if (avarOff >= 0 && avarLen >= 8) {
      final int avAxisCount = bd.getUint16(avarOff + 6, Endian.big);
      int pos = avarOff + 8;
      final int avEnd = avarOff + avarLen;
      for (int i = 0; i < avAxisCount && i < axisCount; i++) {
        if (pos + 2 > avEnd) break;
        final int pairCount = bd.getUint16(pos, Endian.big);
        pos += 2;
        if (pos + pairCount * 4 > avEnd) break;
        if (pairCount >= 2) {
          final List<double> fm = <double>[];
          final List<double> to = <double>[];
          for (int p = 0; p < pairCount; p++) {
            fm.add(bd.getInt16(pos, Endian.big) / 16384.0);
            to.add(bd.getInt16(pos + 2, Endian.big) / 16384.0);
            pos += 4;
          }
          avarFrom[i] = fm;
          avarTo[i] = to;
        } else {
          pos += pairCount * 4;
        }
      }
    }

    final int ivsRel = bd.getUint32(hvarOff + 4, Endian.big);
    final int advMapRel = bd.getUint32(hvarOff + 8, Endian.big);
    final int ivsOff = hvarOff + ivsRel;
    if (ivsOff + 8 > bd.lengthInBytes) return null;
    final int regListRel = bd.getUint32(ivsOff + 2, Endian.big);
    final int regListOff = ivsOff + regListRel;
    if (regListOff + 4 > bd.lengthInBytes) return null;
    final int regAxisCount = bd.getUint16(regListOff, Endian.big);
    final int regCount = bd.getUint16(regListOff + 2, Endian.big);
    if (regListOff + 4 + regCount * regAxisCount * 6 > bd.lengthInBytes) {
      return null;
    }
    final int subCount = bd.getUint16(ivsOff + 6, Endian.big);
    if (ivsOff + 8 + subCount * 4 > bd.lengthInBytes) return null;
    final List<int> subOffs = <int>[
      for (int s = 0; s < subCount; s++)
        ivsOff + bd.getUint32(ivsOff + 8 + s * 4, Endian.big),
    ];
    final int advMapOff = advMapRel != 0 ? hvarOff + advMapRel : -1;
    return _TtfHvar._(
      bd,
      tags,
      mins,
      defs,
      maxs,
      avarFrom,
      avarTo,
      ivsOff,
      advMapOff,
      regAxisCount,
      regCount,
      regListOff,
      subOffs,
    );
  }

  Float64List computeRegionScalars({
    required double wght,
    Map<int, double>? axisValues,
  }) {
    final Float64List coords = Float64List(_regionAxisCount);
    for (int a = 0; a < _regionAxisCount && a < _axisTags.length; a++) {
      final int tag = _axisTags[a];
      double? userVal = axisValues?[tag];
      if (userVal == null && tag == 0x77676874) {
        userVal = wght; // 'wght'
      }
      if (userVal == null) {
        coords[a] = 0.0;
        continue;
      }
      final double minV = _axisMin[a];
      final double defV = _axisDef[a];
      final double maxV = _axisMax[a];
      final double clamped = userVal.clamp(minV, maxV);
      double norm;
      if (clamped < defV && defV > minV) {
        norm = (clamped - defV) / (defV - minV);
      } else if (clamped > defV && maxV > defV) {
        norm = (clamped - defV) / (maxV - defV);
      } else {
        norm = 0.0;
      }
      final List<double>? fm = _avarFrom[a];
      final List<double>? to = _avarTo[a];
      if (fm != null && to != null && fm.length >= 2) {
        if (norm <= fm.first) {
          norm = to.first;
        } else if (norm >= fm.last) {
          norm = to.last;
        } else {
          for (int i = 0; i + 1 < fm.length; i++) {
            if (norm >= fm[i] && norm <= fm[i + 1]) {
              final double span = fm[i + 1] - fm[i];
              norm = span > 1e-9
                  ? to[i] + (to[i + 1] - to[i]) * ((norm - fm[i]) / span)
                  : to[i];
              break;
            }
          }
        }
      }
      coords[a] = norm;
    }

    final Float64List scalars = Float64List(_regionCount);
    for (int r = 0; r < _regionCount; r++) {
      double s = 1.0;
      for (int a = 0; a < _regionAxisCount; a++) {
        final int p = _regionListOff + 4 + (r * _regionAxisCount + a) * 6;
        final double start = _bd.getInt16(p, Endian.big) / 16384.0;
        final double peak = _bd.getInt16(p + 2, Endian.big) / 16384.0;
        final double end = _bd.getInt16(p + 4, Endian.big) / 16384.0;
        final double c = coords[a];
        if (peak == 0.0 || c == peak) continue;
        if (start > peak || peak > end || (start < 0.0 && end > 0.0)) continue;
        if (c <= start || c >= end) {
          s = 0.0;
          break;
        }
        s *= c < peak ? (c - start) / (peak - start) : (end - c) / (end - peak);
      }
      scalars[r] = s;
    }
    return scalars;
  }

  double advanceDelta(int gid, Float64List regionScalars) {
    int outerIdx = 0;
    int innerIdx = gid;
    if (_advMapOff >= 0 && _advMapOff + 4 <= _bd.lengthInBytes) {
      final int fmt = _bd.getUint8(_advMapOff);
      final int entryFmt = _bd.getUint8(_advMapOff + 1);
      final int innerBits = (entryFmt & 0x0F) + 1;
      final int entrySize = ((entryFmt >> 4) & 0x03) + 1;
      final int mapCount;
      final int dataStart;
      if (fmt == 0) {
        mapCount = _bd.getUint16(_advMapOff + 2, Endian.big);
        dataStart = _advMapOff + 4;
      } else if (fmt == 1 && _advMapOff + 6 <= _bd.lengthInBytes) {
        mapCount = _bd.getUint32(_advMapOff + 2, Endian.big);
        dataStart = _advMapOff + 6;
      } else {
        return 0.0;
      }
      if (mapCount <= 0) return 0.0;
      final int idx = gid < mapCount ? gid : mapCount - 1;
      final int eOff = dataStart + idx * entrySize;
      if (eOff + entrySize > _bd.lengthInBytes) return 0.0;
      int packed = 0;
      for (int b = 0; b < entrySize; b++) {
        packed = (packed << 8) | _bd.getUint8(eOff + b);
      }
      outerIdx = packed >> innerBits;
      innerIdx = packed & ((1 << innerBits) - 1);
    }

    if (outerIdx < 0 || outerIdx >= _subtableOffs.length) return 0.0;
    final int sub = _subtableOffs[outerIdx];
    if (sub + 6 > _bd.lengthInBytes || sub < _ivsOff) return 0.0;
    final int itemCount = _bd.getUint16(sub, Endian.big);
    if (innerIdx < 0 || innerIdx >= itemCount) return 0.0;
    final int wordDeltaField = _bd.getUint16(sub + 2, Endian.big);
    final bool longWords = (wordDeltaField & 0x8000) != 0;
    final int shortCount = wordDeltaField & 0x7FFF;
    final int regIdxCount = _bd.getUint16(sub + 4, Endian.big);
    final int regArrOff = sub + 6;
    final int deltaStart = regArrOff + regIdxCount * 2;
    final int wideBytes = longWords ? 4 : 2;
    final int narrowBytes = longWords ? 2 : 1;
    final int rowBytes =
        shortCount * wideBytes + (regIdxCount - shortCount) * narrowBytes;
    final int rowOff = deltaStart + innerIdx * rowBytes;
    if (rowOff + rowBytes > _bd.lengthInBytes) return 0.0;

    double delta = 0.0;
    int pos = rowOff;
    for (int k = 0; k < regIdxCount; k++) {
      final int regIdx = _bd.getUint16(regArrOff + k * 2, Endian.big);
      final int d;
      if (k < shortCount) {
        d = longWords
            ? _bd.getInt32(pos, Endian.big)
            : _bd.getInt16(pos, Endian.big);
        pos += wideBytes;
      } else {
        d = longWords ? _bd.getInt16(pos, Endian.big) : _bd.getInt8(pos);
        pos += narrowBytes;
      }
      if (regIdx < regionScalars.length) {
        delta += d * regionScalars[regIdx];
      }
    }
    return delta;
  }
}

/// Minimal OpenType `GPOS` `kern` (PairPos Format 1 & Format 2, plus
/// ExtensionPos Type 9) reader for exact horizontal pair kerning matching
/// HarfBuzz / `package:rive`.
final class _TtfGposKern {
  _TtfGposKern._(this._bd, this._lookupListOff, this._kernLookupIndices);

  final ByteData _bd;
  final int _lookupListOff;
  final List<int> _kernLookupIndices;

  static _TtfGposKern? tryParse(
    ByteData bd, {
    required int gposOff,
    required int gposLen,
  }) {
    if (gposLen < 10 || gposOff + 10 > bd.lengthInBytes) return null;
    final int scriptListOff = gposOff + bd.getUint16(gposOff + 4, Endian.big);
    final int featureListOff = gposOff + bd.getUint16(gposOff + 6, Endian.big);
    final int lookupListOff = gposOff + bd.getUint16(gposOff + 8, Endian.big);
    if (scriptListOff + 2 > bd.lengthInBytes ||
        featureListOff + 2 > bd.lengthInBytes ||
        lookupListOff + 2 > bd.lengthInBytes) {
      return null;
    }
    final int scriptCount = bd.getUint16(scriptListOff, Endian.big);
    final int featCount = bd.getUint16(featureListOff, Endian.big);
    final int lookupCount = bd.getUint16(lookupListOff, Endian.big);
    List<int>? dfltLookups;
    List<int>? latnLookups;
    for (int i = 0; i < scriptCount; i++) {
      final int rec = scriptListOff + 2 + i * 6;
      if (rec + 6 > bd.lengthInBytes) break;
      final int tag = bd.getUint32(rec, Endian.big);
      if (tag != 0x44464C54 && tag != 0x6C61746E) continue; // 'DFLT' / 'latn'
      final int sOff = scriptListOff + bd.getUint16(rec + 4, Endian.big);
      if (sOff + 2 > bd.lengthInBytes) continue;
      final int defLangRel = bd.getUint16(sOff, Endian.big);
      if (defLangRel == 0) continue;
      final int lOff = sOff + defLangRel;
      if (lOff + 6 > bd.lengthInBytes) continue;
      final int fCount = bd.getUint16(lOff + 4, Endian.big);
      final Set<int> lkSet = <int>{};
      for (int j = 0; j < fCount; j++) {
        if (lOff + 6 + j * 2 + 2 > bd.lengthInBytes) break;
        final int fi = bd.getUint16(lOff + 6 + j * 2, Endian.big);
        if (fi >= featCount) continue;
        final int frec = featureListOff + 2 + fi * 6;
        if (frec + 6 > bd.lengthInBytes) continue;
        if (bd.getUint32(frec, Endian.big) != 0x6B65726E) continue; // 'kern'
        final int fOff = featureListOff + bd.getUint16(frec + 4, Endian.big);
        if (fOff + 4 > bd.lengthInBytes) continue;
        final int lc = bd.getUint16(fOff + 2, Endian.big);
        for (int k = 0; k < lc; k++) {
          if (fOff + 4 + k * 2 + 2 > bd.lengthInBytes) break;
          final int li = bd.getUint16(fOff + 4 + k * 2, Endian.big);
          if (li < lookupCount) lkSet.add(li);
        }
      }
      if (lkSet.isNotEmpty) {
        final List<int> sorted = lkSet.toList()..sort();
        if (tag == 0x44464C54) {
          dfltLookups = sorted;
        } else {
          latnLookups = sorted;
        }
      }
    }
    final List<int>? active = dfltLookups ?? latnLookups;
    if (active == null || active.isEmpty) return null;
    return _TtfGposKern._(bd, lookupListOff, active);
  }

  int kernPair(int g1, int g2) {
    int total = 0;
    for (final int li in _kernLookupIndices) {
      final int lPtrOff = _lookupListOff + 2 + li * 2;
      if (lPtrOff + 2 > _bd.lengthInBytes) continue;
      final int lOff = _lookupListOff + _bd.getUint16(lPtrOff, Endian.big);
      if (lOff + 6 > _bd.lengthInBytes) continue;
      final int lType = _bd.getUint16(lOff, Endian.big);
      final int stCount = _bd.getUint16(lOff + 4, Endian.big);
      bool matched = false;
      for (int s = 0; s < stCount && !matched; s++) {
        final int sPtrOff = lOff + 6 + s * 2;
        if (sPtrOff + 2 > _bd.lengthInBytes) break;
        int stOff = lOff + _bd.getUint16(sPtrOff, Endian.big);
        int actualType = lType;
        if (lType == 9) {
          if (stOff + 8 > _bd.lengthInBytes) continue;
          actualType = _bd.getUint16(stOff + 2, Endian.big);
          stOff = stOff + _bd.getUint32(stOff + 4, Endian.big);
        }
        if (actualType != 2 || stOff + 10 > _bd.lengthInBytes) continue;
        final int fmt = _bd.getUint16(stOff, Endian.big);
        final int covOff = stOff + _bd.getUint16(stOff + 2, Endian.big);
        final int? covIdx = _lookupCoverage(covOff, g1);
        if (covIdx == null) continue;
        final int vf1 = _bd.getUint16(stOff + 4, Endian.big);
        final int vf2 = _bd.getUint16(stOff + 6, Endian.big);
        final int s1 = _valueRecordSize(vf1);
        final int s2 = _valueRecordSize(vf2);
        if (fmt == 1) {
          final int psPtrOff = stOff + 10 + covIdx * 2;
          if (psPtrOff + 2 > _bd.lengthInBytes) continue;
          final int psOff = stOff + _bd.getUint16(psPtrOff, Endian.big);
          if (psOff + 2 > _bd.lengthInBytes) continue;
          final int pvCount = _bd.getUint16(psOff, Endian.big);
          final int stride = 2 + s1 + s2;
          int lo = 0;
          int hi = pvCount - 1;
          while (lo <= hi) {
            final int mid = (lo + hi) >> 1;
            final int po = psOff + 2 + mid * stride;
            if (po + stride > _bd.lengthInBytes) break;
            final int sec = _bd.getUint16(po, Endian.big);
            if (g2 < sec) {
              hi = mid - 1;
            } else if (g2 > sec) {
              lo = mid + 1;
            } else {
              total += _readXAdvance(po + 2, vf1);
              matched = true;
              break;
            }
          }
        } else if (fmt == 2) {
          if (stOff + 16 > _bd.lengthInBytes) continue;
          final int cd1Off = stOff + _bd.getUint16(stOff + 8, Endian.big);
          final int cd2Off = stOff + _bd.getUint16(stOff + 10, Endian.big);
          final int c1Cnt = _bd.getUint16(stOff + 12, Endian.big);
          final int c2Cnt = _bd.getUint16(stOff + 14, Endian.big);
          final int c1 = _lookupClass(cd1Off, g1);
          final int c2 = _lookupClass(cd2Off, g2);
          if (c1 < c1Cnt && c2 < c2Cnt) {
            final int stride = s1 + s2;
            final int recOff = stOff + 16 + (c1 * c2Cnt + c2) * stride;
            if (recOff + s1 <= _bd.lengthInBytes) {
              total += _readXAdvance(recOff, vf1);
              matched = true;
            }
          }
        }
      }
    }
    return total;
  }

  int? _lookupCoverage(int covOff, int gid) {
    if (covOff + 4 > _bd.lengthInBytes) return null;
    final int fmt = _bd.getUint16(covOff, Endian.big);
    final int cnt = _bd.getUint16(covOff + 2, Endian.big);
    if (fmt == 1) {
      int lo = 0;
      int hi = cnt - 1;
      while (lo <= hi) {
        final int mid = (lo + hi) >> 1;
        final int o = covOff + 4 + mid * 2;
        if (o + 2 > _bd.lengthInBytes) return null;
        final int g = _bd.getUint16(o, Endian.big);
        if (gid < g) {
          hi = mid - 1;
        } else if (gid > g) {
          lo = mid + 1;
        } else {
          return mid;
        }
      }
    } else if (fmt == 2) {
      int lo = 0;
      int hi = cnt - 1;
      while (lo <= hi) {
        final int mid = (lo + hi) >> 1;
        final int o = covOff + 4 + mid * 6;
        if (o + 6 > _bd.lengthInBytes) return null;
        final int s = _bd.getUint16(o, Endian.big);
        final int e = _bd.getUint16(o + 2, Endian.big);
        if (gid < s) {
          hi = mid - 1;
        } else if (gid > e) {
          lo = mid + 1;
        } else {
          return _bd.getUint16(o + 4, Endian.big) + (gid - s);
        }
      }
    }
    return null;
  }

  int _lookupClass(int cdOff, int gid) {
    if (cdOff + 4 > _bd.lengthInBytes) return 0;
    final int fmt = _bd.getUint16(cdOff, Endian.big);
    if (fmt == 1) {
      if (cdOff + 6 > _bd.lengthInBytes) return 0;
      final int startGid = _bd.getUint16(cdOff + 2, Endian.big);
      final int cnt = _bd.getUint16(cdOff + 4, Endian.big);
      if (gid >= startGid && gid < startGid + cnt) {
        final int o = cdOff + 6 + (gid - startGid) * 2;
        if (o + 2 <= _bd.lengthInBytes) {
          return _bd.getUint16(o, Endian.big);
        }
      }
      return 0;
    } else if (fmt == 2) {
      final int cnt = _bd.getUint16(cdOff + 2, Endian.big);
      int lo = 0;
      int hi = cnt - 1;
      while (lo <= hi) {
        final int mid = (lo + hi) >> 1;
        final int o = cdOff + 4 + mid * 6;
        if (o + 6 > _bd.lengthInBytes) return 0;
        final int s = _bd.getUint16(o, Endian.big);
        final int e = _bd.getUint16(o + 2, Endian.big);
        if (gid < s) {
          hi = mid - 1;
        } else if (gid > e) {
          lo = mid + 1;
        } else {
          return _bd.getUint16(o + 4, Endian.big);
        }
      }
    }
    return 0;
  }

  static int _valueRecordSize(int vf) {
    int bits = 0;
    for (int i = 0; i < 8; i++) {
      if ((vf & (1 << i)) != 0) bits++;
    }
    return bits * 2;
  }

  int _readXAdvance(int off, int vf) {
    if ((vf & 0x04) == 0) return 0;
    int p = off;
    if ((vf & 0x01) != 0) p += 2;
    if ((vf & 0x02) != 0) p += 2;
    if (p + 2 > _bd.lengthInBytes) return 0;
    return _bd.getInt16(p, Endian.big);
  }
}
