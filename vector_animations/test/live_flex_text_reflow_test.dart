// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

Future<CompiledAnimation> _compile(VectorAnimationData data) =>
    CompiledAnimation.fromBytes(const VectorAnimationsCodec().encode(data));

Future<Uint8List> _renderRgba(
  AnimationRenderer renderer,
  int width,
  int height, {
  int compIdx = 0,
}) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  renderer.paint(canvas, compositionIndex: compIdx, currentFrame: 0.0);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return bd!.buffer.asUint8List();
}

/// Counts non-white pixels inside `[x0..x1, y0..y1)` of an RGBA buffer.
int _countDarkPixels(
  Uint8List rgba,
  int width, {
  required int x0,
  required int y0,
  required int x1,
  required int y1,
  int lumaThreshold = 140,
}) {
  int count = 0;
  for (int y = y0; y < y1; y++) {
    for (int x = x0; x < x1; x++) {
      final int i = (y * width + x) * 4;
      final int luma = (rgba[i] + rgba[i + 1] + rgba[i + 2]) ~/ 3;
      if (luma < lumaThreshold) count++;
    }
  }
  return count;
}

/// Builds a bottom-anchored (`positionBottom: 20`, `positionRight: 16`)
/// fixed-width (`220px`) `hug`-height card containing a `fill`-width `hug`-height
/// data-bound text node + a fixed `24px` footer sibling below it (`gapV: 8`).
VectorAnimationData _buildBottomAnchoredCardDoc() {
  return VectorAnimationData(
    width: 360,
    height: 360,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    flags: CodecFlags.none,
    strings: const <String>[
      'MainVM',
      'body',
      'Default',
      'Short',
      'CardAB',
    ],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      // geom 0: card background rect (updated live by LiveFlexNode 0)
      GeometryData(
        kind: GeometryKind.rect,
        params: Float32List.fromList(<double>[0, 0, 220, 80, 0]),
      ),
      // geom 1: footer bar rect (fixed 196x24)
      GeometryData(
        kind: GeometryKind.rect,
        params: Float32List.fromList(<double>[0, 0, 196, 24, 0]),
      ),
    ],
    shaders: const <ShaderData>[],
    paints: const <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFFEFECE4), // 0: card fill
      PaintData(style: CodecPaintStyle.fill, color: 0xFF1A202C), // 1: text fill
      PaintData(style: CodecPaintStyle.fill, color: 0xFF3B82F6), // 2: footer
    ],
    textConfigs: const <TextConfigData>[
      TextConfigData(
        textId: 3, // "Short"
        fontSize: 18.0,
        lineHeight: 24.0 / 18.0,
        textAlign: 1, // center
        fillPaintId: 1,
        boxWidth: 196.0,
        baselineMode: 1,
      ),
    ],
    effects: const <EffectData>[],
    compositions: const <CompositionData>[
      CompositionData(
        nameId: 4,
        width: 360,
        height: 360,
        nodes: <NodeData>[
          NodeData(id: 0, kind: NodeKind.group),
          NodeData(id: 1, kind: NodeKind.group, parentIndex: 0),
          NodeData(
            id: 2,
            kind: NodeKind.shape,
            parentIndex: 1,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          NodeData(id: 3, kind: NodeKind.group, parentIndex: 1),
          NodeData(id: 4, kind: NodeKind.text, parentIndex: 3, textConfigId: 0),
          NodeData(id: 5, kind: NodeKind.group, parentIndex: 1),
          NodeData(
            id: 6,
            kind: NodeKind.shape,
            parentIndex: 5,
            geometryIds: <int>[1],
            paintIds: <int>[2],
          ),
        ],
      ),
    ],
    animations: const <AnimationClipData>[
      AnimationClipData(
        nameId: 4,
        compositionIndex: 0,
        inPoint: 0,
        outPoint: 60,
        fps: 60,
        tracks: <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[],
    viewModels: const <ViewModelDefData>[
      ViewModelDefData(
        nameId: 0,
        properties: <ViewModelPropertyData>[
          ViewModelPropertyData(
            nameId: 1,
            kind: ViewModelPropertyKind.string,
          ),
        ],
      ),
    ],
    viewModelInstances: const <ViewModelInstanceData>[
      ViewModelInstanceData(
        nameId: 2,
        viewModelIndex: 0,
        values: <ViewModelInstanceValueData>[
          ViewModelInstanceValueData(propertyIndex: 0, stringValueId: 3),
        ],
      ),
    ],
    compositionViewModelIds: const <int>[0],
    dataBindings: <DataBindData>[
      DataBindData(
        compositionIndex: 0,
        targetKind: DataBindTargetKind.textRun,
        targetId: 0,
        targetSubId: 0,
        sourcePath: Uint16List.fromList(<int>[0, 0]),
      ),
    ],
    liveFlexNodes: const <LiveFlexNodeData>[
      LiveFlexNodeData(
        compositionIndex: 0,
        nodeIndex: 1,
        parentFlexIndex: -1,
        rectGeometryIndex: 0,
        direction: 0, // column
        widthScaleType: 0, // fixed
        heightScaleType: 2, // hug
        isAbsolute: true,
        baseWidth: 220.0,
        baseHeight: 80.0,
        padLeft: 12.0,
        padRight: 12.0,
        padTop: 12.0,
        padBottom: 12.0,
        gapV: 8.0,
        posEdgeUnits: (1 << 2) | (1 << 6), // right=pts, bottom=pts
        posRight: 16.0,
        posBottom: 20.0,
      ),
      LiveFlexNodeData(
        compositionIndex: 0,
        nodeIndex: 3,
        parentFlexIndex: 0,
        widthScaleType: 1, // fill
        heightScaleType: 2, // hug
        baseWidth: 196.0,
        baseHeight: 24.0,
        textNodeIndex: 4,
      ),
      LiveFlexNodeData(
        compositionIndex: 0,
        nodeIndex: 5,
        parentFlexIndex: 0,
        widthScaleType: 0,
        heightScaleType: 0,
        baseWidth: 196.0,
        baseHeight: 24.0,
      ),
    ],
  );
}

/// Builds a `flexWrap = 1` row (`200px` wide) containing a `hug`-width dynamic
/// pill (bound to `MainVM.label`) and a fixed `80x32` sibling pill.
VectorAnimationData _buildWrappingPillRowDoc({bool multiRun = false}) {
  return VectorAnimationData(
    width: 300,
    height: 160,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    flags: CodecFlags.none,
    strings: const <String>[
      'MainVM',
      'label',
      'Default',
      'Hi',
      'RowAB',
      'Score: ',
      ' pts',
    ],
    images: const <ImageAssetData>[],
    geometries: <GeometryData>[
      GeometryData(
        kind: GeometryKind.rect,
        params: Float32List.fromList(<double>[0, 0, 200, 32, 0]),
      ),
      GeometryData(
        kind: GeometryKind.rect,
        params: Float32List.fromList(<double>[0, 0, 48, 32, 16]),
      ),
    ],
    shaders: const <ShaderData>[],
    paints: const <PaintData>[
      PaintData(style: CodecPaintStyle.fill, color: 0xFF1F2937),
      PaintData(style: CodecPaintStyle.fill, color: 0xFF334155),
    ],
    textConfigs: <TextConfigData>[
      if (multiRun)
        const TextConfigData(
          textId: 3,
          fontSize: 16.0,
          textAlign: 1,
          fillPaintId: 0,
          baselineMode: 1,
          runs: <TextRunData>[
            TextRunData(textId: 5, fontSize: 16.0, fillPaintId: 0), // "Score: "
            TextRunData(
                textId: 3, fontSize: 16.0, fillPaintId: 0), // bound run 1
            TextRunData(textId: 6, fontSize: 16.0, fillPaintId: 0), // " pts"
          ],
        )
      else
        const TextConfigData(
          textId: 3, // "Hi"
          fontSize: 16.0,
          textAlign: 1, // center
          fillPaintId: 0,
          baselineMode: 1,
        ),
    ],
    effects: const <EffectData>[],
    compositions: const <CompositionData>[
      CompositionData(
        nameId: 4,
        width: 300,
        height: 160,
        nodes: <NodeData>[
          NodeData(id: 0, kind: NodeKind.group),
          NodeData(id: 1, kind: NodeKind.group, parentIndex: 0),
          NodeData(id: 2, kind: NodeKind.group, parentIndex: 1),
          NodeData(
            id: 3,
            kind: NodeKind.shape,
            parentIndex: 2,
            geometryIds: <int>[1],
            paintIds: <int>[1],
          ),
          NodeData(id: 4, kind: NodeKind.text, parentIndex: 2, textConfigId: 0),
          NodeData(id: 5, kind: NodeKind.group, parentIndex: 1),
        ],
      ),
    ],
    animations: const <AnimationClipData>[
      AnimationClipData(
        nameId: 4,
        compositionIndex: 0,
        inPoint: 0,
        outPoint: 60,
        fps: 60,
        tracks: <TrackData>[],
      ),
    ],
    stateMachines: const <StateMachineData>[],
    viewModels: const <ViewModelDefData>[
      ViewModelDefData(
        nameId: 0,
        properties: <ViewModelPropertyData>[
          ViewModelPropertyData(
            nameId: 1,
            kind: ViewModelPropertyKind.string,
          ),
        ],
      ),
    ],
    viewModelInstances: const <ViewModelInstanceData>[
      ViewModelInstanceData(
        nameId: 2,
        viewModelIndex: 0,
        values: <ViewModelInstanceValueData>[
          ViewModelInstanceValueData(propertyIndex: 0, stringValueId: 3),
        ],
      ),
    ],
    compositionViewModelIds: const <int>[0],
    dataBindings: <DataBindData>[
      DataBindData(
        compositionIndex: 0,
        targetKind: DataBindTargetKind.textRun,
        targetId: 0,
        targetSubId: multiRun ? 1 : 0,
        sourcePath: Uint16List.fromList(<int>[0, 0]),
      ),
    ],
    liveFlexNodes: const <LiveFlexNodeData>[
      LiveFlexNodeData(
        compositionIndex: 0,
        nodeIndex: 1,
        parentFlexIndex: -1,
        rectGeometryIndex: 0,
        direction: 2, // row
        wrap: 1, // wrap
        widthScaleType: 0,
        heightScaleType: 2,
        baseWidth: 200.0,
        baseHeight: 32.0,
        gapH: 8.0,
        gapV: 8.0,
      ),
      LiveFlexNodeData(
        compositionIndex: 0,
        nodeIndex: 2,
        parentFlexIndex: 0,
        rectGeometryIndex: 1,
        widthScaleType: 2, // hug
        heightScaleType: 0, // fixed
        baseWidth: 48.0,
        baseHeight: 32.0,
        padLeft: 12.0,
        padRight: 12.0,
        textNodeIndex: 4,
      ),
      LiveFlexNodeData(
        compositionIndex: 0,
        nodeIndex: 5,
        parentFlexIndex: 0,
        widthScaleType: 0,
        heightScaleType: 0,
        baseWidth: 80.0,
        baseHeight: 32.0,
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('General Dynamic Runtime Flexbox Text Reflow (Rive Spec)', () {
    test(
        'ViewModel string mutation wraps multi-line text, expands hug-height card upward from bottom anchor, and shifts sibling down',
        () async {
      final CompiledAnimation anim =
          await _compile(_buildBottomAnchoredCardDoc());
      final AnimationEvaluator eval = AnimationEvaluator(anim);
      final AnimationRenderer renderer = AnimationRenderer(
        animation: anim,
        evaluator: eval,
      );

      eval.evaluateClip(0, 0.0);
      final double shortCardH = eval.geometryParamOverrides[0]![3];
      final double shortCardY = eval.nodeStatesByComp[0][1].posY;
      final double shortCardX = eval.nodeStatesByComp[0][1].posX;
      final double shortFooterY = eval.nodeStatesByComp[0][5].posY;
      expect(shortCardX, closeTo(124.0, 0.5)); // 360 - 16 - 220
      expect(shortCardY + shortCardH, closeTo(340.0, 0.5)); // 360 - 20
      expect(eval.liveTextBoxWidths[(0, 4)], closeTo(196.0, 0.5));

      eval.viewModelRuntime!.setPropertyByName(
        0,
        'body',
        'Dynamic ViewModel text wraps cleanly across multiple lines.',
      );
      eval.evaluateClip(0, 1.0);

      final double longCardH = eval.geometryParamOverrides[0]![3];
      final double longCardY = eval.nodeStatesByComp[0][1].posY;
      final double longFooterY = eval.nodeStatesByComp[0][5].posY;

      expect(longCardH, greaterThan(shortCardH + 60.0));
      expect(longCardY + longCardH, closeTo(340.0, 0.5));
      expect(longCardY, lessThan(shortCardY - 60.0));
      expect(longFooterY - shortFooterY, closeTo(longCardH - shortCardH, 1.0));

      final Uint8List rgba = await _renderRgba(renderer, 360, 360);
      final int insideTextPx = _countDarkPixels(
        rgba,
        360,
        x0: 136,
        y0: longCardY.round() + 12,
        x1: 332,
        y1: (longCardY + longFooterY).round(),
      );
      final int leftOverflowPx = _countDarkPixels(
        rgba,
        360,
        x0: 0,
        y0: 0,
        x1: 120,
        y1: 360,
      );
      final int rightOverflowPx = _countDarkPixels(
        rgba,
        360,
        x0: 348,
        y0: 0,
        x1: 360,
        y1: 360,
      );
      expect(insideTextPx, greaterThan(400));
      expect(leftOverflowPx, 0);
      expect(rightOverflowPx, 0);

      eval.viewModelRuntime!.setPropertyByName(0, 'body', 'Short');
      eval.evaluateClip(0, 2.0);
      expect(eval.geometryParamOverrides[0]![3], closeTo(shortCardH, 0.5));
      expect(eval.nodeStatesByComp[0][1].posY, closeTo(shortCardY, 0.5));
      expect(eval.nodeStatesByComp[0][5].posY, closeTo(shortFooterY, 0.5));
    });

    test(
        'ViewModel string mutation grows hug-width pill, re-centers text, and wraps sibling onto row 2',
        () async {
      final CompiledAnimation anim = await _compile(_buildWrappingPillRowDoc());
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.evaluateClip(0, 0.0);
      final double shortPillW = eval.geometryParamOverrides[1]![2];
      final double shortTextX = eval.nodeStatesByComp[0][4].posX;
      final double shortSibX = eval.nodeStatesByComp[0][5].posX;
      final double shortSibY = eval.nodeStatesByComp[0][5].posY;
      expect(shortPillW, lessThan(110.0));
      expect(shortTextX, closeTo(shortPillW * 0.5, 0.5));
      expect(shortSibX, closeTo(shortPillW + 8.0, 0.5));
      expect(shortSibY, closeTo(0.0, 0.5));

      eval.viewModelRuntime!
          .setPropertyByName(0, 'label', 'Long Dynamic Label');
      eval.evaluateClip(0, 1.0);
      final double longPillW = eval.geometryParamOverrides[1]![2];
      final double longTextX = eval.nodeStatesByComp[0][4].posX;
      final double wrappedSibX = eval.nodeStatesByComp[0][5].posX;
      final double wrappedSibY = eval.nodeStatesByComp[0][5].posY;
      final double wrappedRowH = eval.geometryParamOverrides[0]![3];

      expect(longPillW, greaterThan(shortPillW + 80.0));
      expect(longTextX, closeTo(longPillW * 0.5, 0.5));
      expect(wrappedSibX, closeTo(0.0, 0.5));
      expect(wrappedSibY, closeTo(40.0, 0.5));
      expect(wrappedRowH, closeTo(72.0, 0.5));

      eval.viewModelRuntime!.setPropertyByName(0, 'label', 'Hi');
      eval.evaluateClip(0, 2.0);
      expect(eval.geometryParamOverrides[1]![2], closeTo(shortPillW, 0.5));
      expect(eval.nodeStatesByComp[0][5].posY, closeTo(0.0, 0.5));
      expect(eval.geometryParamOverrides[0]![3], closeTo(32.0, 0.5));
    });

    test(
        'Multi-run TextConfigData.runs dynamically grows hug-width container when bound run changes',
        () async {
      final CompiledAnimation anim =
          await _compile(_buildWrappingPillRowDoc(multiRun: true));
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.viewModelRuntime!.setPropertyByName(0, 'label', '5');
      eval.evaluateClip(0, 0.0);
      final double smallW = eval.geometryParamOverrides[1]![2];

      eval.viewModelRuntime!.setPropertyByName(0, 'label', '9,999,999');
      eval.evaluateClip(0, 1.0);
      final double bigW = eval.geometryParamOverrides[1]![2];

      expect(bigW, greaterThan(smallW + 50.0));
    });

    test(
        'Responsive root resize (setLiveFlexRootSize / clearLiveFlexRootSize) re-wraps fill-width text and invalidates render cache',
        () async {
      final VectorAnimationData respDoc = VectorAnimationData(
        width: 360,
        height: 360,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        flags: CodecFlags.none,
        strings: const <String>[
          'ResponsiveAB',
          'Responsive layouts re-wrap paragraphs live whenever the container width narrows.',
        ],
        images: const <ImageAssetData>[],
        geometries: <GeometryData>[
          GeometryData(
            kind: GeometryKind.rect,
            params: Float32List.fromList(<double>[0, 0, 340, 60, 0]),
          ),
        ],
        shaders: const <ShaderData>[],
        paints: const <PaintData>[
          PaintData(style: CodecPaintStyle.fill, color: 0xFFEFECE4),
          PaintData(style: CodecPaintStyle.fill, color: 0xFF111827),
        ],
        textConfigs: const <TextConfigData>[
          TextConfigData(
            textId: 1,
            fontSize: 18.0,
            lineHeight: 24.0 / 18.0,
            textAlign: 0,
            fillPaintId: 1,
            boxWidth: 316.0,
            baselineMode: 1,
          ),
        ],
        effects: const <EffectData>[],
        compositions: const <CompositionData>[
          CompositionData(
            nameId: 0,
            width: 360,
            height: 360,
            nodes: <NodeData>[
              NodeData(id: 0, kind: NodeKind.group),
              NodeData(id: 1, kind: NodeKind.group, parentIndex: 0),
              NodeData(
                id: 2,
                kind: NodeKind.shape,
                parentIndex: 1,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
              NodeData(
                  id: 3, kind: NodeKind.text, parentIndex: 1, textConfigId: 0),
            ],
          ),
        ],
        animations: const <AnimationClipData>[
          AnimationClipData(
            nameId: 0,
            compositionIndex: 0,
            inPoint: 0,
            outPoint: 60,
            fps: 60,
            tracks: <TrackData>[],
          ),
        ],
        stateMachines: const <StateMachineData>[],
        liveFlexNodes: const <LiveFlexNodeData>[
          LiveFlexNodeData(
            compositionIndex: 0,
            nodeIndex: 1,
            parentFlexIndex: -1,
            rectGeometryIndex: 0,
            widthScaleType: 1, // fill responsive width
            heightScaleType: 2, // hug wrapped height
            baseWidth: 340.0,
            baseHeight: 60.0,
            padLeft: 12.0,
            padRight: 12.0,
            padTop: 12.0,
            padBottom: 12.0,
            textNodeIndex: 3,
          ),
        ],
      );

      final CompiledAnimation respAnim = await _compile(respDoc);
      final AnimationEvaluator respEval = AnimationEvaluator(respAnim);
      final AnimationRenderer respRenderer = AnimationRenderer(
        animation: respAnim,
        evaluator: respEval,
      );

      respEval.setLiveFlexRootSize(0, 340.0, 360.0);
      final double wideH = respEval.geometryParamOverrides[0]![3];
      expect(respEval.liveTextBoxWidths[(0, 3)], closeTo(316.0, 0.5));
      final Uint8List respWideRgba = await _renderRgba(respRenderer, 360, 360);

      respEval.setLiveFlexRootSize(0, 140.0, 360.0);
      final double narrowH = respEval.geometryParamOverrides[0]![3];
      expect(respEval.liveTextBoxWidths[(0, 3)], closeTo(116.0, 0.5));
      expect(narrowH, greaterThan(wideH + 60.0));
      final Uint8List respNarrowRgba =
          await _renderRgba(respRenderer, 360, 360);

      expect(respNarrowRgba, isNot(equals(respWideRgba)));
      expect(
        _countDarkPixels(respNarrowRgba, 360, x0: 148, y0: 0, x1: 360, y1: 360),
        0,
      );

      respEval.clearLiveFlexRootSize(0);
      expect(respEval.liveTextBoxWidths[(0, 3)], closeTo(336.0, 0.5));
      expect(
        respEval.geometryParamOverrides[0]![3],
        lessThanOrEqualTo(wideH + 1.0),
      );
    });

    test(
        'Programmatic setTextRunOverride persists across evaluateClip and triggers immediate reflow',
        () async {
      final CompiledAnimation anim =
          await _compile(_buildBottomAnchoredCardDoc());
      final AnimationEvaluator eval = AnimationEvaluator(anim);

      eval.evaluateClip(0, 0.0);
      final double baseH = eval.geometryParamOverrides[0]![3];

      eval.setTextRunOverride(
        0,
        0,
        'Programmatically injected multi-line body text that persists across clip evaluation frames without a ViewModel.',
        compositionIndex: 0,
      );
      final double immediateH = eval.geometryParamOverrides[0]![3];
      expect(immediateH, greaterThan(baseH + 60.0));

      eval.evaluateClip(0, 10.0);
      expect(eval.geometryParamOverrides[0]![3], closeTo(immediateH, 0.5));

      eval.clearTextRunOverride(0, 0, compositionIndex: 0);
      eval.evaluateClip(0, 11.0);
      expect(eval.geometryParamOverrides[0]![3], closeTo(baseH, 0.5));
    });

    test(
        'Asymmetric-padded hug-width LiveFlex text leaf aligns across full layout width',
        () async {
      for (final int textAlign in const <int>[0, 1, 2]) {
        final VectorAnimationData doc = VectorAnimationData(
          width: 400.0,
          height: 120.0,
          fps: 60.0,
          inPoint: 0.0,
          outPoint: 60.0,
          flags: CodecFlags.none,
          strings: const <String>['Root', 'Btn', 'Bg', 'Label', 'Hi'],
          images: const <ImageAssetData>[],
          shaders: const <ShaderData>[],
          effects: const <EffectData>[],
          stateMachines: const <StateMachineData>[],
          paints: const <PaintData>[
            PaintData(style: CodecPaintStyle.fill, color: 0xFF542108),
            PaintData(style: CodecPaintStyle.fill, color: 0xFFFFFFFF),
          ],
          geometries: <GeometryData>[
            GeometryData(
              kind: GeometryKind.rect,
              params:
                  Float32List.fromList(<double>[0.0, 0.0, 100.0, 48.0, 8.0]),
            ),
          ],
          textConfigs: <TextConfigData>[
            TextConfigData(
              textId: 4, // 'Hi'
              fontSize: 16.0,
              fillPaintId: 1,
              textAlign: textAlign,
              baselineMode: 1,
            ),
          ],
          compositions: const <CompositionData>[
            CompositionData(
              nameId: 0,
              width: 400.0,
              height: 120.0,
              nodes: <NodeData>[
                NodeData(id: 0, kind: NodeKind.group, nameId: 1),
                NodeData(
                  id: 1,
                  kind: NodeKind.shape,
                  parentIndex: 0,
                  nameId: 2,
                  geometryIds: <int>[0],
                  paintIds: <int>[0],
                ),
                NodeData(
                  id: 2,
                  kind: NodeKind.text,
                  parentIndex: 0,
                  nameId: 3,
                  textConfigId: 0,
                ),
              ],
            ),
          ],
          animations: const <AnimationClipData>[
            AnimationClipData(
              nameId: 0,
              inPoint: 0.0,
              outPoint: 60.0,
              fps: 60.0,
              tracks: <TrackData>[],
            ),
          ],
          liveFlexNodes: const <LiveFlexNodeData>[
            LiveFlexNodeData(
              compositionIndex: 0,
              nodeIndex: 0,
              parentFlexIndex: -1,
              rectGeometryIndex: 0,
              widthScaleType: 2, // hug
              heightScaleType: 2, // hug
              baseWidth: 100.0,
              baseHeight: 48.0,
              padLeft: 62.0,
              padRight: 0.0,
              textNodeIndex: 2,
            ),
          ],
        );

        final CompiledAnimation anim = await _compile(doc);
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        eval.evaluateClip(0, 0.0);

        final double w1 = eval.geometryParamOverrides[0]![2];
        expect(w1, greaterThan(62.0));
        final double expectedX1 = switch (textAlign) {
          1 => w1 * 0.5,
          2 => w1,
          _ => 0.0,
        };
        expect(eval.nodeStatesByComp[0][2].posX, closeTo(expectedX1, 0.5));

        eval.setTextRunOverride(0, 0, 'Register Now >', compositionIndex: 0);
        final double w2 = eval.geometryParamOverrides[0]![2];
        expect(w2, greaterThan(w1 + 80.0));
        final double expectedX2 = switch (textAlign) {
          1 => w2 * 0.5,
          2 => w2,
          _ => 0.0,
        };
        expect(eval.nodeStatesByComp[0][2].posX, closeTo(expectedX2, 0.5));
      }
    });
  });
}
