// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

VectorAnimationData _buildRichVmAnimation() {
  const List<String> strings = <String>[
    'Main', // 0
    'ItemCard', // 1
    'MainVM', // 2
    'ItemVM', // 3
    'StateEnum', // 4
    'Idle', // 5
    'Active', // 6
    'Done', // 7
    'score', // 8 (num)
    'target', // 9 (num)
    'label', // 10 (str)
    'otherLabel', // 11 (str)
    'enabled', // 12 (bool)
    'tint', // 13 (color)
    'otherTint', // 14 (color)
    'mode', // 15 (enum)
    'pulse', // 16 (trigger)
    'items', // 17 (list<ItemVM>)
    'PresetA', // 18
    'PresetB', // 19
    'CardTitle', // 20 (ItemVM prop 0: str)
    'CardAccent', // 21 (ItemVM prop 1: color)
    'Item1', // 22
    'Item2', // 23
    'Hello', // 24
    'World', // 25
    'Alpha', // 26
    'Beta', // 27
    'ChildComp', // 28
    'ChildVM', // 29
    'secret', // 30
    'ChildPreset', // 31
    'ChildSM', // 32
    'flagIn', // 33
    'numIn', // 34
    'trigIn', // 35
  ];

  final ViewModelDefData mainVm = const ViewModelDefData(
    nameId: 2,
    defaultInstanceId: 1, // PresetB is default!
    properties: <ViewModelPropertyData>[
      ViewModelPropertyData(
          nameId: 8, kind: ViewModelPropertyKind.number), // 0: score
      ViewModelPropertyData(
          nameId: 9, kind: ViewModelPropertyKind.number), // 1: target
      ViewModelPropertyData(
          nameId: 10, kind: ViewModelPropertyKind.string), // 2: label
      ViewModelPropertyData(
          nameId: 11, kind: ViewModelPropertyKind.string), // 3: otherLabel
      ViewModelPropertyData(
          nameId: 12, kind: ViewModelPropertyKind.boolean), // 4: enabled
      ViewModelPropertyData(
          nameId: 13, kind: ViewModelPropertyKind.color), // 5: tint
      ViewModelPropertyData(
          nameId: 14, kind: ViewModelPropertyKind.color), // 6: otherTint
      ViewModelPropertyData(
          nameId: 15,
          kind: ViewModelPropertyKind.enumVal,
          refIndex: 0), // 7: mode
      ViewModelPropertyData(
          nameId: 16, kind: ViewModelPropertyKind.trigger), // 8: pulse
      ViewModelPropertyData(
          nameId: 17,
          kind: ViewModelPropertyKind.list,
          refIndex: 1), // 9: items
    ],
  );

  final ViewModelDefData itemVm = const ViewModelDefData(
    nameId: 3,
    properties: <ViewModelPropertyData>[
      ViewModelPropertyData(
          nameId: 20, kind: ViewModelPropertyKind.string), // 0: CardTitle
      ViewModelPropertyData(
          nameId: 21, kind: ViewModelPropertyKind.color), // 1: CardAccent
    ],
  );

  final ViewModelDefData childVm = const ViewModelDefData(
    nameId: 29,
    properties: <ViewModelPropertyData>[
      ViewModelPropertyData(
          nameId: 30, kind: ViewModelPropertyKind.number), // 0: secret
    ],
  );

  return VectorAnimationData(
    width: 200,
    height: 200,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    flags: 0,
    images: const <ImageAssetData>[],
    strings: strings,
    geometries: <GeometryData>[
      GeometryData(
        kind: GeometryKind.staticPath,
        verbs: Uint8List.fromList(<int>[PathVerb.moveTo, PathVerb.lineTo]),
        coordinates: Float32List.fromList(<double>[0.0, 0.0, 100.0, 0.0]),
      ),
    ],
    shaders: <ShaderData>[
      ShaderData(
        kind: ShaderKind.linearGradient,
        startX: 0,
        startY: 0,
        endX: 100,
        endY: 100,
        colors: Uint32List.fromList(<int>[0xFFFF0000, 0xFF0000FF]),
        stops: Float32List.fromList(<double>[0.0, 1.0]),
      ),
    ],
    paints: <PaintData>[
      const PaintData(
        style: CodecPaintStyle.stroke,
        color: 0xFFFFFFFF,
        opacity: 1.0,
        strokeWidth: 2.0,
      ),
      const PaintData(
        style: CodecPaintStyle.fill,
        color: 0xFF112233,
      ),
    ],
    effects: <EffectData>[
      EffectData(
        kind: EffectKind.trimPath,
        params: Float32List.fromList(<double>[0.0, 1.0, 0.0]),
        intParams: Uint32List.fromList(<int>[0]),
      ),
    ],
    textConfigs: const <TextConfigData>[
      TextConfigData(
        textId: 24,
        fontSize: 16.0,
        fillPaintId: 1,
      ),
      TextConfigData(
        textId: 26,
        fontSize: 16.0,
        fillPaintId: 1,
      ),
    ],
    compositions: <CompositionData>[
      // Comp 0: Main
      const CompositionData(
        nameId: 0,
        width: 200,
        height: 200,
        nodes: <NodeData>[
          NodeData(id: 0, kind: NodeKind.group, parentIndex: -1), // 0: root
          NodeData(
              id: 1,
              kind: NodeKind.shape,
              parentIndex: 0), // 1: drawable/followPath owner
          NodeData(id: 2, kind: NodeKind.solo, parentIndex: 0), // 2: solo
          NodeData(id: 3, kind: NodeKind.group, parentIndex: 0), // 3: list host
          NodeData(
              id: 4,
              kind: NodeKind.precomp,
              parentIndex: 0,
              precompIndex: 2), // 4: nested precomp
        ],
      ),
      // Comp 1: ItemCard (ArtboardList item, no SM needed!)
      const CompositionData(
        nameId: 1,
        width: 100,
        height: 40,
        nodes: <NodeData>[
          NodeData(id: 0, kind: NodeKind.group, parentIndex: -1),
          NodeData(id: 1, kind: NodeKind.text, parentIndex: 0, textConfigId: 1),
        ],
      ),
      // Comp 2: ChildComp (with nested SM)
      const CompositionData(
        nameId: 28,
        width: 50,
        height: 50,
        nodes: <NodeData>[
          NodeData(id: 0, kind: NodeKind.group, parentIndex: -1),
        ],
      ),
    ],
    animations: const <AnimationClipData>[
      AnimationClipData(
        nameId: 0,
        compositionIndex: 0,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        tracks: <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[
      StateMachineData(
        nameId: 32,
        compositionIndex: 2,
        inputs: <StateMachineInputData>[
          StateMachineInputData(
              nameId: 33, kind: StateMachineInputKind.boolean),
          StateMachineInputData(nameId: 34, kind: StateMachineInputKind.number),
          StateMachineInputData(
              nameId: 35, kind: StateMachineInputKind.trigger),
        ],
        layers: <StateMachineLayerData>[],
        listeners: <StateMachineListenerData>[],
      ),
    ],
    viewModelEnums: const <ViewModelEnumData>[
      ViewModelEnumData(nameId: 4, valueNameIds: <int>[5, 6, 7]),
    ],
    viewModels: <ViewModelDefData>[mainVm, itemVm, childVm],
    viewModelInstances: const <ViewModelInstanceData>[
      // Global 0: MainVM PresetA
      ViewModelInstanceData(
        nameId: 18,
        viewModelIndex: 0,
        values: <ViewModelInstanceValueData>[
          ViewModelInstanceValueData(propertyIndex: 0, numberValue: 10.0),
          ViewModelInstanceValueData(propertyIndex: 1, numberValue: 20.0),
          ViewModelInstanceValueData(propertyIndex: 2, stringValueId: 24),
        ],
      ),
      // Global 1: MainVM PresetB (defaultInstanceId == 1!)
      ViewModelInstanceData(
        nameId: 19,
        viewModelIndex: 0,
        values: <ViewModelInstanceValueData>[
          ViewModelInstanceValueData(propertyIndex: 0, numberValue: 50.0),
          ViewModelInstanceValueData(propertyIndex: 1, numberValue: 50.0),
          ViewModelInstanceValueData(propertyIndex: 2, stringValueId: 25),
          ViewModelInstanceValueData(propertyIndex: 3, stringValueId: 25),
          ViewModelInstanceValueData(propertyIndex: 4, intValue: 1),
          ViewModelInstanceValueData(propertyIndex: 5, intValue: 0xFFFF0000),
          ViewModelInstanceValueData(propertyIndex: 6, intValue: 0xFF00FF00),
          ViewModelInstanceValueData(propertyIndex: 7, intValue: 1),
          ViewModelInstanceValueData(
            propertyIndex: 9,
            listItemInstanceIndices: <int>[2, 3],
          ),
        ],
      ),
      // Global 2: ItemVM Item1
      ViewModelInstanceData(
        nameId: 22,
        viewModelIndex: 1,
        values: <ViewModelInstanceValueData>[
          ViewModelInstanceValueData(propertyIndex: 0, stringValueId: 26),
          ViewModelInstanceValueData(propertyIndex: 1, intValue: 0xFFAA0000),
        ],
      ),
      // Global 3: ItemVM Item2
      ViewModelInstanceData(
        nameId: 23,
        viewModelIndex: 1,
        values: <ViewModelInstanceValueData>[
          ViewModelInstanceValueData(propertyIndex: 0, stringValueId: 27),
          ViewModelInstanceValueData(propertyIndex: 1, intValue: 0xFF0000AA),
        ],
      ),
      // Global 4: ChildVM ChildPreset
      ViewModelInstanceData(
        nameId: 31,
        viewModelIndex: 2,
        values: <ViewModelInstanceValueData>[
          ViewModelInstanceValueData(propertyIndex: 0, numberValue: 99.0),
        ],
      ),
    ],
    compositionViewModelIds: const <int>[0, 1, 2],
    artboardLists: <ArtboardListData>[
      ArtboardListData(
        compositionIndex: 0,
        hostNodeIndex: 3,
        itemCompositionIndex: 1,
        sourcePath: Uint16List.fromList(<int>[0, 9]),
      ),
    ],
    nestedStateMachines: const <NestedStateMachineData>[
      NestedStateMachineData(
        compositionIndex: 0,
        precompNodeIndex: 4,
        targetStateMachineIndex: 0,
      ),
    ],
    followPaths: const <FollowPathConstraintData>[
      FollowPathConstraintData(
        compositionIndex: 0,
        ownerNodeIndex: 1,
        pathGeometryId: 0,
        pathShapeNodeIndex: 1,
        defaultDistance: 0.0,
      ),
    ],
    liveConstraints: const <LiveConstraintData>[
      LiveConstraintData(
        kind: LiveConstraintKind.translation,
        compositionIndex: 0,
        ownerNodeIndex: 1,
        targetNodeIndex: 0,
        param0: 1.0,
      ),
    ],
    dataBindings: <DataBindData>[
      // ItemCard (comp 1) binds its TextConfig 1 run 0 to ItemVM.CardTitle [1, 0]
      DataBindData(
        compositionIndex: 1,
        targetKind: DataBindTargetKind.textRun,
        targetId: 1,
        targetSubId: 0,
        sourcePath: Uint16List.fromList(<int>[1, 0]),
      ),
    ],
  );
}

void main() {
  group(
      'T6.3 — Data Converters (RangeMapper, Operation, ToString, Interpolator, Group)',
      () {
    test(
        'DataConverterRangeMapper handles minIn/maxIn/minOut/maxOut, clamp, modulo, reverse, and zero-span',
        () {
      // Basic linear remap [10..20] -> [100..200]
      const DataConverterStepData basic = DataConverterStepData(
        kind: DataConverterStepKind.rangeMapper,
        flags: 0,
        p0: 10.0,
        p1: 20.0,
        p2: 100.0,
        p3: 200.0,
      );
      expect(ViewModelRuntime.applyRangeMapperStep(15.0, basic),
          closeTo(150.0, 1e-5));
      expect(ViewModelRuntime.applyRangeMapperStep(25.0, basic),
          closeTo(250.0, 1e-5));

      // Clamped remap (bit 0 = 1)
      const DataConverterStepData clamped = DataConverterStepData(
        kind: DataConverterStepKind.rangeMapper,
        flags: 1,
        p0: 10.0,
        p1: 20.0,
        p2: 100.0,
        p3: 200.0,
      );
      expect(ViewModelRuntime.applyRangeMapperStep(25.0, clamped),
          closeTo(200.0, 1e-5));
      expect(ViewModelRuntime.applyRangeMapperStep(0.0, clamped),
          closeTo(100.0, 1e-5));

      // Reversed + clamped (bit 0 | bit 1 = 3)
      const DataConverterStepData reversed = DataConverterStepData(
        kind: DataConverterStepKind.rangeMapper,
        flags: 3,
        p0: 0.0,
        p1: 10.0,
        p2: 0.0,
        p3: 100.0,
      );
      expect(ViewModelRuntime.applyRangeMapperStep(2.0, reversed),
          closeTo(80.0, 1e-5));
      expect(ViewModelRuntime.applyRangeMapperStep(10.0, reversed),
          closeTo(0.0, 1e-5));

      // Modulo wrapping (bit 2 = 4)
      const DataConverterStepData modulo = DataConverterStepData(
        kind: DataConverterStepKind.rangeMapper,
        flags: 4,
        p0: 0.0,
        p1: 10.0,
        p2: 0.0,
        p3: 360.0,
      );
      expect(ViewModelRuntime.applyRangeMapperStep(12.5, modulo),
          closeTo(90.0, 1e-4));
      expect(ViewModelRuntime.applyRangeMapperStep(-2.5, modulo),
          closeTo(270.0, 1e-4));

      // Zero-span input guard (minIn == maxIn)
      const DataConverterStepData zeroSpan = DataConverterStepData(
        kind: DataConverterStepKind.rangeMapper,
        p0: 5.0,
        p1: 5.0,
        p2: 42.0,
        p3: 100.0,
      );
      expect(ViewModelRuntime.applyRangeMapperStep(5.0, zeroSpan),
          closeTo(42.0, 1e-5));
    });

    test(
        'DataConverterOperation executes all 8 ops with divide-by-0 and mod-by-0 guards',
        () {
      DataConverterStepData opStep(DataConverterOp op, double p0) =>
          DataConverterStepData(
            kind: DataConverterStepKind.operation,
            flags: op.index,
            p0: p0,
          );

      expect(
          ViewModelRuntime.applyOperationStep(
              10.0, opStep(DataConverterOp.add, 5.0)),
          closeTo(15.0, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              10.0, opStep(DataConverterOp.sub, 3.0)),
          closeTo(7.0, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              4.0, opStep(DataConverterOp.mul, 2.5)),
          closeTo(10.0, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              15.0, opStep(DataConverterOp.div, 3.0)),
          closeTo(5.0, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              15.0, opStep(DataConverterOp.div, 0.0)),
          closeTo(0.0, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              10.5, opStep(DataConverterOp.mod, 4.0)),
          closeTo(2.5, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              10.5, opStep(DataConverterOp.mod, 0.0)),
          closeTo(0.0, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              3.6, opStep(DataConverterOp.round, 0.0)),
          closeTo(4.0, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              3.6, opStep(DataConverterOp.floor, 0.0)),
          closeTo(3.0, 1e-5));
      expect(
          ViewModelRuntime.applyOperationStep(
              3.1, opStep(DataConverterOp.ceil, 0.0)),
          closeTo(4.0, 1e-5));
    });

    test(
        'DataConverterToString supports decimals, rounding modes, stripTrailingZeros, and hex',
        () {
      // 2 decimals, round
      expect(
        ViewModelRuntime.applyToStringStep(
          3.146,
          const DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 2,
          ),
        ),
        '3.15',
      );
      // 2 decimals, floor (DataConverterRounding.floor.index = 1 << 4 = 0x10)
      expect(
        ViewModelRuntime.applyToStringStep(
          3.149,
          DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 2 | (DataConverterRounding.floor.index << 4),
          ),
        ),
        '3.14',
      );
      // 1 decimal, ceil
      expect(
        ViewModelRuntime.applyToStringStep(
          3.11,
          DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 1 | (DataConverterRounding.ceil.index << 4),
          ),
        ),
        '3.2',
      );
      // 0 decimals, trunc on negative
      expect(
        ViewModelRuntime.applyToStringStep(
          -3.9,
          DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: DataConverterRounding.trunc.index << 4,
          ),
        ),
        '-3',
      );
      // Strip trailing zeros (bit 6 = 0x40)
      expect(
        ViewModelRuntime.applyToStringStep(
          12.500,
          const DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 3 | 0x40,
          ),
        ),
        '12.5',
      );
      expect(
        ViewModelRuntime.applyToStringStep(
          12.000,
          const DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 3 | 0x40,
          ),
        ),
        '12',
      );
      // Hex formatting (bit 7 = 0x80) for integer and ARGB/RGB color
      expect(
        ViewModelRuntime.applyToStringStep(
          255.0,
          const DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 0x80,
          ),
        ),
        'FF',
      );
      expect(
        ViewModelRuntime.applyToStringStep(
          0.0,
          const DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 6 | 0x80,
          ),
          colorArgb: 0xFF1A2B3C,
        ),
        '#1A2B3C',
      );
      expect(
        ViewModelRuntime.applyToStringStep(
          0.0,
          const DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 0x80,
          ),
          colorArgb: 0x801A2B3C,
        ),
        '#801A2B3C',
      );
    });

    test(
        'DataConverterInterpolator supports linear, cubic-bezier, elastic easing, settling, and reset',
        () {
      // Cubic ease-in-out (0.42, 0.0, 0.58, 1.0)
      final DataConverterStepData cubicStep = DataConverterStepData(
        kind: DataConverterStepKind.interpolate,
        flags: DataConverterEasing.cubic.index,
        p0: 1.0,
        p1: 0.42,
        p2: 0.0,
        p3: 0.58,
        p4: 1.0,
      );
      final DataBindInterpolatorState st = DataBindInterpolatorState(0.0);
      // Unsettled initial step snaps directly to initial target and settles
      expect(st.step(10.0, 1.0, 0.016, easingStep: cubicStep),
          closeTo(10.0, 1e-5));
      expect(st.settledWithTime, isTrue);
      // Target change latches at elapsed=0 -> still at 10.0 on the latching tick
      expect(st.step(110.0, 1.0, 0.016, easingStep: cubicStep),
          closeTo(10.0, 1e-5));
      expect(st.active, isTrue);
      // At t = 0.25, ease-in-out is slower than linear (10 + 25 = 35)
      final double vQuarter = st.step(110.0, 1.0, 0.25, easingStep: cubicStep);
      expect(vQuarter, greaterThan(10.0));
      expect(vQuarter, lessThan(35.0));
      // At t = 0.5, symmetric cubic is exactly midpoint (60.0)
      final double vMid = st.step(110.0, 1.0, 0.25, easingStep: cubicStep);
      expect(vMid, closeTo(60.0, 1e-2));
      // Finish interpolation
      final double vEnd = st.step(110.0, 1.0, 0.6, easingStep: cubicStep);
      expect(vEnd, closeTo(110.0, 1e-5));
      expect(st.active, isFalse);

      // Reset clears settled state so next target snaps immediately
      st.reset();
      expect(st.settledWithTime, isFalse);
      expect(st.step(500.0, 1.0, 0.016, easingStep: cubicStep),
          closeTo(500.0, 1e-5));

      // Elastic ease-out overshoots 1.0 mid-curve
      final DataConverterStepData elasticStep = DataConverterStepData(
        kind: DataConverterStepKind.interpolate,
        flags: DataConverterEasing.elastic.index | (1 << 4),
        p0: 1.0,
        p1: 1.2,
        p2: 0.35,
      );
      double maxElastic = 0.0;
      for (int i = 1; i < 20; i++) {
        final double e = ViewModelRuntime.evaluateInterpolatorEasing(
          i / 20.0,
          elasticStep,
        );
        if (e > maxElastic) maxElastic = e;
      }
      expect(maxElastic, greaterThan(1.05));
    });

    test(
        'DataConverterGroup chains RangeMapper -> Operation -> ToString in order',
        () {
      final VectorAnimationData data = _buildRichVmAnimation();
      final ViewModelRuntime vm = ViewModelRuntime(data);
      // score = 50 -> rangeMap [0..100]->[0..1] = 0.5 -> mul 25 = 12.5 -> toString(decimals=2, stripTrailing) = "12.5"
      final DataBindData db = DataBindData(
        compositionIndex: 0,
        targetKind: DataBindTargetKind.textRun,
        targetId: 0,
        targetSubId: 0,
        sourcePath: Uint16List.fromList(<int>[0, 0]),
        converterChain: <DataConverterStepData>[
          const DataConverterStepData(
            kind: DataConverterStepKind.rangeMapper,
            flags: 1,
            p0: 0.0,
            p1: 100.0,
            p2: 0.0,
            p3: 1.0,
          ),
          DataConverterStepData(
            kind: DataConverterStepKind.operation,
            flags: DataConverterOp.mul.index,
            p0: 25.0,
          ),
          const DataConverterStepData(
            kind: DataConverterStepKind.toStringFmt,
            flags: 2 | 0x40,
          ),
        ],
      );
      expect(vm.evalNumberBinding(db), closeTo(12.5, 1e-5));
      expect(vm.evalStringBinding(db), '12.5');
    });
  });

  group('T6.3 — VmConditionKind, VmActionOp & Codec Roundtrip', () {
    test(
        'evaluates live A op B numberCompare, stringCompare, and colorCompare conditions',
        () {
      final VectorAnimationData data = _buildRichVmAnimation();
      final ViewModelRuntime vm = ViewModelRuntime(data);
      // PresetB: score=50, target=50, label='World', otherLabel='World', tint=0xFFFF0000, otherTint=0xFF00FF00
      final VmTransitionConditionData abEq = VmTransitionConditionData(
        stateMachineIndex: 0,
        layerIndex: 0,
        transitionIndex: 0,
        sourcePath: Uint16List.fromList(<int>[0, 0]),
        rhsSourcePath: Uint16List.fromList(<int>[0, 1]),
        kind: VmConditionKind.numberCompare,
        op: ConditionOp.equal,
      );
      expect(vm.evaluateCondition(abEq, ignoreTriggers: false), isTrue);
      vm.setNumber(<int>[0, 0], 75.0);
      expect(vm.evaluateCondition(abEq, ignoreTriggers: false), isFalse);

      final VmTransitionConditionData abGt = VmTransitionConditionData(
        stateMachineIndex: 0,
        layerIndex: 0,
        transitionIndex: 0,
        sourcePath: Uint16List.fromList(<int>[0, 0]),
        rhsSourcePath: Uint16List.fromList(<int>[0, 1]),
        kind: VmConditionKind.numberCompare,
        op: ConditionOp.greaterThan,
      );
      expect(vm.evaluateCondition(abGt, ignoreTriggers: false), isTrue);

      // stringCompare literal and live RHS
      final VmTransitionConditionData strLit = VmTransitionConditionData(
        stateMachineIndex: 0,
        layerIndex: 0,
        transitionIndex: 0,
        sourcePath: Uint16List.fromList(<int>[0, 2]),
        kind: VmConditionKind.stringCompare,
        op: ConditionOp.equal,
        compareStringId: 25, // 'World'
      );
      expect(vm.evaluateCondition(strLit, ignoreTriggers: false), isTrue);
      final VmTransitionConditionData strNeq = VmTransitionConditionData(
        stateMachineIndex: 0,
        layerIndex: 0,
        transitionIndex: 0,
        sourcePath: Uint16List.fromList(<int>[0, 2]),
        kind: VmConditionKind.stringCompare,
        op: ConditionOp.notEqual,
        compareStringId: 24, // 'Hello'
      );
      expect(vm.evaluateCondition(strNeq, ignoreTriggers: false), isTrue);

      // colorCompare literal and live RHS
      final VmTransitionConditionData colLit = VmTransitionConditionData(
        stateMachineIndex: 0,
        layerIndex: 0,
        transitionIndex: 0,
        sourcePath: Uint16List.fromList(<int>[0, 5]),
        kind: VmConditionKind.colorCompare,
        op: ConditionOp.equal,
        compareInt: 0xFFFF0000,
      );
      expect(vm.evaluateCondition(colLit, ignoreTriggers: false), isTrue);
      final VmTransitionConditionData colNeqLive = VmTransitionConditionData(
        stateMachineIndex: 0,
        layerIndex: 0,
        transitionIndex: 0,
        sourcePath: Uint16List.fromList(<int>[0, 5]),
        rhsSourcePath: Uint16List.fromList(<int>[0, 6]),
        kind: VmConditionKind.colorCompare,
        op: ConditionOp.notEqual,
      );
      expect(vm.evaluateCondition(colNeqLive, ignoreTriggers: false), isTrue);
    });

    test(
        'executes setEnum, setColor, subNumberFromPath, mulNumberFromPath, and copyProperty actions',
        () {
      final VectorAnimationData data = _buildRichVmAnimation();
      final ViewModelRuntime vm = ViewModelRuntime(data);

      // setEnum
      vm.executeAction(
        VmListenerActionData(
          triggerKind: VmActionTriggerKind.pointer,
          op: VmActionOp.setEnum,
          targetPath: Uint16List.fromList(<int>[0, 7]),
          intValue: 2,
        ),
      );
      expect(vm.getEnum(<int>[0, 7]), 2);

      // setColor
      vm.executeAction(
        VmListenerActionData(
          triggerKind: VmActionTriggerKind.pointer,
          op: VmActionOp.setColor,
          targetPath: Uint16List.fromList(<int>[0, 5]),
          intValue: 0xFF123456,
        ),
      );
      expect(vm.getColor(<int>[0, 5]), 0xFF123456);

      // subNumberFromPath (50 - 20 = 30)
      vm.setNumber(<int>[0, 1], 20.0);
      vm.executeAction(
        VmListenerActionData(
          triggerKind: VmActionTriggerKind.pointer,
          op: VmActionOp.subNumberFromPath,
          targetPath: Uint16List.fromList(<int>[0, 0]),
          valuePath: Uint16List.fromList(<int>[0, 1]),
        ),
      );
      expect(vm.getNumber(<int>[0, 0]), closeTo(30.0, 1e-5));

      // mulNumberFromPath (30 * 2.5 = 75)
      vm.executeAction(
        VmListenerActionData(
          triggerKind: VmActionTriggerKind.pointer,
          op: VmActionOp.mulNumberFromPath,
          targetPath: Uint16List.fromList(<int>[0, 0]),
          numberValue: 2.5,
        ),
      );
      expect(vm.getNumber(<int>[0, 0]), closeTo(75.0, 1e-5));

      // copyProperty (number, string, color)
      vm.executeAction(
        VmListenerActionData(
          triggerKind: VmActionTriggerKind.pointer,
          op: VmActionOp.copyProperty,
          targetPath: Uint16List.fromList(<int>[0, 1]),
          valuePath: Uint16List.fromList(<int>[0, 0]),
        ),
      );
      expect(vm.getNumber(<int>[0, 1]), closeTo(75.0, 1e-5));

      vm.setString(<int>[0, 3], 'Copied!');
      vm.executeAction(
        VmListenerActionData(
          triggerKind: VmActionTriggerKind.pointer,
          op: VmActionOp.copyProperty,
          targetPath: Uint16List.fromList(<int>[0, 2]),
          valuePath: Uint16List.fromList(<int>[0, 3]),
        ),
      );
      expect(vm.getString(<int>[0, 2]), 'Copied!');

      vm.executeAction(
        VmListenerActionData(
          triggerKind: VmActionTriggerKind.pointer,
          op: VmActionOp.copyProperty,
          targetPath: Uint16List.fromList(<int>[0, 6]),
          valuePath: Uint16List.fromList(<int>[0, 5]),
        ),
      );
      expect(vm.getColor(<int>[0, 6]), 0xFF123456);
    });

    test(
        'codec roundtrips defaultInstanceId, listItemInstanceIndices, converterChain, rhsSourcePath, and compareStringId',
        () {
      final VectorAnimationData orig = _buildRichVmAnimation();
      final VectorAnimationData withExtras = VectorAnimationData(
        width: orig.width,
        height: orig.height,
        fps: orig.fps,
        inPoint: orig.inPoint,
        outPoint: orig.outPoint,
        flags: orig.flags,
        images: orig.images,
        strings: orig.strings,
        geometries: orig.geometries,
        shaders: orig.shaders,
        paints: orig.paints,
        effects: orig.effects,
        textConfigs: orig.textConfigs,
        compositions: orig.compositions,
        animations: orig.animations,
        stateMachines: orig.stateMachines,
        viewModelEnums: orig.viewModelEnums,
        viewModels: orig.viewModels,
        viewModelInstances: orig.viewModelInstances,
        compositionViewModelIds: orig.compositionViewModelIds,
        artboardLists: orig.artboardLists,
        nestedStateMachines: orig.nestedStateMachines,
        followPaths: orig.followPaths,
        liveConstraints: orig.liveConstraints,
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.strokeThickness,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterChain: const <DataConverterStepData>[
              DataConverterStepData(
                kind: DataConverterStepKind.rangeMapper,
                flags: 3,
                p0: 0,
                p1: 100,
                p2: 1,
                p3: 10,
              ),
              DataConverterStepData(
                kind: DataConverterStepKind.operation,
                flags: 2,
                p0: 2.0,
              ),
            ],
          ),
        ],
        vmTransitionConditions: <VmTransitionConditionData>[
          VmTransitionConditionData(
            stateMachineIndex: 0,
            layerIndex: 0,
            transitionIndex: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            rhsSourcePath: Uint16List.fromList(<int>[0, 1]),
            kind: VmConditionKind.numberCompare,
            op: ConditionOp.greaterThan,
          ),
          VmTransitionConditionData(
            stateMachineIndex: 0,
            layerIndex: 0,
            transitionIndex: 0,
            sourcePath: Uint16List.fromList(<int>[0, 2]),
            kind: VmConditionKind.stringCompare,
            op: ConditionOp.equal,
            compareStringId: 25,
          ),
        ],
      );

      const VectorAnimationsCodec codec = VectorAnimationsCodec();
      final Uint8List encoded = codec.encode(withExtras);
      final VectorAnimationData decoded = codec.decode(encoded);

      expect(decoded.viewModels[0].defaultInstanceId, 1);
      expect(decoded.viewModelInstances[1].values.last.listItemInstanceIndices,
          <int>[2, 3]);
      expect(decoded.dataBindings.first.targetKind,
          DataBindTargetKind.strokeThickness);
      expect(decoded.dataBindings.first.converterChain.length, 2);
      expect(
          decoded.dataBindings.first.converterChain[0].p3, closeTo(10.0, 1e-4));
      expect(decoded.vmTransitionConditions[0].rhsSourcePath, <int>[0, 1]);
      expect(decoded.vmTransitionConditions[1].kind,
          VmConditionKind.stringCompare);
      expect(decoded.vmTransitionConditions[1].compareStringId, 25);
    });
  });

  group(
      'T6.3 — Expanded DataBindTargetKind, Public ViewModelRuntime APIs & ArtboardList per-item binding',
      () {
    test(
        'honors defaultInstanceId, preset switching, cloning, list mutation, listeners, and rejects cross-comp scan',
        () {
      final VectorAnimationData data = _buildRichVmAnimation();
      final ViewModelRuntime vm = ViewModelRuntime(data);

      // Default instance for MainVM is PresetB (defaultInstanceId == 1)
      expect(vm.defaultInstanceForVm(0)!.name, 'PresetB');
      expect(vm.getNumber(<int>[0, 0]), closeTo(50.0, 1e-5));

      // Property listener tracking
      final List<(String, int)> events = <(String, int)>[];
      void listener(LiveViewModelInstance inst, int pi) {
        events.add((inst.name, pi));
      }

      vm.addPropertyListener(listener);
      vm.setNumber(<int>[0, 0], 88.0);
      expect(events, contains(('PresetB', 0)));

      // Switch preset by name
      expect(vm.selectInstanceByName(0, 'PresetA'), isTrue);
      expect(vm.defaultInstanceForVm(0)!.name, 'PresetA');
      expect(vm.getNumber(<int>[0, 0]), closeTo(10.0, 1e-5));
      expect(vm.selectInstanceByName(0, 'NoSuchPreset'), isFalse);

      // Switch back to PresetB & clone instance
      expect(vm.selectInstanceByName(0, 'PresetB'), isTrue);
      final LiveViewModelInstance cloned =
          vm.cloneInstance(vm.defaultInstanceForVm(0)!, name: 'PresetB_Custom');
      expect(vm.setActiveInstance(0, cloned), isTrue);
      vm.setNumber(<int>[0, 0], 123.0);
      expect(vm.getNumber(<int>[0, 0]), closeTo(123.0, 1e-5));
      // Original PresetB untouched
      expect(vm.selectInstanceByName(0, 'PresetB'), isTrue);
      expect(vm.getNumber(<int>[0, 0]), closeTo(88.0, 1e-5));

      // List operations: initial [Item1, Item2]
      expect(vm.listLength(<int>[0, 9]), 2);
      expect(vm.getList(<int>[0, 9])[0].strings[0], 'Alpha');
      expect(vm.getList(<int>[0, 9])[1].strings[0], 'Beta');

      // Swap
      expect(vm.listSwap(<int>[0, 9], 0, 1), isTrue);
      expect(vm.getList(<int>[0, 9])[0].strings[0], 'Beta');
      expect(vm.getList(<int>[0, 9])[1].strings[0], 'Alpha');

      // Clone + Add + RemoveAt
      final LiveViewModelInstance thirdItem =
          vm.cloneInstance(vm.getList(<int>[0, 9])[0], name: 'Item3');
      thirdItem.strings[0] = 'Gamma';
      expect(vm.listAdd(<int>[0, 9], thirdItem), isTrue);
      expect(vm.listLength(<int>[0, 9]), 3);
      final LiveViewModelInstance? removed = vm.listRemoveAt(<int>[0, 9], 1);
      expect(removed?.strings[0], 'Alpha');
      expect(vm.listLength(<int>[0, 9]), 2);

      // Remove listener stops notifications
      final int beforeCount = events.length;
      vm.removePropertyListener(listener);
      vm.setNumber(<int>[0, 0], 1.0);
      expect(events.length, beforeCount);

      // Unsafe cross-composition global scan is GONE: Comp 0 cannot resolve Comp 2's `secret`!
      expect(vm.resolveNamedPath(0, 'secret'), isNull);
      // Comp 2 CAN resolve its own `secret`, and Comp 1 CAN fall back to root Comp 0's `score`
      expect(vm.resolveNamedPath(2, 'secret'), isNotNull);
      expect(vm.resolveNamedPath(1, 'score'), isNotNull);
    });

    test('applies all 15 new DataBindTargetKind variants in AnimationEvaluator',
        () {
      final VectorAnimationData base = _buildRichVmAnimation();
      final VectorAnimationData data = VectorAnimationData(
        width: base.width,
        height: base.height,
        fps: base.fps,
        inPoint: base.inPoint,
        outPoint: base.outPoint,
        flags: base.flags,
        images: base.images,
        strings: base.strings,
        geometries: base.geometries,
        shaders: base.shaders,
        paints: base.paints,
        effects: base.effects,
        textConfigs: base.textConfigs,
        compositions: base.compositions,
        animations: base.animations,
        stateMachines: base.stateMachines,
        viewModelEnums: base.viewModelEnums,
        viewModels: base.viewModels,
        viewModelInstances: base.viewModelInstances,
        compositionViewModelIds: base.compositionViewModelIds,
        artboardLists: const <ArtboardListData>[],
        nestedStateMachines: base.nestedStateMachines,
        followPaths: base.followPaths,
        liveConstraints: base.liveConstraints,
        dataBindings: <DataBindData>[
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.paintOpacity,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 0.01,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.strokeThickness,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 0.2,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.trimStart,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 0.004,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.trimEnd,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 0.016,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.trimOffset,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 0.002,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.gradientStopColor,
            targetId: 0,
            targetSubId: 1,
            sourcePath: Uint16List.fromList(<int>[0, 5]),
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.gradientStopPos,
            targetId: 0,
            targetSubId: 1,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 0.015,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.shaderGradStartX,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.shaderGradEndX,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 1]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 3.0,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.shaderGradEndY,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 1]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 4.0,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.nodeVisible,
            targetId: 1,
            sourcePath: Uint16List.fromList(<int>[0, 4]),
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.soloActiveChild,
            targetId: 2,
            sourcePath: Uint16List.fromList(<int>[0, 7]),
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.constraintStrength,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 0.01,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.followPathDistance,
            targetId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
            converterKind: DataBindConverterKind.scale,
            converterParam: 0.01,
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.nestedInput,
            targetId: 4,
            targetSubId: 0,
            sourcePath: Uint16List.fromList(<int>[0, 4]),
          ),
          DataBindData(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.nestedInput,
            targetId: 4,
            targetSubId: 1,
            sourcePath: Uint16List.fromList(<int>[0, 0]),
          ),
        ],
      );

      final CompiledAnimation compiled = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final AnimationEvaluator eval = AnimationEvaluator(compiled);
      final ViewModelRuntime vm = eval.viewModelRuntime!;
      vm.setBool(<int>[0, 4], false);
      vm.setEnum(<int>[0, 7], 2);

      // Instantiate nested SM first, then evaluate bindings
      eval.advanceNestedForComposition(0, 0.016);
      eval.applyDataBindings(0, dtSeconds: 0.016);

      expect(eval.paintStates[0].opacity, closeTo(0.5, 1e-4));
      expect(eval.paintStates[0].strokeWidth, closeTo(10.0, 1e-4));
      expect(eval.effectStates[0].params[0], closeTo(0.2, 1e-4));
      expect(eval.effectStates[0].params[1], closeTo(0.8, 1e-4));
      expect(eval.effectStates[0].params[2], closeTo(0.1, 1e-4));
      expect(eval.shaderStates[0].dirty, isTrue);
      expect(eval.shaderStates[0].colors?[1], 0xFFFF0000);
      expect(eval.shaderStates[0].stops?[1], closeTo(0.75, 1e-4));
      expect(eval.shaderStates[0].startX, closeTo(50.0, 1e-4));
      expect(eval.shaderStates[0].endX, closeTo(150.0, 1e-4));
      expect(eval.shaderStates[0].endY, closeTo(200.0, 1e-4));
      expect(eval.nodeStatesByComp[0][1].visible, isFalse);
      expect(eval.nodeStatesByComp[0][2].soloActiveChild, 2);
      expect(
          eval.nodeStatesByComp[0][1].motionPathProgress, closeTo(0.5, 1e-4));

      // Verify nestedInput bool & number propagated to child runner
      final NestedPrecompRuntime? nested = eval.nestedInstanceFor(0, 4);
      expect(nested, isNotNull);
      expect(nested!.runner.getBool('flagIn'), isFalse);
      expect(nested.runner.getNumber('numIn'), closeTo(50.0, 1e-4));
    });

    test(
        'ArtboardList binds each item to its own LiveViewModelInstance and reacts to listSwap/listAdd/listRemoveAt',
        () {
      final VectorAnimationData data = _buildRichVmAnimation();
      final CompiledAnimation compiled = CompiledAnimation.fromBytesSync(
          const VectorAnimationsCodec().encode(data));
      final AnimationEvaluator eval = AnimationEvaluator(compiled);
      final ViewModelRuntime vm = eval.viewModelRuntime!;

      eval.advanceNestedForComposition(0, 0.016);
      List<NestedPrecompRuntime>? items = eval.artboardListItemsFor(0, 3);
      expect(items, isNotNull);
      expect(items!.length, 2);
      expect(items[0].evaluator.textRunOverrides[(1, 0)], 'Alpha');
      expect(items[1].evaluator.textRunOverrides[(1, 0)], 'Beta');

      // Mutating item 0's own LiveViewModelInstance only updates item 0!
      items[0].evaluator.vmContext!.strings[0] = 'AlphaEdited';
      eval.advanceNestedForComposition(0, 0.016);
      expect(items[0].evaluator.textRunOverrides[(1, 0)], 'AlphaEdited');
      expect(items[1].evaluator.textRunOverrides[(1, 0)], 'Beta');

      // Swapping list items dynamically rebinds slots
      vm.listSwap(<int>[0, 9], 0, 1);
      eval.advanceNestedForComposition(0, 0.016);
      items = eval.artboardListItemsFor(0, 3)!;
      expect(items[0].evaluator.textRunOverrides[(1, 0)], 'Beta');
      expect(items[1].evaluator.textRunOverrides[(1, 0)], 'AlphaEdited');

      // Adding a 3rd item instantiates a 3rd ArtboardList entry
      final LiveViewModelInstance third =
          vm.cloneInstance(vm.getList(<int>[0, 9])[0], name: 'Item3');
      third.strings[0] = 'Gamma';
      vm.listAdd(<int>[0, 9], third);
      eval.advanceNestedForComposition(0, 0.016);
      items = eval.artboardListItemsFor(0, 3)!;
      expect(items.length, 3);
      expect(items[2].evaluator.textRunOverrides[(1, 0)], 'Gamma');

      // Removing item 0 shrinks list to 2 with updated bindings
      vm.listRemoveAt(<int>[0, 9], 0);
      eval.advanceNestedForComposition(0, 0.016);
      items = eval.artboardListItemsFor(0, 3)!;
      expect(items.length, 2);
      expect(items[0].evaluator.textRunOverrides[(1, 0)], 'AlphaEdited');
      expect(items[1].evaluator.textRunOverrides[(1, 0)], 'Gamma');
    });
  });
}
