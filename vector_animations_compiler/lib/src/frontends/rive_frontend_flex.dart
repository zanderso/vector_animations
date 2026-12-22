// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

typedef _SolvedFlexBox = ({
  double x,
  double y,
  double w,
  double h,
  bool visible,
});

typedef _FlexMargins = ({double l, double r, double t, double b});

typedef _FlexContainerSpec = ({
  int? stId,
  bool isCol,
  bool isReverse,
  int alignType,
  int hAlign,
  int vAlign,
  int justifyMode,
  double cw,
  double ch,
  double padL,
  double padR,
  double padT,
  double padB,
  double gapH,
  double gapV,
  double innerW,
  double innerH,
});

typedef _FlexRelItem = ({
  int objIdx,
  double mw,
  double mh,
  double ml,
  double mr,
  double mt,
  double mb,
  bool mainFill,
  double flexGrow,
  double flexShrink,
  int alignSelf,
});

typedef _FlexEnv = ({
  List<_RivObject> abObjs,
  int sceneEnd,
  Map<int, List<int>> childrenOf,
  List<(double w, double h)> artboardSizes,
  IrDocument? doc,
  Map<int, _TtfMetrics> fontMetricsByRiveAssetId,
  Map<int, int> styleIdByOwner,
  Map<int, Map<int, Object>>? baseProps,
  Map<int, Map<int, Object>>? propOverrides,
  bool writeBack,
  Map<int, _SolvedFlexBox> solved,
  Set<int> hugVisiting,
});

Object? _flexPropOf(_FlexEnv env, int objIdx, int key) {
  final Map<int, Object>? ov = env.propOverrides?[objIdx];
  if (ov != null && ov.containsKey(key)) return ov[key];
  final Map<int, Object>? bp = env.baseProps?[objIdx];
  if (bp != null) return bp[key];
  return env.abObjs[objIdx].props[key];
}

int _flexU32(_FlexEnv env, int objIdx, int key, int def) {
  final Object? v = _flexPropOf(env, objIdx, key);
  return v is int ? v : def;
}

double _flexFlt(_FlexEnv env, int objIdx, int key, double def) {
  final Object? v = _flexPropOf(env, objIdx, key);
  return v is double ? v : (v is int ? v.toDouble() : def);
}

bool _flexHasProp(_FlexEnv env, int objIdx, int key) {
  final Map<int, Object>? ov = env.propOverrides?[objIdx];
  if (ov != null && ov.containsKey(key)) return true;
  final Map<int, Object>? bp = env.baseProps?[objIdx];
  if (bp != null) return bp.containsKey(key);
  return env.abObjs[objIdx].props.containsKey(key);
}

int? _flexStyleId(_FlexEnv env, int objIdx) {
  final int styleId = _flexU32(env, objIdx, RivePropKey.layoutStyleId, -1);
  if (styleId > 0 &&
      styleId < env.sceneEnd &&
      env.abObjs[styleId].typeKey == RiveTypeKey.layoutComponentStyle) {
    return styleId;
  }
  return env.styleIdByOwner[objIdx];
}

int _flexScaleType(_FlexEnv env, int objIdx, int propKey) {
  final int? sid = _flexStyleId(env, objIdx);
  return sid != null ? _flexU32(env, sid, propKey, 0) : 0;
}

_FlexMargins _flexMargins(_FlexEnv env, int? stId) {
  if (stId == null) return (l: 0.0, r: 0.0, t: 0.0, b: 0.0);
  return (
    l: _flexFlt(env, stId, 508, 0.0),
    r: _flexFlt(env, stId, 509, 0.0),
    t: _flexFlt(env, stId, 510, 0.0),
    b: _flexFlt(env, stId, 511, 0.0),
  );
}

double _alignAxisOffset(int align, double freeSpace) => switch (align) {
      1 => freeSpace * 0.5,
      2 => freeSpace,
      _ => 0.0,
    };

/// Returns `(hAlign, vAlign, justifyMode)` where `justifyMode` is:
/// `0 = normal`, `1 = spaceBetween`, `2 = spaceAround`, `3 = spaceEvenly`.
(int hAlign, int vAlign, int justifyMode) _decodeFlexAlign(
  int alignType, {
  int? explicitJustify,
}) {
  // LayoutAlignmentType: 0..2 top(L/C/R), 3..5 center(L/C/R),
  // 6..8 bottom(L/C/R), 9..11 spaceBetween(Start/Center/End),
  // 12..14 spaceAround(Start/Center/End), 15..17 spaceEvenly(Start/Center/End).
  final int h;
  final int v;
  int jm;
  if (alignType >= 9 && alignType <= 17) {
    final int offset = alignType - 9;
    final int cross = offset % 3;
    h = cross;
    v = cross;
    jm = (offset ~/ 3) + 1;
  } else {
    final int a = alignType.clamp(0, 8);
    h = a % 3;
    v = a ~/ 3;
    jm = 0;
  }
  if (explicitJustify != null && explicitJustify >= 3 && explicitJustify <= 5) {
    jm = explicitJustify - 2;
  }
  return (h, v, jm);
}

void _resizeMatchingChildRects(
  _FlexEnv env,
  int layoutObj,
  ({double origW, double origH, double mw, double mh}) dims,
) {
  if (dims.origW <= 1e-3 || dims.origH <= 1e-3) return;
  if ((dims.mw - dims.origW).abs() <= 0.5 &&
      (dims.mh - dims.origH).abs() <= 0.5) {
    return;
  }
  for (final int child in env.childrenOf[layoutObj] ?? const <int>[]) {
    if (env.abObjs[child].typeKey != RiveTypeKey.shape) continue;
    final double sx = env.abObjs[child].flt(RivePropKey.x, 0.0);
    final double sy = env.abObjs[child].flt(RivePropKey.y, 0.0);
    if (sx.abs() > 0.5 || sy.abs() > 0.5) continue;
    _resizeOriginZeroRects(env, child, dims);
  }
}

void _resizeOriginZeroRects(
  _FlexEnv env,
  int shapeObj,
  ({double origW, double origH, double mw, double mh}) dims,
) {
  for (final int sub in env.childrenOf[shapeObj] ?? const <int>[]) {
    if (env.abObjs[sub].typeKey != RiveTypeKey.rectangle) continue;
    final double ox = env.abObjs[sub].flt(RivePropKey.paramOriginX, 0.5);
    final double oy = env.abObjs[sub].flt(RivePropKey.paramOriginY, 0.5);
    if (ox.abs() > 0.01 || oy.abs() > 0.01) continue;
    final double rw = env.abObjs[sub].flt(RivePropKey.paramWidth, 0.0);
    final double rh = env.abObjs[sub].flt(RivePropKey.paramHeight, 0.0);
    if ((rw - dims.origW).abs() <= 0.5 && (rh - dims.origH).abs() <= 0.5) {
      env.abObjs[sub].props[RivePropKey.paramWidth] = dims.mw;
      env.abObjs[sub].props[RivePropKey.paramHeight] = dims.mh;
    }
  }
}

void _commitSolvedFlexBox(
  _FlexEnv env,
  int c,
  ({double x, double y, double w, double h}) box,
) {
  final bool clipEmpty = _flexU32(env, c, RivePropKey.layoutClip, 0) != 0 &&
      (box.w <= 1e-3 || box.h <= 1e-3);
  env.solved[c] = (
    x: box.x,
    y: box.y,
    w: box.w,
    h: box.h,
    visible: !clipEmpty,
  );
  if (!env.writeBack) return;
  final double origW = env.abObjs[c].flt(RivePropKey.width, 0.0);
  final double origH = env.abObjs[c].flt(RivePropKey.height, 0.0);
  env.abObjs[c].props[RivePropKey.x] = box.x;
  env.abObjs[c].props[RivePropKey.y] = box.y;
  env.abObjs[c].props[RivePropKey.width] = box.w;
  env.abObjs[c].props[RivePropKey.height] = box.h;
  _resizeMatchingChildRects(
    env,
    c,
    (origW: origW, origH: origH, mw: box.w, mh: box.h),
  );
}

(double sx, double sy) _computeNestedArtboardFitScale(
  bool isLeaf,
  int fit,
  double rx,
  double ry,
) {
  if (isLeaf) {
    // Rive Fit enum (`prop 538`): 0=fill, 1=contain, 2=cover,
    // 3=fitWidth, 4=fitHeight, 5=none, 6=scaleDown, 7=layout.
    return switch (fit) {
      0 => (rx, ry),
      1 => (math.min(rx, ry), math.min(rx, ry)),
      2 => (math.max(rx, ry), math.max(rx, ry)),
      3 => (rx, rx),
      4 => (ry, ry),
      6 => (math.min(1.0, math.min(rx, ry)), math.min(1.0, math.min(rx, ry))),
      _ => (1.0, 1.0),
    };
  }
  // Rive NestedArtboardLayout fit (`prop 667`):
  // 0=contain, 1=Fit.layout, 2=cover, 3=fitWidth, 4=fitHeight,
  // 5=none, 6=scaleDown, 7=fill.
  return switch (fit) {
    1 || 5 => (1.0, 1.0),
    2 => (math.max(rx, ry), math.max(rx, ry)),
    3 => (rx, rx),
    4 => (ry, ry),
    6 => (math.min(1.0, math.min(rx, ry)), math.min(1.0, math.min(rx, ry))),
    7 => (rx, ry),
    _ => (math.min(rx, ry), math.min(rx, ry)),
  };
}

void _solveNestedArtboardChild(
  _FlexEnv env,
  int c,
  _FlexContainerSpec spec,
) {
  final int targetAb = _flexU32(env, c, RivePropKey.nestedArtboardId, 0);
  if (targetAb < 0 || targetAb >= env.artboardSizes.length) return;
  final (double tw, double th) = env.artboardSizes[targetAb];
  if (tw <= 1e-3 || th <= 1e-3 || spec.innerW <= 1e-3 || spec.innerH <= 1e-3) {
    return;
  }
  final bool isLeaf = env.abObjs[c].typeKey == RiveTypeKey.nestedArtboardLeaf;
  final int fit = isLeaf
      ? _flexU32(env, c, RivePropKey.nestedLeafFit, 1)
      : _flexU32(env, c, RivePropKey.nestedLayoutFit, 0);
  final (double sx, double sy) = _computeNestedArtboardFitScale(
    isLeaf,
    fit,
    spec.innerW / tw,
    spec.innerH / th,
  );
  final double dw = tw * sx;
  final double dh = th * sy;
  final double baseX = isLeaf ? _flexFlt(env, c, RivePropKey.x, 0.0) : 0.0;
  final double baseY = isLeaf ? _flexFlt(env, c, RivePropKey.y, 0.0) : 0.0;
  final (int effH, int effV) =
      _resolveNestedArtboardAlign(env, c, isLeaf, spec);
  final double tx =
      baseX + spec.padL + _alignAxisOffset(effH, spec.innerW - dw);
  final double ty =
      baseY + spec.padT + _alignAxisOffset(effV, spec.innerH - dh);
  env.solved[c] = (x: tx, y: ty, w: dw, h: dh, visible: true);
  if (env.writeBack) {
    env.abObjs[c].props[RivePropKey.x] = tx;
    env.abObjs[c].props[RivePropKey.y] = ty;
    env.abObjs[c].props[RivePropKey.scaleX] = sx;
    env.abObjs[c].props[RivePropKey.scaleY] = sy;
  }
}

(int h, int v) _resolveNestedArtboardAlign(
  _FlexEnv env,
  int c,
  bool isLeaf,
  _FlexContainerSpec spec,
) {
  if (isLeaf) {
    final int a =
        _flexU32(env, c, RivePropKey.nestedLeafAlignment, 4).clamp(0, 8);
    return (a % 3, a ~/ 3);
  }
  if (_flexHasProp(env, c, RivePropKey.nestedLayoutAlignment)) {
    final int a =
        _flexU32(env, c, RivePropKey.nestedLayoutAlignment, 4).clamp(0, 8);
    return (a % 3, a ~/ 3);
  }
  return (spec.hAlign, spec.vAlign);
}

double _estimateFallbackTextLineWidth(
  String line,
  double fs,
  double ls, {
  int fontWeight = 400,
}) {
  if (line.isEmpty) return 0.0;
  double w = 0.0;
  for (int i = 0; i < line.length; i++) {
    final int cu = line.codeUnitAt(i);
    final double ratio = switch (cu) {
      32 => 0.28,
      105 ||
      108 ||
      73 ||
      106 ||
      116 ||
      102 ||
      114 ||
      49 ||
      46 ||
      44 ||
      58 ||
      59 ||
      33 ||
      124 ||
      39 =>
        0.36,
      87 || 77 || 37 || 64 || 109 || 119 => 0.90,
      >= 65 && <= 90 => 0.72,
      >= 48 && <= 57 => 0.62,
      _ => 0.59,
    };
    w += fs * ratio;
  }
  if (fontWeight >= 600) w *= 1.07;
  if (line.length > 1) w += (line.length - 1) * ls;
  return math.max(0.0, w);
}

String? _resolveVmTextValue(IrDocument doc, List<int> path) {
  if (path.length < 2 || path[0] >= doc.viewModels.length) return null;
  final int vmIdx = path[0];
  final int propIdx = path[1];
  final IrViewModelDef vm = doc.viewModels[vmIdx];
  if (propIdx < 0 || propIdx >= vm.properties.length) return null;
  final IrViewModelProperty pDef = vm.properties[propIdx];
  IrViewModelInstance? inst;
  for (final IrViewModelInstance cand in doc.viewModelInstances) {
    if (cand.viewModelIndex == vmIdx) {
      inst = cand;
      break;
    }
  }
  if (inst == null) return null;
  for (final IrViewModelInstanceValue val in inst.values) {
    if (val.propertyIndex != propIdx) continue;
    return _formatVmInstanceText(doc, pDef, val);
  }
  return null;
}

String? _formatVmInstanceText(
  IrDocument doc,
  IrViewModelProperty pDef,
  IrViewModelInstanceValue val,
) =>
    switch (pDef.kind) {
      ViewModelPropertyKind.string => val.stringValue,
      ViewModelPropertyKind.number => val.numberValue.round().toString(),
      ViewModelPropertyKind.enumVal
          when pDef.refIndex < doc.viewModelEnums.length &&
              val.intValue >= 0 &&
              val.intValue < doc.viewModelEnums[pDef.refIndex].values.length =>
        doc.viewModelEnums[pDef.refIndex].values[val.intValue],
      _ => null,
    };

String? _resolveDataBoundRunText(_FlexEnv env, int runObjIdx) {
  final IrDocument? doc = env.doc;
  if (doc == null || doc.viewModels.isEmpty) return null;
  for (final _RivObject db in env.abObjs[runObjIdx].dataBinds) {
    if (db.u32(586, -1) != RivePropKey.textRunText) continue;
    final String? text = _resolveVmTextValue(doc, db.pathIds(588));
    if (text != null) return text;
  }
  return null;
}

typedef _FlexTextStyleInfo = ({
  double fs,
  double ls,
  double lhPx,
  int fw,
  Map<int, double>? axisValues,
  int fontAssetId,
});

_FlexTextStyleInfo _extractFlexTextStyle(_FlexEnv env, int styleObjIdx) {
  final _RivObject so = env.abObjs[styleObjIdx];
  int fw = 400;
  Map<int, double>? axisValues;
  for (final int ax in env.childrenOf[styleObjIdx] ?? const <int>[]) {
    if (env.abObjs[ax].typeKey != RiveTypeKey.textStyleAxis) continue;
    final int axTag = env.abObjs[ax].u32(RivePropKey.textStyleAxisTag, 0);
    if (axTag == 0) continue;
    final double axVal =
        env.abObjs[ax].flt(RivePropKey.textStyleAxisValue, 0.0);
    (axisValues ??= <int, double>{})[axTag] = axVal;
    if (axTag == 0x77676874) fw = axVal.round();
  }
  return (
    fs: so.flt(RivePropKey.textStyleFontSize, 16.0),
    ls: so.flt(RivePropKey.textStyleLetterSpacing, 0.0),
    lhPx: so.flt(RivePropKey.textStyleLineHeight, -1.0),
    fw: fw,
    axisValues: axisValues,
    fontAssetId: so.u32(RivePropKey.textStyleFontAssetId, -1),
  );
}

int _countWrappedTextLines(
  List<String> paragraphs,
  double effWrapW,
  double Function(String) measureStr,
) {
  int wrappedLineCount = 0;
  for (final String para in paragraphs) {
    if (para.isEmpty) {
      wrappedLineCount++;
      continue;
    }
    // Rive's line_breaker wraps on whitespace boundaries (not ASCII hyphens).
    final List<String> spaceWords = para.split(' ');
    String curLine = '';
    for (final String w in spaceWords) {
      if (curLine.isEmpty) {
        curLine = w;
        continue;
      }
      final String cand = '$curLine $w';
      if (measureStr(cand) <= effWrapW + 0.05) {
        curLine = cand;
      } else {
        wrappedLineCount++;
        curLine = w;
      }
    }
    wrappedLineCount++;
  }
  return math.max(1, wrappedLineCount);
}

double _computeTextBlockHeight(
  double fixedH,
  double effWrapW,
  _FlexTextStyleInfo style,
  ({int lineCount, _TtfMetrics? ttf}) metrics,
) {
  if (fixedH > 0.0) return fixedH;
  final _TtfMetrics? ttf = metrics.ttf;
  if (effWrapW > 0.0 &&
      style.lhPx > 0.0 &&
      ttf != null &&
      ttf.ascentRatio > 0.0 &&
      ttf.descentRatio > 0.0) {
    final double rawAsc = ttf.ascentRatio * style.fs;
    final double baseline0 = rawAsc > style.lhPx ? style.lhPx : rawAsc;
    final double descRatio =
        ttf.descentRatio / (ttf.ascentRatio + ttf.descentRatio);
    return baseline0 +
        (metrics.lineCount - 1) * style.lhPx +
        style.lhPx * descRatio;
  }
  final double lineH = style.lhPx > 0.0 ? style.lhPx : style.fs * 1.25;
  return metrics.lineCount * lineH;
}

({String? text, bool isDataBound}) _readFlexTextRun(_FlexEnv env, int sc) {
  String? resolvedVmText;
  final bool isDataBound = env.abObjs[sc].dataBinds.isNotEmpty;
  if (isDataBound) {
    resolvedVmText = _resolveDataBoundRunText(env, sc);
  }
  final Object? ovStr = env.propOverrides?[sc]?[RivePropKey.textRunText];
  final String? s = (ovStr is String ? ovStr : null) ??
      resolvedVmText ??
      env.abObjs[sc].str(RivePropKey.textRunText);
  return (text: s, isDataBound: isDataBound);
}

({double w, double h, bool isDataBound, double fontSize, int lineCount})
    _measureSingleTextObject(_FlexEnv env, int textObjIdx, double? wrapWidth) {
  _FlexTextStyleInfo style = (
    fs: 16.0,
    ls: 0.0,
    lhPx: -1.0,
    fw: 400,
    axisValues: null,
    fontAssetId: -1,
  );
  bool hasStyle = false;
  bool isDataBound = false;
  final StringBuffer sb = StringBuffer();
  for (final int sc in env.childrenOf[textObjIdx] ?? const <int>[]) {
    final int stk = env.abObjs[sc].typeKey;
    if (stk == RiveTypeKey.textStyle && !hasStyle) {
      hasStyle = true;
      style = _extractFlexTextStyle(env, sc);
    } else if (stk == RiveTypeKey.textValueRun) {
      final run = _readFlexTextRun(env, sc);
      if (run.isDataBound) isDataBound = true;
      if (run.text != null) sb.write(run.text);
    }
  }
  String rawText = sb.toString();
  while (rawText.endsWith('\n') || rawText.endsWith('\r')) {
    rawText = rawText.substring(0, rawText.length - 1);
  }
  return _layoutMeasuredTextBlock(
    env,
    env.abObjs[textObjIdx],
    style,
    (rawText: rawText, isDataBound: isDataBound, wrapWidth: wrapWidth),
  );
}

double _measureTextLineWithFont(
  _TtfMetrics? ttf,
  _FlexTextStyleInfo style,
  String line,
) =>
    ttf != null
        ? ttf.measureLineWidth(
            line,
            style.fs,
            style.ls,
            fontWeight: style.fw,
            axisValues: style.axisValues,
          )
        : _estimateFallbackTextLineWidth(
            line,
            style.fs,
            style.ls,
            fontWeight: style.fw,
          );

double _measureUnwrappedTextWidth(
  List<String> lines,
  _TtfMetrics? ttf,
  _FlexTextStyleInfo style,
  ({bool isDataBound, bool hasDoc, String rawText}) ctx,
) {
  double tw = 0.0;
  for (final String line in lines) {
    final double lw = _measureTextLineWithFont(ttf, style, line);
    if (lw > tw) tw = lw;
  }
  if (ctx.isDataBound &&
      !ctx.hasDoc &&
      ctx.rawText.length <= 2 &&
      int.tryParse(ctx.rawText) != null) {
    return math.max(tw, 2.4 * 0.58 * style.fs);
  }
  return tw;
}

({double w, double h, bool isDataBound, double fontSize, int lineCount})
    _layoutMeasuredTextBlock(
  _FlexEnv env,
  _RivObject to,
  _FlexTextStyleInfo style,
  ({String rawText, bool isDataBound, double? wrapWidth}) input,
) {
  final int sizing = to.u32(RivePropKey.textSizing, 0);
  final double fixedW =
      (sizing == 1 || sizing == 2) ? to.flt(RivePropKey.textWidth, 0.0) : 0.0;
  final double fixedH = sizing == 2 ? to.flt(RivePropKey.textHeight, 0.0) : 0.0;
  final List<String> lines =
      input.rawText.isEmpty ? const <String>[''] : input.rawText.split('\n');
  final _TtfMetrics? ttf = style.fontAssetId >= 0
      ? env.fontMetricsByRiveAssetId[style.fontAssetId]
      : env.fontMetricsByRiveAssetId.values.firstOrNull;

  final double effWrapW = fixedW > 0.0
      ? fixedW
      : (input.wrapWidth != null && input.wrapWidth! > 0.0
          ? input.wrapWidth!
          : 0.0);
  final double tw;
  final int wrappedLineCount;
  if (effWrapW > 0.0) {
    tw = effWrapW;
    wrappedLineCount = _countWrappedTextLines(
      lines,
      effWrapW,
      (String line) => _measureTextLineWithFont(ttf, style, line),
    );
  } else {
    tw = _measureUnwrappedTextWidth(lines, ttf, style, (
      isDataBound: input.isDataBound,
      hasDoc: env.doc != null,
      rawText: input.rawText,
    ));
    wrappedLineCount = lines.length;
  }
  final double th = _computeTextBlockHeight(
    fixedH,
    effWrapW,
    style,
    (lineCount: wrappedLineCount, ttf: ttf),
  );
  return (
    w: tw,
    h: th,
    isDataBound: input.isDataBound,
    fontSize: style.fs,
    lineCount: wrappedLineCount,
  );
}

(double w, double h, bool isDataBound, double fontSize, int lineCount)
    _measureIntrinsicTextSize(
  _FlexEnv env,
  int containerObj, {
  double? wrapWidth,
}) {
  double maxW = 0.0;
  double maxH = 0.0;
  bool anyDataBound = false;
  double outFs = 16.0;
  int outLines = 1;
  for (final int child in env.childrenOf[containerObj] ?? const <int>[]) {
    if (env.abObjs[child].typeKey != RiveTypeKey.text) continue;
    final res = _measureSingleTextObject(env, child, wrapWidth);
    if (res.isDataBound) anyDataBound = true;
    if (res.w > maxW) maxW = res.w;
    if (res.h > maxH) maxH = res.h;
    outFs = res.fontSize;
    outLines = res.lineCount;
  }
  return (maxW, maxH, anyDataBound, outFs, outLines);
}

bool _isRelativeFlexChild(_FlexEnv env, int k) {
  final int? kst = _flexStyleId(env, k);
  if (kst == null) return true;
  return _flexU32(env, kst, RivePropKey.layoutDisplay, 0) == 0 &&
      _flexU32(env, kst, 597, 1) != 2;
}

({List<int> relKids, double nestedW, double nestedH}) _collectHugChildren(
  _FlexEnv env,
  int containerObj,
) {
  final List<int> cRelKids = <int>[];
  double nestedW = 0.0;
  double nestedH = 0.0;
  for (final int k in env.childrenOf[containerObj] ?? const <int>[]) {
    final int ktk = env.abObjs[k].typeKey;
    if (ktk == RiveTypeKey.layoutComponent) {
      if (_isRelativeFlexChild(env, k)) cRelKids.add(k);
      continue;
    }
    if (ktk != RiveTypeKey.nestedArtboardLayout) continue;
    final int tab = _flexU32(env, k, RivePropKey.nestedArtboardId, 0);
    if (tab < 0 || tab >= env.artboardSizes.length) continue;
    final (double tw, double th) = env.artboardSizes[tab];
    if (tw > nestedW) nestedW = tw;
    if (th > nestedH) nestedH = th;
  }
  return (relKids: cRelKids, nestedW: nestedW, nestedH: nestedH);
}

(double w, double h) _measureLeafHugSize(
  _FlexEnv env,
  int c,
  ({
    double rawW,
    double rawH,
    double padL,
    double padR,
    double padT,
    double padB,
    double nestedW,
    double nestedH,
    double? availW,
  }) info,
) {
  final bool hugW =
      _flexScaleType(env, c, RivePropKey.layoutWidthScaleType) == 2;
  final bool fillW =
      _flexScaleType(env, c, RivePropKey.layoutWidthScaleType) == 1;
  final double? wrapW = !hugW
      ? math.max(
          0.0,
          (fillW && info.availW != null ? info.availW! : info.rawW) -
              info.padL -
              info.padR,
        )
      : null;
  final (double tw, double th, bool isDataBound, double textFs, int lineCount) =
      _measureIntrinsicTextSize(env, c, wrapWidth: wrapW);
  if (tw > 0.0 || th > 0.0) {
    final double hw = info.padL + info.padR + tw;
    final bool validRawH = !isDataBound &&
        (wrapW == null || wrapW <= 0.0) &&
        lineCount == 1 &&
        info.rawH >= textFs * 0.8 &&
        info.rawH <= textFs * 2.0;
    return (hw, validRawH ? info.rawH : (info.padT + info.padB + th));
  }
  if (info.nestedW > 0.0 || info.nestedH > 0.0) {
    return (
      info.padL + info.padR + info.nestedW,
      info.padT + info.padB + info.nestedH
    );
  }
  return (info.rawW, info.rawH);
}

double _higherOf(double a, double b) => b > a ? b : a;

(double w, double h) _measureWrappedHugContent(
  List<({double ow, double oh})> childBoxes,
  bool cIsCol,
  ({double mainGap, double crossGap, double maxMain}) axis,
) {
  double curMain = 0.0;
  double curCross = 0.0;
  double maxLineMain = 0.0;
  double totalCross = 0.0;
  int lineCount = 0;
  int lineItems = 0;
  for (final box in childBoxes) {
    final (double im, double ic) = cIsCol ? (box.oh, box.ow) : (box.ow, box.oh);
    final double addMain = lineItems == 0 ? im : (axis.mainGap + im);
    if (lineItems > 0 && curMain + addMain > axis.maxMain + 0.5) {
      maxLineMain = _higherOf(maxLineMain, curMain);
      totalCross += curCross;
      lineCount++;
      curMain = im;
      curCross = ic;
      lineItems = 1;
      continue;
    }
    curMain += addMain;
    curCross = _higherOf(curCross, ic);
    lineItems++;
  }
  if (lineItems > 0) {
    maxLineMain = _higherOf(maxLineMain, curMain);
    totalCross += curCross;
    lineCount++;
  }
  if (lineCount > 1) totalCross += (lineCount - 1) * axis.crossGap;
  return cIsCol ? (totalCross, maxLineMain) : (maxLineMain, totalCross);
}

(double w, double h) _measureContainerHugChildren(
  _FlexEnv env,
  List<int> cRelKids,
  ({
    bool cIsCol,
    int cFlexWrap,
    double cPadL,
    double cPadR,
    double cPadT,
    double cPadB,
    double cGapH,
    double cGapV,
    double? availW,
    double? availH,
  }) cfg,
) {
  final double? cInnerMaxW = cfg.availW != null
      ? math.max(0.0, cfg.availW! - cfg.cPadL - cfg.cPadR)
      : null;
  final double? cInnerMaxH = cfg.availH != null
      ? math.max(0.0, cfg.availH! - cfg.cPadT - cfg.cPadB)
      : null;
  final List<({double ow, double oh})> childBoxes = <({double ow, double oh})>[
    for (final int k in cRelKids)
      _measureHugChildOuterBox(env, k, (maxW: cInnerMaxW, maxH: cInnerMaxH)),
  ];
  final double mainGap = cfg.cIsCol ? cfg.cGapV : cfg.cGapH;
  final double crossGap = cfg.cIsCol ? cfg.cGapH : cfg.cGapV;
  final double? maxMain = cfg.cIsCol ? cInnerMaxH : cInnerMaxW;
  if (cfg.cFlexWrap != 0 &&
      maxMain != null &&
      maxMain > 1e-3 &&
      cRelKids.length > 1) {
    final (double cw, double ch) = _measureWrappedHugContent(
      childBoxes,
      cfg.cIsCol,
      (mainGap: mainGap, crossGap: crossGap, maxMain: maxMain),
    );
    return (cfg.cPadL + cfg.cPadR + cw, cfg.cPadT + cfg.cPadB + ch);
  }
  double sumW = 0.0, maxW = 0.0, sumH = 0.0, maxH = 0.0;
  for (final box in childBoxes) {
    sumW += box.ow;
    if (box.ow > maxW) maxW = box.ow;
    sumH += box.oh;
    if (box.oh > maxH) maxH = box.oh;
  }
  if (cfg.cIsCol) {
    return (
      cfg.cPadL + cfg.cPadR + maxW,
      cfg.cPadT + cfg.cPadB + sumH + cfg.cGapV * (cRelKids.length - 1),
    );
  }
  return (
    cfg.cPadL + cfg.cPadR + sumW + cfg.cGapH * (cRelKids.length - 1),
    cfg.cPadT + cfg.cPadB + maxH,
  );
}

bool _isFillOrHug(int scaleType) => scaleType == 1 || scaleType == 2;

double? _availForFillAxis(int scaleType, double? maxSpan, double marginSum) =>
    (scaleType == 1 && maxSpan != null)
        ? math.max(0.0, maxSpan - marginSum)
        : null;

double _pickHugAxis(int scaleType, double raw, double sub) =>
    (scaleType == 2 || (scaleType == 1 && sub > 0.0)) ? sub : raw;

({double ow, double oh}) _measureHugChildOuterBox(
  _FlexEnv env,
  int k,
  ({double? maxW, double? maxH}) innerMax,
) {
  final _FlexMargins km = _flexMargins(env, _flexStyleId(env, k));
  double kw = _flexFlt(env, k, RivePropKey.width, 0.0);
  double kh = _flexFlt(env, k, RivePropKey.height, 0.0);
  final int ws = _flexScaleType(env, k, RivePropKey.layoutWidthScaleType);
  final int hs = _flexScaleType(env, k, RivePropKey.layoutHeightScaleType);
  if (_isFillOrHug(ws) || _isFillOrHug(hs)) {
    final (double subW, double subH) = _measureFlexHugSize(
      env,
      k,
      availW: _availForFillAxis(ws, innerMax.maxW, km.l + km.r),
      availH: _availForFillAxis(hs, innerMax.maxH, km.t + km.b),
    );
    kw = _pickHugAxis(ws, kw, subW);
    kh = _pickHugAxis(hs, kh, subH);
  }
  return (ow: kw + km.l + km.r, oh: kh + km.t + km.b);
}

(double w, double h) _measureFlexHugSize(
  _FlexEnv env,
  int c, {
  double? availW,
  double? availH,
}) {
  final double rawW = _flexFlt(env, c, RivePropKey.width, 0.0);
  final double rawH = _flexFlt(env, c, RivePropKey.height, 0.0);
  if (!env.hugVisiting.add(c)) return (rawW, rawH);
  try {
    final int? cStId = _flexStyleId(env, c);
    final int cFlexDir = cStId != null ? _flexU32(env, cStId, 598, 2) : 2;
    final double cPadL = cStId != null ? _flexFlt(env, cStId, 512, 0.0) : 0.0;
    final double cPadR = cStId != null ? _flexFlt(env, cStId, 513, 0.0) : 0.0;
    final double cPadT = cStId != null ? _flexFlt(env, cStId, 514, 0.0) : 0.0;
    final double cPadB = cStId != null ? _flexFlt(env, cStId, 515, 0.0) : 0.0;
    final kidsInfo = _collectHugChildren(env, c);

    double hw;
    double hh;
    if (kidsInfo.relKids.isEmpty) {
      (hw, hh) = _measureLeafHugSize(env, c, (
        rawW: rawW,
        rawH: rawH,
        padL: cPadL,
        padR: cPadR,
        padT: cPadT,
        padB: cPadB,
        nestedW: kidsInfo.nestedW,
        nestedH: kidsInfo.nestedH,
        availW: availW,
      ));
    } else {
      (hw, hh) = _measureContainerHugChildren(env, kidsInfo.relKids, (
        cIsCol: cFlexDir == 0 || cFlexDir == 1,
        cFlexWrap: cStId != null ? _flexU32(env, cStId, 604, 0) : 0,
        cPadL: cPadL,
        cPadR: cPadR,
        cPadT: cPadT,
        cPadB: cPadB,
        cGapH: cStId != null ? _flexFlt(env, cStId, 498, 0.0) : 0.0,
        cGapV: cStId != null ? _flexFlt(env, cStId, 499, 0.0) : 0.0,
        availW: availW,
        availH: availH,
      ));
    }
    return _clampHugToMaxBounds(env, cStId, hw, hh);
  } finally {
    env.hugVisiting.remove(c);
  }
}

(double w, double h) _clampHugToMaxBounds(
  _FlexEnv env,
  int? cStId,
  double hw,
  double hh,
) {
  if (cStId == null) return (hw, hh);
  double outW = hw;
  double outH = hh;
  if (_flexU32(env, cStId, 629, 0) == 1) {
    final double maxWLim = _flexFlt(env, cStId, 500, 0.0);
    if (maxWLim > 0.0 && outW > maxWLim) outW = maxWLim;
  }
  if (_flexU32(env, cStId, 630, 0) == 1) {
    final double maxHLim = _flexFlt(env, cStId, 501, 0.0);
    if (maxHLim > 0.0 && outH > maxHLim) outH = maxHLim;
  }
  return (outW, outH);
}

double _measureFlexChildAxis(
  _FlexEnv env,
  int c,
  ({
    int scaleType,
    int unit,
    double raw,
    double inner,
    double avail,
    bool isHeight,
    double? hugAvailW,
    double? hugAvailH,
  }) axis,
) {
  if (axis.scaleType == 1) return axis.avail;
  if (axis.unit == 2) {
    return axis.raw > 0 ? axis.inner * (axis.raw / 100.0) : 0.0;
  }
  if (axis.scaleType != 2) return axis.raw;
  final (double hw, double hh) = _measureFlexHugSize(
    env,
    c,
    availW: axis.hugAvailW,
    availH: axis.hugAvailH,
  );
  if (axis.isHeight) return hh > 0.0 ? hh : axis.raw;
  return hw > 0.0 ? hw : (axis.raw > 0.0 ? axis.raw : axis.avail);
}

(double w, double h) _measureFlexChild(
  _FlexEnv env,
  int c,
  _FlexContainerSpec spec,
  _FlexMargins m,
) {
  final int? cstId = _flexStyleId(env, c);
  final int wu = cstId != null ? _flexU32(env, cstId, 607, 1) : 1;
  final int hu = cstId != null ? _flexU32(env, cstId, 608, 1) : 1;
  final double rawW = _flexFlt(env, c, RivePropKey.width, 0.0);
  final double rawH = _flexFlt(env, c, RivePropKey.height, 0.0);
  final double availW = math.max(0.0, spec.innerW - m.l - m.r);
  final double availH = math.max(0.0, spec.innerH - m.t - m.b);
  final double mw = _measureFlexChildAxis(env, c, (
    scaleType: _flexScaleType(env, c, RivePropKey.layoutWidthScaleType),
    unit: wu,
    raw: rawW,
    inner: spec.innerW,
    avail: availW,
    isHeight: false,
    hugAvailW: availW > 0.0 ? availW : null,
    hugAvailH: null,
  ));
  final double mh = _measureFlexChildAxis(env, c, (
    scaleType: _flexScaleType(env, c, RivePropKey.layoutHeightScaleType),
    unit: hu,
    raw: rawH,
    inner: spec.innerH,
    avail: availH,
    isHeight: true,
    hugAvailW: mw > 0.0 ? mw : (availW > 0.0 ? availW : null),
    hugAvailH: availH > 0.0 ? availH : null,
  ));
  return (mw, mh);
}

(double cursor, double stepGap) _computeFlexLineJustify(
  _FlexContainerSpec spec,
  int count,
  ({
    double rawMainSum,
    double totalMainWithGap,
    double availMain,
    double gap
  }) m,
) {
  final double free = m.availMain - m.rawMainSum;
  if (free > 0.0) {
    if (spec.justifyMode == 1 && count > 1) return (0.0, free / (count - 1));
    if (spec.justifyMode == 2 && count >= 1) {
      final double slot = free / count;
      return (slot * 0.5, slot);
    }
    if (spec.justifyMode == 3 && count >= 1) {
      final double slot = free / (count + 1);
      return (slot, slot);
    }
  }
  final int mainAlign = spec.isCol ? spec.vAlign : spec.hAlign;
  return (_alignAxisOffset(mainAlign, m.availMain - m.totalMainWithGap), m.gap);
}

int _resolveFlexCrossAlign(int alignSelf, int defaultCrossAlign) =>
    switch (alignSelf) {
      1 || 4 => 0, // flexStart / stretch
      2 => 1, // center
      3 => 2, // flexEnd
      _ => defaultCrossAlign,
    };

_FlexRelItem _withResizedFlexMain(
  _FlexRelItem it,
  bool isCol,
  double newMain,
) =>
    (
      objIdx: it.objIdx,
      mw: isCol ? it.mw : newMain,
      mh: isCol ? newMain : it.mh,
      ml: it.ml,
      mr: it.mr,
      mt: it.mt,
      mb: it.mb,
      mainFill: it.mainFill,
      flexGrow: it.flexGrow,
      flexShrink: it.flexShrink,
      alignSelf: it.alignSelf,
    );

_FlexRelItem _measureSingleRelativeFlexItem(
  _FlexEnv env,
  int c,
  _FlexContainerSpec spec,
) {
  final int? cstId = _flexStyleId(env, c);
  final _FlexMargins m = _flexMargins(env, cstId);
  final (double mw, double mh) = _measureFlexChild(env, c, spec, m);
  final bool mainFill = _flexScaleType(
        env,
        c,
        spec.isCol
            ? RivePropKey.layoutHeightScaleType
            : RivePropKey.layoutWidthScaleType,
      ) ==
      1;
  final double authoredGrow = cstId != null
      ? math.max(0.0, _flexFlt(env, cstId, RivePropKey.layoutFlexGrow, 0.0))
      : 0.0;
  final double effGrow = mainFill && authoredGrow <= 0.0 ? 1.0 : authoredGrow;
  final double authoredShrink = cstId != null
      ? math.max(0.0, _flexFlt(env, cstId, RivePropKey.layoutFlexShrink, 0.0))
      : 0.0;
  final int alignSelf =
      cstId != null ? _flexU32(env, cstId, RivePropKey.layoutAlignSelf, 0) : 0;
  return (
    objIdx: c,
    mw: mainFill && !spec.isCol ? 0.0 : mw,
    mh: mainFill && spec.isCol ? 0.0 : mh,
    ml: m.l,
    mr: m.r,
    mt: m.t,
    mb: m.b,
    mainFill: mainFill,
    flexGrow: effGrow,
    flexShrink: authoredShrink,
    alignSelf: alignSelf,
  );
}

({
  List<_FlexRelItem> items,
  double baseMainSum,
  double totalGrow,
}) _measureRelativeFlexItems(
  _FlexEnv env,
  List<int> relLayoutKids,
  _FlexContainerSpec spec,
) {
  final List<_FlexRelItem> items = <_FlexRelItem>[];
  double baseMainSum = 0.0;
  double totalGrow = 0.0;
  for (final int c in relLayoutKids) {
    final _FlexRelItem it = _measureSingleRelativeFlexItem(env, c, spec);
    items.add(it);
    totalGrow += it.flexGrow;
    baseMainSum +=
        spec.isCol ? (it.mh + it.mt + it.mb) : (it.mw + it.ml + it.mr);
  }
  return (items: items, baseMainSum: baseMainSum, totalGrow: totalGrow);
}

void _applyFlexGrowAndShrink(
  List<_FlexRelItem> items,
  bool isCol,
  ({
    double availMain,
    double totalGap,
    double baseMainSum,
    double totalGrow,
    int flexWrap,
  }) cfg,
) {
  if (cfg.totalGrow > 1e-6) {
    final double freeMain =
        math.max(0.0, cfg.availMain - cfg.totalGap - cfg.baseMainSum);
    for (int i = 0; i < items.length; i++) {
      final _FlexRelItem it = items[i];
      if (it.flexGrow <= 1e-6) continue;
      final double base = isCol ? it.mh : it.mw;
      items[i] = _withResizedFlexMain(
        it,
        isCol,
        base + freeMain * (it.flexGrow / cfg.totalGrow),
      );
    }
  }
  if (cfg.flexWrap != 0 || cfg.availMain <= 1e-3) return;
  _applyFlexShrink(items, isCol, cfg.availMain, cfg.totalGap);
}

({double overflow, double weightedShrink}) _computeFlexOverflow(
  List<_FlexRelItem> items,
  bool isCol,
  double availMain,
  double totalGap,
) {
  double curMainTotal = totalGap;
  double weightedShrink = 0.0;
  for (final _FlexRelItem it in items) {
    final double sz = isCol ? it.mh : it.mw;
    curMainTotal += sz + (isCol ? it.mt + it.mb : it.ml + it.mr);
    if (it.flexShrink > 1e-6 && sz > 1e-6) {
      weightedShrink += it.flexShrink * sz;
    }
  }
  return (overflow: curMainTotal - availMain, weightedShrink: weightedShrink);
}

void _applyFlexShrink(
  List<_FlexRelItem> items,
  bool isCol,
  double availMain,
  double totalGap,
) {
  final (:double overflow, :double weightedShrink) =
      _computeFlexOverflow(items, isCol, availMain, totalGap);
  if (overflow <= 1e-3 || weightedShrink <= 1e-6) return;
  for (int i = 0; i < items.length; i++) {
    final _FlexRelItem it = items[i];
    final double sz = isCol ? it.mh : it.mw;
    if (it.flexShrink <= 1e-6 || sz <= 1e-6) continue;
    final double shrunk =
        math.max(0.0, sz - overflow * (it.flexShrink * sz / weightedShrink));
    items[i] = _withResizedFlexMain(it, isCol, shrunk);
  }
}

List<({List<int> indices, double mainWithGap, double crossSize})>
    _partitionWrappedFlexLines(
  List<_FlexRelItem> items,
  bool isCol,
  double availMain,
  double gap,
) {
  final List<({List<int> indices, double mainWithGap, double crossSize})>
      lines = <({List<int> indices, double mainWithGap, double crossSize})>[];
  List<int> curLine = <int>[];
  double curMain = 0.0;
  double curCross = 0.0;
  for (int i = 0; i < items.length; i++) {
    final _FlexRelItem it = items[i];
    final double im = isCol ? (it.mh + it.mt + it.mb) : (it.mw + it.ml + it.mr);
    final double ic = isCol ? (it.mw + it.ml + it.mr) : (it.mh + it.mt + it.mb);
    final double addMain = curLine.isEmpty ? im : (gap + im);
    if (curLine.isNotEmpty && curMain + addMain > availMain + 0.5) {
      lines.add((indices: curLine, mainWithGap: curMain, crossSize: curCross));
      curLine = <int>[i];
      curMain = im;
      curCross = ic;
    } else {
      curLine.add(i);
      curMain += addMain;
      if (ic > curCross) curCross = ic;
    }
  }
  if (curLine.isNotEmpty) {
    lines.add((indices: curLine, mainWithGap: curMain, crossSize: curCross));
  }
  return lines;
}

double _placeSingleFlexItem(
  _FlexEnv env,
  _FlexContainerSpec spec,
  _FlexRelItem it,
  ({
    double cursor,
    double stepGap,
    double lineCross,
    double crossCursor,
    double availMain,
  }) pos,
) {
  double mw = it.mw;
  double mh = it.mh;
  if (it.alignSelf == 4) {
    if (spec.isCol) {
      mw = math.max(0.0, pos.lineCross - it.ml - it.mr);
    } else {
      mh = math.max(0.0, pos.lineCross - it.mt - it.mb);
    }
  }
  final double cx;
  final double cy;
  final double nextCursor;
  if (spec.isCol) {
    cy = spec.isReverse
        ? spec.padT + (pos.availMain - pos.cursor - it.mb - mh)
        : spec.padT + pos.cursor + it.mt;
    final int effH = _resolveFlexCrossAlign(it.alignSelf, spec.hAlign);
    cx = spec.padL +
        pos.crossCursor +
        it.ml +
        _alignAxisOffset(effH, pos.lineCross - it.ml - it.mr - mw);
    nextCursor = pos.cursor + mh + it.mt + it.mb + pos.stepGap;
  } else {
    cx = spec.isReverse
        ? spec.padL + (pos.availMain - pos.cursor - it.mr - mw)
        : spec.padL + pos.cursor + it.ml;
    final int effV = _resolveFlexCrossAlign(it.alignSelf, spec.vAlign);
    cy = spec.padT +
        pos.crossCursor +
        it.mt +
        _alignAxisOffset(effV, pos.lineCross - it.mt - it.mb - mh);
    nextCursor = pos.cursor + mw + it.ml + it.mr + pos.stepGap;
  }
  _commitSolvedFlexBox(env, it.objIdx, (x: cx, y: cy, w: mw, h: mh));
  _layoutFlexContainer(env, it.objIdx, mw, mh);
  return nextCursor;
}

void _placeFlexLine(
  _FlexEnv env,
  _FlexContainerSpec spec,
  List<_FlexRelItem> items,
  ({
    List<int> indices,
    double mainWithGap,
    double lineCross,
    double crossCursor,
    double availMain,
    double gap,
  }) line,
) {
  double rawItemMainSum = 0.0;
  for (final int idx in line.indices) {
    final _FlexRelItem it = items[idx];
    rawItemMainSum +=
        spec.isCol ? (it.mh + it.mt + it.mb) : (it.mw + it.ml + it.mr);
  }
  var (double cursor, double stepGap) = _computeFlexLineJustify(
    spec,
    line.indices.length,
    (
      rawMainSum: rawItemMainSum,
      totalMainWithGap: line.mainWithGap,
      availMain: line.availMain,
      gap: line.gap,
    ),
  );
  for (final int idx in line.indices) {
    cursor = _placeSingleFlexItem(env, spec, items[idx], (
      cursor: cursor,
      stepGap: stepGap,
      lineCross: line.lineCross,
      crossCursor: line.crossCursor,
      availMain: line.availMain,
    ));
  }
}

void _layoutWrappedFlexLines(
  _FlexEnv env,
  _FlexContainerSpec spec,
  List<_FlexRelItem> items,
  ({double availMain, double gap}) axis,
) {
  final lines =
      _partitionWrappedFlexLines(items, spec.isCol, axis.availMain, axis.gap);
  final double crossGap = spec.isCol ? spec.gapH : spec.gapV;
  double totalCross = 0.0;
  for (int li = 0; li < lines.length; li++) {
    totalCross += lines[li].crossSize + (li > 0 ? crossGap : 0.0);
  }
  final double availCross = spec.isCol ? spec.innerW : spec.innerH;
  final int crossAlign = spec.isCol ? spec.hAlign : spec.vAlign;
  double crossCursor = _alignAxisOffset(crossAlign, availCross - totalCross);
  for (final line in lines) {
    _placeFlexLine(env, spec, items, (
      indices: line.indices,
      mainWithGap: line.mainWithGap,
      lineCross: line.crossSize,
      crossCursor: crossCursor,
      availMain: axis.availMain,
      gap: axis.gap,
    ));
    crossCursor += line.crossSize + crossGap;
  }
}

void _layoutRelativeFlexChildren(
  _FlexEnv env,
  List<int> relLayoutKids,
  _FlexContainerSpec spec,
) {
  if (relLayoutKids.isEmpty) return;
  final double gap = spec.isCol ? spec.gapV : spec.gapH;
  final double totalGap = gap * math.max(0, relLayoutKids.length - 1);
  final double availMain = spec.isCol ? spec.innerH : spec.innerW;
  final measured = _measureRelativeFlexItems(env, relLayoutKids, spec);
  final int flexWrap =
      spec.stId != null ? _flexU32(env, spec.stId!, 604, 0) : 0;
  _applyFlexGrowAndShrink(measured.items, spec.isCol, (
    availMain: availMain,
    totalGap: totalGap,
    baseMainSum: measured.baseMainSum,
    totalGrow: measured.totalGrow,
    flexWrap: flexWrap,
  ));

  if (flexWrap != 0 && relLayoutKids.length > 1 && availMain > 1e-3) {
    _layoutWrappedFlexLines(
      env,
      spec,
      measured.items,
      (availMain: availMain, gap: gap),
    );
    return;
  }

  double mainSum = 0.0;
  for (final _FlexRelItem it in measured.items) {
    mainSum += spec.isCol ? (it.mh + it.mt + it.mb) : (it.mw + it.ml + it.mr);
  }
  _placeFlexLine(env, spec, measured.items, (
    indices: <int>[for (int i = 0; i < measured.items.length; i++) i],
    mainWithGap: mainSum + totalGap,
    lineCross: spec.isCol ? spec.innerW : spec.innerH,
    crossCursor: 0.0,
    availMain: availMain,
    gap: gap,
  ));
}

({bool hasStart, bool hasEnd, double start, double end}) _resolveAbsoluteInsets(
  _FlexEnv env,
  int? cstId,
  double containerSpan,
  ({int startUnitKey, int endUnitKey, int startValKey, int endValKey}) keys,
) {
  if (cstId == null) {
    return (hasStart: false, hasEnd: false, start: 0.0, end: 0.0);
  }
  final int uS = _flexU32(env, cstId, keys.startUnitKey, 0);
  final int uE = _flexU32(env, cstId, keys.endUnitKey, 0);
  final bool bothZero = uS == 0 && uE == 0;
  final bool hasS = uS == 1 ||
      uS == 2 ||
      (bothZero && _flexHasProp(env, cstId, keys.startValKey));
  final bool hasE = uE == 1 ||
      uE == 2 ||
      (bothZero && _flexHasProp(env, cstId, keys.endValKey));
  final double rawS = _flexFlt(env, cstId, keys.startValKey, 0.0);
  final double rawE = _flexFlt(env, cstId, keys.endValKey, 0.0);
  return (
    hasStart: hasS,
    hasEnd: hasE,
    start: uS == 2 ? containerSpan * (rawS / 100.0) : rawS,
    end: uE == 2 ? containerSpan * (rawE / 100.0) : rawE,
  );
}

double _positionAbsoluteAxis(
  ({bool hasStart, bool hasEnd, double start, double end}) insets,
  ({double marginStart, double marginEnd, double size}) item,
  ({double span, double padStart, double innerSpan, int align}) container,
) {
  if (insets.hasEnd && !insets.hasStart) {
    return container.span - insets.end - item.size - item.marginEnd;
  }
  if (insets.hasStart) return insets.start + item.marginStart;
  return container.padStart +
      item.marginStart +
      _alignAxisOffset(
        container.align,
        container.innerSpan - item.marginStart - item.marginEnd - item.size,
      );
}

void _layoutAbsoluteFlexChild(
  _FlexEnv env,
  int c,
  _FlexContainerSpec spec,
) {
  final int? cstId = _flexStyleId(env, c);
  final _FlexMargins m = _flexMargins(env, cstId);
  final (double rawMw, double rawMh) = _measureFlexChild(env, c, spec, m);
  final hIn = _resolveAbsoluteInsets(env, cstId, spec.cw, (
    startUnitKey: 621,
    endUnitKey: 622,
    startValKey: RivePropKey.layoutPosLeft,
    endValKey: RivePropKey.layoutPosRight,
  ));
  final vIn = _resolveAbsoluteInsets(env, cstId, spec.ch, (
    startUnitKey: 623,
    endUnitKey: 624,
    startValKey: RivePropKey.layoutPosTop,
    endValKey: RivePropKey.layoutPosBottom,
  ));
  final int wu = cstId != null ? _flexU32(env, cstId, 607, 1) : 1;
  final int hu = cstId != null ? _flexU32(env, cstId, 608, 1) : 1;
  final bool stretchW = hIn.hasStart &&
      hIn.hasEnd &&
      (wu == 3 ||
          _flexScaleType(env, c, RivePropKey.layoutWidthScaleType) == 1);
  final bool stretchH = vIn.hasStart &&
      vIn.hasEnd &&
      (hu == 3 ||
          _flexScaleType(env, c, RivePropKey.layoutHeightScaleType) == 1);
  final double mw = stretchW
      ? math.max(0.0, spec.cw - hIn.start - hIn.end - m.l - m.r)
      : rawMw;
  final double mh = stretchH
      ? math.max(0.0, spec.ch - vIn.start - vIn.end - m.t - m.b)
      : rawMh;
  final int cAlign = cstId != null
      ? _flexU32(env, cstId, 632, spec.alignType)
      : spec.alignType;
  final (int chA, int cvA, int _) = _decodeFlexAlign(cAlign);
  final double cx = _positionAbsoluteAxis(
    hIn,
    (marginStart: m.l, marginEnd: m.r, size: mw),
    (span: spec.cw, padStart: spec.padL, innerSpan: spec.innerW, align: chA),
  );
  final double cy = _positionAbsoluteAxis(
    vIn,
    (marginStart: m.t, marginEnd: m.b, size: mh),
    (span: spec.ch, padStart: spec.padT, innerSpan: spec.innerH, align: cvA),
  );
  _commitSolvedFlexBox(env, c, (x: cx, y: cy, w: mw, h: mh));
  _layoutFlexContainer(env, c, mw, mh);
}

void _layoutHiddenFlexChild(_FlexEnv env, int c) {
  final double hidRawW = _flexFlt(env, c, RivePropKey.width, 0.0);
  final double hidRawH = _flexFlt(env, c, RivePropKey.height, 0.0);
  final bool hugW =
      _flexScaleType(env, c, RivePropKey.layoutWidthScaleType) == 2;
  final bool hugH =
      _flexScaleType(env, c, RivePropKey.layoutHeightScaleType) == 2;
  final (double hidHugW, double hidHugH) =
      (hugW || hugH) ? _measureFlexHugSize(env, c) : (hidRawW, hidRawH);
  _layoutFlexContainer(
    env,
    c,
    hugW ? hidHugW : hidRawW,
    hugH ? hidHugH : hidRawH,
  );
  env.solved[c] = (x: 0.0, y: 0.0, w: 0.0, h: 0.0, visible: false);
  if (env.writeBack) {
    env.abObjs[c].props[RivePropKey.width] = 0.0;
    env.abObjs[c].props[RivePropKey.height] = 0.0;
  }
}

_FlexContainerSpec _readFlexContainerSpec(
  _FlexEnv env,
  int ownerObj,
  double cw,
  double ch,
) {
  final int? stId = _flexStyleId(env, ownerObj);
  final int flexDir = stId != null ? _flexU32(env, stId, 598, 2) : 2;
  final int alignType = stId != null ? _flexU32(env, stId, 632, 0) : 0;
  final int? explicitJustify = (stId != null &&
          _flexHasProp(env, stId, RivePropKey.layoutJustifyContent))
      ? _flexU32(env, stId, RivePropKey.layoutJustifyContent, 0)
      : null;
  final (int hAlign, int vAlign, int justifyMode) =
      _decodeFlexAlign(alignType, explicitJustify: explicitJustify);
  final double padL = stId != null ? _flexFlt(env, stId, 512, 0.0) : 0.0;
  final double padR = stId != null ? _flexFlt(env, stId, 513, 0.0) : 0.0;
  final double padT = stId != null ? _flexFlt(env, stId, 514, 0.0) : 0.0;
  final double padB = stId != null ? _flexFlt(env, stId, 515, 0.0) : 0.0;
  return (
    stId: stId,
    isCol: flexDir == 0 || flexDir == 1,
    isReverse: flexDir == 1 || flexDir == 3,
    alignType: alignType,
    hAlign: hAlign,
    vAlign: vAlign,
    justifyMode: justifyMode,
    cw: cw,
    ch: ch,
    padL: padL,
    padR: padR,
    padT: padT,
    padB: padB,
    gapH: stId != null ? _flexFlt(env, stId, 498, 0.0) : 0.0,
    gapV: stId != null ? _flexFlt(env, stId, 499, 0.0) : 0.0,
    innerW: math.max(0.0, cw - padL - padR),
    innerH: math.max(0.0, ch - padT - padB),
  );
}

void _scaleNSlicerChild(_FlexEnv env, int c, _FlexContainerSpec spec) {
  final double sw = _flexFlt(env, c, 697, 0.0);
  final double sh = _flexFlt(env, c, 698, 0.0);
  if (env.writeBack &&
      sw > 1e-3 &&
      sh > 1e-3 &&
      spec.innerW > 1e-3 &&
      spec.innerH > 1e-3) {
    env.abObjs[c].props[RivePropKey.scaleX] = spec.innerW / sw;
    env.abObjs[c].props[RivePropKey.scaleY] = spec.innerH / sh;
  }
}

void _classifyLayoutComponentChild(
  _FlexEnv env,
  int c,
  ({List<int> rel, List<int> abs, List<int> hidden}) buckets,
) {
  final int? cstId = _flexStyleId(env, c);
  if (cstId != null &&
      _flexU32(env, cstId, RivePropKey.layoutDisplay, 0) != 0) {
    buckets.hidden.add(c);
  } else if (cstId != null && _flexU32(env, cstId, 597, 1) == 2) {
    buckets.abs.add(c);
  } else {
    buckets.rel.add(c);
  }
}

void _layoutFlexContainer(_FlexEnv env, int ownerObj, double cw, double ch) {
  final _FlexContainerSpec spec = _readFlexContainerSpec(env, ownerObj, cw, ch);
  final buckets = (rel: <int>[], abs: <int>[], hidden: <int>[]);

  for (final int c in env.childrenOf[ownerObj] ?? const <int>[]) {
    switch (env.abObjs[c].typeKey) {
      case RiveTypeKey.layoutComponent:
        _classifyLayoutComponentChild(env, c, buckets);
      case RiveTypeKey.nSlicer:
        _scaleNSlicerChild(env, c, spec);
      case RiveTypeKey.nestedArtboardLayout:
      case RiveTypeKey.nestedArtboardLeaf:
        _solveNestedArtboardChild(env, c, spec);
    }
  }

  _layoutRelativeFlexChildren(env, buckets.rel, spec);
  for (final int c in buckets.abs) {
    _layoutAbsoluteFlexChild(env, c, spec);
  }
  for (final int c in buckets.hidden) {
    _layoutHiddenFlexChild(env, c);
  }
}

extension _RiveFrontendFlex on RiveFrontend {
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
    final Map<int, _SolvedFlexBox> solved = <int, _SolvedFlexBox>{};
    bool hasAnyLayout = false;
    final Map<int, int> styleIdByOwner = <int, int>{};
    for (int i = 1; i < sceneEnd; i++) {
      final _RivObject o = abObjs[i];
      if (o.typeKey == RiveTypeKey.layoutComponent ||
          o.typeKey == RiveTypeKey.nestedArtboardLayout ||
          o.typeKey == RiveTypeKey.nestedArtboardLeaf) {
        hasAnyLayout = true;
      } else if (o.typeKey == RiveTypeKey.layoutComponentStyle) {
        styleIdByOwner.putIfAbsent(o.u32(RivePropKey.parentId, 0), () => i);
      }
    }
    if (!hasAnyLayout) return solved;

    final _FlexEnv env = (
      abObjs: abObjs,
      sceneEnd: sceneEnd,
      childrenOf: childrenOf,
      artboardSizes: artboardSizes,
      doc: doc,
      fontMetricsByRiveAssetId: fontMetricsByRiveAssetId,
      styleIdByOwner: styleIdByOwner,
      baseProps: baseProps,
      propOverrides: propOverrides,
      writeBack: writeBack,
      solved: solved,
      hugVisiting: <int>{},
    );
    _layoutFlexContainer(env, 0, artboardWidth, artboardHeight);
    return solved;
  }
}
