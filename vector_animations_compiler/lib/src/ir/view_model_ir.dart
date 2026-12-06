// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Mutable IR structures for ViewModels, Data Bindings, ArtboardLists, and
/// Live Nested State Machines.
library;

import 'package:vector_animations_codec/vector_animations_codec.dart';

/// Mutable IR ViewModel enum definition.
final class IrViewModelEnum {
  /// Creates an IR ViewModel enum.
  IrViewModelEnum({required this.name, List<String>? values})
      : values = values ?? <String>[];

  /// Enum name.
  String name;

  /// Ordered option names.
  final List<String> values;
}

/// Mutable IR ViewModel property declaration.
final class IrViewModelProperty {
  /// Creates an IR ViewModel property.
  IrViewModelProperty({
    required this.name,
    required this.kind,
    this.refIndex = kNoResourceId,
  });

  /// Property name.
  String name;

  /// Value kind.
  ViewModelPropertyKind kind;

  /// Referenced enum or ViewModel index.
  int refIndex;
}

/// Mutable IR ViewModel schema definition.
final class IrViewModelDef {
  /// Creates an IR ViewModel definition.
  IrViewModelDef({
    required this.name,
    List<IrViewModelProperty>? properties,
    this.defaultInstanceId = 0,
  }) : properties = properties ?? <IrViewModelProperty>[];

  /// ViewModel name.
  String name;

  /// Ordered property declarations.
  final List<IrViewModelProperty> properties;

  /// 0-based default instance index within this ViewModel's instances (`Rive prop 567`).
  int defaultInstanceId;
}

/// Mutable IR ViewModel instance property value.
final class IrViewModelInstanceValue {
  /// Creates an IR ViewModel instance value.
  IrViewModelInstanceValue({
    required this.propertyIndex,
    this.numberValue = 0.0,
    this.intValue = 0,
    this.stringValue,
    List<int>? listItemInstanceIndices,
  }) : listItemInstanceIndices = listItemInstanceIndices ?? <int>[];

  /// Index into parent ViewModel's properties.
  int propertyIndex;

  /// Numeric value.
  double numberValue;

  /// Integer/color/enum/bool/instanceRef value.
  int intValue;

  /// Optional string value.
  String? stringValue;

  /// Initial list item indices into `IrDocument.viewModelInstances` (`Rive tk=427`).
  final List<int> listItemInstanceIndices;
}

/// Mutable IR ViewModel instance preset.
final class IrViewModelInstance {
  /// Creates an IR ViewModel instance preset.
  IrViewModelInstance({
    required this.name,
    required this.viewModelIndex,
    List<IrViewModelInstanceValue>? values,
  }) : values = values ?? <IrViewModelInstanceValue>[];

  /// Instance name.
  String name;

  /// Owning ViewModel index.
  int viewModelIndex;

  /// Initial property values.
  final List<IrViewModelInstanceValue> values;
}

/// Mutable IR live data binding.
final class IrDataBind {
  /// Creates an IR data binding.
  IrDataBind({
    required this.compositionIndex,
    required this.targetKind,
    required this.targetId,
    required this.sourcePath,
    this.targetSubId = kNoResourceId,
    this.converterKind = DataBindConverterKind.none,
    this.converterParam = 0.0,
    List<DataConverterStepData>? converterChain,
  }) : converterChain = converterChain ?? <DataConverterStepData>[];

  /// Owning composition index.
  int compositionIndex;

  /// Target resource/property kind.
  DataBindTargetKind targetKind;

  /// Target resource ID.
  int targetId;

  /// Secondary target ID.
  int targetSubId;

  /// ViewModel path `[vmIdx, propIdx, ...]`.
  List<int> sourcePath;

  /// Converter kind.
  DataBindConverterKind converterKind;

  /// Converter numeric parameter.
  double converterParam;

  /// Optional ordered converter chain (`DataConverterGroup` / rich converters).
  List<DataConverterStepData> converterChain;
}

/// Mutable IR dynamic artboard list.
final class IrArtboardList {
  /// Creates an IR artboard list.
  IrArtboardList({
    required this.compositionIndex,
    required this.hostNodeId,
    required this.itemCompositionIndex,
    required this.sourcePath,
    this.maxItems = 16,
  });

  /// Owning composition index.
  int compositionIndex;

  /// Host group node ID in [compositionIndex].
  int hostNodeId;

  /// Instantiated item composition index.
  int itemCompositionIndex;

  /// Source ViewModel count/list path.
  List<int> sourcePath;

  /// Upper item clamp.
  int maxItems;
}

/// Mutable IR ViewModel state machine transition condition.
final class IrVmTransitionCondition {
  /// Creates an IR ViewModel transition condition.
  IrVmTransitionCondition({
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
    this.compareString,
  });

  /// State machine index.
  int stateMachineIndex;

  /// Layer index.
  int layerIndex;

  /// Transition index.
  int transitionIndex;

  /// Source ViewModel path.
  List<int> sourcePath;

  /// Evaluation kind.
  VmConditionKind kind;

  /// Comparison operator.
  ConditionOp op;

  /// Numeric RHS value.
  double compareValue;

  /// Integer/enum/bool/color RHS value.
  int compareInt;

  /// Whether RHS is the dynamic `ArtboardList` item index.
  bool compareToListIndex;

  /// Optional RHS ViewModel path for live `A op B` comparisons.
  List<int>? rhsSourcePath;

  /// Optional string literal RHS for [VmConditionKind.stringCompare].
  String? compareString;
}

/// Mutable IR ViewModel mutation action.
final class IrVmListenerAction {
  /// Creates an IR ViewModel action.
  IrVmListenerAction({
    required this.triggerKind,
    required this.op,
    required this.targetPath,
    this.stateMachineIndex = 0,
    this.targetNodeId = kNoResourceId,
    this.pointerEvent = PointerListenerEvent.pointerDown,
    this.animationIndex = kNoResourceId,
    this.eventFrame = 0.0,
    this.eventName,
    this.valuePath,
    this.stringValue,
    this.numberValue = 0.0,
    this.intValue = 0,
  });

  /// Trigger source kind.
  VmActionTriggerKind triggerKind;

  /// Operation.
  VmActionOp op;

  /// Target ViewModel property path.
  List<int> targetPath;

  /// State machine index (for pointer trigger).
  int stateMachineIndex;

  /// Target node ID (for pointer trigger).
  int targetNodeId;

  /// Pointer event (for pointer trigger).
  PointerListenerEvent pointerEvent;

  /// Animation clip index (for animationEvent trigger).
  int animationIndex;

  /// Event frame (for animationEvent trigger) or nested SM index hint (for nestedEvent).
  double eventFrame;

  /// Optional Rive event name (for `VmActionTriggerKind.nestedEvent`).
  String? eventName;

  /// Optional source value path.
  List<int>? valuePath;

  /// Optional string literal.
  String? stringValue;

  /// Optional numeric literal.
  double numberValue;

  /// Optional integer/enum/bool literal.
  int intValue;
}

/// Mutable IR live nested state machine binding.
final class IrNestedStateMachine {
  /// Creates an IR nested state machine binding.
  IrNestedStateMachine({
    required this.compositionIndex,
    required this.precompNodeId,
    required this.targetStateMachineIndex,
    this.boundVmPath,
    List<NestedInputInitData>? initialInputs,
    this.speed = 1.0,
  }) : initialInputs = initialInputs ?? <NestedInputInitData>[];

  /// Parent composition index.
  int compositionIndex;

  /// Precomp node ID in [compositionIndex].
  int precompNodeId;

  /// Target state machine index.
  int targetStateMachineIndex;

  /// Optional bound ViewModel path.
  List<int>? boundVmPath;

  /// Optional initial nested input values.
  final List<NestedInputInitData> initialInputs;

  /// Playback speed multiplier (`NestedArtboard.speed`, `prop 907`).
  double speed;
}

/// Mutable IR live runtime FollowPathConstraint binding.
final class IrFollowPath {
  /// Creates an IR follow-path constraint.
  IrFollowPath({
    required this.compositionIndex,
    required this.ownerNodeId,
    required this.pathGeometryId,
    required this.pathShapeNodeId,
    this.defaultDistance = 0.0,
    this.strength = 1.0,
    this.orient = true,
    this.offset = false,
  });

  /// Owning composition index.
  int compositionIndex;

  /// Constrained owner node ID in [compositionIndex].
  int ownerNodeId;

  /// Target path geometry ID in `IrDocument.geometries`.
  int pathGeometryId;

  /// Shape node ID in [compositionIndex] whose local space holds the path.
  int pathShapeNodeId;

  /// Rest-pose normalized distance in `[0.0, 1.0]`.
  double defaultDistance;

  /// Blend strength in `[0.0, 1.0]`.
  double strength;

  /// Whether to orient along the path tangent.
  bool orient;

  /// Whether to add the owner's base local translation as an offset.
  bool offset;
}

/// Mutable IR descriptor for a live runtime IK, Distance, or JoystickHandle constraint.
final class IrLiveConstraint {
  /// Creates an IR live constraint.
  IrLiveConstraint({
    required this.kind,
    required this.compositionIndex,
    required this.ownerNodeId,
    required this.targetNodeId,
    this.secondaryNodeId = kNoResourceId,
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
  LiveConstraintKind kind;

  /// Owning composition index.
  int compositionIndex;

  /// Primary node ID.
  int ownerNodeId;

  /// Target node ID (or packed joystick input indices).
  int targetNodeId;

  /// Secondary node ID (parent bone for 2-bone IK) or SM index (JoystickHandle).
  int secondaryNodeId;

  /// Mode / invert flags.
  int flags;

  /// Float parameter 0.
  double param0;

  /// Float parameter 1.
  double param1;

  /// Float parameter 2.
  double param2;

  /// Float parameter 3.
  double param3;

  /// Optional min/max clamp bitmask (`1=minX, 2=maxX, 4=minY, 8=maxY, 16=minMaxLocal`).
  int clampFlags;

  /// Minimum X (or rotation) clamp bound.
  double minX;

  /// Maximum X (or rotation) clamp bound.
  double maxX;

  /// Minimum Y clamp bound.
  double minY;

  /// Maximum Y clamp bound.
  double maxY;
}
