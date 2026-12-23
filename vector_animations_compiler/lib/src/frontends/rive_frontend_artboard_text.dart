// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

typedef _BuiltTextInfo = ({
  int textConfigId,
  double fontSize,
  int align,
  double anchorX,
  double anchorY,
});

typedef _ResolvedTextStyle = ({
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
});

_BuiltTextInfo? _buildTextConfigForObj(_ArtboardCtx ctx, int textObjIdx) {
  final _RivObject to = ctx.abObjs[textObjIdx];
  final List<int> runObjs =
      ctx.idx.textRunsByTextObj[textObjIdx] ?? const <int>[];
  final List<int> styleObjs =
      ctx.idx.textStylesByTextObj[textObjIdx] ?? const <int>[];

  final collected = _collectBuiltTextRuns(ctx, runObjs, styleObjs);
  if (collected.fullText.isEmpty || !collected.anyRenderableRun) return null;

  final _ResolvedTextStyle primary =
      _resolveTextStyle(ctx, collected.firstStyleObjIdx, styleObjs);
  final bool anyExtraFills =
      collected.anyExtraFills || primary.extraFillPaintIds.isNotEmpty;
  final layout =
      _resolveTextBoxAndAlignment(ctx, to, collected.fullText, primary);

  final int cfgId = ctx.doc.textConfigs.length;
  int runSlot = 0;
  for (final int rIdx in runObjs) {
    if (ctx.abObjs[rIdx].str(RivePropKey.textRunText) != null) {
      ctx.textConfigRunByRunObj[rIdx] = (cfgId, runSlot++);
    }
  }
  final bool emitMultiRun = collected.builtRuns.length > 1 ||
      primary.blurSigma > 1e-3 ||
      anyExtraFills;
  ctx.doc.textConfigs.add(
    IrTextConfig(
      text: collected.fullText,
      fontFamily: primary.fontFamily,
      fontSize: primary.fontSize,
      fontWeight: primary.fontWeight,
      italic: primary.italic,
      letterSpacing: primary.letterSpacing,
      lineHeight: primary.lineHeight,
      textAlign: layout.codecAlign,
      fillPaintId: primary.fillPaintId,
      strokePaintId: primary.strokePaintId,
      boxWidth: layout.boxWidth,
      boxHeight: layout.boxHeight,
      verticalAlign: layout.verticalAlign,
      baselineMode: to.u32(RivePropKey.textOrigin, 0) == 1 ? 0 : 1,
      overflow: to.u32(RivePropKey.textOverflow, 0).clamp(0, 3),
      runs: emitMultiRun ? collected.builtRuns : null,
    ),
  );
  return (
    textConfigId: cfgId,
    fontSize: primary.fontSize,
    align: layout.codecAlign,
    anchorX: layout.anchorX,
    anchorY: layout.anchorY,
  );
}

({
  String fullText,
  List<IrTextRun> builtRuns,
  int? firstStyleObjIdx,
  bool anyExtraFills,
  bool anyRenderableRun,
}) _collectBuiltTextRuns(
  _ArtboardCtx ctx,
  List<int> runObjs,
  List<int> styleObjs,
) {
  final StringBuffer sb = StringBuffer();
  final List<IrTextRun> builtRuns = <IrTextRun>[];
  int? firstStyleObjIdx;
  bool anyExtraFills = false;
  bool anyRenderableRun = false;
  for (final int rIdx in runObjs) {
    final String? s = ctx.abObjs[rIdx].str(RivePropKey.textRunText);
    final int rStyleIdx = ctx.abObjs[rIdx].u32(RivePropKey.textRunStyleId, -1);
    firstStyleObjIdx ??= rStyleIdx;
    if (s == null) continue;
    final _ResolvedTextStyle st = _resolveTextStyle(ctx, rStyleIdx, styleObjs);
    if (!st.missingExternalFont) anyRenderableRun = true;
    sb.write(s);
    if (st.extraFillPaintIds.isNotEmpty) anyExtraFills = true;
    builtRuns.add(
      IrTextRun(
        text: s,
        fontFamily: st.fontFamily,
        fontSize: st.fontSize,
        fontWeight: st.fontWeight,
        italic: st.italic,
        letterSpacing: st.letterSpacing,
        fillPaintId: st.fillPaintId,
        strokePaintId: st.strokePaintId,
        blurSigma: st.blurSigma,
        extraFillPaintIds: st.extraFillPaintIds,
        extraFillBlurSigmas: st.extraFillBlurSigmas,
      ),
    );
  }
  return (
    fullText: sb.toString(),
    builtRuns: builtRuns,
    firstStyleObjIdx: firstStyleObjIdx,
    anyExtraFills: anyExtraFills,
    anyRenderableRun: anyRenderableRun,
  );
}

_ResolvedTextStyle _resolveTextStyle(
  _ArtboardCtx ctx,
  int? styleIdx,
  List<int> styleObjs,
) {
  int? resolvedIdx = styleIdx;
  if (resolvedIdx == null ||
      resolvedIdx <= 0 ||
      resolvedIdx >= ctx.sceneEnd ||
      ctx.abObjs[resolvedIdx].typeKey != RiveTypeKey.textStyle) {
    resolvedIdx = styleObjs.isNotEmpty ? styleObjs.first : null;
  }
  if (resolvedIdx == null) {
    return (
      fontFamily: null,
      missingExternalFont: false,
      fontSize: 16.0,
      fontWeight: 400,
      italic: false,
      letterSpacing: 0.0,
      lineHeight: 0.0,
      fillPaintId: null,
      strokePaintId: null,
      blurSigma: 0.0,
      extraFillPaintIds: <int>[],
      extraFillBlurSigmas: <double>[],
    );
  }
  final _RivObject sto = ctx.abObjs[resolvedIdx];
  final double fontSize = sto.flt(RivePropKey.textStyleFontSize, 16.0);
  final double letterSpacing = sto.flt(RivePropKey.textStyleLetterSpacing, 0.0);
  final double lhPx = sto.flt(RivePropKey.textStyleLineHeight, -1.0);
  final double lineHeight =
      (lhPx > 0.0 && fontSize > 0.0) ? lhPx / fontSize : 0.0;
  final ({int weight, bool italic}) axes =
      _readTextStyleVariationAxes(ctx, resolvedIdx);
  final int fontAssetId = sto.u32(RivePropKey.textStyleFontAssetId, -1);
  final String? fontFamily =
      fontAssetId >= 0 ? ctx.fontNameByRiveAssetId[fontAssetId] : null;
  final bool missingExternalFont = fontAssetId >= 0 && fontFamily == null;
  final ({
    int? fillPaintId,
    double blurSigma,
    List<int> extraFillPaintIds,
    List<double> extraFillBlurSigmas,
  }) fills = _resolveTextStyleFills(ctx, resolvedIdx);
  final List<int> sStrokes =
      ctx.idx.strokesByContainerObj[resolvedIdx] ?? const <int>[];
  final int? strokePaintId =
      sStrokes.isNotEmpty ? _buildPaintForObj(ctx, sStrokes.first) : null;

  return (
    fontFamily: fontFamily,
    missingExternalFont: missingExternalFont,
    fontSize: fontSize,
    fontWeight: axes.weight,
    italic: axes.italic,
    letterSpacing: letterSpacing,
    lineHeight: lineHeight,
    fillPaintId: fills.fillPaintId,
    strokePaintId: strokePaintId,
    blurSigma: fills.blurSigma,
    extraFillPaintIds: fills.extraFillPaintIds,
    extraFillBlurSigmas: fills.extraFillBlurSigmas,
  );
}

({int weight, bool italic}) _readTextStyleVariationAxes(
  _ArtboardCtx ctx,
  int styleObjIdx,
) {
  int fontWeight = 400;
  bool italic = false;
  for (final int axObj
      in ctx.idx.textStyleAxesByStyleObj[styleObjIdx] ?? const <int>[]) {
    final int tag = ctx.abObjs[axObj].u32(RivePropKey.textStyleAxisTag, 0);
    final double val =
        ctx.abObjs[axObj].flt(RivePropKey.textStyleAxisValue, 0.0);
    if (tag == 0x77676874) {
      fontWeight = val.round().clamp(100, 900);
    } else if (tag == 0x6974616C && val >= 0.5) {
      italic = true;
    }
  }
  return (weight: fontWeight, italic: italic);
}

({
  int? fillPaintId,
  double blurSigma,
  List<int> extraFillPaintIds,
  List<double> extraFillBlurSigmas,
}) _resolveTextStyleFills(_ArtboardCtx ctx, int styleObjIdx) {
  int? fillPaintId;
  double blurSigma = 0.0;
  final List<int> extraFillPaintIds = <int>[];
  final List<double> extraFillBlurSigmas = <double>[];
  for (final int fObj
      in ctx.idx.fillsByContainerObj[styleObjIdx] ?? const <int>[]) {
    final int? pid = _buildPaintForObj(ctx, fObj);
    if (pid == null) continue;
    double fBlur = 0.0;
    final int? featherObj = ctx.idx.featherByPaintObj[fObj];
    if (featherObj != null) {
      final double fStr =
          ctx.abObjs[featherObj].flt(RivePropKey.featherStrength, 12.0);
      if (fStr > 1e-3) fBlur = fStr * 0.5;
    }
    if (fillPaintId == null) {
      fillPaintId = pid;
      blurSigma = fBlur;
    } else {
      extraFillPaintIds.add(pid);
      extraFillBlurSigmas.add(fBlur);
    }
  }
  return (
    fillPaintId: fillPaintId,
    blurSigma: blurSigma,
    extraFillPaintIds: extraFillPaintIds,
    extraFillBlurSigmas: extraFillBlurSigmas,
  );
}

({
  int codecAlign,
  double boxWidth,
  double boxHeight,
  int verticalAlign,
  double anchorX,
  double anchorY,
}) _resolveTextBoxAndAlignment(
  _ArtboardCtx ctx,
  _RivObject to,
  String fullText,
  _ResolvedTextStyle primary,
) {
  final int textParentObj = to.u32(RivePropKey.parentId, 0);
  final bool parentIsLayout = textParentObj > 0 &&
      textParentObj < ctx.sceneEnd &&
      ctx.abObjs[textParentObj].typeKey == RiveTypeKey.layoutComponent;
  final int sizing = to.u32(RivePropKey.textSizing, 0);
  final double boxWidth = _resolveTextBoxWidth(
    ctx,
    to,
    sizing,
    textParentObj,
    parentIsLayout,
  );
  final double boxHeight =
      sizing == 2 ? to.flt(RivePropKey.textHeight, 0.0) : 0.0;
  final int verticalAlign = switch (to.u32(RivePropKey.textVerticalAlign, 0)) {
    2 => 1,
    1 => 2,
    _ => 0,
  };
  final double textOriginX = to.flt(RivePropKey.textOriginX, 0.0);
  final double textOriginY = to.flt(RivePropKey.textOriginY, 0.0);
  int codecAlign = switch (to.u32(RivePropKey.textAlign, 0)) {
    2 => 1,
    1 => 2,
    _ => 0,
  };
  double originAnchorX = 0.0;
  if (boxWidth > 0.0) {
    if (textOriginX.abs() > 1e-4) originAnchorX = boxWidth * textOriginX;
  } else if (!parentIsLayout) {
    codecAlign = _originXToCodecAlign(textOriginX, fallback: 0);
  } else if (textOriginX.abs() > 1e-4) {
    codecAlign = _originXToCodecAlign(textOriginX, fallback: codecAlign);
  } else if (!fullText.contains('\n')) {
    codecAlign = _maybeResolveHugParentAlign(ctx, textParentObj) ?? codecAlign;
  }

  final double originAnchorY = _resolveTextOriginAnchorY(
    textOriginY: textOriginY,
    boxHeight: boxHeight,
    fullText: fullText,
    primary: primary,
  );
  return (
    codecAlign: codecAlign,
    boxWidth: boxWidth,
    boxHeight: boxHeight,
    verticalAlign: verticalAlign,
    anchorX: originAnchorX,
    anchorY: originAnchorY,
  );
}

double _resolveTextOriginAnchorY({
  required double textOriginY,
  required double boxHeight,
  required String fullText,
  required _ResolvedTextStyle primary,
}) {
  if (textOriginY.abs() <= 1e-4) return 0.0;
  if (boxHeight > 0.0) return boxHeight * textOriginY;
  if (primary.fontSize <= 0.0) return 0.0;
  final int lineCount = fullText.split('\n').length;
  final double lineH =
      (primary.lineHeight > 0.0 ? primary.lineHeight : 1.2) * primary.fontSize;
  return lineCount * lineH * textOriginY;
}

int _originXToCodecAlign(double textOriginX, {required int fallback}) {
  if ((textOriginX - 0.5).abs() < 0.01) return 1;
  if ((textOriginX - 1.0).abs() < 0.01) return 2;
  return fallback;
}

double _resolveTextBoxWidth(
  _ArtboardCtx ctx,
  _RivObject to,
  int sizing,
  int textParentObj,
  bool parentIsLayout,
) {
  final double boxWidth =
      (sizing == 1 || sizing == 2) ? to.flt(RivePropKey.textWidth, 0.0) : 0.0;
  if (boxWidth > 0.0 || !parentIsLayout) return boxWidth;
  final int pStyleId = _layoutStyleIdFor(ctx, textParentObj);
  final int pWMode = pStyleId > 0
      ? ctx.abObjs[pStyleId].u32(RivePropKey.layoutWidthScaleType, 0)
      : 0;
  if (pWMode == 2) return boxWidth;
  final double pw = ctx.abObjs[textParentObj].flt(RivePropKey.width, 0.0);
  final double pPadL = pStyleId > 0 ? ctx.abObjs[pStyleId].flt(512, 0.0) : 0.0;
  final double pPadR = pStyleId > 0 ? ctx.abObjs[pStyleId].flt(513, 0.0) : 0.0;
  final double innerPw = pw - pPadL - pPadR;
  return innerPw > 1e-3 ? innerPw : boxWidth;
}

int? _maybeResolveHugParentAlign(_ArtboardCtx ctx, int textParentObj) {
  final int pStyleId = _layoutStyleIdFor(ctx, textParentObj);
  if (pStyleId <= 0) return null;
  final _RivObject pStyle = ctx.abObjs[pStyleId];
  if (pStyle.u32(RivePropKey.layoutWidthScaleType, 0) != 2) return null;
  if (pStyle.flt(512, 0.0).abs() > 1e-3 || pStyle.flt(513, 0.0).abs() > 1e-3) {
    return null;
  }
  final int gpObj = ctx.abObjs[textParentObj].u32(RivePropKey.parentId, 0);
  final int gpStyleId = (gpObj > 0 &&
          gpObj < ctx.sceneEnd &&
          ctx.abObjs[gpObj].typeKey == RiveTypeKey.layoutComponent)
      ? _layoutStyleIdFor(ctx, gpObj)
      : -1;
  final int gpAlign = gpStyleId > 0 ? ctx.abObjs[gpStyleId].u32(632, 0) : 0;
  return gpAlign >= 9 && gpAlign <= 11 ? 1 : (gpAlign.clamp(0, 8) % 3);
}

int _layoutStyleIdFor(_ArtboardCtx ctx, int layoutObjIdx) {
  final int id = ctx.abObjs[layoutObjIdx].u32(
    RivePropKey.layoutStyleId,
    ctx.idx.layoutStyleByOwnerObj[layoutObjIdx] ?? -1,
  );
  return (id > 0 && id < ctx.sceneEnd) ? id : -1;
}

void _applyTextNodeTransform(
  _ArtboardCtx ctx,
  int objIdx,
  int parentObjIdx,
  IrTransform tf,
  _BuiltTextInfo textInfo, {
  required bool useParentVAlign,
}) {
  final bool inLayoutOrigin = parentObjIdx > 0 &&
      ctx.abObjs[parentObjIdx].typeKey == RiveTypeKey.layoutComponent &&
      tf.posX == 0.0 &&
      tf.posY == 0.0;
  if (!inLayoutOrigin) {
    if (textInfo.anchorX != 0.0 || textInfo.anchorY != 0.0) {
      tf.anchorX += textInfo.anchorX;
      tf.anchorY += textInfo.anchorY;
    }
    return;
  }
  final double pw = ctx.abObjs[parentObjIdx].flt(RivePropKey.width, 0.0);
  double ph = ctx.abObjs[parentObjIdx].flt(RivePropKey.height, 0.0);
  final int pStyleId = _layoutStyleIdFor(ctx, parentObjIdx);
  final pad = _readLayoutPadding(ctx, pStyleId);
  if (ph <= 1e-3 && textInfo.fontSize > 0.0) {
    ph = textInfo.fontSize * 1.25 + pad.t + pad.b;
  }
  final double innerPw = math.max(0.0, pw - pad.l - pad.r);
  final double innerPh = math.max(0.0, ph - pad.t - pad.b);
  final bool hasTextBox =
      ctx.doc.textConfigs[textInfo.textConfigId].boxWidth > 0.0;
  final bool pIsHugW = pStyleId > 0 &&
      ctx.abObjs[pStyleId].u32(RivePropKey.layoutWidthScaleType, 0) == 2;
  tf.posX = _resolveLayoutTextPosX(
    hasTextBox: hasTextBox,
    pIsHugW: pIsHugW,
    align: textInfo.align,
    pw: pw,
    innerPw: innerPw,
    pPadL: pad.l,
    pPadR: pad.r,
    currentX: tf.posX,
  );
  final bool pIsHugH = pStyleId > 0 &&
      ctx.abObjs[pStyleId].u32(RivePropKey.layoutHeightScaleType, 0) == 2;
  if (!ctx.keyed.keyedTransformObjIds.contains(objIdx) &&
      !(hasTextBox && pIsHugH)) {
    final double extraY = _resolveLayoutTextExtraY(
      ctx,
      pStyleId,
      innerPh,
      textInfo.fontSize,
      useParentVAlign: useParentVAlign,
    );
    tf.posY = pad.t + extraY;
  } else if (pad.t != 0.0) {
    tf.posY = pad.t;
  }
}

({double l, double r, double t, double b}) _readLayoutPadding(
  _ArtboardCtx ctx,
  int styleId,
) {
  if (styleId <= 0) return (l: 0.0, r: 0.0, t: 0.0, b: 0.0);
  final _RivObject so = ctx.abObjs[styleId];
  return (
    l: so.flt(512, 0.0),
    r: so.flt(513, 0.0),
    t: so.flt(514, 0.0),
    b: so.flt(515, 0.0),
  );
}

double _resolveLayoutTextPosX({
  required bool hasTextBox,
  required bool pIsHugW,
  required int align,
  required double pw,
  required double innerPw,
  required double pPadL,
  required double pPadR,
  required double currentX,
}) {
  if (hasTextBox) return pPadL != 0.0 ? pPadL : currentX;
  if (pIsHugW && pw > 0.0) {
    return switch (align) {
      1 => pw * 0.5,
      2 => pw,
      _ => 0.0,
    };
  }
  if (align == 1 && pw > 0.0) return pPadL + innerPw * 0.5;
  if (align == 2 && pw > 0.0) return pw - pPadR;
  return pPadL != 0.0 ? pPadL : currentX;
}

double _resolveLayoutTextExtraY(
  _ArtboardCtx ctx,
  int pStyleId,
  double innerPh,
  double fontSize, {
  required bool useParentVAlign,
}) {
  final double lineH = fontSize * 1.2;
  if (innerPh <= lineH) return 0.0;
  if (!useParentVAlign) return (innerPh - lineH) * 0.5;
  final int pAlignType = pStyleId > 0 ? ctx.abObjs[pStyleId].u32(632, 0) : 0;
  final int pVAlign = pAlignType >= 9 && pAlignType <= 11
      ? (pAlignType - 9)
      : (pAlignType.clamp(0, 8) ~/ 3);
  return switch (pVAlign) {
    1 => (innerPh - lineH) * 0.5,
    2 => innerPh - lineH,
    _ => 0.0,
  };
}
