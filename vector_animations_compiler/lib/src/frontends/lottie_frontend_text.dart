// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _TextLayerSpec = ({
  String text,
  bool hasAnimatedKeyframes,
  double size,
  String? fontName,
  String fontFamily,
  String fontStyle,
  int lottieJustify,
  int irTextAlign,
  double glyphTrackingPx,
  double trackingPx,
  double lineHeightPx,
  double baselineShift,
  bool hasBox,
  double boxX,
  double boxY,
  double boxW,
  double boxH,
  bool strokeOverFill,
  int? fillPaintId,
  int? strokePaintId,
});

String _normalizeLottieText(String raw) => raw
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .replaceAll('\u0003', '\n');

void _compileTextLayer(
  Map<String, Object?> layer,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  final List<(double frame, Map<String, Object?> docMap)> textKeyframes =
      _extractTextDocumentKeyframes(layer);
  if (textKeyframes.isEmpty) return;

  final _TextLayerSpec spec = _buildTextLayerSpec(textKeyframes, ctx);
  final List<_TextAnimator> animators = _parseTextAnimators(layer);
  if (animators.isNotEmpty && spec.text.isNotEmpty) {
    _compileAnimatedTextLayer(
      spec,
      textKeyframes,
      animators,
      node,
      compIdx,
      ctx,
    );
    return;
  }

  _compileTextPayload(spec, textKeyframes, node, compIdx, ctx);
}

void _compileTextPayload(
  _TextLayerSpec spec,
  List<(double frame, Map<String, Object?> docMap)> textKeyframes,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  // H-LOT-3: Expand embedded Lottie vector glyphs (`chars`) into compile-time
  // vector shapes for static text layers so all 3 backends render text!
  if (!spec.hasAnimatedKeyframes &&
      ctx.glyphs.isNotEmpty &&
      spec.text.isNotEmpty &&
      _tryCompileVectorGlyphText(spec, node, compIdx, ctx)) {
    return;
  }

  // H-LOT-4: System-font text layout with accurate font weight/italic,
  // alignment, line height, tracking, stroke (`of` ordering), box width &
  // box height (`sz[1]`), box/baseline offset, and animated `t.d.k` keyframes.
  final List<int> emittedTextConfigIds =
      _compileSystemFontText(spec, node, compIdx, ctx);

  if (spec.hasAnimatedKeyframes) {
    _emitTextDocumentTracks(
      textKeyframes,
      emittedTextConfigIds,
      spec,
      compIdx,
      ctx,
    );
  }
}

void _emitTextDocumentTracks(
  List<(double frame, Map<String, Object?> docMap)> textKeyframes,
  List<int> emittedTextConfigIds,
  _TextLayerSpec spec,
  int compIdx,
  _LottieContext ctx,
) {
  for (final int tcId in emittedTextConfigIds) {
    ctx.anim.tracks.add(
      IrTrack(
        targetKind: TrackTargetKind.textRun,
        compositionIndex: compIdx,
        targetId: tcId << 6,
        property: AnimatedProperty.textValue,
        valueType: KeyframeValueType.intVal,
        keyframes: <IrKeyframe>[
          for (final (double frame, Map<String, Object?> dm) in textKeyframes)
            IrKeyframe(
              frame: frame,
              valueType: KeyframeValueType.intVal,
              interpolation: InterpolationMode.hold,
              stringValue: _normalizeLottieText((dm['t'] as String?) ?? ''),
            ),
        ],
      ),
    );
  }
  if (spec.fillPaintId != null) {
    _emitTextHoldColorTrack(textKeyframes, 'fc', spec.fillPaintId!, ctx);
  }
  if (spec.strokePaintId != null) {
    _emitTextHoldColorTrack(textKeyframes, 'sc', spec.strokePaintId!, ctx);
    _emitTextHoldStrokeWidthTrack(textKeyframes, spec.strokePaintId!, ctx);
  }
}

List<(double frame, Map<String, Object?> docMap)> _extractTextDocumentKeyframes(
  Map<String, Object?> layer,
) {
  final Map<String, Object?>? t = _asMapOrNull(layer['t']);
  final Map<String, Object?>? d = _asMapOrNull(t?['d']);
  final List<Object?> kList = _list(d?['k']);
  if (kList.isEmpty || kList.first is! Map<String, Object?>) {
    return const <(double, Map<String, Object?>)>[];
  }
  return <(double, Map<String, Object?>)>[
    for (final Object? rawKf in kList)
      if (rawKf case {'s': final Map<String, Object?> s})
        (_num(rawKf['t'], 0.0), s),
  ];
}

_TextLayerSpec _buildTextLayerSpec(
  List<(double frame, Map<String, Object?> docMap)> textKeyframes,
  _LottieContext ctx,
) {
  final Map<String, Object?> docMap = textKeyframes.first.$2;
  final double size = _num(docMap['s'], 16.0);
  final String? fontName = docMap['f'] as String?;
  final (String fontFamily, String fontStyle) =
      (fontName != null ? ctx.fontInfoByName[fontName] : null) ??
          (fontName ?? '', 'Regular');
  // Lottie justification (`j`): 0=left, 1=right, 2=center, 3..6=justify variants.
  // IrTextConfig.textAlign: 0 = left, 1 = center, 2 = right.
  final int lottieJustify = _int(docMap['j'], 0);
  final int irTextAlign = switch (lottieJustify) {
    1 || 4 => 2,
    2 || 5 => 1,
    _ => 0,
  };
  final double rawTracking = _num(docMap['tr'], 0.0);
  final List<Object?> psList = _list(docMap['ps']);
  final List<Object?> szList = _list(docMap['sz']);
  final bool hasBox = psList.length >= 2 && szList.length >= 2;

  int? fillPaintId;
  if (docMap['fc'] != null || textKeyframes.any((kf) => kf.$2['fc'] != null)) {
    fillPaintId = ctx.doc.paints.length;
    ctx.doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.fill,
        color: _colorFromArray(docMap['fc'], 0xFF000000),
      ),
    );
  }
  final double sw = _num(docMap['sw'], 0.0);
  final bool anyStroke = (docMap['sc'] != null && sw > 1e-4) ||
      textKeyframes.any(
        (kf) => kf.$2['sc'] != null && _num(kf.$2['sw'], 0.0) > 1e-4,
      );
  int? strokePaintId;
  if (anyStroke) {
    strokePaintId = ctx.doc.paints.length;
    ctx.doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.stroke,
        color: _colorFromArray(docMap['sc'], 0xFF000000),
        strokeWidth: sw,
      ),
    );
  }
  return (
    text: _normalizeLottieText((docMap['t'] as String?) ?? ''),
    hasAnimatedKeyframes: textKeyframes.length > 1,
    size: size,
    fontName: fontName,
    fontFamily: fontFamily,
    fontStyle: fontStyle,
    lottieJustify: lottieJustify,
    irTextAlign: irTextAlign,
    glyphTrackingPx: rawTracking / 10.0,
    trackingPx: rawTracking * size / 1000.0,
    lineHeightPx: _num(docMap['lh'], size * 1.2),
    baselineShift: _num(docMap['ls'], 0.0),
    hasBox: hasBox,
    boxX: hasBox ? _num(psList[0], 0.0) : 0.0,
    boxY: hasBox ? _num(psList[1], 0.0) : 0.0,
    boxW: hasBox ? _num(szList[0], 0.0) : 0.0,
    boxH: hasBox ? _num(szList[1], 0.0) : 0.0,
    strokeOverFill: docMap['of'] != false,
    fillPaintId: fillPaintId,
    strokePaintId: strokePaintId,
  );
}

_LottieGlyph? _lookupTextGlyph(
  _TextLayerSpec spec,
  String ch,
  _LottieContext ctx,
) =>
    ctx.glyphs[(spec.fontFamily, spec.fontStyle, ch)] ??
    ctx.glyphs[(spec.fontName ?? '', spec.fontStyle, ch)] ??
    ctx.glyphsByChar[ch];

bool _canCompileVectorGlyphs(_TextLayerSpec spec, _LottieContext ctx) {
  if (ctx.glyphs.isEmpty || spec.text.isEmpty) return false;
  bool hasNonSpace = false;
  for (int i = 0; i < spec.text.length; i++) {
    final String ch = spec.text[i];
    if (ch == '\n' || ch == ' ' || ch == '\t') continue;
    hasNonSpace = true;
    if (_lookupTextGlyph(spec, ch, ctx) == null) return false;
  }
  return hasNonSpace;
}

bool _tryCompileVectorGlyphText(
  _TextLayerSpec spec,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  if (!_canCompileVectorGlyphs(spec, ctx)) return false;

  node.kind = NodeKind.group;
  final List<int> textPaints = <int>[
    if (!spec.strokeOverFill && spec.strokePaintId != null) spec.strokePaintId!,
    if (spec.fillPaintId != null) spec.fillPaintId!,
    if (spec.strokeOverFill && spec.strokePaintId != null) spec.strokePaintId!,
  ];
  final List<String> lines = spec.text.split('\n');
  final double lineStartY = spec.hasBox ? (spec.boxY + spec.lineHeightPx) : 0.0;
  for (int li = 0; li < lines.length; li++) {
    _emitGlyphTextLine(
      lines[li],
      isLastLine: li == lines.length - 1,
      lineY: lineStartY + li * spec.lineHeightPx - spec.baselineShift,
      spec: spec,
      parentNodeId: node.id,
      textPaints: textPaints,
      compIdx: compIdx,
      ctx: ctx,
    );
  }
  return true;
}

double _glyphAdvancePx(
  _LottieGlyph? g,
  String ch,
  double fontScale,
  _TextLayerSpec spec, {
  required double extraSpaceGap,
  required double extraCharGap,
}) {
  final double adv =
      (g != null ? g.width : (ch == ' ' ? 25.0 : 50.0)) * fontScale;
  return adv +
      spec.glyphTrackingPx +
      (ch == ' ' ? extraSpaceGap : 0.0) +
      extraCharGap;
}

(double, double) _systemFontTextOffset(_TextLayerSpec spec) => (
      spec.boxX,
      (spec.hasBox ? (spec.boxY + spec.lineHeightPx) : 0.0) -
          spec.baselineShift,
    );

void _emitGlyphTextLine(
  String line, {
  required bool isLastLine,
  required double lineY,
  required _TextLayerSpec spec,
  required int parentNodeId,
  required List<int> textPaints,
  required int compIdx,
  required _LottieContext ctx,
}) {
  final IrComposition comp = ctx.doc.compositions[compIdx];
  final double fontScale = spec.size / 100.0;
  final (
    :double startX,
    :double extraSpaceGap,
    :double extraCharGap,
  ) = _layoutGlyphTextLineMetrics(line, spec, ctx, isLastLine: isLastLine);

  double cursorX = startX;
  for (int ci = 0; ci < line.length; ci++) {
    final String ch = line[ci];
    final _LottieGlyph? g = _lookupTextGlyph(spec, ch, ctx);
    if (g != null && g.shapes.isNotEmpty) {
      final int gNodeId = comp.nodes.length;
      comp.nodes.add(
        IrNode(
          id: gNodeId,
          kind: NodeKind.group,
          parentId: parentNodeId,
          transform: IrTransform(
            posX: cursorX,
            posY: lineY,
            scaleX: fontScale,
            scaleY: fontScale,
          ),
        ),
      );
      _compileShapeItems(
        g.shapes,
        gNodeId,
        compIdx,
        ctx,
        frontPaints: textPaints,
      );
    }
    cursorX += _glyphAdvancePx(
      g,
      ch,
      fontScale,
      spec,
      extraSpaceGap: extraSpaceGap,
      extraCharGap: extraCharGap,
    );
  }
}

({double startX, double extraSpaceGap, double extraCharGap})
    _layoutGlyphTextLineMetrics(
  String line,
  _TextLayerSpec spec,
  _LottieContext ctx, {
  required bool isLastLine,
}) {
  final double fontScale = spec.size / 100.0;
  double lineWidth = 0.0;
  int spaceCount = 0;
  for (int ci = 0; ci < line.length; ci++) {
    final String ch = line[ci];
    if (ch == ' ') spaceCount++;
    final _LottieGlyph? g = _lookupTextGlyph(spec, ch, ctx);
    final double rawW = g?.width ?? (ch == ' ' ? 25.0 : 50.0);
    lineWidth += rawW * fontScale + spec.glyphTrackingPx;
  }

  final int j = spec.lottieJustify;
  final bool wantsJustify =
      j == 6 || ((j == 3 || j == 4 || j == 5) && !isLastLine);
  if (spec.hasBox && spec.boxW > lineWidth + 1e-3 && wantsJustify) {
    final double slack = spec.boxW - lineWidth;
    if (spaceCount > 0) {
      return (
        startX: spec.boxX,
        extraSpaceGap: slack / spaceCount,
        extraCharGap: 0.0,
      );
    }
    return (
      startX: spec.boxX,
      extraSpaceGap: 0.0,
      extraCharGap: line.length > 1 ? slack / (line.length - 1) : 0.0,
    );
  }
  final double startX = switch (j) {
    1 || 4 => spec.boxX + spec.boxW - lineWidth,
    2 || 5 => spec.boxX + spec.boxW / 2.0 - lineWidth / 2.0,
    _ => spec.boxX,
  };
  return (startX: startX, extraSpaceGap: 0.0, extraCharGap: 0.0);
}

const List<(List<String>, int)> _kFontWeightHints = <(List<String>, int)>[
  (<String>['black', 'heavy'], 900),
  (<String>['extrabold', 'ultrabold'], 800),
  (<String>['semibold', 'demibold'], 600),
  (<String>['bold'], 700),
  (<String>['medium'], 500),
  (<String>['extralight', 'ultralight'], 200),
  (<String>['light'], 300),
  (<String>['thin'], 100),
];

int _inferFontWeight(String lowerStyle) {
  for (final (List<String> tokens, int weight) in _kFontWeightHints) {
    if (tokens.any(lowerStyle.contains)) return weight;
  }
  return 400;
}

int _addIrTextConfig(
  _LottieContext ctx,
  _TextLayerSpec spec, {
  required int? fillPaintId,
  required int? strokePaintId,
}) {
  final String lowerStyle =
      '${spec.fontName ?? ''} ${spec.fontStyle}'.toLowerCase();
  final int tcId = ctx.doc.textConfigs.length;
  ctx.doc.textConfigs.add(
    IrTextConfig(
      text: spec.text,
      fontFamily: spec.fontFamily.isNotEmpty ? spec.fontFamily : spec.fontName,
      fontSize: spec.size,
      fontWeight: _inferFontWeight(lowerStyle),
      italic: lowerStyle.contains('italic') || lowerStyle.contains('oblique'),
      letterSpacing: spec.trackingPx,
      lineHeight: spec.size > 1e-4 ? spec.lineHeightPx / spec.size : 1.2,
      textAlign: spec.irTextAlign,
      fillPaintId: fillPaintId,
      strokePaintId: strokePaintId,
      boxWidth: spec.boxW,
      boxHeight: spec.boxH,
    ),
  );
  return tcId;
}

List<int> _compileSystemFontText(
  _TextLayerSpec spec,
  IrNode node,
  int compIdx,
  _LottieContext ctx,
) {
  final (double offsetX, double offsetY) = _systemFontTextOffset(spec);
  final IrComposition comp = ctx.doc.compositions[compIdx];

  if (!spec.strokeOverFill &&
      spec.fillPaintId != null &&
      spec.strokePaintId != null) {
    // Fill-over-stroke (`of: false`) on system fonts: emit stroke-only text
    // child behind fill-only text child so fill renders on top of stroke.
    final int strokeTcId = _addIrTextConfig(
      ctx,
      spec,
      fillPaintId: null,
      strokePaintId: spec.strokePaintId,
    );
    final int fillTcId = _addIrTextConfig(
      ctx,
      spec,
      fillPaintId: spec.fillPaintId,
      strokePaintId: null,
    );
    node.kind = NodeKind.group;
    for (final int tcId in <int>[strokeTcId, fillTcId]) {
      _addOffsetTextChildNode(comp, node.id, tcId, (offsetX, offsetY));
    }
    return <int>[strokeTcId, fillTcId];
  }

  final int tcId = _addIrTextConfig(
    ctx,
    spec,
    fillPaintId: spec.fillPaintId,
    strokePaintId: spec.strokePaintId,
  );
  if (offsetX.abs() > 1e-4 || offsetY.abs() > 1e-4) {
    node.kind = NodeKind.group;
    _addOffsetTextChildNode(comp, node.id, tcId, (offsetX, offsetY));
  } else {
    node.textConfigId = tcId;
  }
  return <int>[tcId];
}

void _addOffsetTextChildNode(
  IrComposition comp,
  int parentId,
  int tcId,
  (double, double) offset,
) {
  final (double ox, double oy) = offset;
  comp.nodes.add(
    IrNode(
      id: comp.nodes.length,
      kind: NodeKind.text,
      parentId: parentId,
      textConfigId: tcId,
      transform: IrTransform(posX: ox, posY: oy),
    ),
  );
}

void _emitTextHoldColorTrack(
  List<(double frame, Map<String, Object?> docMap)> textKeyframes,
  String key,
  int paintId,
  _LottieContext ctx,
) {
  final List<IrKeyframe> kfs = <IrKeyframe>[];
  int? firstC;
  bool varies = false;
  for (final (double frame, Map<String, Object?> dm) in textKeyframes) {
    final int c = _colorFromArray(dm[key], 0xFF000000);
    firstC ??= c;
    if (c != firstC) varies = true;
    kfs.add(
      IrKeyframe(
        frame: frame,
        valueType: KeyframeValueType.color,
        interpolation: InterpolationMode.hold,
        colorValue: c,
      ),
    );
  }
  if (varies) {
    _addIrTrack(
      ctx,
      (kind: TrackTargetKind.paint, id: paintId, compIdx: 0),
      AnimatedProperty.color,
      KeyframeValueType.color,
      kfs,
    );
  }
}

void _emitTextHoldStrokeWidthTrack(
  List<(double frame, Map<String, Object?> docMap)> textKeyframes,
  int strokePaintId,
  _LottieContext ctx,
) {
  final List<IrKeyframe> swKfs = <IrKeyframe>[];
  double? firstSw;
  bool varies = false;
  for (final (double frame, Map<String, Object?> dm) in textKeyframes) {
    final double kSw = _num(dm['sw'], 0.0);
    firstSw ??= kSw;
    if ((kSw - firstSw).abs() > 1e-4) varies = true;
    swKfs.add(
      IrKeyframe(
        frame: frame,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.hold,
        scalarValue: kSw,
      ),
    );
  }
  if (varies) {
    _addIrTrack(
      ctx,
      (kind: TrackTargetKind.paint, id: strokePaintId, compIdx: 0),
      AnimatedProperty.strokeWidth,
      KeyframeValueType.scalar,
      swKfs,
    );
  }
}
