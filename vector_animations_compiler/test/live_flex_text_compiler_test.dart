// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Builds a synthetic Rive v7 `.riv` containing a ViewModel (`MainVM.body`)
/// bound to a `TextValueRun` inside a bottom-anchored (`positionBottom: 20`),
/// fixed-width (`220px`), `hug`-height `LayoutComponent` card.
Uint8List _buildBottomAnchoredDynamicCardRiv() {
  final RiveBinaryWriter w = RiveBinaryWriter();
  // ViewModel definition + string property + default instance (before Artboard).
  w
    ..addObject(RiveTypeKey.backboard, <int, Object>{})
    ..addObject(435, <int, Object>{
      557: 'MainVM',
    })
    ..addObject(443, <int, Object>{
      557: 'body',
    })
    ..addObject(437, <int, Object>{
      557: 'Default',
      566: 0, // viewModelIndex
    })
    ..addObject(433, <int, Object>{
      554: 0, // viewModelPropertyId
      561: 'Short',
    });

  // Artboard (obj 0)
  w.addObject(RiveTypeKey.artboard, <int, Object>{
    RivePropKey.name: 'CardAB',
    RivePropKey.width: 400.0,
    RivePropKey.height: 300.0,
    583: 0, // viewModelId
  });
  // obj 1: outer bottom-anchored card (fixed width 220, hug height, absolute bottom=20)
  w.addObject(RiveTypeKey.layoutComponent, <int, Object>{
    RivePropKey.name: 'Card',
    RivePropKey.parentId: 0,
    RivePropKey.width: 220.0,
    RivePropKey.height: 60.0,
    RivePropKey.layoutStyleId: 2,
  });
  // obj 2: style for Card
  w.addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
    RivePropKey.parentId: 1,
    597: 2, // positionType = absolute
    598: 0, // flexDirection = column
    RivePropKey.layoutWidthScaleType: 0, // fixed
    RivePropKey.layoutHeightScaleType: 2, // hug
    512: 12.0, // padLeft
    513: 12.0, // padRight
    514: 10.0, // padTop
    515: 10.0, // padBottom
    622: 1, // posRight unit = points
    624: 1, // posBottom unit = points
    RivePropKey.layoutPosRight: 16.0,
    RivePropKey.layoutPosBottom: 20.0,
  });
  // obj 3: card background fill
  w.addObject(RiveTypeKey.fill, <int, Object>{
    RivePropKey.parentId: 1,
    RivePropKey.fillRule: 0,
  });
  // obj 4: solid color for card fill
  w.addObject(RiveTypeKey.solidColor, <int, Object>{
    RivePropKey.parentId: 3,
    RivePropKey.colorValue: const RiveColor(0xFFF5F0E6),
  });
  // obj 5: Text child of Card (autoWidth inside fixed-width LayoutComponent)
  w.addObject(RiveTypeKey.text, <int, Object>{
    RivePropKey.name: 'BodyText',
    RivePropKey.parentId: 1,
    RivePropKey.textAlign: 2, // center
  });
  // obj 6: TextStyle
  w.addObject(RiveTypeKey.textStyle, <int, Object>{
    RivePropKey.parentId: 5,
    RivePropKey.textStyleFontSize: 18.0,
    RivePropKey.textStyleLineHeight: 24.0,
  });
  // obj 7: Fill for TextStyle
  w.addObject(RiveTypeKey.fill, <int, Object>{
    RivePropKey.parentId: 6,
  });
  // obj 8: SolidColor for TextStyle
  w.addObject(RiveTypeKey.solidColor, <int, Object>{
    RivePropKey.parentId: 7,
    RivePropKey.colorValue: const RiveColor(0xFF1F2937),
  });
  // obj 9: TextValueRun bound to MainVM.body
  w.addObject(RiveTypeKey.textValueRun, <int, Object>{
    RivePropKey.parentId: 5,
    RivePropKey.textRunStyleId: 6,
    RivePropKey.textRunText: 'Short',
  });
  // Out-of-band DataBindContext attached to preceding obj 9 -> prop 268 (textRunText), path [0, 0]
  w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
    586: RivePropKey.textRunText,
    588: Uint8List.fromList(<int>[0, 0]),
  });

  return w.toBytes();
}

/// Builds a synthetic Rive v7 `.riv` containing a `flexWrap = 1` row with:
/// - Pill 1 (`hug`-width, ViewModel-bound label `MainVM.label`), and
/// - Pill 2 (`hug`-width, static `"Static"` label).
Uint8List _buildWrappingDynamicPillRowRiv() {
  final RiveBinaryWriter w = RiveBinaryWriter();
  w
    ..addObject(RiveTypeKey.backboard, <int, Object>{})
    ..addObject(435, <int, Object>{
      557: 'MainVM',
    })
    ..addObject(443, <int, Object>{
      557: 'label',
    })
    ..addObject(437, <int, Object>{
      557: 'Default',
      566: 0,
    })
    ..addObject(433, <int, Object>{
      554: 0,
      561: 'Hi',
    });

  // obj 0: Artboard
  w.addObject(RiveTypeKey.artboard, <int, Object>{
    RivePropKey.name: 'RowAB',
    RivePropKey.width: 300.0,
    RivePropKey.height: 200.0,
    583: 0,
  });
  // obj 1: Row container (fixed 220px wide, hug height, flexWrap=1)
  w.addObject(RiveTypeKey.layoutComponent, <int, Object>{
    RivePropKey.name: 'Row',
    RivePropKey.parentId: 0,
    RivePropKey.width: 220.0,
    RivePropKey.height: 40.0,
    RivePropKey.layoutStyleId: 2,
  });
  w.addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
    RivePropKey.parentId: 1,
    598: 2, // row
    604: 1, // wrap
    498: 8.0, // gapH
    499: 8.0, // gapV
    RivePropKey.layoutWidthScaleType: 0, // fixed
    RivePropKey.layoutHeightScaleType: 2, // hug
  });
  // obj 3: Dynamic Pill 1 (hug width, fixed height 36)
  w.addObject(RiveTypeKey.layoutComponent, <int, Object>{
    RivePropKey.name: 'DynPill',
    RivePropKey.parentId: 1,
    RivePropKey.width: 40.0,
    RivePropKey.height: 36.0,
    RivePropKey.layoutStyleId: 4,
  });
  w.addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
    RivePropKey.parentId: 3,
    RivePropKey.layoutWidthScaleType: 2, // hug
    RivePropKey.layoutHeightScaleType: 0, // fixed
    512: 12.0,
    513: 12.0,
  });
  // obj 5..9: Text + Style + Fill + Color + Run + DataBind for DynPill
  w.addObject(RiveTypeKey.text, <int, Object>{
    RivePropKey.parentId: 3,
    RivePropKey.textAlign: 2,
  });
  w.addObject(RiveTypeKey.textStyle, <int, Object>{
    RivePropKey.parentId: 5,
    RivePropKey.textStyleFontSize: 16.0,
  });
  w.addObject(RiveTypeKey.fill, <int, Object>{RivePropKey.parentId: 6});
  w.addObject(RiveTypeKey.solidColor, <int, Object>{
    RivePropKey.parentId: 7,
    RivePropKey.colorValue: const RiveColor(0xFF000000),
  });
  w.addObject(RiveTypeKey.textValueRun, <int, Object>{
    RivePropKey.parentId: 5,
    RivePropKey.textRunStyleId: 6,
    RivePropKey.textRunText: 'Hi',
  });
  w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
    586: RivePropKey.textRunText,
    588: Uint8List.fromList(<int>[0, 0]),
  });

  // obj 10: Static Pill 2 (hug width, fixed height 36, NOT data-bound)
  w.addObject(RiveTypeKey.layoutComponent, <int, Object>{
    RivePropKey.name: 'StaticPill',
    RivePropKey.parentId: 1,
    RivePropKey.width: 80.0,
    RivePropKey.height: 36.0,
    RivePropKey.layoutStyleId: 11,
  });
  w.addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
    RivePropKey.parentId: 10,
    RivePropKey.layoutWidthScaleType: 2, // hug
    RivePropKey.layoutHeightScaleType: 0, // fixed
    512: 12.0,
    513: 12.0,
  });
  w.addObject(RiveTypeKey.text, <int, Object>{
    RivePropKey.parentId: 10,
    RivePropKey.textAlign: 2,
  });
  w.addObject(RiveTypeKey.textStyle, <int, Object>{
    RivePropKey.parentId: 12,
    RivePropKey.textStyleFontSize: 16.0,
  });
  w.addObject(RiveTypeKey.fill, <int, Object>{RivePropKey.parentId: 13});
  w.addObject(RiveTypeKey.solidColor, <int, Object>{
    RivePropKey.parentId: 14,
    RivePropKey.colorValue: const RiveColor(0xFF000000),
  });
  w.addObject(RiveTypeKey.textValueRun, <int, Object>{
    RivePropKey.parentId: 12,
    RivePropKey.textRunStyleId: 13,
    RivePropKey.textRunText: 'Static',
  });

  return w.toBytes();
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('Dynamic Runtime Flexbox Text Compiler Support', () {
    test(
        'Bottom-anchored data-bound hug-height card emits LiveFlexNode with textNodeIndex & absolute insets and survives optimization',
        () {
      final Uint8List riv = _buildBottomAnchoredDynamicCardRiv();
      for (final OptimizationConfig opt in <OptimizationConfig>[
        OptimizationConfig.none(),
        OptimizationConfig.balanced(),
        OptimizationConfig.size(),
      ]) {
        final CompilationResult res = compiler.compileRive(
          riv,
          optimization: opt,
        );
        expect(res.ir.validateReferences(), isEmpty);
        final VectorAnimationData data = codec.decode(res.bytes);
        expect(data.liveFlexNodes, hasLength(1));
        final LiveFlexNodeData lf = data.liveFlexNodes.single;
        expect(lf.widthScaleType, 0); // fixed 220
        expect(lf.heightScaleType, 2); // hug
        expect(lf.baseWidth, closeTo(220.0, 0.5));
        expect(lf.isAbsolute, isTrue);
        expect(lf.posEdgeUnits, (1 << 2) | (1 << 6)); // right + bottom points
        expect(lf.posRight, closeTo(16.0, 0.5));
        expect(lf.posBottom, closeTo(20.0, 0.5));
        expect(lf.rectGeometryIndex, isNot(kNoResourceId));
        expect(lf.textNodeIndex, greaterThanOrEqualTo(0));

        final NodeData textNode =
            data.compositions[lf.compositionIndex].nodes[lf.textNodeIndex];
        expect(textNode.kind, NodeKind.text);
        final TextConfigData tc = data.textConfigs[textNode.textConfigId];
        expect(tc.boxWidth, closeTo(196.0, 0.5)); // 220 - 12 - 12
        expect(textNode.transform.posX, closeTo(12.0, 0.5)); // padLeft
      }
    });

    test(
        'Wrapping row keeps data-bound hug-width pill live while freezing static sibling pill',
        () {
      final Uint8List riv = _buildWrappingDynamicPillRowRiv();
      final CompilationResult res = compiler.compileRive(
        riv,
        optimization: OptimizationConfig.balanced(),
      );
      expect(res.ir.validateReferences(), isEmpty);
      final VectorAnimationData data = codec.decode(res.bytes);
      expect(data.liveFlexNodes, hasLength(3));
      final LiveFlexNodeData row = data.liveFlexNodes[0];
      final LiveFlexNodeData dynPill = data.liveFlexNodes[1];
      final LiveFlexNodeData staticPill = data.liveFlexNodes[2];
      expect(row.wrap, 1);
      expect(row.heightScaleType, 2);
      expect(dynPill.parentFlexIndex, 0);
      expect(dynPill.widthScaleType, 2); // live hug width!
      expect(dynPill.textNodeIndex, greaterThanOrEqualTo(0));
      expect(staticPill.parentFlexIndex, 0);
      expect(staticPill.widthScaleType, 0); // frozen static leaf
      expect(staticPill.textNodeIndex, -1);
    });

    test(
        'IrDocument.validateReferences rejects out-of-bounds IrLiveFlexNode.textNodeIndex',
        () {
      final IrDocument doc = IrDocument(
        width: 100,
        height: 100,
        fps: 60,
        compositions: <IrComposition>[
          IrComposition(
            name: 'Root',
            width: 100,
            height: 100,
            nodes: <IrNode>[
              IrNode(id: 0, kind: NodeKind.group, name: 'G'),
            ],
          ),
        ],
        liveFlexNodes: <IrLiveFlexNode>[
          IrLiveFlexNode(
            compositionIndex: 0,
            nodeId: 0,
            textNodeIndex: 5,
          ),
        ],
      );
      expect(
        doc.validateReferences().any((String e) => e.contains('textNodeIndex')),
        isTrue,
      );
    });

    test(
        'Auto-Wrapping Pill Menu attaches live textNodeIndex to all 5 data-bound pill leaves',
        () {
      final File f = File(
        '../vector_animations/examples/gallery/assets/rive_mp_auto_wrapping_pill_menu.riv',
      );
      final VectorAnimationData data = codec.decode(
        compiler
            .compileRive(
              f.readAsBytesSync(),
              optimization: OptimizationConfig.balanced(),
            )
            .bytes,
      );
      final List<LiveFlexNodeData> textLeaves = data.liveFlexNodes
          .where((LiveFlexNodeData lf) => lf.textNodeIndex >= 0)
          .toList();
      expect(textLeaves, hasLength(5));
      for (final LiveFlexNodeData lf in textLeaves) {
        expect(lf.widthScaleType, 2); // live hug width for dynamic labels
        final NodeData tn =
            data.compositions[lf.compositionIndex].nodes[lf.textNodeIndex];
        expect(tn.kind, NodeKind.text);
      }
    });
  });
}
