// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Immutable data model for Rive-compatible ViewModels, Data Bindings,
/// ArtboardLists, and Live Nested State Machines.
library;

import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'constants.dart';

/// Value kind of a ViewModel property.
enum ViewModelPropertyKind {
  /// Floating-point number (`0`).
  number,

  /// UTF-8 string (`1`).
  string,

  /// Boolean flag (`2`).
  boolean,

  /// 32-bit ARGB color (`3`).
  color,

  /// Enumerated option index (`4`, references [ViewModelEnumData] via `refIndex`).
  enumVal,

  /// Pulse trigger (`5`).
  trigger,

  /// Nested ViewModel instance (`6`, references [ViewModelDefData] via `refIndex`).
  viewModel,

  /// Dynamic ViewModel list (`7`, references element [ViewModelDefData] via `refIndex`).
  list,
}

/// Target resource/property kind for a [DataBindData] binding.
enum DataBindTargetKind {
  /// Overrides a text config / text run string (`targetId = textConfigId`, `targetSubId = runIndex` or `kNoResourceId`).
  textRun,

  /// Overrides a paint ARGB color (`targetId = paintId`).
  paintColor,

  /// Overrides a linear/radial gradient startY (`targetId = shaderId`).
  shaderGradStartY,

  /// Overrides a rect geometry width as percentage of `targetSubId` (`targetId = geometryId`).
  layoutWidth,

  /// Overrides a node's `scaleX` (`targetId = nodeId`).
  nodeScaleX,

  /// Overrides a node's `scaleY` (`targetId = nodeId`).
  nodeScaleY,

  /// Overrides a node's `posX` (`targetId = nodeId`).
  nodePosX,

  /// Overrides a node's `posY` (`targetId = nodeId`).
  nodePosY,

  /// Overrides a node's `opacity` (`targetId = nodeId`).
  nodeOpacity,

  /// Overrides a node's `rotation` in radians (`targetId = nodeId`).
  nodeRotation,

  /// Writes a derived numeric value into a ViewModel property
  /// (`targetId = (destVmIdx << 8) | destPropIdx`).
  vmNumber,

  /// Measures the live deformed world arc length of a runtime-skinned path
  /// geometry (`targetSubId = pathGeometryId`) and writes it into a ViewModel
  /// numeric property (`targetId = (destVmIdx << 8) | destPropIdx`).
  vmPathLength,

  /// Writes a node's live `posX` (`targetSubId = nodeId`) into a ViewModel
  /// numeric property (`targetId = (destVmIdx << 8) | destPropIdx`).
  vmNodePosX,

  /// Writes a node's live `posY` (`targetSubId = nodeId`) into a ViewModel
  /// numeric property (`targetId = (destVmIdx << 8) | destPropIdx`).
  vmNodePosY,

  /// Overrides a paint's opacity in `[0.0, 1.0]` (`targetId = paintId`).
  paintOpacity,

  /// Overrides a stroke paint's thickness (`targetId = paintId`).
  strokeThickness,

  /// Overrides a `TrimPath` effect's `start` parameter (`targetId = effectId`).
  trimStart,

  /// Overrides a `TrimPath` effect's `end` parameter (`targetId = effectId`).
  trimEnd,

  /// Overrides a `TrimPath` effect's `offset` parameter (`targetId = effectId`).
  trimOffset,

  /// Overrides a gradient stop's ARGB color (`targetId = shaderId`, `targetSubId = stopIndex`).
  gradientStopColor,

  /// Overrides a gradient stop's offset position in `[0.0, 1.0]` (`targetId = shaderId`, `targetSubId = stopIndex`).
  gradientStopPos,

  /// Overrides a linear/radial gradient `startX` (`targetId = shaderId`).
  shaderGradStartX,

  /// Overrides a linear/radial gradient `endX` (`targetId = shaderId`).
  shaderGradEndX,

  /// Overrides a linear/radial gradient `endY` (`targetId = shaderId`).
  shaderGradEndY,

  /// Overrides a drawable node's visibility (`targetId = nodeId`).
  nodeVisible,

  /// Overrides a `NodeKind.solo` node's active child index (`targetId = nodeId`).
  soloActiveChild,

  /// Overrides a live constraint's strength (`targetId = liveConstraintIndex`).
  constraintStrength,

  /// Overrides a `FollowPathConstraint`'s normalized distance (`targetId = followPathIndex`).
  followPathDistance,

  /// Overrides a nested state machine input (`targetId = precompNodeId`, `targetSubId = inputIndex`).
  nestedInput,
}

/// Arithmetic operation kind for [DataConverterStepKind.operation].
enum DataConverterOp {
  /// Addition (`v + p0`).
  add,

  /// Subtraction (`v - p0`).
  sub,

  /// Multiplication (`v * p0`).
  mul,

  /// Division (`p0 != 0 ? v / p0 : 0.0`).
  div,

  /// Modulo (`p0 != 0 ? v % p0 : 0.0`).
  mod,

  /// Round to nearest integer (`v.roundToDouble()`).
  round,

  /// Floor (`v.floorToDouble()`).
  floor,

  /// Ceil (`v.ceilToDouble()`).
  ceil,
}

/// Easing curve mode for [DataConverterStepKind.interpolate].
enum DataConverterEasing {
  /// Linear interpolation (`0`).
  linear,

  /// Cubic Bézier interpolation (`1`, `p1=x1, p2=y1, p3=x2, p4=y2`).
  cubic,

  /// Elastic interpolation (`2`, `p1=amplitude, p2=period`, `flags >> 4`: `0=in, 1=out, 2=inOut`).
  elastic,
}

/// Rounding mode for [DataConverterStepKind.toStringFmt].
enum DataConverterRounding {
  /// Round to nearest (`0`).
  round,

  /// Round toward negative infinity (`1`).
  floor,

  /// Round toward positive infinity (`2`).
  ceil,

  /// Truncate toward zero (`3`).
  trunc,
}

/// Kind of a single step inside a [DataBindData.converterChain].
enum DataConverterStepKind {
  /// Full range mapper: maps `[p0=minIn, p1=maxIn]` onto `[p2=minOut, p3=maxOut]`.
  ///
  /// `flags`: bit 0 (`1`) = clamp, bit 1 (`2`) = reverse, bit 2 (`4`) = modulo.
  rangeMapper,

  /// Arithmetic operation (`flags` = [DataConverterOp.index], `p0` = constant operand).
  operation,

  /// Number or color to string formatter.
  ///
  /// `flags`:
  /// - bits 0..3 (`0x0F`): decimal places (`0..15`)
  /// - bits 4..5 (`0x30`): [DataConverterRounding.index]
  /// - bit 6 (`0x40`): strip trailing fractional zeros
  /// - bit 7 (`0x80`): format integer / color as uppercase hex
  toStringFmt,

  /// Time-based interpolator (`p0` = duration in seconds).
  ///
  /// `flags`:
  /// - bits 0..3: [DataConverterEasing.index]
  /// - bits 4..5: elastic easing direction (`0=in`, `1=out`, `2=inOut`)
  /// - `cubic`: `p1=x1, p2=y1, p3=x2, p4=y2`
  /// - `elastic`: `p1=amplitude, p2=period`
  interpolate,

  /// Converts a boolean to a numeric value (`p0` = true value, default `1.0`; `p1` = false value).
  boolToNumber,

  /// Negates a boolean value (`!v`).
  boolNegate,
}

/// Immutable step in an ordered converter pipeline attached to a [DataBindData].
@immutable
final class DataConverterStepData {
  /// Creates a converter pipeline step.
  const DataConverterStepData({
    required this.kind,
    this.flags = 0,
    this.p0 = 0.0,
    this.p1 = 0.0,
    this.p2 = 0.0,
    this.p3 = 0.0,
    this.p4 = 0.0,
  });

  /// Converter step kind.
  final DataConverterStepKind kind;

  /// Step-specific bitflags or sub-enum index.
  final int flags;

  /// Step parameter 0.
  final double p0;

  /// Step parameter 1.
  final double p1;

  /// Step parameter 2.
  final double p2;

  /// Step parameter 3.
  final double p3;

  /// Step parameter 4.
  final double p4;
}

/// Optional value converter applied during [DataBindData] evaluation.
enum DataBindConverterKind {
  /// Direct pass-through (`0`).
  none,

  /// Format numeric value as rounded integer string (`1`, e.g. `3000.0 -> "3000"`).
  toStringInt,

  /// Multiply numeric value by `converterParam` (`2`, e.g. `0.01`).
  scale,

  /// Add `converterParam` to numeric value (`3`).
  offset,

  /// Subtract `converterParam` from numeric value, clamped `>= 0` (`4`).
  subtractConst,

  /// Range-map `[0, converterParam]` onto `[0, vm[targetSubId >> 8][targetSubId & 0xFF]]` (`5`).
  rangeMapToVm,

  /// Time-based linear interpolation toward the source numeric value over
  /// `converterParam` seconds (`6`, Rive `DataConverterInterpolator`, `tk=534`).
  interpolate,

  /// Time-based linear interpolation over `converterParam` seconds followed by
  /// rounded integer string formatting (`7`, e.g. `DataConverterGroup` of
  /// `DataConverterInterpolator` + `DataConverterToString`).
  interpolateToStringInt,

  /// Converts a boolean ViewModel property into a numeric `0.0` / `1.0` value
  /// (`8`, Rive `DataConverterBooleanToNumber`, `tk=617`).
  boolToNumber,
}

/// Condition evaluation kind for a ViewModel-driven state machine transition.
enum VmConditionKind {
  /// Compare enum property index against `compareInt` (`0`).
  enumCompare,

  /// Fires when trigger property is pulsed (`1`).
  triggerFired,

  /// Fires when numeric property value changes from previous tick (`2`).
  numberChanged,

  /// Compare numeric property against `compareValue` or item `listIndex` (`3`).
  numberCompare,

  /// Compare boolean property against `compareInt != 0` (`4`).
  boolCompare,

  /// Compare string property against `compareStringId` or `rhsSourcePath` (`5`).
  stringCompare,

  /// Compare 32-bit ARGB color property against `compareInt` or `rhsSourcePath` (`6`).
  colorCompare,
}

/// Trigger source for a [VmListenerActionData] mutation.
enum VmActionTriggerKind {
  /// Triggered by a pointer event on a state machine target node (`0`).
  pointer,

  /// Triggered when an animation clip crosses `eventFrame` (`1`).
  animationEvent,

  /// Triggered when a nested or same-artboard Rive Event matches in
  /// `StateMachineRunner.handleNestedEvent` (`2`).
  ///
  /// Uses `animationIndex` to carry the interned event name string table ID.
  nestedEvent,
}

/// Mutation operation performed by a [VmListenerActionData].
enum VmActionOp {
  /// Pulse a ViewModel trigger property (`0`).
  fireTrigger,

  /// Assign a literal string (`stringValId`) to a string property (`1`).
  setString,

  /// Assign a literal number (`numberVal`) to a number property (`2`).
  setNumber,

  /// Add the current numeric value at `valuePath` into `targetPath` (`3`).
  addNumberFromPath,

  /// Assign a literal enum index (`intVal`) to an enum property (`4`).
  setEnum,

  /// Assign a literal boolean (`intVal != 0`) to a boolean property (`5`).
  setBool,

  /// Invert (`!current`) a boolean property (`6`, Rive `DataConverterBooleanNegate`, `tk=535`).
  toggleBool,

  /// Assign a literal 32-bit ARGB color (`intValue`) to a color property (`7`).
  setColor,

  /// Subtract the numeric value at `valuePath` (or `numberValue`) from `targetPath` (`8`).
  subNumberFromPath,

  /// Multiply `targetPath` by the numeric value at `valuePath` (or `numberValue`) (`9`).
  mulNumberFromPath,

  /// Copy the live value from `valuePath` into `targetPath` (`10`).
  copyProperty,
}

/// Named ViewModel enum definition.
@immutable
final class ViewModelEnumData {
  /// Creates a ViewModel enum definition.
  const ViewModelEnumData({
    required this.nameId,
    required this.valueNameIds,
  });

  /// String table index for the enum name.
  final int nameId;

  /// String table indices for each enum option in declaration order.
  final List<int> valueNameIds;
}

/// Single declared property inside a [ViewModelDefData].
@immutable
final class ViewModelPropertyData {
  /// Creates a ViewModel property definition.
  const ViewModelPropertyData({
    required this.nameId,
    required this.kind,
    this.refIndex = kNoResourceId,
  });

  /// String table index for the property name.
  final int nameId;

  /// Value kind.
  final ViewModelPropertyKind kind;

  /// Referenced enum index (for `enumVal`) or ViewModel index (for `viewModel`/`list`).
  final int refIndex;
}

/// ViewModel schema definition.
@immutable
final class ViewModelDefData {
  /// Creates a ViewModel definition.
  const ViewModelDefData({
    required this.nameId,
    required this.properties,
    this.defaultInstanceId = 0,
  });

  /// String table index for the ViewModel name.
  final int nameId;

  /// Ordered property declarations.
  final List<ViewModelPropertyData> properties;

  /// 0-based default instance index within this ViewModel's instances (`Rive prop 567`).
  final int defaultInstanceId;
}

/// Initial value for one property in a [ViewModelInstanceData].
@immutable
final class ViewModelInstanceValueData {
  /// Creates an instance property value.
  const ViewModelInstanceValueData({
    required this.propertyIndex,
    this.numberValue = 0.0,
    this.intValue = 0,
    this.stringValueId = kNoResourceId,
    this.listItemInstanceIndices = const <int>[],
  });

  /// Index into [ViewModelDefData.properties].
  final int propertyIndex;

  /// Numeric default value.
  final double numberValue;

  /// Integer/color/enum/bool/referenced-instance default value.
  final int intValue;

  /// String table index for string default values.
  final int stringValueId;

  /// Initial list item indices into `VectorAnimationData.viewModelInstances`
  /// for `ViewModelPropertyKind.list` properties (`Rive ViewModelInstanceListItem 427`).
  final List<int> listItemInstanceIndices;
}

/// Pre-authored ViewModel instance preset.
@immutable
final class ViewModelInstanceData {
  /// Creates a ViewModel instance preset.
  const ViewModelInstanceData({
    required this.nameId,
    required this.viewModelIndex,
    required this.values,
  });

  /// String table index for the instance name.
  final int nameId;

  /// Index into `VectorAnimationData.viewModels`.
  final int viewModelIndex;

  /// Initial property values.
  final List<ViewModelInstanceValueData> values;
}

/// Live data binding connecting a ViewModel property path to a scene target.
@immutable
final class DataBindData {
  /// Creates a data binding entry.
  const DataBindData({
    required this.compositionIndex,
    required this.targetKind,
    required this.targetId,
    required this.sourcePath,
    this.targetSubId = kNoResourceId,
    this.converterKind = DataBindConverterKind.none,
    this.converterParam = 0.0,
    this.converterChain = const <DataConverterStepData>[],
  });

  /// Owning composition index.
  final int compositionIndex;

  /// Target resource/property kind.
  final DataBindTargetKind targetKind;

  /// Target resource ID (node, paint, shader, geometry, or textConfig).
  final int targetId;

  /// Optional secondary target ID (e.g. text run index or layout parent width).
  final int targetSubId;

  /// Rive-style `[vmIndex, propIndex, ...]` path into the active ViewModel.
  final Uint16List sourcePath;

  /// Optional legacy single value converter.
  final DataBindConverterKind converterKind;

  /// Optional legacy converter numeric parameter.
  final double converterParam;

  /// Optional ordered converter pipeline (`DataConverterGroup` or rich converter
  /// parameters such as `RangeMapper`, `Operation`, `ToString`, `Interpolator`).
  /// When non-empty, supersedes [converterKind] / [converterParam].
  final List<DataConverterStepData> converterChain;
}

/// Dynamic artboard list host (`Rive ArtboardList`, `tk=559`).
@immutable
final class ArtboardListData {
  /// Creates an artboard list descriptor.
  const ArtboardListData({
    required this.compositionIndex,
    required this.hostNodeIndex,
    required this.itemCompositionIndex,
    required this.sourcePath,
    this.maxItems = 16,
  });

  /// Parent composition hosting the list.
  final int compositionIndex;

  /// Group node index in [compositionIndex] where list items render.
  final int hostNodeIndex;

  /// Composition index instantiated for each list item.
  final int itemCompositionIndex;

  /// ViewModel path yielding the dynamic item count (number or list).
  final Uint16List sourcePath;

  /// Upper clamp on instantiated items per list.
  final int maxItems;
}

/// ViewModel-backed state machine transition condition (`Rive tk=482`).
@immutable
final class VmTransitionConditionData {
  /// Creates a ViewModel transition condition.
  const VmTransitionConditionData({
    required this.stateMachineIndex,
    required this.layerIndex,
    required this.transitionIndex,
    required this.sourcePath,
    required this.kind,
    this.op = ConditionOp.equal,
    this.compareValue = 0.0,
    this.compareInt = 0,
    this.compareToListIndex = false,
    this.rhsSourcePath,
    this.compareStringId = kNoResourceId,
  });

  /// Index into `VectorAnimationData.stateMachines`.
  final int stateMachineIndex;

  /// Index into `stateMachines[stateMachineIndex].layers`.
  final int layerIndex;

  /// Index into `layers[layerIndex].transitions`.
  final int transitionIndex;

  /// ViewModel property path `[vmIdx, propIdx, ...]`.
  final Uint16List sourcePath;

  /// Condition evaluation kind.
  final VmConditionKind kind;

  /// Comparison operator.
  final ConditionOp op;

  /// Numeric RHS value.
  final double compareValue;

  /// Integer/enum/bool/color RHS value.
  final int compareInt;

  /// When true, compares against the runtime `ArtboardList` item index.
  final bool compareToListIndex;

  /// Optional RHS ViewModel property path for live `A op B` comparisons.
  final Uint16List? rhsSourcePath;

  /// Optional string table index for [VmConditionKind.stringCompare] literal RHS.
  final int compareStringId;
}

/// ViewModel mutation action triggered by pointer listener or animation event.
@immutable
final class VmListenerActionData {
  /// Creates a ViewModel action.
  const VmListenerActionData({
    required this.triggerKind,
    required this.op,
    required this.targetPath,
    this.stateMachineIndex = 0,
    this.targetNodeIndex = kNoResourceId,
    this.pointerEvent = PointerListenerEvent.pointerDown,
    this.animationIndex = kNoResourceId,
    this.eventFrame = 0.0,
    this.valuePath,
    this.stringValueId = kNoResourceId,
    this.numberValue = 0.0,
    this.intValue = 0,
  });

  /// Whether fired by pointer interaction or animation event keyframe.
  final VmActionTriggerKind triggerKind;

  /// Operation to perform on [targetPath].
  final VmActionOp op;

  /// Destination ViewModel property path.
  final Uint16List targetPath;

  /// Owning state machine index (when `triggerKind == pointer`).
  final int stateMachineIndex;

  /// Target hit-test node index (when `triggerKind == pointer`).
  final int targetNodeIndex;

  /// Pointer event kind (when `triggerKind == pointer`).
  final PointerListenerEvent pointerEvent;

  /// Owning animation clip index (when `triggerKind == animationEvent`).
  final int animationIndex;

  /// Frame timestamp at which the animation event fires.
  final double eventFrame;

  /// Optional source path for `addNumberFromPath`.
  final Uint16List? valuePath;

  /// Optional string table index for `setString`.
  final int stringValueId;

  /// Optional numeric literal for `setNumber`.
  final double numberValue;

  /// Optional integer/enum/bool literal.
  final int intValue;
}

/// Initial state machine input override on a [NestedStateMachineData].
@immutable
final class NestedInputInitData {
  /// Creates a nested input initializer.
  const NestedInputInitData({
    required this.inputIndex,
    this.numberValue = 0.0,
    this.boolValue = false,
  });

  /// Input index on the child state machine.
  final int inputIndex;

  /// Numeric initial value.
  final double numberValue;

  /// Boolean initial value.
  final bool boolValue;
}

/// Live nested state machine attached to a `NodeKind.precomp` node.
@immutable
final class NestedStateMachineData {
  /// Creates a live nested state machine binding.
  const NestedStateMachineData({
    required this.compositionIndex,
    required this.precompNodeIndex,
    required this.targetStateMachineIndex,
    this.boundVmPath,
    this.initialInputs = const <NestedInputInitData>[],
    this.speed = 1.0,
  });

  /// Parent composition containing [precompNodeIndex].
  final int compositionIndex;

  /// `NodeKind.precomp` node index in [compositionIndex].
  final int precompNodeIndex;

  /// Target state machine index in `VectorAnimationData.stateMachines`.
  final int targetStateMachineIndex;

  /// Optional ViewModel property path binding parent VM -> nested artboard VM.
  final Uint16List? boundVmPath;

  /// Optional initial nested input values (`NestedNumber`/`NestedBool`).
  final List<NestedInputInitData> initialInputs;

  /// Playback speed multiplier from Rive `NestedArtboard.speed` (`prop 907`).
  final double speed;
}

/// Live runtime FollowPathConstraint binding (`Rive FollowPathConstraint`, `tk=165`).
@immutable
final class FollowPathConstraintData {
  /// Creates a live runtime follow-path constraint descriptor.
  const FollowPathConstraintData({
    required this.compositionIndex,
    required this.ownerNodeIndex,
    required this.pathGeometryId,
    required this.pathShapeNodeIndex,
    this.defaultDistance = 0.0,
    this.strength = 1.0,
    this.orient = true,
    this.offset = false,
  });

  /// Owning composition index in `VectorAnimationData.compositions`.
  final int compositionIndex;

  /// Constrained owner node index in `compositions[compositionIndex].nodes`.
  final int ownerNodeIndex;

  /// Target path geometry index in `VectorAnimationData.geometries`.
  final int pathGeometryId;

  /// Shape node index in `compositions[compositionIndex].nodes` whose local
  /// space holds the deformed path geometry coordinates.
  final int pathShapeNodeIndex;

  /// Rest-pose normalized distance in `[0.0, 1.0]` used when no active track
  /// keys `AnimatedProperty.motionPathProgress` on [ownerNodeIndex].
  final double defaultDistance;

  /// Blend strength in `[0.0, 1.0]`.
  final double strength;

  /// Whether to orient the owner node's rotation along the path tangent.
  final bool orient;

  /// Whether to add the owner node's base local translation as an offset.
  final bool offset;
}

/// Kind of live runtime constraint solved per frame at runtime.
enum LiveConstraintKind {
  /// 1-bone aim or 2-bone analytic IK constraint (`Rive IKConstraint`, `tk=81`).
  ik,

  /// Distance limit/min/exact constraint (`Rive DistanceConstraint`, `tk=82`).
  distance,

  /// Live handle-node to Joystick `(x, y)` input driver (`Rive Joystick.handleSourceId`, `prop 313`).
  joystickHandle,

  /// Live rotation constraint (`Rive RotationConstraint`, `tk=89`).
  rotation,

  /// Live translation constraint (`Rive TranslationConstraint`, `tk=87`).
  translation,

  /// Live inverse-local matrix constraint for clip-matte space compensation
  /// nodes whose target ancestor is mutated live at runtime (`FollowPath` /
  /// `LiveConstraint`).
  inverseLocal,

  /// Live scale constraint (`Rive ScaleConstraint`, `tk=88`).
  scale,

  /// Live full TRS transform constraint (`Rive TransformConstraint`, `tk=83`).
  transform,
}

/// Live runtime IK, Distance, Transform, Scale, Rotation, Translation, or
/// JoystickHandle constraint descriptor.
@immutable
final class LiveConstraintData {
  /// Creates a live runtime constraint descriptor.
  const LiveConstraintData({
    required this.kind,
    required this.compositionIndex,
    required this.ownerNodeIndex,
    required this.targetNodeIndex,
    this.secondaryNodeIndex = kNoResourceId,
    this.flags = 0,
    this.param0 = 0.0,
    this.param1 = 0.0,
    this.param2 = 0.0,
    this.param3 = 0.0,
    this.clampFlags = 0,
    this.minX = 0.0,
    this.maxX = 0.0,
    this.minY = 0.0,
    this.maxY = 0.0,
  });

  /// Constraint kind.
  final LiveConstraintKind kind;

  /// Owning composition index.
  final int compositionIndex;

  /// Primary node index: tip bone (IK), constrained node (Distance/Transform/
  /// Translation/Rotation/Scale), or handle node (JoystickHandle).
  final int ownerNodeIndex;

  /// Target node index (constraints), or packed `(xInputIdx << 8) | yInputIdx`
  /// (`0xFF` = unused) for JoystickHandle.
  final int targetNodeIndex;

  /// Optional parent bone node index (2+ bone IK), or `stateMachineIndex`
  /// (JoystickHandle).
  final int secondaryNodeIndex;

  /// Bit flags:
  /// - IK: bit 0 `invertDirection`
  /// - Distance: bits 0..1 `mode` (`0..2`), bit 3 `destLocal`, bit 4 `srcLocal`
  /// - JoystickHandle: bit 0 `invertX`, bit 1 `invertY`
  /// - Translation/Scale: bit 0 `offset`, bit 1 `destLocal`, bit 3 `srcLocal`,
  ///   bit 4 `skipCopyX`, bit 5 `skipCopyY`
  /// - Rotation: bit 0 `offset`, bit 1 `destLocal`, bit 3 `srcLocal`,
  ///   bit 4 `skipCopy`
  /// - Transform: bit 1 `destLocal`, bit 3 `srcLocal`
  final int flags;

  /// Parameter 0: IK/Translation/Rotation/Scale/Transform `strength`,
  /// Distance `distance`, JoystickHandle `centerX`.
  final double param0;

  /// Parameter 1: IK `parentBoneCount` (`>= 2` for multi-bone chains),
  /// Distance `strength`, Translation/Scale `copyX`, Rotation `copyFactor`,
  /// Transform `originX`, JoystickHandle `centerY`.
  final double param1;

  /// Parameter 2: Translation/Scale `copyY`, Transform `originY`,
  /// JoystickHandle `halfWidth`.
  final double param2;

  /// Parameter 3: JoystickHandle `halfHeight`.
  final double param3;

  /// Optional min/max clamp bitmask (omitted on the wire when `0`):
  /// bit 0 `hasMinX`, bit 1 `hasMaxX`, bit 2 `hasMinY`, bit 3 `hasMaxY`,
  /// bit 4 `minMaxLocal`.
  final int clampFlags;

  /// Minimum X (or rotation) clamp bound when `(clampFlags & 1) != 0`.
  final double minX;

  /// Maximum X (or rotation) clamp bound when `(clampFlags & 2) != 0`.
  final double maxX;

  /// Minimum Y clamp bound when `(clampFlags & 4) != 0`.
  final double minY;

  /// Maximum Y clamp bound when `(clampFlags & 8) != 0`.
  final double maxY;
}

/// Live runtime Flexbox layout node for multi-layer or dynamic wrapping
/// Rive `LayoutComponent` subtrees.
///
/// Entries are ordered topologically (parent before child) and in exact
/// authored flex sibling order (matching Rive's Yoga child order, not
/// reverse paint order).
@immutable
final class LiveFlexNodeData {
  /// Creates a live runtime Flexbox layout node descriptor.
  const LiveFlexNodeData({
    required this.compositionIndex,
    required this.nodeIndex,
    this.parentFlexIndex = -1,
    this.rectGeometryIndex = kNoResourceId,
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
  final int compositionIndex;

  /// Target scene-graph node index in [compositionIndex].
  final int nodeIndex;

  /// Parent index in `VectorAnimationData.liveFlexNodes`, or `-1` for a root
  /// flex container whose box dimensions are fixed/animated directly.
  final int parentFlexIndex;

  /// Optional `GeometryKind.rect` index (background and/or clip mask rect)
  /// resized to match this node's solved `(w, h)`, or [kNoResourceId].
  final int rectGeometryIndex;

  /// Flex direction: `0=column`, `1=columnReverse`, `2=row`, `3=rowReverse`.
  final int direction;

  /// Flex wrap: `0=noWrap`, `1=wrap`, `2=wrapReverse`.
  final int wrap;

  /// Horizontal alignment: `0=start`, `1=center`, `2=end`.
  final int hAlign;

  /// Vertical alignment: `0=start`, `1=center`, `2=end`.
  final int vAlign;

  /// Justify distribution mode: `0=normal`, `1=spaceBetween`, `2=spaceAround`,
  /// `3=spaceEvenly`.
  final int justifyMode;

  /// Width scale type: `0=fixed`, `1=fill`, `2=hug`.
  final int widthScaleType;

  /// Height scale type: `0=fixed`, `1=fill`, `2=hug`.
  final int heightScaleType;

  /// Width unit: `1=points`, `2=percent`.
  final int widthUnit;

  /// Height unit: `1=points`, `2=percent`.
  final int heightUnit;

  /// Cross-axis self alignment override: `0=auto`, `1=start`, `2=center`,
  /// `3=end`, `4=stretch`.
  final int alignSelf;

  /// Whether this child uses `positionType == absolute` (excluded from flex flow).
  final bool isAbsolute;

  /// Whether this node clips children to its resolved box (`clipToBounds`).
  final bool clipToBounds;

  /// Fixed width (or measured visible intrinsic width for leaf flex nodes).
  final double baseWidth;

  /// Fixed height (or measured visible intrinsic height for leaf flex nodes).
  final double baseHeight;

  /// Optional positive maximum width clamp (`0` = unclamped).
  final double maxWidth;

  /// Optional positive maximum height clamp (`0` = unclamped).
  final double maxHeight;

  /// Left padding in pixels.
  final double padLeft;

  /// Right padding in pixels.
  final double padRight;

  /// Top padding in pixels.
  final double padTop;

  /// Bottom padding in pixels.
  final double padBottom;

  /// Left margin in pixels.
  final double marginLeft;

  /// Right margin in pixels.
  final double marginRight;

  /// Top margin in pixels.
  final double marginTop;

  /// Bottom margin in pixels.
  final double marginBottom;

  /// Horizontal gap between items/columns in pixels.
  final double gapH;

  /// Vertical gap between items/rows in pixels.
  final double gapV;

  /// Flex grow factor.
  final double flexGrow;

  /// Flex shrink factor.
  final double flexShrink;

  /// Optional child `NodeKind.text` index in [compositionIndex] whose live
  /// runtime dimensions drive this leaf container's `hug` sizing, or `-1`.
  final int textNodeIndex;

  /// Packed 2-bit Yoga edge units for `isAbsolute` positioning:
  /// `(uL & 3) | ((uR & 3) << 2) | ((uT & 3) << 4) | ((uB & 3) << 6)`
  /// where `0=undefined`, `1=points`, `2=percent`, `3=auto`.
  final int posEdgeUnits;

  /// Absolute left inset (points or percent per [posEdgeUnits]).
  final double posLeft;

  /// Absolute right inset (points or percent per [posEdgeUnits]).
  final double posRight;

  /// Absolute top inset (points or percent per [posEdgeUnits]).
  final double posTop;

  /// Absolute bottom inset (points or percent per [posEdgeUnits]).
  final double posBottom;
}
