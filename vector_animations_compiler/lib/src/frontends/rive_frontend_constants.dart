// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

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

  /// Audio event declaration (`407`).
  static const int audioEvent = 407;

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

  /// Scripted boolean input property (`631`).
  static const int scriptInputBoolean = 631;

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

  /// AudioEvent assetId (`uint`, key `408`).
  static const int audioEventAssetId = 408;

  /// AudioAsset volume (`float`, key `530`, default `1.0`).
  static const int audioAssetVolume = 530;

  /// ScriptedDrawable scriptAssetId (`uint`, key `848`).
  static const int scriptAssetId = 848;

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

/// Complete Rive v7 schema property backing-type table matching
/// `RiveCoreContext.coreType` (`rive-0.13.20`).
int? _knownBackingType(int propKey) => switch (propKey) {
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
      816 ||
      848 =>
        RiveBackingType.uint,
      _ => null,
    };
