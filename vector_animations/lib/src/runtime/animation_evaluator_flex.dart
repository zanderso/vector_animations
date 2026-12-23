// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'animation_evaluator.dart';

typedef _FlexCtx = ({
  int compIdx,
  CompositionData comp,
  List<LiveFlexNodeData> flexNodes,
  List<List<int>> childrenByFlex,
  List<EvaluatedNodeState> states,
});

typedef _AbsParentBox = ({
  double width,
  double height,
  double padL,
  double padR,
  double padT,
  double padB,
  int hAlign,
  int vAlign,
});

typedef _FlexLineSpec = ({
  LiveFlexNodeData parent,
  double padL,
  double padT,
  double availMain,
  double lineCross,
  double crossCursor,
  double cursor,
  double stepGap,
  bool isCol,
  bool isReverse,
});

extension _AnimationEvaluatorFlex on AnimationEvaluator {
  void _initLiveFlexLayouts() {
    final List<LiveFlexNodeData> nodes = animation.data.liveFlexNodes;
    final int n = nodes.length;
    final int compCount = animation.data.compositions.length;
    final List<List<int>> roots = List<List<int>>.generate(
      compCount,
      (_) => <int>[],
      growable: false,
    );
    final List<List<int>> kids = List<List<int>>.generate(
      n,
      (_) => <int>[],
      growable: false,
    );
    _lfWidth = Float64List(n);
    _lfHeight = Float64List(n);
    _lfGapH = Float64List(n);
    _lfGapV = Float64List(n);
    for (int i = 0; i < n; i++) {
      final LiveFlexNodeData lf = nodes[i];
      if (lf.parentFlexIndex < 0) {
        if (lf.compositionIndex < compCount) roots[lf.compositionIndex].add(i);
      } else if (lf.parentFlexIndex < n) {
        kids[lf.parentFlexIndex].add(i);
      }
    }
    _liveFlexRootsByComp = roots;
    _liveFlexChildren = kids;
    _resetLiveFlexParams();
  }

  void _resetLiveFlexParams() {
    final Float64List? w = _lfWidth;
    if (w == null) return;
    final Float64List h = _lfHeight!;
    final Float64List gh = _lfGapH!;
    final Float64List gv = _lfGapV!;
    final List<LiveFlexNodeData> nodes = animation.data.liveFlexNodes;
    for (int i = 0; i < nodes.length; i++) {
      final LiveFlexNodeData lf = nodes[i];
      w[i] = lf.baseWidth;
      h[i] = lf.baseHeight;
      gh[i] = lf.gapH;
      gv[i] = lf.gapV;
    }
  }

  void _refreshLiveFlexLayouts(int? compositionIndex) {
    if (!_hasLiveFlexLayouts) return;
    if (compositionIndex != null) {
      _evaluateLiveFlexLayouts(compositionIndex);
      return;
    }
    for (int ci = 0; ci < animation.data.compositions.length; ci++) {
      _evaluateLiveFlexLayouts(ci);
    }
  }

  void _initFlexOffsetNodes() {
    final VectorAnimationData data = animation.data;
    final int numComps = data.compositions.length;
    List<Set<int>>? xSets;
    List<Set<int>>? ySets;
    for (final AnimationClipData clip in data.animations) {
      for (final TrackData tr in clip.tracks) {
        if (tr.targetKind != TrackTargetKind.node ||
            tr.compositionIndex < 0 ||
            tr.compositionIndex >= numComps) {
          continue;
        }
        if (tr.property == AnimatedProperty.flexOffsetX) {
          xSets ??= List<Set<int>>.generate(numComps, (_) => <int>{});
          xSets[tr.compositionIndex].add(tr.targetId);
          _hasFlexOffsets = true;
        } else if (tr.property == AnimatedProperty.flexOffsetY) {
          ySets ??= List<Set<int>>.generate(numComps, (_) => <int>{});
          ySets[tr.compositionIndex].add(tr.targetId);
          _hasFlexOffsets = true;
        }
      }
    }
    _flexOffsetXNodesByComp = _freezeIndexSets(xSets);
    _flexOffsetYNodesByComp = _freezeIndexSets(ySets);
  }

  void _applyDeferredFlexOffsets(int compIdx, List<_LayerSamplePair> pairs) {
    final List<NodeData> cNodes = animation.data.compositions[compIdx].nodes;
    final List<EvaluatedNodeState> cStates = nodeStatesByComp[compIdx];
    final List<int>? fxNodes = _flexOffsetXNodesByComp?[compIdx];
    if (fxNodes != null) {
      for (final int ni in fxNodes) {
        cStates[ni].posX = cNodes[ni].transform.posX;
      }
    }
    final List<int>? fyNodes = _flexOffsetYNodesByComp?[compIdx];
    if (fyNodes != null) {
      for (final int ni in fyNodes) {
        cStates[ni].posY = cNodes[ni].transform.posY;
      }
    }
    _deferFlexOffsets = true;
    for (final _LayerSamplePair pair in pairs) {
      final Map<(int, int, bool), (double val, bool snap)> prevFlex =
          _collectLayerFlexOffsets(pair.prevSamples, pair.prevAdditive);
      final Map<(int, int, bool), (double val, bool snap)> curFlex =
          _collectLayerFlexOffsets(pair.curSamples, pair.curAdditive);
      _commitLayerFlexPair(pair, prevFlex, curFlex);
    }
    _deferFlexOffsets = false;
    _layerFlexAccum = null;
  }

  Map<(int, int, bool), (double val, bool snap)> _collectLayerFlexOffsets(
    List<(int, double, double)> samples,
    List<bool> additiveFlags,
  ) {
    final Map<(int, int, bool), (double val, bool snap)> accum =
        <(int, int, bool), (double, bool)>{};
    if (samples.isEmpty) return accum;
    _layerFlexAccum = accum;
    for (int i = 0; i < samples.length; i++) {
      final (int animIdx, double frame, double weight) = samples[i];
      final bool isAdd = i < additiveFlags.length && additiveFlags[i];
      _applyClip(animIdx, frame, weight, additive: isAdd);
    }
    return accum;
  }

  void _commitLayerFlexPair(
    _LayerSamplePair pair,
    Map<(int, int, bool), (double val, bool snap)> prevFlex,
    Map<(int, int, bool), (double val, bool snap)> curFlex,
  ) {
    if (prevFlex.isEmpty && curFlex.isEmpty) return;
    final Set<(int, int, bool)> keys = <(int, int, bool)>{
      ...prevFlex.keys,
      ...curFlex.keys,
    };
    for (final (int ci, int ni, bool isY) in keys) {
      if (ci >= nodeStatesByComp.length || ni >= nodeStatesByComp[ci].length) {
        continue;
      }
      final (double val, bool snap)? pEntry = prevFlex[(ci, ni, isY)];
      final (double val, bool snap)? cEntry = curFlex[(ci, ni, isY)];
      final double pVal = pEntry?.$1 ?? 0.0;
      final double cVal = cEntry?.$1 ?? 0.0;
      final double effW = (cEntry?.$2 ?? false) ? 1.0 : pair.curWeight;
      final double delta = pair.prevSamples.isEmpty
          ? (cVal * effW)
          : (pVal + (cVal - pVal) * effW);
      if (isY) {
        nodeStatesByComp[ci][ni].posY += delta;
      } else {
        nodeStatesByComp[ci][ni].posX += delta;
      }
    }
  }

  /// Solves all live runtime Flexbox layout trees in [compIdx] using each
  /// child's live evaluated `visible` state (`layoutDisplay`) and animated
  /// `gapH`/`gapV`/`width`/`height` parameters, updating node `(posX, posY)`
  /// and `rectGeometryIndex` `(sizeX, sizeY)` in lockstep.
  void _evaluateLiveFlexLayouts(int compIdx) {
    final List<List<int>>? rootsByComp = _liveFlexRootsByComp;
    if (rootsByComp == null || compIdx < 0 || compIdx >= rootsByComp.length) {
      return;
    }
    final List<int> roots = rootsByComp[compIdx];
    if (roots.isEmpty) return;

    final CompositionData comp = animation.data.compositions[compIdx];
    final _FlexCtx ctx = (
      compIdx: compIdx,
      comp: comp,
      flexNodes: animation.data.liveFlexNodes,
      childrenByFlex: _liveFlexChildren!,
      states: nodeStatesByComp[compIdx],
    );
    final ({double width, double height})? rootSizeOv =
        _liveFlexRootSizeOverrides[compIdx];
    final double artW = rootSizeOv?.width ?? comp.width;
    final double artH = rootSizeOv?.height ?? comp.height;

    for (final int rootFlexIdx in roots) {
      final LiveFlexNodeData rlf = ctx.flexNodes[rootFlexIdx];
      if (rlf.isAbsolute && rlf.posEdgeUnits != 0) {
        _layoutAbsoluteBox(
          rootFlexIdx,
          ctx,
          (
            width: artW,
            height: artH,
            padL: 0.0,
            padR: 0.0,
            padT: 0.0,
            padB: 0.0,
            hAlign: 0,
            vAlign: 0,
          ),
        );
        continue;
      }
      double rw = _resolveFlexRootWidth(rootFlexIdx, ctx, rootSizeOv, artW);
      if (rlf.maxWidth > 0.0 && rw > rlf.maxWidth) rw = rlf.maxWidth;
      double rh = _resolveFlexRootHeight(
        rootFlexIdx,
        ctx,
        (rootSizeOv: rootSizeOv, rw: rw, artW: artW, artH: artH),
      );
      if (rlf.maxHeight > 0.0 && rh > rlf.maxHeight) rh = rlf.maxHeight;
      _layoutFlexContainer(rootFlexIdx, rw, rh, ctx);
    }
  }

  double _resolveFlexRootWidth(
    int fi,
    _FlexCtx ctx,
    ({double width, double height})? rootSizeOv,
    double artW,
  ) {
    final LiveFlexNodeData rlf = ctx.flexNodes[fi];
    if (rootSizeOv != null && rlf.widthScaleType != 2) return rootSizeOv.width;
    if (rlf.widthScaleType == 2) {
      final (double hw, double _) =
          _measureFlexHugSize(fi, ctx, availW: artW > 0.0 ? artW : null);
      return hw > 0.0 ? hw : _lfWidth![fi];
    }
    if (rlf.widthScaleType == 1 && artW > 0.0) return artW;
    return _lfWidth![fi];
  }

  double _resolveFlexRootHeight(
    int fi,
    _FlexCtx ctx,
    ({
      ({double width, double height})? rootSizeOv,
      double rw,
      double artW,
      double artH,
    }) dim,
  ) {
    final LiveFlexNodeData rlf = ctx.flexNodes[fi];
    if (dim.rootSizeOv != null && rlf.heightScaleType != 2) {
      return dim.rootSizeOv!.height;
    }
    if (rlf.heightScaleType == 2) {
      final (double _, double hh) = _measureFlexHugSize(
        fi,
        ctx,
        availW: dim.rw > 0.0 ? dim.rw : (dim.artW > 0.0 ? dim.artW : null),
        availH: dim.artH > 0.0 ? dim.artH : null,
      );
      return hh > 0.0 ? hh : _lfHeight![fi];
    }
    if (rlf.heightScaleType == 1 && dim.artH > 0.0) return dim.artH;
    return _lfHeight![fi];
  }

  void _updateFlexRectGeom(int rectGid, double w, double h) {
    if (rectGid == kNoResourceId || rectGid >= geometryParamOverrides.length) {
      return;
    }
    final Float32List? params = geometryParamOverrides[rectGid];
    if (params != null && params.length >= 4) {
      params[2] = w;
      params[3] = h;
    }
  }

  ({int tcId, TextConfigData tc})? _textConfigForNode(
    CompositionData comp,
    int textNodeIdx,
  ) {
    if (textNodeIdx < 0 || textNodeIdx >= comp.nodes.length) return null;
    final int tcId = comp.nodes[textNodeIdx].textConfigId;
    if (tcId == kNoResourceId || tcId >= animation.data.textConfigs.length) {
      return null;
    }
    return (tcId: tcId, tc: animation.data.textConfigs[tcId]);
  }

  ({double width, double height, int lineCount}) _measureFlexText(
    _FlexCtx ctx,
    int textNodeIdx, {
    double? wrapWidth,
  }) {
    final ({int tcId, TextConfigData tc})? info =
        _textConfigForNode(ctx.comp, textNodeIdx);
    if (info == null) return (width: 0.0, height: 0.0, lineCount: 0);
    final int textSig = _computeTextSignature(info.tcId, info.tc);
    final int wrapQ = (wrapWidth != null && wrapWidth > 0.0)
        ? (wrapWidth * 10.0).round()
        : -1;
    final int cacheKey = Object.hash(ctx.compIdx, textNodeIdx, textSig, wrapQ);
    final ({double width, double height, int lineCount})? cached =
        _liveTextMeasureCache[cacheKey];
    if (cached != null) return cached;
    final ({double width, double height, int lineCount}) measured =
        animation.measureLiveText(
      info.tc,
      textRunOverrides,
      info.tcId,
      wrapWidth: wrapWidth,
    );
    if (_liveTextMeasureCache.length >= 256) _liveTextMeasureCache.clear();
    _liveTextMeasureCache[cacheKey] = measured;
    return measured;
  }

  int _computeTextSignature(int tcId, TextConfigData tc) {
    if (tc.runs.isNotEmpty) {
      return Object.hashAll(<String>[
        for (int ri = 0; ri < tc.runs.length; ri++)
          textRunOverrides[(tcId, ri)] ??
              animation.data.stringAt(tc.runs[ri].textId) ??
              '',
      ]);
    }
    return (textRunOverrides[(tcId, 0)] ??
            animation.data.stringAt(tc.textId) ??
            '')
        .hashCode;
  }

  bool _shouldSkipUnloadedFontMeasure(
    LiveFlexNodeData lf,
    CompositionData comp,
    double lfWidth,
    double? wrapW,
  ) {
    final ({int tcId, TextConfigData tc})? info =
        _textConfigForNode(comp, lf.textNodeIndex);
    if (info == null) return false;
    if (_areTextConfigFontsReady(info.tc)) return false;
    final bool textChanged = _isTextConfigOverridden(info.tcId, info.tc);
    final bool widthUnchanged = wrapW == null ||
        (lf.padLeft + lf.padRight + wrapW - lfWidth).abs() < 0.5;
    return !textChanged && widthUnchanged;
  }

  bool _areTextConfigFontsReady(TextConfigData tc) {
    if (!animation.isFontReadyForMeasurement(
      animation.data.stringAt(tc.fontFamilyId),
    )) {
      return false;
    }
    for (final TextRunData run in tc.runs) {
      if (!animation.isFontReadyForMeasurement(
        animation.data.stringAt(run.fontFamilyId),
      )) {
        return false;
      }
    }
    return true;
  }

  bool _isTextConfigOverridden(int tcId, TextConfigData tc) {
    if (tc.runs.isNotEmpty) {
      for (int ri = 0; ri < tc.runs.length; ri++) {
        final String? ov = textRunOverrides[(tcId, ri)];
        if (ov != null &&
            ov != (animation.data.stringAt(tc.runs[ri].textId) ?? '')) {
          return true;
        }
      }
      return false;
    }
    final String? ov = textRunOverrides[(tcId, 0)];
    return ov != null && ov != (animation.data.stringAt(tc.textId) ?? '');
  }

  (double w, double h) _measureLeafFlexHugSize(
    int fi,
    LiveFlexNodeData lf,
    _FlexCtx ctx, {
    double? availW,
  }) {
    final double baseW = _lfWidth![fi];
    final double baseH = _lfHeight![fi];
    if (lf.textNodeIndex < 0) return (baseW, baseH);
    final double? wrapW = _leafTextWrapWidth(lf, baseW, availW);
    if (_shouldSkipUnloadedFontMeasure(lf, ctx.comp, baseW, wrapW)) {
      return (baseW, baseH);
    }
    final ({double width, double height, int lineCount}) m =
        _measureFlexText(ctx, lf.textNodeIndex, wrapWidth: wrapW);
    if (m.width <= 0.0 && m.height <= 0.0) return (baseW, baseH);
    double outW = lf.widthScaleType == 2
        ? lf.padLeft + lf.padRight + m.width
        : (wrapW != null ? lf.padLeft + lf.padRight + wrapW : baseW);
    double outH = baseH;
    if (lf.heightScaleType == 2) {
      final double measuredH = lf.padTop + lf.padBottom + m.height;
      final bool preserveSingleLine = wrapW == null &&
          m.lineCount == 1 &&
          baseH > 0.0 &&
          (baseH - measuredH).abs() < 4.0;
      if (!preserveSingleLine) outH = measuredH;
    }
    if (lf.maxWidth > 0.0 && outW > lf.maxWidth) outW = lf.maxWidth;
    if (lf.maxHeight > 0.0 && outH > lf.maxHeight) outH = lf.maxHeight;
    return (outW, outH);
  }

  (double w, double h) _measureFlexHugSize(
    int fi,
    _FlexCtx ctx, {
    double? availW,
    double? availH,
  }) {
    final LiveFlexNodeData lf = ctx.flexNodes[fi];
    final List<int> allKids = ctx.childrenByFlex[fi];
    if (allKids.isEmpty) {
      return _measureLeafFlexHugSize(fi, lf, ctx, availW: availW);
    }
    final List<int> visKids = _visibleFlowChildren(allKids, ctx);
    if (visKids.isEmpty) {
      return (lf.padLeft + lf.padRight, lf.padTop + lf.padBottom);
    }
    final bool isCol = lf.direction == 0 || lf.direction == 1;
    final double? innerMaxW = _innerAvailableSize(
      availW,
      lf.widthScaleType,
      (_lfWidth![fi], lf.maxWidth, lf.padLeft + lf.padRight),
    );
    final double? innerMaxH = _innerAvailableSize(
      availH,
      lf.heightScaleType,
      (_lfHeight![fi], lf.maxHeight, lf.padTop + lf.padBottom),
    );
    final ({List<double> kws, List<double> khs}) childSizes =
        _measureHugChildren(
      visKids,
      ctx,
      innerMaxW: innerMaxW,
      innerMaxH: innerMaxH,
    );
    final double? maxMain = isCol ? innerMaxH : innerMaxW;
    final _HugLayoutCfg cfg = (
      flexNodes: ctx.flexNodes,
      isCol: isCol,
      gapH: _lfGapH![fi],
      gapV: _lfGapV![fi],
      maxMain: maxMain ?? 0.0,
    );
    final bool wrap =
        lf.wrap != 0 && maxMain != null && maxMain > 1e-3 && visKids.length > 1;
    double hw;
    double hh;
    (hw, hh) = wrap
        ? _computeWrappedHugDimensions(lf, visKids, childSizes, cfg)
        : _computeLinearHugDimensions(lf, visKids, childSizes, cfg);
    if (lf.maxWidth > 0.0 && hw > lf.maxWidth) hw = lf.maxWidth;
    if (lf.maxHeight > 0.0 && hh > lf.maxHeight) hh = lf.maxHeight;
    return (hw, hh);
  }

  ({List<double> kws, List<double> khs}) _measureHugChildren(
    List<int> visKids,
    _FlexCtx ctx, {
    double? innerMaxW,
    double? innerMaxH,
  }) {
    final List<double> kws = <double>[];
    final List<double> khs = <double>[];
    for (final int k in visKids) {
      final (double kw, double kh) =
          _measureSingleHugChild(k, ctx, innerMaxW, innerMaxH);
      kws.add(kw);
      khs.add(kh);
    }
    return (kws: kws, khs: khs);
  }

  (double, double) _measureSingleHugChild(
    int k,
    _FlexCtx ctx,
    double? innerMaxW,
    double? innerMaxH,
  ) {
    final LiveFlexNodeData klf = ctx.flexNodes[k];
    final bool khugW = klf.widthScaleType == 2;
    final bool khugH = klf.heightScaleType == 2;
    final bool kfillW = klf.widthScaleType == 1;
    final bool kfillH = klf.heightScaleType == 1;
    double kw = _lfWidth![k];
    double kh = _lfHeight![k];
    if (!khugW && !khugH && !kfillW && !kfillH) return (kw, kh);
    final (double subW, double subH) = _measureFlexHugSize(
      k,
      ctx,
      availW: (kfillW && innerMaxW != null)
          ? math.max(0.0, innerMaxW - klf.marginLeft - klf.marginRight)
          : null,
      availH: (kfillH && innerMaxH != null)
          ? math.max(0.0, innerMaxH - klf.marginTop - klf.marginBottom)
          : null,
    );
    if (khugW || (kfillW && subW > 0.0)) kw = subW;
    if (khugH || (kfillH && subH > 0.0)) kh = subH;
    return (kw, kh);
  }

  void _layoutAbsoluteBox(int fi, _FlexCtx ctx, _AbsParentBox parent) {
    final LiveFlexNodeData lf = ctx.flexNodes[fi];
    final int uL = lf.posEdgeUnits & 3;
    final int uR = (lf.posEdgeUnits >>> 2) & 3;
    final int uT = (lf.posEdgeUnits >>> 4) & 3;
    final int uB = (lf.posEdgeUnits >>> 6) & 3;
    final bool hasPL = uL == 1 || uL == 2;
    final bool hasPR = uR == 1 || uR == 2;
    final bool hasPT = uT == 1 || uT == 2;
    final bool hasPB = uB == 1 || uB == 2;
    final double pL =
        uL == 2 ? parent.width * (lf.posLeft / 100.0) : lf.posLeft;
    final double pR =
        uR == 2 ? parent.width * (lf.posRight / 100.0) : lf.posRight;
    final double pT = uT == 2 ? parent.height * (lf.posTop / 100.0) : lf.posTop;
    final double pB =
        uB == 2 ? parent.height * (lf.posBottom / 100.0) : lf.posBottom;
    final double innerParentW =
        math.max(0.0, parent.width - parent.padL - parent.padR);
    final double innerParentH =
        math.max(0.0, parent.height - parent.padT - parent.padB);

    final double rw = _resolveAbsWidth(
      fi,
      lf,
      ctx,
      (
        parentW: parent.width,
        innerParentW: innerParentW,
        hasBoth: hasPL && hasPR,
        pL: pL,
        pR: pR,
      ),
    );
    final double rh = _resolveAbsHeight(
      fi,
      lf,
      ctx,
      (
        parentW: parent.width,
        parentH: parent.height,
        innerParentH: innerParentH,
        rw: rw,
        hasBoth: hasPT && hasPB,
        pT: pT,
        pB: pB,
      ),
    );
    final double? posX = _resolveAbsAxisPos(
      (
        hasStart: hasPL,
        hasEnd: hasPR,
        startOffset: pL,
        endOffset: pR,
        marginStart: lf.marginLeft,
        marginEnd: lf.marginRight,
        size: rw,
        parentSize: parent.width,
        parentPadStart: parent.padL,
        innerParentSize: innerParentW,
        align: parent.hAlign,
        hasParent: lf.parentFlexIndex >= 0,
      ),
    );
    if (posX != null) ctx.states[lf.nodeIndex].posX = posX;
    final double? posY = _resolveAbsAxisPos(
      (
        hasStart: hasPT,
        hasEnd: hasPB,
        startOffset: pT,
        endOffset: pB,
        marginStart: lf.marginTop,
        marginEnd: lf.marginBottom,
        size: rh,
        parentSize: parent.height,
        parentPadStart: parent.padT,
        innerParentSize: innerParentH,
        align: parent.vAlign,
        hasParent: lf.parentFlexIndex >= 0,
      ),
    );
    if (posY != null) ctx.states[lf.nodeIndex].posY = posY;
    _layoutFlexContainer(fi, rw, rh, ctx);
  }

  double _resolveAbsWidth(
    int fi,
    LiveFlexNodeData lf,
    _FlexCtx ctx,
    ({
      double parentW,
      double innerParentW,
      bool hasBoth,
      double pL,
      double pR,
    }) d,
  ) {
    double rw;
    if (d.hasBoth && (lf.widthUnit == 3 || lf.widthScaleType == 1)) {
      rw = math.max(
        0.0,
        d.parentW - d.pL - d.pR - lf.marginLeft - lf.marginRight,
      );
    } else if (lf.widthScaleType == 1) {
      rw = math.max(0.0, d.innerParentW - lf.marginLeft - lf.marginRight);
    } else if (lf.widthUnit == 2 && _lfWidth![fi] > 0.0) {
      rw = d.parentW * (_lfWidth![fi] / 100.0);
    } else if (lf.widthScaleType == 2) {
      final (double hw, double _) = _measureFlexHugSize(
        fi,
        ctx,
        availW: d.parentW > 0.0 ? d.parentW : null,
      );
      rw = hw > 0.0 ? hw : _lfWidth![fi];
    } else {
      rw = _lfWidth![fi];
    }
    if (lf.maxWidth > 0.0 && rw > lf.maxWidth) rw = lf.maxWidth;
    return rw;
  }

  double _resolveAbsHeight(
    int fi,
    LiveFlexNodeData lf,
    _FlexCtx ctx,
    ({
      double parentW,
      double parentH,
      double innerParentH,
      double rw,
      bool hasBoth,
      double pT,
      double pB,
    }) d,
  ) {
    double rh = _lfHeight![fi];
    if (d.hasBoth && (lf.heightUnit == 3 || lf.heightScaleType == 1)) {
      rh = math.max(
        0.0,
        d.parentH - d.pT - d.pB - lf.marginTop - lf.marginBottom,
      );
    } else if (lf.heightScaleType == 1) {
      rh = math.max(0.0, d.innerParentH - lf.marginTop - lf.marginBottom);
    } else if (lf.heightUnit == 2 && rh > 0.0) {
      rh = d.parentH * (rh / 100.0);
    } else if (lf.heightScaleType == 2) {
      final double? availW =
          _positiveOrNull(d.rw) ?? _positiveOrNull(d.parentW);
      final (double _, double hh) = _measureFlexHugSize(
        fi,
        ctx,
        availW: availW,
        availH: _positiveOrNull(d.parentH),
      );
      if (hh > 0.0) rh = hh;
    }
    if (lf.maxHeight > 0.0 && rh > lf.maxHeight) rh = lf.maxHeight;
    return rh;
  }

  void _layoutFlexContainer(int fi, double cw, double ch, _FlexCtx ctx) {
    final LiveFlexNodeData lf = ctx.flexNodes[fi];
    _updateFlexRectGeom(lf.rectGeometryIndex, cw, ch);
    _updateFlexTextBoxLayout(lf, cw, ctx);

    final List<int> allKids = ctx.childrenByFlex[fi];
    if (allKids.isEmpty) return;

    final List<int> visKids = <int>[];
    final List<int> absKids = <int>[];
    for (final int c in allKids) {
      final LiveFlexNodeData clf = ctx.flexNodes[c];
      if (clf.nodeIndex >= ctx.states.length) continue;
      if (!ctx.states[clf.nodeIndex].visible) {
        if (clf.clipToBounds) {
          _updateFlexRectGeom(clf.rectGeometryIndex, 0.0, 0.0);
        }
        continue;
      }
      if (clf.isAbsolute) {
        absKids.add(c);
      } else {
        visKids.add(c);
      }
    }
    if (visKids.isNotEmpty) {
      _layoutFlowChildren(fi, lf, visKids, (cw: cw, ch: ch, ctx: ctx));
    }
    for (final int c in absKids) {
      _layoutAbsoluteBox(
        c,
        ctx,
        (
          width: cw,
          height: ch,
          padL: lf.padLeft,
          padR: lf.padRight,
          padT: lf.padTop,
          padB: lf.padBottom,
          hAlign: lf.hAlign,
          vAlign: lf.vAlign,
        ),
      );
    }
  }

  void _updateFlexTextBoxLayout(
    LiveFlexNodeData lf,
    double cw,
    _FlexCtx ctx,
  ) {
    if (lf.textNodeIndex < 0 || lf.textNodeIndex >= ctx.states.length) return;
    final ({int tcId, TextConfigData tc})? info =
        _textConfigForNode(ctx.comp, lf.textNodeIndex);
    if (info == null) return;
    final double innerW = math.max(0.0, cw - lf.padLeft - lf.padRight);
    final bool isBoxed = lf.widthScaleType != 2 || info.tc.boxWidth > 0.0;
    if (isBoxed && innerW > 1e-3) {
      liveTextBoxWidths[(ctx.compIdx, lf.textNodeIndex)] = innerW;
      ctx.states[lf.textNodeIndex].posX = lf.padLeft;
    } else {
      liveTextBoxWidths.remove((ctx.compIdx, lf.textNodeIndex));
      ctx.states[lf.textNodeIndex].posX = switch (info.tc.textAlign) {
        1 => cw * 0.5,
        2 => cw,
        _ => 0.0,
      };
    }
  }

  void _layoutFlowChildren(
    int fi,
    LiveFlexNodeData lf,
    List<int> visKids,
    ({double cw, double ch, _FlexCtx ctx}) env,
  ) {
    final bool isCol = lf.direction == 0 || lf.direction == 1;
    final bool isReverse = lf.direction == 1 || lf.direction == 3;
    final double innerW = math.max(0.0, env.cw - lf.padLeft - lf.padRight);
    final double innerH = math.max(0.0, env.ch - lf.padTop - lf.padBottom);
    final double gap = isCol ? _lfGapV![fi] : _lfGapH![fi];
    final double crossGap = isCol ? _lfGapH![fi] : _lfGapV![fi];
    final double availMain = isCol ? innerH : innerW;
    final double availCross = isCol ? innerW : innerH;
    final double totalGap = gap * math.max(0, visKids.length - 1);

    final ({
      List<double> mws,
      List<double> mhs,
      List<double> flexGrows,
      double baseMainSum,
      double totalGrow,
    }) measured = _measureFlowChildren(
      visKids,
      env.ctx,
      (innerW: innerW, innerH: innerH, isCol: isCol),
    );
    _applyFlexGrow(
      measured.mws,
      measured.mhs,
      measured.flexGrows,
      (
        availMain: availMain,
        totalGap: totalGap,
        baseMainSum: measured.baseMainSum,
        totalGrow: measured.totalGrow,
        isCol: isCol,
      ),
    );
    if (lf.wrap == 0 && availMain > 1e-3) {
      _applyFlexShrink(
        visKids,
        env.ctx.flexNodes,
        (mws: measured.mws, mhs: measured.mhs),
        (availMain: availMain, totalGap: totalGap, isCol: isCol),
      );
    }

    if (lf.wrap != 0 && visKids.length > 1 && availMain > 1e-3) {
      _layoutWrappedFlowLines(
        lf,
        visKids,
        (mws: measured.mws, mhs: measured.mhs),
        (
          ctx: env.ctx,
          availMain: availMain,
          availCross: availCross,
          gap: gap,
          crossGap: crossGap,
          isCol: isCol,
          isReverse: isReverse,
        ),
      );
      return;
    }

    double mainSum = 0.0;
    for (int idx = 0; idx < visKids.length; idx++) {
      mainSum += _itemMainSize(
        env.ctx.flexNodes[visKids[idx]],
        measured.mws[idx],
        measured.mhs[idx],
        isCol,
      );
    }
    final (double cursor, double stepGap) = _computeLineJustify(
      (
        justifyMode: lf.justifyMode,
        count: visKids.length,
        availMain: availMain,
        rawMainSum: mainSum,
        totalMainWithGap: mainSum + totalGap,
        mainAlign: isCol ? lf.vAlign : lf.hAlign,
        gap: gap,
      ),
    );
    _placeFlexLine(
      visKids,
      List<int>.generate(visKids.length, (int i) => i, growable: false),
      (mws: measured.mws, mhs: measured.mhs),
      (
        ctx: env.ctx,
        spec: (
          parent: lf,
          padL: lf.padLeft,
          padT: lf.padTop,
          availMain: availMain,
          lineCross: isCol ? innerW : innerH,
          crossCursor: 0.0,
          cursor: cursor,
          stepGap: stepGap,
          isCol: isCol,
          isReverse: isReverse,
        ),
      ),
    );
  }

  ({
    List<double> mws,
    List<double> mhs,
    List<double> flexGrows,
    double baseMainSum,
    double totalGrow,
  }) _measureFlowChildren(
    List<int> visKids,
    _FlexCtx ctx,
    ({double innerW, double innerH, bool isCol}) box,
  ) {
    final List<double> mws = <double>[];
    final List<double> mhs = <double>[];
    final List<double> flexGrows = <double>[];
    double baseMainSum = 0.0;
    double totalGrow = 0.0;

    for (final int c in visKids) {
      final LiveFlexNodeData clf = ctx.flexNodes[c];
      final double availW =
          math.max(0.0, box.innerW - clf.marginLeft - clf.marginRight);
      final double availH =
          math.max(0.0, box.innerH - clf.marginTop - clf.marginBottom);
      double mw = _resolveChildWidth(c, ctx, box.innerW, availW);
      double mh = _resolveChildHeight(c, ctx, (box.innerH, availW, availH, mw));
      final bool mainFill =
          box.isCol ? clf.heightScaleType == 1 : clf.widthScaleType == 1;
      if (mainFill) {
        if (box.isCol) {
          mh = 0.0;
        } else {
          mw = 0.0;
        }
      }
      final double effGrow =
          (mainFill && clf.flexGrow <= 0.0) ? 1.0 : clf.flexGrow;
      mws.add(mw);
      mhs.add(mh);
      flexGrows.add(effGrow);
      totalGrow += effGrow;
      baseMainSum += _itemMainSize(clf, mw, mh, box.isCol);
    }
    return (
      mws: mws,
      mhs: mhs,
      flexGrows: flexGrows,
      baseMainSum: baseMainSum,
      totalGrow: totalGrow,
    );
  }

  double _resolveChildWidth(
    int c,
    _FlexCtx ctx,
    double innerW,
    double availW,
  ) {
    final LiveFlexNodeData clf = ctx.flexNodes[c];
    final double rawW = _lfWidth![c];
    if (clf.widthScaleType == 1) return availW;
    if (clf.widthUnit == 2) return rawW > 0.0 ? innerW * (rawW / 100.0) : 0.0;
    if (clf.widthScaleType == 2) {
      final (double hw, double _) = _measureFlexHugSize(
        c,
        ctx,
        availW: availW > 0.0 ? availW : null,
      );
      return hw > 0.0 ? hw : (rawW > 0.0 ? rawW : availW);
    }
    return rawW;
  }

  double _resolveChildHeight(
    int c,
    _FlexCtx ctx,
    (double innerH, double availW, double availH, double mw) dim,
  ) {
    final LiveFlexNodeData clf = ctx.flexNodes[c];
    final (double innerH, double availW, double availH, double mw) = dim;
    final double rawH = _lfHeight![c];
    if (clf.heightScaleType == 1) return availH;
    if (clf.heightUnit == 2) return rawH > 0.0 ? innerH * (rawH / 100.0) : 0.0;
    if (clf.heightScaleType == 2) {
      final (double _, double hh) = _measureFlexHugSize(
        c,
        ctx,
        availW: mw > 0.0 ? mw : (availW > 0.0 ? availW : null),
        availH: availH > 0.0 ? availH : null,
      );
      return hh > 0.0 ? hh : rawH;
    }
    return rawH;
  }

  void _layoutWrappedFlowLines(
    LiveFlexNodeData lf,
    List<int> visKids,
    ({List<double> mws, List<double> mhs}) sizes,
    ({
      _FlexCtx ctx,
      double availMain,
      double availCross,
      double gap,
      double crossGap,
      bool isCol,
      bool isReverse,
    }) env,
  ) {
    final ({
      List<List<int>> lines,
      List<double> lineMainSums,
      List<double> lineCrossMaxes,
    }) wrapped = _partitionFlexLines(
      visKids,
      env.ctx.flexNodes,
      sizes,
      (availMain: env.availMain, gap: env.gap, isCol: env.isCol),
    );
    double totalCross = 0.0;
    for (int li = 0; li < wrapped.lines.length; li++) {
      totalCross += wrapped.lineCrossMaxes[li];
      if (li > 0) totalCross += env.crossGap;
    }
    final int crossAlign = env.isCol ? lf.hAlign : lf.vAlign;
    double crossCursor = switch (crossAlign) {
      1 => (env.availCross - totalCross) * 0.5,
      2 => env.availCross - totalCross,
      _ => 0.0,
    };
    for (int li = 0; li < wrapped.lines.length; li++) {
      final List<int> line = wrapped.lines[li];
      final double lineCross = wrapped.lineCrossMaxes[li];
      double rawItemMainSum = 0.0;
      for (final int idx in line) {
        rawItemMainSum += _itemMainSize(
          env.ctx.flexNodes[visKids[idx]],
          sizes.mws[idx],
          sizes.mhs[idx],
          env.isCol,
        );
      }
      final (double lineCursor, double lineStepGap) = _computeLineJustify(
        (
          justifyMode: lf.justifyMode,
          count: line.length,
          availMain: env.availMain,
          rawMainSum: rawItemMainSum,
          totalMainWithGap: wrapped.lineMainSums[li],
          mainAlign: env.isCol ? lf.vAlign : lf.hAlign,
          gap: env.gap,
        ),
      );
      _placeFlexLine(
        visKids,
        line,
        sizes,
        (
          ctx: env.ctx,
          spec: (
            parent: lf,
            padL: lf.padLeft,
            padT: lf.padTop,
            availMain: env.availMain,
            lineCross: lineCross,
            crossCursor: crossCursor,
            cursor: lineCursor,
            stepGap: lineStepGap,
            isCol: env.isCol,
            isReverse: env.isReverse,
          ),
        ),
      );
      crossCursor += lineCross + env.crossGap;
    }
  }

  void _placeFlexLine(
    List<int> visKids,
    List<int> lineIndices,
    ({List<double> mws, List<double> mhs}) sizes,
    ({_FlexCtx ctx, _FlexLineSpec spec}) env,
  ) {
    final _FlexLineSpec s = env.spec;
    double cursor = s.cursor;
    for (final int idx in lineIndices) {
      final int c = visKids[idx];
      final LiveFlexNodeData clf = env.ctx.flexNodes[c];
      double mw = sizes.mws[idx];
      double mh = sizes.mhs[idx];
      final double ml = clf.marginLeft;
      final double mr = clf.marginRight;
      final double mt = clf.marginTop;
      final double mb = clf.marginBottom;
      if (clf.alignSelf == 4 && s.isCol) {
        mw = math.max(0.0, s.lineCross - ml - mr);
      } else if (clf.alignSelf == 4) {
        mh = math.max(0.0, s.lineCross - mt - mb);
      }
      final double cx;
      final double cy;
      if (s.isCol) {
        cy = s.isReverse
            ? s.padT + (s.availMain - cursor - mb - mh)
            : s.padT + cursor + mt;
        cx = s.padL +
            s.crossCursor +
            ml +
            _crossAxisOffset(
              clf.alignSelf,
              s.parent.hAlign,
              s.lineCross - ml - mr - mw,
            );
        cursor += mh + mt + mb + s.stepGap;
      } else {
        cx = s.isReverse
            ? s.padL + (s.availMain - cursor - mr - mw)
            : s.padL + cursor + ml;
        cy = s.padT +
            s.crossCursor +
            mt +
            _crossAxisOffset(
              clf.alignSelf,
              s.parent.vAlign,
              s.lineCross - mt - mb - mh,
            );
        cursor += mw + ml + mr + s.stepGap;
      }
      env.ctx.states[clf.nodeIndex].posX = cx;
      env.ctx.states[clf.nodeIndex].posY = cy;
      _layoutFlexContainer(c, mw, mh, env.ctx);
    }
  }
}

List<List<int>>? _freezeIndexSets(List<Set<int>>? sets) => sets == null
    ? null
    : <List<int>>[for (final Set<int> s in sets) s.toList(growable: false)];

List<int> _visibleFlowChildren(List<int> allKids, _FlexCtx ctx) {
  final List<int> visKids = <int>[];
  for (final int c in allKids) {
    final LiveFlexNodeData clf = ctx.flexNodes[c];
    if (!clf.isAbsolute &&
        clf.nodeIndex < ctx.states.length &&
        ctx.states[clf.nodeIndex].visible) {
      visKids.add(c);
    }
  }
  return visKids;
}

double _itemMainSize(LiveFlexNodeData clf, double w, double h, bool isCol) =>
    isCol
        ? (h + clf.marginTop + clf.marginBottom)
        : (w + clf.marginLeft + clf.marginRight);

double _itemCrossSize(LiveFlexNodeData clf, double w, double h, bool isCol) =>
    isCol
        ? (w + clf.marginLeft + clf.marginRight)
        : (h + clf.marginTop + clf.marginBottom);

typedef _HugLayoutCfg = ({
  List<LiveFlexNodeData> flexNodes,
  bool isCol,
  double gapH,
  double gapV,
  double maxMain,
});

double? _positiveOrNull(double v) => v > 0.0 ? v : null;

double? _leafTextWrapWidth(LiveFlexNodeData lf, double baseW, double? availW) {
  if (lf.widthScaleType == 2) return null;
  final double containerW =
      (lf.widthScaleType == 1 && availW != null && availW > 0.0)
          ? availW
          : baseW;
  final double inner = containerW - lf.padLeft - lf.padRight;
  return inner > 1e-3 ? inner : null;
}

double? _innerAvailableSize(
  double? avail,
  int scaleType,
  (double base, double maxVal, double padSum) d,
) {
  final (double base, double maxVal, double padSum) = d;
  final double? eff = avail ??
      (scaleType == 0 && base > 0.0 ? base : (maxVal > 0.0 ? maxVal : null));
  return eff != null ? math.max(0.0, eff - padSum) : null;
}

(double, double) _computeWrappedHugDimensions(
  LiveFlexNodeData lf,
  List<int> visKids,
  ({List<double> kws, List<double> khs}) childSizes,
  _HugLayoutCfg cfg,
) {
  final double mainGap = cfg.isCol ? cfg.gapV : cfg.gapH;
  final double crossGap = cfg.isCol ? cfg.gapH : cfg.gapV;
  final ({
    List<List<int>> lines,
    List<double> lineMainSums,
    List<double> lineCrossMaxes,
  }) wrapped = _partitionFlexLines(
    visKids,
    cfg.flexNodes,
    (mws: childSizes.kws, mhs: childSizes.khs),
    (availMain: cfg.maxMain, gap: mainGap, isCol: cfg.isCol),
  );
  double maxLineMain = 0.0;
  double totalCross = 0.0;
  for (int i = 0; i < wrapped.lines.length; i++) {
    if (wrapped.lineMainSums[i] > maxLineMain) {
      maxLineMain = wrapped.lineMainSums[i];
    }
    totalCross += wrapped.lineCrossMaxes[i];
    if (i > 0) totalCross += crossGap;
  }
  return (
    lf.padLeft + lf.padRight + (cfg.isCol ? totalCross : maxLineMain),
    lf.padTop + lf.padBottom + (cfg.isCol ? maxLineMain : totalCross),
  );
}

(double, double) _computeLinearHugDimensions(
  LiveFlexNodeData lf,
  List<int> visKids,
  ({List<double> kws, List<double> khs}) childSizes,
  _HugLayoutCfg cfg,
) {
  double sumW = 0.0;
  double maxW = 0.0;
  double sumH = 0.0;
  double maxH = 0.0;
  for (int ki = 0; ki < visKids.length; ki++) {
    final LiveFlexNodeData klf = cfg.flexNodes[visKids[ki]];
    final double ow = childSizes.kws[ki] + klf.marginLeft + klf.marginRight;
    final double oh = childSizes.khs[ki] + klf.marginTop + klf.marginBottom;
    sumW += ow;
    if (ow > maxW) maxW = ow;
    sumH += oh;
    if (oh > maxH) maxH = oh;
  }
  if (cfg.isCol) {
    return (
      lf.padLeft + lf.padRight + maxW,
      lf.padTop + lf.padBottom + sumH + cfg.gapV * (visKids.length - 1),
    );
  }
  return (
    lf.padLeft + lf.padRight + sumW + cfg.gapH * (visKids.length - 1),
    lf.padTop + lf.padBottom + maxH,
  );
}

double? _resolveAbsAxisPos(
  ({
    bool hasStart,
    bool hasEnd,
    double startOffset,
    double endOffset,
    double marginStart,
    double marginEnd,
    double size,
    double parentSize,
    double parentPadStart,
    double innerParentSize,
    int align,
    bool hasParent,
  }) d,
) {
  if (d.hasEnd && !d.hasStart) {
    return d.parentSize - d.endOffset - d.size - d.marginEnd;
  }
  if (d.hasStart) return d.startOffset + d.marginStart;
  if (!d.hasParent) return null;
  final double free = d.innerParentSize - d.marginStart - d.marginEnd - d.size;
  return d.parentPadStart +
      d.marginStart +
      switch (d.align) {
        1 => free * 0.5,
        2 => free,
        _ => 0.0,
      };
}

void _applyFlexGrow(
  List<double> mws,
  List<double> mhs,
  List<double> flexGrows,
  ({
    double availMain,
    double totalGap,
    double baseMainSum,
    double totalGrow,
    bool isCol,
  }) cfg,
) {
  if (cfg.totalGrow <= 1e-6) return;
  final double freeMain =
      math.max(0.0, cfg.availMain - cfg.totalGap - cfg.baseMainSum);
  final List<double> target = cfg.isCol ? mhs : mws;
  for (int idx = 0; idx < flexGrows.length; idx++) {
    final double g = flexGrows[idx];
    if (g <= 1e-6) continue;
    target[idx] += freeMain * (g / cfg.totalGrow);
  }
}

void _applyFlexShrink(
  List<int> visKids,
  List<LiveFlexNodeData> flexNodes,
  ({List<double> mws, List<double> mhs}) sizes,
  ({double availMain, double totalGap, bool isCol}) cfg,
) {
  final List<double> mainSizes = cfg.isCol ? sizes.mhs : sizes.mws;
  double curMainTotal = cfg.totalGap;
  double weightedShrink = 0.0;
  for (int idx = 0; idx < visKids.length; idx++) {
    final LiveFlexNodeData clf = flexNodes[visKids[idx]];
    final double sz = mainSizes[idx];
    final double marg = cfg.isCol
        ? (clf.marginTop + clf.marginBottom)
        : (clf.marginLeft + clf.marginRight);
    curMainTotal += sz + marg;
    if (clf.flexShrink > 1e-6 && sz > 1e-6) {
      weightedShrink += clf.flexShrink * sz;
    }
  }
  final double overflow = curMainTotal - cfg.availMain;
  if (overflow <= 1e-3 || weightedShrink <= 1e-6) return;
  for (int idx = 0; idx < visKids.length; idx++) {
    final double sh = flexNodes[visKids[idx]].flexShrink;
    final double sz = mainSizes[idx];
    if (sh <= 1e-6 || sz <= 1e-6) continue;
    mainSizes[idx] = math.max(0.0, sz - overflow * (sh * sz / weightedShrink));
  }
}

({
  List<List<int>> lines,
  List<double> lineMainSums,
  List<double> lineCrossMaxes,
}) _partitionFlexLines(
  List<int> visKids,
  List<LiveFlexNodeData> flexNodes,
  ({List<double> mws, List<double> mhs}) sizes,
  ({double availMain, double gap, bool isCol}) cfg,
) {
  final List<List<int>> lines = <List<int>>[];
  final List<double> lineMainSums = <double>[];
  final List<double> lineCrossMaxes = <double>[];
  List<int> curLine = <int>[];
  double curMain = 0.0;
  double curCross = 0.0;
  for (int idx = 0; idx < visKids.length; idx++) {
    final LiveFlexNodeData clf = flexNodes[visKids[idx]];
    final double im =
        _itemMainSize(clf, sizes.mws[idx], sizes.mhs[idx], cfg.isCol);
    final double ic =
        _itemCrossSize(clf, sizes.mws[idx], sizes.mhs[idx], cfg.isCol);
    final double addMain = curLine.isEmpty ? im : (cfg.gap + im);
    if (curLine.isNotEmpty && curMain + addMain > cfg.availMain + 0.5) {
      lines.add(curLine);
      lineMainSums.add(curMain);
      lineCrossMaxes.add(curCross);
      curLine = <int>[idx];
      curMain = im;
      curCross = ic;
    } else {
      curLine.add(idx);
      curMain += addMain;
      if (ic > curCross) curCross = ic;
    }
  }
  if (curLine.isNotEmpty) {
    lines.add(curLine);
    lineMainSums.add(curMain);
    lineCrossMaxes.add(curCross);
  }
  return (
    lines: lines,
    lineMainSums: lineMainSums,
    lineCrossMaxes: lineCrossMaxes,
  );
}

(double cursor, double stepGap) _computeLineJustify(
  ({
    int justifyMode,
    int count,
    double availMain,
    double rawMainSum,
    double totalMainWithGap,
    int mainAlign,
    double gap,
  }) d,
) {
  if (d.availMain > d.rawMainSum) {
    if (d.justifyMode == 1 && d.count > 1) {
      return (0.0, (d.availMain - d.rawMainSum) / (d.count - 1));
    }
    if (d.justifyMode == 2 && d.count >= 1) {
      final double slot = (d.availMain - d.rawMainSum) / d.count;
      return (slot * 0.5, slot);
    }
    if (d.justifyMode == 3 && d.count >= 1) {
      final double slot = (d.availMain - d.rawMainSum) / (d.count + 1);
      return (slot, slot);
    }
  }
  final double cur = switch (d.mainAlign) {
    1 => (d.availMain - d.totalMainWithGap) * 0.5,
    2 => d.availMain - d.totalMainWithGap,
    _ => 0.0,
  };
  return (cur, d.gap);
}

double _crossAxisOffset(int alignSelf, int defaultCrossAlign, double free) {
  final int eff = switch (alignSelf) {
    1 || 4 => 0,
    2 => 1,
    3 => 2,
    _ => defaultCrossAlign,
  };
  return switch (eff) {
    1 => free * 0.5,
    2 => free,
    _ => 0.0,
  };
}
