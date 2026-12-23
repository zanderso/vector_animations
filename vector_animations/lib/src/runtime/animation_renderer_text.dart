// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_renderer.dart';

final class _TextLayout {
  const _TextLayout({
    required this.configId,
    required this.tc,
    required this.align,
    required this.effectiveBoxW,
    required this.hasBox,
    required this.layoutWidth,
    required this.layoutWidthQ,
    required this.hasOverflowClip,
    required this.overflowEllipsis,
    required this.overflowMaxLines,
  });

  factory _TextLayout.create(
    int configId,
    TextConfigData tc,
    double? liveBoxW,
  ) {
    final ui.TextAlign align = switch (tc.textAlign) {
      1 => ui.TextAlign.center,
      2 => ui.TextAlign.right,
      _ => ui.TextAlign.left,
    };
    final double effectiveBoxW =
        (liveBoxW != null && liveBoxW > 0.0) ? liveBoxW : tc.boxWidth;
    final bool hasBox = effectiveBoxW > 0.0;
    final double layoutWidth = hasBox ? effectiveBoxW : double.infinity;
    final bool hasOverflowClip = (tc.overflow == 1 ||
            tc.overflow == 2 ||
            (tc.overflow == 3 && tc.boxHeight > 0.0)) &&
        (effectiveBoxW > 0.0 || tc.boxHeight > 0.0);
    final String? overflowEllipsis =
        (tc.overflow == 3 && hasBox) ? '\u2026' : null;
    final int? overflowMaxLines =
        overflowEllipsis != null ? _computeOverflowMaxLines(tc) : null;
    return _TextLayout(
      configId: configId,
      tc: tc,
      align: align,
      effectiveBoxW: effectiveBoxW,
      hasBox: hasBox,
      layoutWidth: layoutWidth,
      layoutWidthQ: hasBox ? (layoutWidth * 10.0).round() : -1,
      hasOverflowClip: hasOverflowClip,
      overflowEllipsis: overflowEllipsis,
      overflowMaxLines: overflowMaxLines,
    );
  }

  final int configId;
  final TextConfigData tc;
  final ui.TextAlign align;
  final double effectiveBoxW;
  final bool hasBox;
  final double layoutWidth;
  final int layoutWidthQ;
  final bool hasOverflowClip;
  final String? overflowEllipsis;
  final int? overflowMaxLines;

  ui.ParagraphStyle createParagraphStyle() => ui.ParagraphStyle(
        textAlign: hasBox ? align : ui.TextAlign.left,
        fontSize: tc.fontSize,
        maxLines: overflowMaxLines,
        ellipsis: overflowEllipsis,
      );

  double? get multiRunHeight =>
      tc.lineHeight > 0.0 && (hasBox || tc.baselineMode == 0)
          ? tc.lineHeight
          : null;

  double alignedDx(double intrinsicWidth) => hasBox
      ? 0.0
      : switch (tc.textAlign) {
          1 => -intrinsicWidth / 2.0,
          2 => -intrinsicWidth,
          _ => 0.0,
        };

  String prepareTrailingSpaces(String s, {bool isLastRun = true}) =>
      CompiledAnimation.prepareRiveText(
        s,
        isRive: tc.baselineMode == 1,
        hasBox: hasBox,
        textAlign: tc.textAlign,
        isLastRun: isLastRun,
      );

  static int _computeOverflowMaxLines(TextConfigData tc) {
    if (tc.boxHeight <= 0.0) return 1;
    final double lineStep =
        (tc.lineHeight > 0.0 ? tc.lineHeight : 1.2) * tc.fontSize;
    return math.max(1, (tc.boxHeight / lineStep).floor());
  }
}

final class _TextPaintSpec {
  const _TextPaintSpec({
    required this.argb,
    required this.shader,
    required this.paintId,
    this.blurSigma = 0.0,
    this.isStroke = false,
    this.strokeW = 0.0,
  });

  final int argb;
  final ui.Shader? shader;
  final int paintId;
  final double blurSigma;
  final bool isStroke;
  final double strokeW;
}

final class _MultiRunData {
  const _MultiRunData({
    required this.texts,
    required this.fillPaintIds,
    required this.colors,
    required this.strokePaintIds,
  });

  final List<String> texts;
  final List<int> fillPaintIds;
  final List<int> colors;
  final List<int> strokePaintIds;
}

final class _ModifiedRunEntry {
  const _ModifiedRunEntry({
    required this.primary,
    required this.primaryIsDyn,
    required this.extraFills,
    required this.stroke,
    required this.strokeIsDyn,
  });

  final ui.Paragraph primary;
  final bool primaryIsDyn;
  final List<(ui.Paragraph, bool)> extraFills;
  final ui.Paragraph? stroke;
  final bool strokeIsDyn;

  void drawPasses(ui.Canvas canvas, ui.Offset offset,
      {required bool strokeFirst}) {
    if (strokeFirst && stroke != null) {
      canvas.drawParagraph(stroke!, offset);
    }
    canvas.drawParagraph(primary, offset);
    for (final (ui.Paragraph ep, bool _) in extraFills) {
      canvas.drawParagraph(ep, offset);
    }
    if (!strokeFirst && stroke != null) {
      canvas.drawParagraph(stroke!, offset);
    }
  }

  void disposeDynamic() {
    if (primaryIsDyn) primary.dispose();
    for (final (ui.Paragraph ep, bool isDyn) in extraFills) {
      if (isDyn) ep.dispose();
    }
    if (stroke != null && strokeIsDyn) stroke!.dispose();
  }
}

final class _SingleRunPassSpec {
  const _SingleRunPassSpec({
    required this.passTag,
    required this.argb,
    this.paintId = kNoResourceId,
    this.isStroke = false,
    this.strokeW = 0.0,
  });

  final int passTag;
  final int argb;
  final int paintId;
  final bool isStroke;
  final double strokeW;
}

extension _AnimationRendererText on AnimationRenderer {
  void _cacheParagraph(int key, ui.Paragraph paragraph) {
    if (_paragraphCache.length >= 256) {
      for (final ui.Paragraph p in _paragraphCache.values) {
        p.dispose();
      }
      _paragraphCache.clear();
    }
    _paragraphCache[key] = paragraph;
  }

  ui.Paint _buildTextForegroundPaint(_TextPaintSpec spec) {
    final ui.Paint fg = ui.Paint()
      ..color = spec.shader != null
          ? ui.Color.fromARGB((spec.argb >>> 24) & 0xFF, 255, 255, 255)
          : ui.Color(spec.argb)
      ..shader = spec.shader;
    if (spec.paintId != kNoResourceId &&
        spec.paintId < animation.data.paints.length) {
      final PaintData pd = animation.data.paints[spec.paintId];
      fg.blendMode = _toUiBlendMode(pd.blendMode);
      if (spec.isStroke) {
        fg.style = ui.PaintingStyle.stroke;
        _applyStrokeGeometry(fg, pd, spec.strokeW);
      }
    } else if (spec.isStroke) {
      fg
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = spec.strokeW;
    }
    if (spec.blurSigma > 1e-3) {
      fg.maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, spec.blurSigma);
    }
    return fg;
  }

  void _pushStyledRun(
    ui.ParagraphBuilder pb,
    _TextLayout layout,
    TextRunData run,
    ({ui.Paint fg, String text}) span,
  ) {
    final String? rFamily = animation.data.stringAt(
      run.fontFamilyId != kNoResourceId
          ? run.fontFamilyId
          : layout.tc.fontFamilyId,
    );
    final (ui.FontWeight? rWeight, List<ui.FontVariation>? rVars) =
        animation.resolveFontWeight(rFamily, run.fontWeight);
    pb
      ..pushStyle(
        ui.TextStyle(
          foreground: span.fg,
          fontSize: run.fontSize,
          fontFamily: rFamily,
          fontWeight: rWeight,
          fontVariations: rVars,
          fontStyle: run.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
          letterSpacing: run.letterSpacing,
          height: layout.multiRunHeight,
        ),
      )
      ..addText(span.text)
      ..pop();
  }

  double _computeRiveTopLead(_TextLayout layout, ui.Paragraph p, String? fam) {
    final List<ui.LineMetrics> metrics = p.computeLineMetrics();
    if (metrics.isEmpty) return 0.0;
    final ui.LineMetrics m = metrics.first;
    final double? hbRatio =
        fam != null ? animation.fontAscentRatioByFamily[fam] : null;
    double targetBaseline =
        hbRatio != null ? hbRatio * layout.tc.fontSize : m.unscaledAscent;
    // When an explicit custom lineHeight on unboxed (autoWidth) text is
    // tighter than the font's natural ascent (e.g. Amiri 1.124*79=88.8px
    // with 68px lineHeight in Treasure Valley), Rive anchors line 0 baseline
    // to lhPx; boxed text (hasBox) passes `height: tc.lineHeight` directly
    // to SkParagraph and uses natural `realAscent`.
    if (!layout.hasBox && layout.tc.lineHeight > 0.0) {
      final double lhPx = layout.tc.lineHeight * layout.tc.fontSize;
      if (targetBaseline > lhPx) {
        targetBaseline = lhPx;
      }
    }
    return m.baseline - targetBaseline;
  }

  double _computeVerticalAlignDelta(
    _TextLayout layout,
    ui.Paragraph p,
    double leadOffset,
  ) {
    final TextConfigData tc = layout.tc;
    if (tc.boxHeight <= 0.0 || tc.verticalAlign == 0) return 0.0;
    final List<ui.LineMetrics> vMetrics = p.computeLineMetrics();
    final double contentH;
    if (vMetrics.isNotEmpty) {
      final ui.LineMetrics last = vMetrics.last;
      // When an explicit Rive lineHeight is larger than natural ascent+descent,
      // Rive computes line bottom as `realAscent + lineHeight * descRatio`
      // rather than inflating descent by the full line box height.
      final double rawSpan = last.unscaledAscent + last.descent;
      final double effectiveDescent =
          (tc.baselineMode == 1 && tc.lineHeight > 0.0 && rawSpan > 1e-3)
              ? (tc.lineHeight * tc.fontSize * (last.descent / rawSpan))
              : last.descent;
      contentH = last.baseline + effectiveDescent - leadOffset;
    } else {
      contentH = p.height - leadOffset;
    }
    final double extraH = tc.boxHeight - contentH;
    return switch (tc.verticalAlign) {
      1 => extraH * 0.5,
      2 => extraH,
      _ => 0.0,
    };
  }

  void _paintTextNode(
    ui.Canvas canvas,
    NodeData node,
    int compIdx,
    int nodeIdx,
  ) {
    if (node.textConfigId == kNoResourceId ||
        node.textConfigId >= animation.data.textConfigs.length) {
      return;
    }
    final _TextLayout layout = _TextLayout.create(
      node.textConfigId,
      animation.data.textConfigs[node.textConfigId],
      evaluator.liveTextBoxWidths[(compIdx, nodeIdx)],
    );
    if (layout.hasOverflowClip) {
      canvas.save();
      canvas.clipRect(
        ui.Rect.fromLTWH(
          0.0,
          0.0,
          layout.effectiveBoxW > 0.0 ? layout.effectiveBoxW : 1e6,
          layout.tc.boxHeight > 0.0 ? layout.tc.boxHeight : 1e6,
        ),
      );
    }
    try {
      if (layout.tc.runs.isNotEmpty) {
        _paintMultiRunText(canvas, layout);
      } else {
        _paintSingleRunText(canvas, layout);
      }
    } finally {
      if (layout.hasOverflowClip) {
        canvas.restore();
      }
    }
  }

  void _paintMultiRunText(ui.Canvas canvas, _TextLayout layout) {
    final TextConfigData tc = layout.tc;
    final List<int> fillPaintIds = <int>[
      for (final TextRunData r in tc.runs)
        r.fillPaintId != kNoResourceId ? r.fillPaintId : tc.fillPaintId,
    ];
    final _MultiRunData runs = _MultiRunData(
      texts: <String>[
        for (int ri = 0; ri < tc.runs.length; ri++)
          evaluator.textRunOverrides[(layout.configId, ri)] ??
              animation.data.stringAt(tc.runs[ri].textId) ??
              '',
      ],
      fillPaintIds: fillPaintIds,
      colors: <int>[
        for (final int pid in fillPaintIds) _resolvePaintArgb(pid, 0xFF000000),
      ],
      strokePaintIds: <int>[
        for (final TextRunData r in tc.runs)
          r.strokePaintId != kNoResourceId ? r.strokePaintId : tc.strokePaintId,
      ],
    );
    for (int ri = 0; ri < tc.runs.length; ri++) {
      final EvaluatedTextRunModifier? mod =
          evaluator.textRunModifiers[(layout.configId, ri)];
      if (mod != null && !mod.isIdentity) {
        _paintModifiedMultiRunText(canvas, layout, runs);
        return;
      }
    }
    _paintCombinedMultiRunText(canvas, layout, runs);
  }

  ui.Paragraph _getOrBuildModifiedRunParagraph(
    _TextLayout layout,
    TextRunData run,
    String runText,
    _ModifiedRunBuildReq req,
  ) {
    ui.Paragraph? para = req.isDynShader ? null : _paragraphCache[req.cacheKey];
    if (para != null) return para;
    final ui.Paint fg = _buildTextForegroundPaint(req.paintSpec);
    final ui.ParagraphBuilder pb = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.left, fontSize: run.fontSize),
    );
    _pushStyledRun(pb, layout, run, (fg: fg, text: runText));
    para = pb.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    if (!req.isDynShader) {
      _cacheParagraph(req.cacheKey, para);
    }
    return para;
  }

  _ModifiedRunEntry _buildModifiedRunEntry(
    _TextLayout layout,
    _MultiRunData runs,
    int ri,
  ) {
    final TextRunData r = layout.tc.runs[ri];
    final String runText = runs.texts[ri];
    final int runPaintId = runs.fillPaintIds[ri];
    final (ui.Shader? rShader, int rShaderId, bool rDynShader) =
        _resolvePaintShader(runPaintId);
    final ui.Paragraph primary = _getOrBuildModifiedRunParagraph(
      layout,
      r,
      runText,
      _ModifiedRunBuildReq(
        cacheKey: Object.hash(
          layout.configId,
          0x52554E31, // 'RUN1'
          ri,
          runText,
          runs.colors[ri],
          rShaderId,
        ),
        isDynShader: rDynShader,
        paintSpec: _TextPaintSpec(
          argb: runs.colors[ri],
          shader: rShader,
          paintId: runPaintId,
          blurSigma: r.blurSigma,
        ),
      ),
    );
    final List<(ui.Paragraph, bool)> extraFills = <(ui.Paragraph, bool)>[];
    for (int ei = 0; ei < r.extraFillPaintIds.length; ei++) {
      final int epid = r.extraFillPaintIds[ei];
      if (epid == kNoResourceId || epid >= evaluator.paintStates.length) {
        continue;
      }
      final int eArgb = _resolvePaintArgb(epid, 0x00000000);
      final (ui.Shader? eShader, int eShaderId, bool eDynShader) =
          _resolvePaintShader(epid);
      final double eBlur =
          ei < r.extraFillBlurSigmas.length ? r.extraFillBlurSigmas[ei] : 0.0;
      final ui.Paragraph ep = _getOrBuildModifiedRunParagraph(
        layout,
        r,
        runText,
        _ModifiedRunBuildReq(
          cacheKey: Object.hash(
            layout.configId,
            0x52455831, // 'REX1'
            ri,
            ei,
            runText,
            eArgb,
            eShaderId,
            (eBlur * 100).round(),
          ),
          isDynShader: eDynShader,
          paintSpec: _TextPaintSpec(
            argb: eArgb,
            shader: eShader,
            paintId: epid,
            blurSigma: eBlur,
          ),
        ),
      );
      extraFills.add((ep, eDynShader));
    }
    ui.Paragraph? stroke;
    bool strokeIsDyn = false;
    final int spid = runs.strokePaintIds[ri];
    if (spid != kNoResourceId &&
        spid < evaluator.paintStates.length &&
        evaluator.paintStates[spid].strokeWidth > 1e-4) {
      final double sw = evaluator.paintStates[spid].strokeWidth;
      final int sArgb = _resolvePaintArgb(spid, 0xFF000000);
      final (ui.Shader? sShader, int sShaderId, bool sDynShader) =
          _resolvePaintShader(spid);
      stroke = _getOrBuildModifiedRunParagraph(
        layout,
        r,
        runText,
        _ModifiedRunBuildReq(
          cacheKey: Object.hash(
            layout.configId,
            0x52535431, // 'RST1'
            ri,
            runText,
            sArgb,
            sShaderId,
            (sw * 100).round(),
          ),
          isDynShader: sDynShader,
          paintSpec: _TextPaintSpec(
            argb: sArgb,
            shader: sShader,
            paintId: spid,
            isStroke: true,
            strokeW: sw,
          ),
        ),
      );
      strokeIsDyn = sDynShader;
    }
    return _ModifiedRunEntry(
      primary: primary,
      primaryIsDyn: rDynShader,
      extraFills: extraFills,
      stroke: stroke,
      strokeIsDyn: strokeIsDyn,
    );
  }

  void _drawModifiedRunEntry(
    ui.Canvas canvas,
    _TextLayout layout,
    _ModifiedRunEntry entry,
    _ModifiedRunDrawPos pos,
  ) {
    final bool strokeFirst = layout.tc.runs[pos.ri].strokeFirst;
    final EvaluatedTextRunModifier? mod =
        evaluator.textRunModifiers[(layout.configId, pos.ri)];
    if (mod == null || mod.isIdentity) {
      entry.drawPasses(
        canvas,
        ui.Offset(pos.curX, pos.baseDy),
        strokeFirst: strokeFirst,
      );
      return;
    }
    if (mod.opacity <= 1e-4) return;
    final List<ui.LineMetrics> metrics = entry.primary.computeLineMetrics();
    final double runBaseline =
        metrics.isNotEmpty ? metrics.first.baseline : layout.tc.fontSize;
    final double pivotX = entry.primary.maxIntrinsicWidth * 0.5;
    final double pivotY = runBaseline;
    canvas.save();
    canvas.translate(
      pos.curX + pivotX + mod.dx,
      pos.baseDy + pivotY + mod.dy,
    );
    if (mod.rotation != 0.0) canvas.rotate(mod.rotation);
    if (mod.scaleX != 1.0 || mod.scaleY != 1.0) {
      canvas.scale(mod.scaleX, mod.scaleY);
    }
    canvas.translate(-pivotX, -pivotY);
    if (mod.opacity < 0.999) {
      final ui.Paint opPaint = ui.Paint()
        ..color = ui.Color.fromARGB(
          (mod.opacity * 255.0).round().clamp(0, 255),
          255,
          255,
          255,
        );
      canvas.saveLayer(null, opPaint);
      entry.drawPasses(canvas, ui.Offset.zero, strokeFirst: strokeFirst);
      canvas.restore();
    } else {
      entry.drawPasses(canvas, ui.Offset.zero, strokeFirst: strokeFirst);
    }
    canvas.restore();
  }

  void _paintModifiedMultiRunText(
    ui.Canvas canvas,
    _TextLayout layout,
    _MultiRunData runs,
  ) {
    final TextConfigData tc = layout.tc;
    final List<_ModifiedRunEntry?> entries =
        List<_ModifiedRunEntry?>.filled(tc.runs.length, null);
    double totalWidth = 0.0;
    ui.Paragraph? firstParaForAlign;
    for (int ri = 0; ri < tc.runs.length; ri++) {
      if (runs.texts[ri].isEmpty) continue;
      final _ModifiedRunEntry entry = _buildModifiedRunEntry(layout, runs, ri);
      entries[ri] = entry;
      totalWidth += entry.primary.maxIntrinsicWidth;
      firstParaForAlign ??= entry.primary;
    }
    double baseDy = tc.baselineMode == 1 ? 0.0 : -tc.fontSize;
    if (firstParaForAlign != null) {
      double leadOffset = 0.0;
      if (tc.baselineMode == 1) {
        leadOffset = _computeRiveTopLead(
          layout,
          firstParaForAlign,
          animation.data.stringAt(tc.fontFamilyId),
        );
        baseDy -= leadOffset;
      }
      baseDy +=
          _computeVerticalAlignDelta(layout, firstParaForAlign, leadOffset);
    }
    double curX = layout.hasBox
        ? switch (tc.textAlign) {
            1 => (tc.boxWidth - totalWidth) * 0.5,
            2 => tc.boxWidth - totalWidth,
            _ => 0.0,
          }
        : layout.alignedDx(totalWidth);
    for (int ri = 0; ri < tc.runs.length; ri++) {
      final _ModifiedRunEntry? entry = entries[ri];
      if (entry == null) continue;
      _drawModifiedRunEntry(
        canvas,
        layout,
        entry,
        _ModifiedRunDrawPos(ri: ri, curX: curX, baseDy: baseDy),
      );
      curX += entry.primary.maxIntrinsicWidth;
      entry.disposeDynamic();
    }
  }

  ui.Paragraph _buildMultiRunParagraph(
    _TextLayout layout,
    _MultiRunData runs,
    List<ui.Paint> paintsByRun,
  ) {
    final ui.ParagraphBuilder pb =
        ui.ParagraphBuilder(layout.createParagraphStyle());
    final int runCount = layout.tc.runs.length;
    for (int ri = 0; ri < runCount; ri++) {
      final String runText = runs.texts[ri];
      if (runText.isEmpty) continue;
      final String effectiveText =
          ri == runCount - 1 ? layout.prepareTrailingSpaces(runText) : runText;
      _pushStyledRun(
        pb,
        layout,
        layout.tc.runs[ri],
        (fg: paintsByRun[ri], text: effectiveText),
      );
    }
    return pb.build()
      ..layout(ui.ParagraphConstraints(width: layout.layoutWidth));
  }

  _MultiRunStrokeInputs _resolveMultiRunStrokeInputs(
    _TextLayout layout,
    _MultiRunData runs,
    bool strokeFirstPass,
  ) {
    final TextConfigData tc = layout.tc;
    final List<int> strokeColors = <int>[];
    final List<int> strokeWidthsQ = <int>[];
    final List<(ui.Shader?, int, bool)> strokeShaders =
        <(ui.Shader?, int, bool)>[];
    bool anyDynShader = false;
    for (int ri = 0; ri < tc.runs.length; ri++) {
      final int spid = runs.strokePaintIds[ri];
      final bool active =
          tc.runs[ri].strokeFirst == strokeFirstPass && spid != kNoResourceId;
      strokeColors
          .add(active ? _resolvePaintArgb(spid, 0x00000000) : 0x00000000);
      strokeWidthsQ.add(
        active && spid < evaluator.paintStates.length
            ? (evaluator.paintStates[spid].strokeWidth * 100).round()
            : 0,
      );
      final (ui.Shader?, int, bool) sh =
          active ? _resolvePaintShader(spid) : (null, kNoResourceId, false);
      strokeShaders.add(sh);
      if (sh.$3) anyDynShader = true;
    }
    return _MultiRunStrokeInputs(
      colors: strokeColors,
      widthsQ: strokeWidthsQ,
      shaders: strokeShaders,
      anyDynShader: anyDynShader,
      strokeFirstPass: strokeFirstPass,
    );
  }

  List<ui.Paint> _buildMultiRunStrokePaints(
    _TextLayout layout,
    _MultiRunData runs,
    _MultiRunStrokeInputs inputs,
  ) {
    final TextConfigData tc = layout.tc;
    return <ui.Paint>[
      for (int ri = 0; ri < tc.runs.length; ri++)
        () {
          final int spid = runs.strokePaintIds[ri];
          final bool hasRunStroke =
              tc.runs[ri].strokeFirst == inputs.strokeFirstPass &&
                  spid != kNoResourceId &&
                  spid < evaluator.paintStates.length &&
                  evaluator.paintStates[spid].strokeWidth > 1e-4;
          if (!hasRunStroke) {
            return ui.Paint()..color = const ui.Color(0x00000000);
          }
          return _buildTextForegroundPaint(
            _TextPaintSpec(
              argb: inputs.colors[ri],
              shader: inputs.shaders[ri].$1,
              paintId: spid,
              isStroke: true,
              strokeW: evaluator.paintStates[spid].strokeWidth,
            ),
          );
        }(),
    ];
  }

  void _drawMultiRunStrokePass(
    ui.Canvas canvas,
    _TextLayout layout,
    _MultiRunDrawPass pass, {
    required bool strokeFirstPass,
  }) {
    final _MultiRunData runs = pass.runs;
    final _MultiRunStrokeInputs inputs =
        _resolveMultiRunStrokeInputs(layout, runs, strokeFirstPass);
    final int strokeKey = Object.hash(
      layout.configId,
      strokeFirstPass ? 0x52535442 : 0x52535452, // 'RSTB' / 'RSTR'
      layout.layoutWidthQ,
      Object.hashAll(runs.texts),
      Object.hashAll(inputs.colors),
      Object.hashAll(inputs.widthsQ),
      Object.hashAll(<int>[for (final (_, int sid, _) in inputs.shaders) sid]),
    );
    ui.Paragraph? strokePara =
        inputs.anyDynShader ? null : _paragraphCache[strokeKey];
    if (strokePara == null) {
      final List<ui.Paint> paints =
          _buildMultiRunStrokePaints(layout, runs, inputs);
      strokePara = _buildMultiRunParagraph(layout, runs, paints);
      if (!inputs.anyDynShader) _cacheParagraph(strokeKey, strokePara);
    }
    canvas.drawParagraph(strokePara, pass.offset);
    if (inputs.anyDynShader) strokePara.dispose();
  }

  void _drawMultiRunExtraFillPasses(
    ui.Canvas canvas,
    _TextLayout layout,
    _MultiRunDrawPass pass,
  ) {
    final TextConfigData tc = layout.tc;
    int maxExtraFills = 0;
    for (final TextRunData r in tc.runs) {
      if (r.extraFillPaintIds.length > maxExtraFills) {
        maxExtraFills = r.extraFillPaintIds.length;
      }
    }
    for (int extraIdx = 0; extraIdx < maxExtraFills; extraIdx++) {
      _drawSingleExtraFillPass(canvas, layout, pass, extraIdx);
    }
  }

  ({
    List<int> colors,
    List<(ui.Shader?, int, bool)> shaders,
    bool anyDynShader,
  }) _resolveExtraFillInputs(TextConfigData tc, int extraIdx) {
    bool extraDynShader = false;
    final List<int> extraColors = <int>[];
    final List<(ui.Shader?, int, bool)> extraShaders =
        <(ui.Shader?, int, bool)>[];
    for (final TextRunData r in tc.runs) {
      final int epid = extraIdx < r.extraFillPaintIds.length
          ? r.extraFillPaintIds[extraIdx]
          : kNoResourceId;
      if (epid != kNoResourceId) {
        extraColors.add(_resolvePaintArgb(epid, 0x00000000));
        final (ui.Shader?, int, bool) sh = _resolvePaintShader(epid);
        extraShaders.add(sh);
        if (sh.$3) extraDynShader = true;
      } else {
        extraColors.add(0x00000000);
        extraShaders.add((null, kNoResourceId, false));
      }
    }
    return (
      colors: extraColors,
      shaders: extraShaders,
      anyDynShader: extraDynShader,
    );
  }

  void _drawSingleExtraFillPass(
    ui.Canvas canvas,
    _TextLayout layout,
    _MultiRunDrawPass pass,
    int extraIdx,
  ) {
    final TextConfigData tc = layout.tc;
    final _MultiRunData runs = pass.runs;
    final (
      :List<int> colors,
      :List<(ui.Shader?, int, bool)> shaders,
      :bool anyDynShader
    ) = _resolveExtraFillInputs(tc, extraIdx);
    final int extraKey = Object.hash(
      layout.configId,
      0x45464C30 + extraIdx,
      layout.layoutWidthQ,
      Object.hashAll(runs.texts),
      Object.hashAll(colors),
      Object.hashAll(<int>[for (final (_, int sid, _) in shaders) sid]),
    );
    ui.Paragraph? extraPara = anyDynShader ? null : _paragraphCache[extraKey];
    if (extraPara == null) {
      final List<ui.Paint> paints = <ui.Paint>[
        for (int ri = 0; ri < tc.runs.length; ri++)
          _buildExtraFillPaint(
            tc.runs[ri],
            extraIdx,
            colors[ri],
            shaders[ri].$1,
          ),
      ];
      extraPara = _buildMultiRunParagraph(layout, runs, paints);
      if (!anyDynShader) _cacheParagraph(extraKey, extraPara);
    }
    canvas.drawParagraph(extraPara, pass.offset);
    if (anyDynShader) extraPara.dispose();
  }

  ui.Paint _buildExtraFillPaint(
    TextRunData run,
    int extraIdx,
    int extraArgb,
    ui.Shader? extraShader,
  ) {
    final int epid = extraIdx < run.extraFillPaintIds.length
        ? run.extraFillPaintIds[extraIdx]
        : kNoResourceId;
    if (epid == kNoResourceId) {
      return ui.Paint()..color = const ui.Color(0x00000000);
    }
    final double eBlur = extraIdx < run.extraFillBlurSigmas.length
        ? run.extraFillBlurSigmas[extraIdx]
        : 0.0;
    return _buildTextForegroundPaint(
      _TextPaintSpec(
        argb: extraArgb,
        shader: extraShader,
        paintId: epid,
        blurSigma: eBlur,
      ),
    );
  }

  ui.Offset _computeCombinedMultiRunOffset(
    _TextLayout layout,
    ui.Paragraph paragraph,
  ) {
    final TextConfigData tc = layout.tc;
    final double dx = layout.alignedDx(paragraph.maxIntrinsicWidth);
    double dy = tc.baselineMode == 1 ? 0.0 : -tc.fontSize;
    double leadOffset = 0.0;
    if (tc.baselineMode == 1) {
      leadOffset = _computeRiveTopLead(
        layout,
        paragraph,
        animation.data.stringAt(tc.fontFamilyId),
      );
      dy -= leadOffset;
    }
    dy += _computeVerticalAlignDelta(layout, paragraph, leadOffset);
    return ui.Offset(dx, dy);
  }

  void _paintCombinedMultiRunText(
    ui.Canvas canvas,
    _TextLayout layout,
    _MultiRunData runs,
  ) {
    final TextConfigData tc = layout.tc;
    final List<(ui.Shader?, int, bool)> runShaders = <(ui.Shader?, int, bool)>[
      for (final int pid in runs.fillPaintIds) _resolvePaintShader(pid),
    ];
    final bool anyDynShader =
        runShaders.any(((ui.Shader?, int, bool) sh) => sh.$3);
    final int key = Object.hash(
      layout.configId,
      0x52554E53, // 'RUNS'
      layout.layoutWidthQ,
      Object.hashAll(runs.texts),
      Object.hashAll(runs.colors),
      Object.hashAll(<int>[for (final (_, int sid, _) in runShaders) sid]),
    );
    ui.Paragraph? paragraph = anyDynShader ? null : _paragraphCache[key];
    if (paragraph == null) {
      final List<ui.Paint> paints = <ui.Paint>[
        for (int ri = 0; ri < tc.runs.length; ri++)
          _buildTextForegroundPaint(
            _TextPaintSpec(
              argb: runs.colors[ri],
              shader: runShaders[ri].$1,
              paintId: runs.fillPaintIds[ri],
              blurSigma: tc.runs[ri].blurSigma,
            ),
          ),
      ];
      paragraph = _buildMultiRunParagraph(layout, runs, paints);
      if (!anyDynShader) _cacheParagraph(key, paragraph);
    }

    final ui.Offset offset = _computeCombinedMultiRunOffset(layout, paragraph);
    final (:bool anyBackStroke, :bool anyFrontStroke) =
        _detectMultiRunStrokes(tc, runs.strokePaintIds);
    final _MultiRunDrawPass drawPass =
        _MultiRunDrawPass(runs: runs, offset: offset);
    if (anyBackStroke) {
      _drawMultiRunStrokePass(canvas, layout, drawPass, strokeFirstPass: true);
    }
    canvas.drawParagraph(paragraph, offset);
    _drawMultiRunExtraFillPasses(canvas, layout, drawPass);
    if (anyFrontStroke) {
      _drawMultiRunStrokePass(canvas, layout, drawPass, strokeFirstPass: false);
    }
    if (anyDynShader) paragraph.dispose();
  }

  ({bool anyBackStroke, bool anyFrontStroke}) _detectMultiRunStrokes(
    TextConfigData tc,
    List<int> runStrokePaintIds,
  ) {
    bool anyBack = false;
    bool anyFront = false;
    for (int ri = 0; ri < tc.runs.length; ri++) {
      final int spid = runStrokePaintIds[ri];
      if (spid == kNoResourceId ||
          spid >= evaluator.paintStates.length ||
          evaluator.paintStates[spid].strokeWidth <= 1e-4) {
        continue;
      }
      if (tc.runs[ri].strokeFirst) {
        anyBack = true;
      } else {
        anyFront = true;
      }
    }
    return (anyBackStroke: anyBack, anyFrontStroke: anyFront);
  }

  ui.Paragraph _getOrBuildSingleRunLineParagraph(
    _TextLayout layout,
    _SingleRunPassSpec spec,
    _SingleRunLineContext lineCtx,
    String lineText,
  ) {
    final int key = Object.hash(
      layout.configId,
      spec.passTag,
      lineCtx.lineIndex,
      layout.layoutWidthQ,
      lineText,
      spec.argb,
      lineCtx.shaderId,
      spec.isStroke ? (spec.strokeW * 100).round() : 0,
    );
    ui.Paragraph? paragraph = lineCtx.isDynShader ? null : _paragraphCache[key];
    if (paragraph != null) return paragraph;

    final TextConfigData tc = layout.tc;
    final ui.Paint fg = _buildTextForegroundPaint(
      _TextPaintSpec(
        argb: spec.argb,
        shader: lineCtx.shader,
        paintId: spec.paintId,
        isStroke: spec.isStroke,
        strokeW: spec.strokeW,
      ),
    );
    final ui.ParagraphBuilder pb =
        ui.ParagraphBuilder(layout.createParagraphStyle())
          ..pushStyle(
            ui.TextStyle(
              foreground: fg,
              fontSize: tc.fontSize,
              fontFamily: lineCtx.fontFamily,
              fontWeight: lineCtx.fontWeight,
              fontVariations: lineCtx.fontVariations,
              fontStyle: tc.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
              letterSpacing: tc.letterSpacing,
              height:
                  layout.hasBox && tc.lineHeight > 0.0 ? tc.lineHeight : null,
            ),
          )
          ..addText(layout.prepareTrailingSpaces(lineText));
    paragraph = pb.build()
      ..layout(ui.ParagraphConstraints(width: layout.layoutWidth));
    if (!lineCtx.isDynShader) _cacheParagraph(key, paragraph);
    return paragraph;
  }

  double _computeSingleRunLineDy(
    _TextLayout layout,
    ui.Paragraph paragraph,
    int lineIndex,
    double leadOffset,
  ) {
    final TextConfigData tc = layout.tc;
    final double lineStep =
        (tc.lineHeight > 0.0 ? tc.lineHeight : 1.2) * tc.fontSize;
    double dy;
    if (tc.baselineMode == 1) {
      dy = lineIndex * lineStep - leadOffset;
    } else {
      final double boxTopLead = layout.hasBox && tc.lineHeight > 0.0
          ? (tc.lineHeight - 1.0) * tc.fontSize * 0.5
          : 0.0;
      dy = lineIndex * lineStep - tc.fontSize - boxTopLead;
    }
    if (layout.hasBox) {
      dy += _computeVerticalAlignDelta(layout, paragraph, leadOffset);
    }
    return dy;
  }

  void _drawSingleRunPass(
    ui.Canvas canvas,
    _TextLayout layout,
    String text,
    _SingleRunPassSpec spec,
  ) {
    final TextConfigData tc = layout.tc;
    final String? baseFamily = animation.data.stringAt(tc.fontFamilyId);
    final (ui.FontWeight? weight, List<ui.FontVariation>? variations) =
        animation.resolveFontWeight(baseFamily, tc.fontWeight);
    final (ui.Shader? passShader, int passShaderId, bool passDynShader) =
        _resolvePaintShader(spec.paintId);
    final List<String> lines =
        layout.hasBox ? <String>[text] : text.split('\n');
    double leadOffset = 0.0;
    for (int li = 0; li < lines.length; li++) {
      final String lineText = lines[li];
      if (lineText.isEmpty) continue;
      final ui.Paragraph paragraph = _getOrBuildSingleRunLineParagraph(
        layout,
        spec,
        _SingleRunLineContext(
          lineIndex: li,
          fontFamily: baseFamily,
          fontWeight: weight,
          fontVariations: variations,
          shader: passShader,
          shaderId: passShaderId,
          isDynShader: passDynShader,
        ),
        lineText,
      );
      if (tc.baselineMode == 1 && li == 0) {
        leadOffset = _computeRiveTopLead(layout, paragraph, baseFamily);
      }
      final double dx = layout.alignedDx(paragraph.maxIntrinsicWidth);
      final double dy =
          _computeSingleRunLineDy(layout, paragraph, li, leadOffset);
      canvas.drawParagraph(paragraph, ui.Offset(dx, dy));
      if (passDynShader) paragraph.dispose();
    }
  }

  void _paintSingleRunText(ui.Canvas canvas, _TextLayout layout) {
    final TextConfigData tc = layout.tc;
    final String text = evaluator.textRunOverrides[(layout.configId, 0)] ??
        animation.data.stringAt(tc.textId) ??
        '';
    if (text.isEmpty) return;

    final _SingleRunPassSpec? fillSpec = tc.fillPaintId != kNoResourceId &&
            tc.fillPaintId < evaluator.paintStates.length
        ? _SingleRunPassSpec(
            passTag: 0,
            argb: _resolvePaintArgb(tc.fillPaintId, 0xFF000000),
            paintId: tc.fillPaintId,
          )
        : (tc.strokePaintId == kNoResourceId
            ? const _SingleRunPassSpec(passTag: 0, argb: 0xFF000000)
            : null);

    _SingleRunPassSpec? strokeSpec;
    if (tc.strokePaintId != kNoResourceId &&
        tc.strokePaintId < evaluator.paintStates.length) {
      final double sw = evaluator.paintStates[tc.strokePaintId].strokeWidth;
      if (sw > 1e-4) {
        strokeSpec = _SingleRunPassSpec(
          passTag: 1,
          argb: _resolvePaintArgb(tc.strokePaintId, 0xFF000000),
          paintId: tc.strokePaintId,
          isStroke: true,
          strokeW: sw,
        );
      }
    }

    final List<_SingleRunPassSpec?> ordered = tc.strokeFirst
        ? <_SingleRunPassSpec?>[strokeSpec, fillSpec]
        : <_SingleRunPassSpec?>[fillSpec, strokeSpec];
    for (final _SingleRunPassSpec? spec in ordered) {
      if (spec != null) _drawSingleRunPass(canvas, layout, text, spec);
    }
  }
}

final class _ModifiedRunBuildReq {
  const _ModifiedRunBuildReq({
    required this.cacheKey,
    required this.isDynShader,
    required this.paintSpec,
  });

  final int cacheKey;
  final bool isDynShader;
  final _TextPaintSpec paintSpec;
}

final class _MultiRunDrawPass {
  const _MultiRunDrawPass({
    required this.runs,
    required this.offset,
  });

  final _MultiRunData runs;
  final ui.Offset offset;
}

final class _ModifiedRunDrawPos {
  const _ModifiedRunDrawPos({
    required this.ri,
    required this.curX,
    required this.baseDy,
  });

  final int ri;
  final double curX;
  final double baseDy;
}

final class _MultiRunStrokeInputs {
  const _MultiRunStrokeInputs({
    required this.colors,
    required this.widthsQ,
    required this.shaders,
    required this.anyDynShader,
    required this.strokeFirstPass,
  });

  final List<int> colors;
  final List<int> widthsQ;
  final List<(ui.Shader?, int, bool)> shaders;
  final bool anyDynShader;
  final bool strokeFirstPass;
}

final class _SingleRunLineContext {
  const _SingleRunLineContext({
    required this.lineIndex,
    required this.fontFamily,
    required this.fontWeight,
    required this.fontVariations,
    required this.shader,
    required this.shaderId,
    required this.isDynShader,
  });

  final int lineIndex;
  final String? fontFamily;
  final ui.FontWeight? fontWeight;
  final List<ui.FontVariation>? fontVariations;
  final ui.Shader? shader;
  final int shaderId;
  final bool isDynShader;
}
