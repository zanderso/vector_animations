// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'svg_frontend.dart';

const Set<String> _nonVisualSvgTags = <String>{
  'defs',
  'title',
  'desc',
  'metadata',
  'style',
};

const Set<String> _skippedVisitTags = <String>{
  'defs',
  'style',
  'title',
  'desc',
  'metadata',
  'linearGradient',
  'radialGradient',
  'pattern',
  'clipPath',
  'mask',
  'marker',
  'filter',
  'symbol',
  'animate',
  'animateTransform',
  'animateMotion',
  'animateColor',
  'set',
};

typedef _ElementEmitContext = ({
  int parentNodeId,
  _InheritedStyle style,
  Affine2D tf,
  List<IrMask> masks,
  MatteMode matteMode,
  int matteSourceNodeId,
  List<int> effectIds,
  _SvgContext ctx,
});

typedef _VisitStyleBundle = ({
  int parentNodeId,
  _InheritedStyle style,
  Affine2D attrTf,
  Affine2D tf,
  bool hasAnimCssTf,
  List<int> effectIds,
  _SvgContext ctx,
});

typedef _FastPatternShape = ({
  int geomId,
  List<int> paintIds,
  Affine2D tf,
  double op,
  CodecBlendMode blend,
});

typedef _TextChunk = ({
  double x,
  double y,
  _InheritedStyle baseStyle,
  XmlElement? sourceEl,
  List<IrTextRun> runs,
  int? primaryFillId,
  int? primaryStrokeId,
});

IrTransform _affineToIrTransform(Affine2D tf) =>
    tf.isIdentity ? IrTransform() : IrTransform(affineMatrix: tf.toList());

bool _isContainerVisible(
  XmlElement el,
  _InheritedStyle style,
  _SvgContext ctx,
) =>
    style.displayNone
        ? false
        : (style.visibilityHidden ? _hasVisibleDescendant(el, ctx) : true);

(int? fillId, int? strokeId) _findFillAndStrokePaintIds(
  List<int> paintIds,
  _SvgContext ctx,
) =>
    (
      paintIds
          .where((int id) => ctx.doc.paints[id].style == CodecPaintStyle.fill)
          .firstOrNull,
      paintIds
          .where((int id) => ctx.doc.paints[id].style == CodecPaintStyle.stroke)
          .firstOrNull,
    );

bool _isSmilAdditiveTransform(XmlElement c) =>
    (c.getAttribute('additive') ?? '').toLowerCase() == 'sum' ||
    (c.getAttribute('by') != null &&
        c.getAttribute('from') == null &&
        c.getAttribute('values') == null);

int _countVisualUseLeaves(XmlElement el, int count) {
  int cur = count;
  for (final XmlElement child in el.childElements) {
    final String ct = child.name.local;
    if (_nonVisualSvgTags.contains(ct) || _smilElementTags.contains(ct)) {
      continue;
    }
    if (ct == 'use') return 2;
    if (ct != 'g' && ct != 'a' && ct != 'switch') {
      cur++;
      if (cur >= 2) return cur;
    }
    cur = _countVisualUseLeaves(child, cur);
    if (cur >= 2) return cur;
  }
  return cur;
}

bool _useRefHasCycle(
  XmlElement useEl,
  Set<String> path,
  _SvgContext ctx,
  Set<String> safeIds,
) {
  final String? refId = SvgAnimationFrontend._useRefId(useEl);
  if (refId == null) return false;
  if (path.contains(refId)) return true;
  if (safeIds.contains(refId)) return false;
  final XmlElement? next = ctx.elementsById[refId];
  if (next == null) return false;
  path.add(refId);
  final bool hasCycle = _subtreeHasUseCycle(next, path, ctx, safeIds);
  path.remove(refId);
  if (hasCycle) return true;
  safeIds.add(refId);
  return false;
}

bool _subtreeHasUseCycle(
  XmlElement el,
  Set<String> path,
  _SvgContext ctx,
  Set<String> safeIds,
) {
  for (final XmlElement child in el.childElements) {
    final String tag = child.name.local;
    if (_nonVisualSvgTags.contains(tag)) continue;
    final bool cycle = tag == 'use'
        ? _useRefHasCycle(child, path, ctx, safeIds)
        : _subtreeHasUseCycle(child, path, ctx, safeIds);
    if (cycle) return true;
  }
  return false;
}

bool _subtreeHasAnimations(
  XmlElement el,
  _InheritedStyle parentStyle,
  _SvgContext ctx,
  Set<String> visitedUseIds,
) {
  final String tag = el.name.local;
  if (_smilElementTags.contains(tag)) return true;
  if (_nonVisualSvgTags.contains(tag)) return false;

  final _InheritedStyle st = parentStyle.merge(el, ctx);
  if (_parseCssAnimations(st).isNotEmpty) return true;

  final _InheritedStyle childStyle = st.forChildren();
  if (tag == 'use') {
    final String? refId = SvgAnimationFrontend._useRefId(el);
    final XmlElement? target = refId != null && visitedUseIds.add(refId)
        ? ctx.elementsById[refId]
        : null;
    if (target != null &&
        _subtreeHasAnimations(target, childStyle, ctx, visitedUseIds)) {
      return true;
    }
  }
  for (final XmlElement child in el.childElements) {
    if (_subtreeHasAnimations(child, childStyle, ctx, visitedUseIds)) {
      return true;
    }
  }
  return false;
}

/// Checks whether any descendant of [el] explicitly sets `visibility="visible"`
/// (without an intervening `display="none"`), so a container with
/// `visibility="hidden"` remains traversable to reveal that descendant.
bool _hasVisibleDescendant(XmlElement el, _SvgContext ctx) {
  for (final XmlElement child in el.childElements) {
    final Map<String, String> cssMap = _computeElementCascadedCss(
      child,
      const <String, String>{},
      ctx,
    );
    final String? disp = (cssMap['display'] ?? child.getAttribute('display'))
        ?.trim()
        .toLowerCase();
    if (disp == 'none') continue;
    final String? vis =
        (cssMap['visibility'] ?? child.getAttribute('visibility'))
            ?.trim()
            .toLowerCase();
    if (vis == 'visible' || _hasVisibleDescendant(child, ctx)) return true;
  }
  return false;
}

IrNode _createStyledNode(
  XmlElement el,
  NodeKind kind,
  _ElementEmitContext ec, {
  String? nameOverride,
  bool? visibleOverride,
  int? imageId,
  int? textConfigId,
}) =>
    IrNode(
      id: ec.ctx.comp.nodes.length,
      kind: kind,
      parentId: ec.parentNodeId,
      name: nameOverride ?? el.getAttribute('id'),
      opacity: ec.style.opacity,
      visible: visibleOverride ?? ec.style.visible,
      blendMode: ec.style.blendMode,
      transform: _affineToIrTransform(ec.tf),
      masks: ec.masks,
      matteMode: ec.matteMode,
      matteSourceNodeId: ec.matteSourceNodeId,
      effectIds: ec.effectIds,
      imageId: imageId,
      textConfigId: textConfigId,
    );

extension _SvgFrontendElements on SvgAnimationFrontend {
  void _visitElement(
    XmlElement el,
    int parentNodeId,
    _InheritedStyle inherited,
    _SvgContext ctx,
  ) {
    final String tag = el.name.local;
    if (_skippedVisitTags.contains(tag)) return;

    final _InheritedStyle style = inherited.merge(el, ctx);
    final Affine2D attrTf = parseSvgTransform(el.getAttribute('transform'));
    final Affine2D tf = _composeStaticCssTransform(attrTf, style, null, ctx);
    final _VisitStyleBundle bundle = (
      parentNodeId: parentNodeId,
      style: style,
      attrTf: attrTf,
      tf: tf,
      hasAnimCssTf: _hasAnimatedCssTransform(style, ctx),
      effectIds: _resolveFilters(el, style, ctx),
      ctx: ctx,
    );

    switch (tag) {
      case 'g' || 'a':
        _emitGroupElement(el, bundle);
      case 'svg':
        _emitNestedSvgElement(el, bundle);
      case 'use':
        _emitUseElement(el, bundle);
      case 'image' || 'text':
        final List<IrMask> masks = _resolveClipMasks(el, style, ctx);
        final (MatteMode matteMode, int matteSourceNodeId) = _resolveSvgMask(
          el,
          style,
          parentNodeId,
          tf,
          ctx,
        );
        final _ElementEmitContext ec = (
          parentNodeId: parentNodeId,
          style: style,
          tf: tf,
          masks: masks,
          matteMode: matteMode,
          matteSourceNodeId: matteSourceNodeId,
          effectIds: bundle.effectIds,
          ctx: ctx,
        );
        if (tag == 'image') {
          _emitImageElement(el, ec);
        } else {
          _emitTextElement(el, ec);
        }
      default:
        _emitShapeElement(el, bundle);
    }
  }

  void _emitGroupElement(XmlElement el, _VisitStyleBundle b) {
    final List<IrMask> masks = _resolveClipMasks(el, b.style, b.ctx);
    final (MatteMode matteMode, int matteSourceNodeId) = _resolveSvgMask(
      el,
      b.style,
      b.parentNodeId,
      b.tf,
      b.ctx,
    );
    int groupParentId = b.parentNodeId;
    Affine2D groupTf = b.tf;
    if (!b.attrTf.isIdentity && b.hasAnimCssTf) {
      final int staticWrapId = b.ctx.comp.nodes.length;
      b.ctx.comp.nodes.add(
        IrNode(
          id: staticWrapId,
          kind: NodeKind.group,
          parentId: b.parentNodeId,
          transform: IrTransform(affineMatrix: b.attrTf.toList()),
        ),
      );
      groupParentId = staticWrapId;
      groupTf = Affine2D.identity;
    }
    final IrNode groupNode = _createStyledNode(
      el,
      NodeKind.group,
      (
        parentNodeId: groupParentId,
        style: b.style,
        tf: groupTf,
        masks: masks,
        matteMode: matteMode,
        matteSourceNodeId: matteSourceNodeId,
        effectIds: b.effectIds,
        ctx: b.ctx,
      ),
      visibleOverride: _isContainerVisible(el, b.style, b.ctx),
    );
    b.ctx.comp.nodes.add(groupNode);
    final int childParentId = _attachSmilAnimations(
      el,
      groupNode,
      null,
      null,
      null,
      b.ctx,
      style: b.style,
    );
    _attachCssAnimations(el, b.style, groupNode, null, null, null, b.ctx);
    for (final XmlElement child in el.childElements) {
      _visitElement(child, childParentId, b.style.forChildren(), b.ctx);
    }
  }

  void _emitNestedSvgElement(XmlElement el, _VisitStyleBundle b) {
    final _SvgContext ctx = b.ctx;
    final double nx = _parseCssLength(
          el.getAttribute('x'),
          fontSize: b.style.fontSize,
          rootFontSize: ctx.rootFontSize,
          percentBase: ctx.viewportWidth,
        ) ??
        0.0;
    final double ny = _parseCssLength(
          el.getAttribute('y'),
          fontSize: b.style.fontSize,
          rootFontSize: ctx.rootFontSize,
          percentBase: ctx.viewportHeight,
        ) ??
        0.0;
    final double nw = _parseCssLength(
          el.getAttribute('width'),
          fontSize: b.style.fontSize,
          rootFontSize: ctx.rootFontSize,
          percentBase: ctx.viewportWidth,
        ) ??
        ctx.viewportWidth;
    final double nh = _parseCssLength(
          el.getAttribute('height'),
          fontSize: b.style.fontSize,
          rootFontSize: ctx.rootFontSize,
          percentBase: ctx.viewportHeight,
        ) ??
        ctx.viewportHeight;
    final Affine2D nestedTf = b.tf.multiply(Affine2D.translate(nx, ny));
    final List<IrMask> masks = _resolveClipMasks(el, b.style, ctx);
    final String? overflow =
        (el.getAttribute('overflow') ?? b.style.overflow)?.trim().toLowerCase();
    if (overflow != 'visible' && nw > 0.0 && nh > 0.0) {
      final int clipGid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.rect,
          params: <double>[0.0, 0.0, nw, nh, 0.0, 0.0],
        ),
      );
      masks.add(IrMask(geometryId: clipGid, mode: MaskMode.intersect));
    }
    final (MatteMode matteMode, int matteSourceNodeId) = _resolveSvgMask(
      el,
      b.style,
      b.parentNodeId,
      nestedTf,
      ctx,
    );
    final IrNode svgNode = _createStyledNode(
      el,
      NodeKind.group,
      (
        parentNodeId: b.parentNodeId,
        style: b.style,
        tf: nestedTf,
        masks: masks,
        matteMode: matteMode,
        matteSourceNodeId: matteSourceNodeId,
        effectIds: b.effectIds,
        ctx: ctx,
      ),
      visibleOverride: _isContainerVisible(el, b.style, ctx),
    );
    ctx.comp.nodes.add(svgNode);
    int childParentId =
        _attachSmilAnimations(el, svgNode, null, null, null, ctx);
    _attachCssAnimations(el, b.style, svgNode, null, null, null, ctx);

    final (double, double, double, double)? vb =
        SvgAnimationFrontend._parseViewBox(el);
    if (vb != null) {
      final Affine2D vbTf = SvgAnimationFrontend._computeViewBoxTransform(
        0.0,
        0.0,
        nw,
        nh,
        vb.$1,
        vb.$2,
        vb.$3,
        vb.$4,
        el.getAttribute('preserveAspectRatio'),
      );
      if (!vbTf.isIdentity) {
        final int vbId = ctx.comp.nodes.length;
        ctx.comp.nodes.add(
          IrNode(
            id: vbId,
            kind: NodeKind.group,
            parentId: childParentId,
            transform: IrTransform(affineMatrix: vbTf.toList()),
          ),
        );
        childParentId = vbId;
      }
    }

    final double prevVpW = ctx.viewportWidth;
    final double prevVpH = ctx.viewportHeight;
    ctx.viewportWidth = vb != null ? vb.$3 : nw;
    ctx.viewportHeight = vb != null ? vb.$4 : nh;
    try {
      for (final XmlElement child in el.childElements) {
        _visitElement(child, childParentId, b.style.forChildren(), ctx);
      }
    } finally {
      ctx.viewportWidth = prevVpW;
      ctx.viewportHeight = prevVpH;
    }
  }

  void _visitSymbolTarget(
    XmlElement target,
    int parentId,
    _InheritedStyle childStyle,
    ({double? useW, double? useH, _SvgContext ctx}) opts,
  ) {
    int curParentId = parentId;
    final (double, double, double, double)? symVb =
        SvgAnimationFrontend._parseViewBox(target);
    if (symVb != null &&
        opts.useW != null &&
        opts.useH != null &&
        opts.useW! > 0 &&
        opts.useH! > 0) {
      final Affine2D symTf = SvgAnimationFrontend._computeViewBoxTransform(
        0.0,
        0.0,
        opts.useW!,
        opts.useH!,
        symVb.$1,
        symVb.$2,
        symVb.$3,
        symVb.$4,
        target.getAttribute('preserveAspectRatio'),
      );
      if (!symTf.isIdentity) {
        final int symId = opts.ctx.comp.nodes.length;
        opts.ctx.comp.nodes.add(
          IrNode(
            id: symId,
            kind: NodeKind.group,
            parentId: curParentId,
            transform: IrTransform(affineMatrix: symTf.toList()),
          ),
        );
        curParentId = symId;
      }
    }
    final _InheritedStyle symStyle =
        childStyle.merge(target, opts.ctx).forChildren();
    for (final XmlElement child in target.childElements) {
      _visitElement(child, curParentId, symStyle, opts.ctx);
    }
  }

  int _getOrCreateSharedUseComp(
    String refId,
    XmlElement target,
    _InheritedStyle childStyle,
    ({double? useW, double? useH, _SvgContext ctx}) opts,
  ) {
    final _SvgContext ctx = opts.ctx;
    final String symbolViewBoxKey = target.name.local == 'symbol'
        ? '${opts.useW?.toStringAsFixed(4)}x${opts.useH?.toStringAsFixed(4)}'
        : '';
    final String cacheKey = '$refId|${childStyle.inheritedStyleCacheKey()}|'
        '${ctx.viewportWidth.toStringAsFixed(4)}x'
        '${ctx.viewportHeight.toStringAsFixed(4)}|$symbolViewBoxKey';
    final int? existing = ctx.sharedUseComps[cacheKey];
    if (existing != null) return existing;

    final IrComposition subComp = IrComposition(
      name: 'use_$refId',
      width: ctx.viewportWidth,
      height: ctx.viewportHeight,
      clipToBounds: false,
    );
    final int subCompIdx = ctx.doc.compositions.length;
    ctx.doc.compositions.add(subComp);
    ctx.sharedUseComps[cacheKey] = subCompIdx;
    final _SvgContext subCtx = ctx.subContext(subComp);
    if (target.name.local == 'symbol') {
      _visitSymbolTarget(target, -1, childStyle, (
        useW: opts.useW,
        useH: opts.useH,
        ctx: subCtx,
      ));
    } else {
      _visitElement(target, -1, childStyle, subCtx);
    }
    return subCompIdx;
  }

  void _emitUseElement(XmlElement el, _VisitStyleBundle b) {
    final _SvgContext ctx = b.ctx;
    final String? refId = SvgAnimationFrontend._useRefId(el);
    if (refId == null || ctx.activeUseIds.contains(refId)) return;
    final XmlElement? target = ctx.elementsById[refId];
    if (target == null) return;

    ctx.activeUseIds.add(refId);
    try {
      final double x = _parseCssLength(
            el.getAttribute('x'),
            fontSize: b.style.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportWidth,
          ) ??
          0.0;
      final double y = _parseCssLength(
            el.getAttribute('y'),
            fontSize: b.style.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportHeight,
          ) ??
          0.0;
      final Affine2D combined = b.tf.multiply(Affine2D.translate(x, y));
      final List<IrMask> masks = _resolveClipMasks(el, b.style, ctx);
      final (MatteMode matteMode, int matteSourceNodeId) = _resolveSvgMask(
        el,
        b.style,
        b.parentNodeId,
        combined,
        ctx,
      );
      final IrNode useGroup = _createStyledNode(
        el,
        NodeKind.group,
        (
          parentNodeId: b.parentNodeId,
          style: b.style,
          tf: combined,
          masks: masks,
          matteMode: matteMode,
          matteSourceNodeId: matteSourceNodeId,
          effectIds: b.effectIds,
          ctx: ctx,
        ),
        nameOverride: el.getAttribute('id') ?? 'use_$refId',
        visibleOverride: _isContainerVisible(target, b.style, ctx),
      );
      ctx.comp.nodes.add(useGroup);
      final int childParentId = _attachSmilAnimations(
        el,
        useGroup,
        null,
        null,
        null,
        ctx,
      );
      _attachCssAnimations(el, b.style, useGroup, null, null, null, ctx);

      final _InheritedStyle childStyle = b.style.forChildren();
      final bool isSymbol = target.name.local == 'symbol';
      final double? useW = isSymbol
          ? _parseCssLength(
              el.getAttribute('width'),
              fontSize: b.style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportWidth,
            )
          : null;
      final double? useH = isSymbol
          ? _parseCssLength(
              el.getAttribute('height'),
              fontSize: b.style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportHeight,
            )
          : null;

      final bool canShareSubComp = (ctx.useRefCounts[refId] ?? 0) >= 2 &&
          const <String>{'g', 'symbol', 'svg', 'a'}
              .contains(target.name.local) &&
          _countVisualUseLeaves(target, 0) >= 2 &&
          !_subtreeHasUseCycle(
            target,
            Set<String>.of(ctx.activeUseIds),
            ctx,
            <String>{},
          ) &&
          !_subtreeHasAnimations(target, childStyle, ctx, <String>{refId});

      if (canShareSubComp) {
        final int subCompIdx = _getOrCreateSharedUseComp(
          refId,
          target,
          childStyle,
          (useW: useW, useH: useH, ctx: ctx),
        );
        if (childParentId == useGroup.id) {
          useGroup
            ..kind = NodeKind.precomp
            ..precompIndex = subCompIdx;
        } else {
          ctx.comp.nodes.add(
            IrNode(
              id: ctx.comp.nodes.length,
              kind: NodeKind.precomp,
              parentId: childParentId,
              name: 'use_${refId}_ref',
              precompIndex: subCompIdx,
            ),
          );
        }
      } else if (isSymbol) {
        _visitSymbolTarget(target, childParentId, childStyle, (
          useW: useW,
          useH: useH,
          ctx: ctx,
        ));
      } else {
        // Visit `<g>` and all other targets directly so `<g>`'s own
        // attributes, transform, opacity, clip, and animations are preserved.
        _visitElement(target, childParentId, childStyle, ctx);
      }
    } finally {
      ctx.activeUseIds.remove(refId);
    }
  }

  ({bool hasSmilXY, double smilBaseX, double smilBaseY}) _extractShapeSmilXY(
    XmlElement el,
    IrGeometry geom,
    _SvgContext ctx,
  ) {
    final bool isBox =
        geom.kind == GeometryKind.rect || geom.kind == GeometryKind.ellipse;
    if (!isBox || geom.params.length < 2) {
      return (hasSmilXY: false, smilBaseX: 0.0, smilBaseY: 0.0);
    }
    bool animatesPosX = false;
    bool animatesPosY = false;
    for (final XmlElement c in el.childElements) {
      if (!const <String>{'animate', 'set'}.contains(c.name.local)) continue;
      if (_resolveSmilBeginSeconds(c, ctx) == null) continue;
      switch ((c.getAttribute('attributeName') ?? '').trim()) {
        case 'x' || 'cx':
          animatesPosX = true;
        case 'y' || 'cy':
          animatesPosY = true;
      }
    }
    if (!animatesPosX && !animatesPosY) {
      return (hasSmilXY: false, smilBaseX: 0.0, smilBaseY: 0.0);
    }
    double smilBaseX = 0.0;
    double smilBaseY = 0.0;
    if (animatesPosX) {
      smilBaseX = geom.params[0];
      geom.params[0] = 0.0;
    }
    if (animatesPosY) {
      smilBaseY = geom.params[1];
      geom.params[1] = 0.0;
    }
    return (hasSmilXY: true, smilBaseX: smilBaseX, smilBaseY: smilBaseY);
  }

  ({
    bool wrapped,
    int effectiveParentId,
    IrTransform leafTf,
    List<IrMask> leafMasks,
    MatteMode leafMatteMode,
    int leafMatteSource,
  }) _wrapShapeTransformHierarchy(
    XmlElement el,
    _VisitStyleBundle b,
    ({
      Affine2D shapeTf,
      List<IrMask> masks,
      MatteMode matteMode,
      int matteSourceNodeId,
      bool hasSmilXY,
      double smilBaseX,
      double smilBaseY,
    }) info,
  ) {
    final _SvgContext ctx = b.ctx;
    final List<XmlElement> animTfs = <XmlElement>[
      for (final XmlElement c in el.childElements)
        if (c.name.local == 'animateTransform' &&
            _resolveSmilBeginSeconds(c, ctx) != null)
          c,
    ];
    final bool needsCssStaticWrap = !b.attrTf.isIdentity && b.hasAnimCssTf;
    final bool needsOuterTfWrapper = animTfs.length > 1 ||
        needsCssStaticWrap ||
        (info.hasSmilXY && (!info.shapeTf.isIdentity || animTfs.isNotEmpty)) ||
        (!info.shapeTf.isIdentity && animTfs.any(_isSmilAdditiveTransform));
    final IrTransform? smilLeafTf = info.hasSmilXY
        ? IrTransform(posX: info.smilBaseX, posY: info.smilBaseY)
        : null;

    if (!needsOuterTfWrapper) {
      return (
        wrapped: false,
        effectiveParentId: b.parentNodeId,
        leafTf: smilLeafTf ?? _affineToIrTransform(info.shapeTf),
        leafMasks: info.masks,
        leafMatteMode: info.matteMode,
        leafMatteSource: info.matteSourceNodeId,
      );
    }

    final Affine2D outerAffine =
        needsCssStaticWrap && animTfs.isEmpty && !info.hasSmilXY
            ? b.attrTf
            : info.shapeTf;
    final IrNode outerNode = IrNode(
      id: ctx.comp.nodes.length,
      kind: NodeKind.group,
      parentId: b.parentNodeId,
      transform: _affineToIrTransform(outerAffine),
      masks: info.masks,
      matteMode: info.matteMode,
      matteSourceNodeId: info.matteSourceNodeId,
    );
    ctx.comp.nodes.add(outerNode);
    final int effectiveParentId = _attachSmilAnimateTransforms(
      animTfs,
      outerNode,
      ctx,
      alwaysWrap: true,
    );
    return (
      wrapped: true,
      effectiveParentId: effectiveParentId,
      leafTf: smilLeafTf ?? IrTransform(),
      leafMasks: <IrMask>[],
      leafMatteMode: MatteMode.none,
      leafMatteSource: -1,
    );
  }

  _InheritedStyle _applyPathLengthScaling(
    XmlElement el,
    IrGeometry geom,
    _InheritedStyle style,
  ) {
    final double? pathLengthAttr = double.tryParse(
      (el.getAttribute('pathLength') ?? '').trim(),
    );
    if (pathLengthAttr == null || pathLengthAttr <= 1e-6) return style;
    final double actualLen = _computeGeometryPathLength(geom);
    if (actualLen <= 1e-6) return style;
    final double scale = actualLen / pathLengthAttr;
    return style.copyWith(
      dashArray: style.dashArray?.map((double d) => d * scale).toList(),
      dashOffset: style.dashOffset * scale,
    );
  }

  void _emitShapeElement(XmlElement el, _VisitStyleBundle b) {
    final _SvgContext ctx = b.ctx;
    final String tag = el.name.local;
    final bool needsSvgCircleStart = (tag == 'circle' || tag == 'ellipse') &&
        _elementUsesDashedStroke(el, b.style, ctx) &&
        !el.childElements.any(
          (XmlElement c) =>
              (c.name.local == 'animate' || c.name.local == 'set') &&
              _resolveSmilBeginSeconds(c, ctx) != null &&
              const <String>{'r', 'rx', 'ry', 'cx', 'cy'}
                  .contains(c.getAttribute('attributeName')),
        );
    final IrGeometry? geom = _parseShapeGeometry(
      el,
      b.style.fillRule,
      svg3OClockEllipse: needsSvgCircleStart,
      style: b.style,
      ctx: ctx,
    );
    if (geom == null) return;

    // Re-compose static CSS `transform` with shape bbox when `transform-box: fill-box`
    // is active (now that `geom` is known).
    final Affine2D shapeTf = _composeStaticCssTransform(
      b.attrTf,
      b.style,
      geom,
      ctx,
    );
    final List<IrMask> masks = _resolveClipMasks(
      el,
      b.style,
      ctx,
      hostGeom: geom,
    );
    final (MatteMode matteMode, int matteSourceNodeId) = _resolveSvgMask(
      el,
      b.style,
      b.parentNodeId,
      shapeTf,
      ctx,
      hostGeom: geom,
    );
    final _InheritedStyle effectiveStyle = _applyPathLengthScaling(
      el,
      geom,
      b.style,
    );
    final int geomId = ctx.doc.geometries.length;
    ctx.doc.geometries.add(geom);

    // Check for `<pattern>` fill (`fill="url(#patternId)"`) (`H-SVG-2`).
    final String? fillUrlId = _extractUrlId(effectiveStyle.fill);
    final XmlElement? patternEl =
        fillUrlId != null ? ctx.elementsById[fillUrlId] : null;
    if (patternEl != null && patternEl.name.local == 'pattern') {
      _emitPatternFilledShape(
        el: el,
        patternEl: patternEl,
        geom: geom,
        geomId: geomId,
        ec: (
          parentNodeId: b.parentNodeId,
          style: effectiveStyle,
          tf: shapeTf,
          masks: masks,
          matteMode: matteMode,
          matteSourceNodeId: matteSourceNodeId,
          effectIds: b.effectIds,
          ctx: ctx,
        ),
      );
      return;
    }

    final smilXY = _extractShapeSmilXY(el, geom, ctx);
    final List<int> paintIds = _createPaintsForStyle(
      effectiveStyle,
      ctx,
      geometry: geom,
    );
    final (int? fillPaintId, int? strokePaintId) = _findFillAndStrokePaintIds(
      paintIds,
      ctx,
    );
    final wrap = _wrapShapeTransformHierarchy(el, b, (
      shapeTf: shapeTf,
      masks: masks,
      matteMode: matteMode,
      matteSourceNodeId: matteSourceNodeId,
      hasSmilXY: smilXY.hasSmilXY,
      smilBaseX: smilXY.smilBaseX,
      smilBaseY: smilXY.smilBaseY,
    ));

    final bool hasMarkers =
        const <String>{'path', 'line', 'polyline', 'polygon'}.contains(tag) &&
            (effectiveStyle.markerStart != null ||
                effectiveStyle.markerMid != null ||
                effectiveStyle.markerEnd != null);
    final List<String> paintOrder = _parsePaintOrder(effectiveStyle.paintOrder);
    final bool markersBeforeShape = hasMarkers &&
        paintOrder.indexOf('markers') <
            math.min(paintOrder.indexOf('fill'), paintOrder.indexOf('stroke'));

    final Affine2D markerTf = wrap.wrapped ? Affine2D.identity : shapeTf;
    if (markersBeforeShape) {
      _emitMarkersForShape(
        geom: geom,
        parentNodeId: wrap.effectiveParentId,
        shapeTf: markerTf,
        style: effectiveStyle,
        ctx: ctx,
      );
    }

    final IrNode shapeNode = IrNode(
      id: ctx.comp.nodes.length,
      kind: NodeKind.shape,
      parentId: wrap.effectiveParentId,
      name: el.getAttribute('id'),
      opacity: effectiveStyle.opacity,
      visible: effectiveStyle.visible,
      blendMode: effectiveStyle.blendMode,
      transform: wrap.leafTf,
      masks: wrap.leafMasks,
      matteMode: wrap.leafMatteMode,
      matteSourceNodeId: wrap.leafMatteSource,
      effectIds: b.effectIds,
      geometryIds: <int>[geomId],
      paintIds: paintIds,
    );
    ctx.comp.nodes.add(shapeNode);

    if (hasMarkers && !markersBeforeShape) {
      _emitMarkersForShape(
        geom: geom,
        parentNodeId: wrap.effectiveParentId,
        shapeTf: markerTf,
        style: effectiveStyle,
        ctx: ctx,
      );
    }

    _attachSmilAnimations(
      el,
      shapeNode,
      geomId,
      fillPaintId,
      strokePaintId,
      ctx,
      skipAnimateTransform: wrap.wrapped,
      style: effectiveStyle,
    );
    final (int? curFillPaintId, int? curStrokePaintId) =
        _findFillAndStrokePaintIds(shapeNode.paintIds, ctx);
    _attachCssAnimations(
      el,
      effectiveStyle,
      shapeNode,
      geomId,
      curFillPaintId,
      curStrokePaintId,
      ctx,
    );
  }

  /// Decodes inline `data:image/...;base64,...` `<image>` elements into
  /// `IrImageAsset` + `NodeKind.image` (`H-SVG-2`).
  void _emitImageElement(XmlElement el, _ElementEmitContext ec) {
    final decoded = _decodeInlineSvgImage(
      el.getAttribute('href') ?? el.getAttribute('xlink:href'),
    );
    if (decoded == null) return;

    final _SvgContext ctx = ec.ctx;
    final double x = _parseCssLength(
          el.getAttribute('x'),
          fontSize: ec.style.fontSize,
          rootFontSize: ctx.rootFontSize,
          percentBase: ctx.viewportWidth,
        ) ??
        0.0;
    final double y = _parseCssLength(
          el.getAttribute('y'),
          fontSize: ec.style.fontSize,
          rootFontSize: ctx.rootFontSize,
          percentBase: ctx.viewportHeight,
        ) ??
        0.0;
    final double? attrW = _parseCssLength(
      el.getAttribute('width'),
      fontSize: ec.style.fontSize,
      rootFontSize: ctx.rootFontSize,
      percentBase: ctx.viewportWidth,
    );
    final double? attrH = _parseCssLength(
      el.getAttribute('height'),
      fontSize: ec.style.fontSize,
      rootFontSize: ctx.rootFontSize,
      percentBase: ctx.viewportHeight,
    );
    if ((attrW != null && attrW <= 0.0) || (attrH != null && attrH <= 0.0)) {
      return;
    }

    final (CodecImageFormat _, int intrinsicW, int intrinsicH) =
        inspectEncodedImage(
      decoded.bytes,
      fallbackFormat: decoded.format,
      fallbackWidth: (attrW ?? 1.0).round().clamp(1, 8192),
      fallbackHeight: (attrH ?? 1.0).round().clamp(1, 8192),
    );
    final double targetW = attrW ?? intrinsicW.toDouble();
    final double targetH = attrH ?? intrinsicH.toDouble();
    final int imgId = ctx.doc.images.length;
    ctx.doc.images.add(
      IrImageAsset(
        format: decoded.format,
        width: intrinsicW,
        height: intrinsicH,
        bytes: decoded.bytes,
        name: el.getAttribute('id') ?? 'svg_img_$imgId',
      ),
    );

    final String? parAttr = el.getAttribute('preserveAspectRatio');
    final Affine2D parTf = SvgAnimationFrontend._computeViewBoxTransform(
      x,
      y,
      targetW,
      targetH,
      0.0,
      0.0,
      intrinsicW.toDouble(),
      intrinsicH.toDouble(),
      parAttr,
    );
    final List<IrMask> sliceMasks = <IrMask>[];
    final String parLow = (parAttr ?? '').toLowerCase();
    if (parLow.contains('slice') && !parLow.contains('none')) {
      final Affine2D? invPar = parTf.invert();
      if (invPar != null) {
        final (double cx0, double cy0) = invPar.apply(x, y);
        final (double cx1, double cy1) = invPar.apply(x + targetW, y + targetH);
        final double clipW = (cx1 - cx0).abs();
        final double clipH = (cy1 - cy0).abs();
        if (clipW > 1e-4 && clipH > 1e-4) {
          final int clipGid = ctx.doc.geometries.length;
          ctx.doc.geometries.add(
            IrGeometry(
              kind: GeometryKind.rect,
              params: <double>[
                math.min(cx0, cx1),
                math.min(cy0, cy1),
                clipW,
                clipH,
                0.0,
                0.0,
              ],
            ),
          );
          sliceMasks.add(IrMask(geometryId: clipGid, mode: MaskMode.intersect));
        }
      }
    }

    if (el.childElements.isNotEmpty ||
        _parseCssAnimations(ec.style).isNotEmpty) {
      // Keep the element's `transform`, SMIL/CSS animations, opacity, masks,
      // and effects on an outer host group so `<animateTransform>` operates in
      // user space without overwriting `parTf`.
      final IrNode hostGroup = _createStyledNode(el, NodeKind.group, ec);
      ctx.comp.nodes.add(hostGroup);
      final int childParentId = _attachSmilAnimations(
        el,
        hostGroup,
        null,
        null,
        null,
        ctx,
        style: ec.style,
      );
      _attachCssAnimations(el, ec.style, hostGroup, null, null, null, ctx);
      ctx.comp.nodes.add(
        IrNode(
          id: ctx.comp.nodes.length,
          kind: NodeKind.image,
          parentId: childParentId,
          transform: _affineToIrTransform(parTf),
          masks: sliceMasks,
          imageId: imgId,
        ),
      );
      return;
    }

    ctx.comp.nodes.add(
      _createStyledNode(
        el,
        NodeKind.image,
        (
          parentNodeId: ec.parentNodeId,
          style: ec.style,
          tf: ec.tf.multiply(parTf),
          masks: <IrMask>[...ec.masks, ...sliceMasks],
          matteMode: ec.matteMode,
          matteSourceNodeId: ec.matteSourceNodeId,
          effectIds: ec.effectIds,
          ctx: ctx,
        ),
        imageId: imgId,
      ),
    );
  }

  /// Lowers a `<pattern>` fill into a shape-clipped group of tiled pattern cells
  /// (plus optional stroke overlay), rendering identically across VANIM, GLSL,
  /// and Flutter GPU (`H-SVG-2`).
  void _emitPatternFilledShape({
    required XmlElement el,
    required XmlElement patternEl,
    required IrGeometry geom,
    required int geomId,
    required _ElementEmitContext ec,
  }) {
    final _SvgContext ctx = ec.ctx;
    final (double bx, double by, double bw, double bh) =
        _geometryBoundingBox(geom) ??
            (0.0, 0.0, ctx.comp.width, ctx.comp.height);
    final IrNode hostGroup = _createStyledNode(el, NodeKind.group, ec);
    ctx.comp.nodes.add(hostGroup);

    final grid = _computePatternGrid(patternEl, (bx, by, bw, bh), ctx);
    if (grid != null) {
      _emitPatternTileContent(
        patternEl,
        grid,
        geomId,
        hostGroup.id,
        ec.style.fillOpacity,
        ctx,
      );
    }

    // If the pattern-filled shape also has a stroke, emit the stroke on top.
    int? strokePaintId;
    if (ec.style.stroke != null && ec.style.stroke != 'none') {
      final List<int> strokePaints = _createPaintsForStyle(
        ec.style.copyWith(fill: 'none'),
        ctx,
        geometry: geom,
      );
      if (strokePaints.isNotEmpty) {
        strokePaintId = strokePaints.first;
        ctx.comp.nodes.add(
          IrNode(
            id: ctx.comp.nodes.length,
            kind: NodeKind.shape,
            parentId: hostGroup.id,
            geometryIds: <int>[geomId],
            paintIds: strokePaints,
          ),
        );
      }
    }

    _attachSmilAnimations(el, hostGroup, geomId, null, strokePaintId, ctx);
    _attachCssAnimations(
      el,
      ec.style,
      hostGroup,
      geomId,
      null,
      strokePaintId,
      ctx,
    );
  }

  void _emitPatternTileContent(
    XmlElement patternEl,
    _PatternGridSpec grid,
    int geomId,
    int hostGroupId,
    double fillOpacity,
    _SvgContext ctx,
  ) {
    // Keep the host shape's clip boundary on an untransformed `clipGroupId`
    // so `patternTransform` transforms only the pattern tiles inside it.
    final int clipGroupId = ctx.comp.nodes.length;
    ctx.comp.nodes.add(
      IrNode(
        id: clipGroupId,
        kind: NodeKind.group,
        parentId: hostGroupId,
        opacity: fillOpacity,
        masks: <IrMask>[IrMask(geometryId: geomId, mode: MaskMode.intersect)],
      ),
    );
    int tileParentId = clipGroupId;
    if (!grid.patTf.isIdentity) {
      tileParentId = ctx.comp.nodes.length;
      ctx.comp.nodes.add(
        IrNode(
          id: tileParentId,
          kind: NodeKind.group,
          parentId: clipGroupId,
          transform: IrTransform(affineMatrix: grid.patTf.toList()),
        ),
      );
    }

    final _InheritedStyle patStyle = const _InheritedStyle(fill: 'black')
        .merge(patternEl, ctx)
        .forChildren();
    final List<_FastPatternShape>? fastShapes = _collectSimplePatternShapes(
      patternEl,
      patStyle,
      ctx,
    );
    final bool useSharedRows = fastShapes != null &&
        grid.maxRows >= 4 &&
        grid.maxCols >= 4 &&
        grid.maxRows * grid.maxCols > 256;
    if (useSharedRows) {
      _emitSharedPatternRows(
        patternEl,
        patStyle,
        fastShapes,
        (grid: grid, tileParentId: tileParentId, ctx: ctx),
      );
      return;
    }
    _emitDirectPatternTiles(
      patternEl,
      patStyle,
      fastShapes,
      (grid: grid, tileParentId: tileParentId, ctx: ctx),
    );
  }

  void _emitDirectPatternTiles(
    XmlElement patternEl,
    _InheritedStyle patStyle,
    List<_FastPatternShape>? fastShapes,
    ({_PatternGridSpec grid, int tileParentId, _SvgContext ctx}) opts,
  ) {
    final _PatternGridSpec g = opts.grid;
    final _SvgContext ctx = opts.ctx;
    for (int row = 0; row < g.maxRows; row++) {
      final double ty = g.py + (g.iyStart + row) * g.ph;
      for (int col = 0; col < g.maxCols; col++) {
        final double tx = g.px + (g.ixStart + col) * g.pw;
        if (fastShapes != null) {
          for (final _FastPatternShape s in fastShapes) {
            ctx.comp.nodes.add(
              _buildPatternShapeNode(
                s,
                ctx.comp.nodes.length,
                opts.tileParentId,
                Affine2D.translate(tx, ty).multiply(s.tf),
              ),
            );
          }
        } else {
          final int tileId = ctx.comp.nodes.length;
          ctx.comp.nodes.add(
            IrNode(
              id: tileId,
              kind: NodeKind.group,
              parentId: opts.tileParentId,
              transform: IrTransform(posX: tx, posY: ty),
            ),
          );
          for (final XmlElement child in patternEl.childElements) {
            _visitElement(child, tileId, patStyle, ctx);
          }
        }
      }
    }
  }

  /// Lowers `<text>` and nested `<tspan>` runs into `NodeKind.text` (`H-SVG-3`),
  /// using [IrTextConfig.runs] for inline `<tspan>` children and honoring
  /// `dominant-baseline` and root/child `dx`/`dy`.
  void _emitTextElement(XmlElement el, _ElementEmitContext ec) {
    final _SvgContext ctx = ec.ctx;
    final double baseX = (_parseCssLength(
              el.getAttribute('x'),
              fontSize: ec.style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportWidth,
            ) ??
            0.0) +
        (_parseCssLength(
              el.getAttribute('dx'),
              fontSize: ec.style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportWidth,
            ) ??
            0.0);
    final double baseY = (_parseCssLength(
              el.getAttribute('y'),
              fontSize: ec.style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportHeight,
            ) ??
            0.0) +
        (_parseCssLength(
              el.getAttribute('dy'),
              fontSize: ec.style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportHeight,
            ) ??
            0.0);

    final bool hasTspans = el.childElements.any(
      (XmlElement c) => c.name.local == 'tspan',
    );
    if (!hasTspans) {
      _emitSimpleTextNode(el, baseX, baseY, ec);
      return;
    }

    final List<_TextChunk> chunks = _collectTextChunks(
      el,
      ec.style,
      baseX,
      baseY,
      ctx,
    );
    if (chunks.isEmpty) return;

    // Single inline chunk (no positioned/animated `<tspan>`): emit one
    // `NodeKind.text` with multi-style `IrTextConfig.runs` directly.
    if (chunks.length == 1 && chunks.first.sourceEl == null) {
      final _TextChunk chunk = chunks.first;
      final int cfgId = _addTextConfigForChunk(chunk, ec.style, ctx);
      _emitAnchoredTextNode(el, ec, (
        x: chunk.x,
        y: chunk.y,
        cfgId: cfgId,
        fillId: chunk.primaryFillId,
        strokeId: chunk.primaryStrokeId,
      ));
      return;
    }

    // Multiple positioned chunks: emit host group + one `NodeKind.text` per chunk.
    final IrNode textGroup = _createStyledNode(el, NodeKind.group, ec);
    ctx.comp.nodes.add(textGroup);
    for (final _TextChunk chunk in chunks) {
      final int cfgId = _addTextConfigForChunk(chunk, chunk.baseStyle, ctx);
      final double yAdj = chunk.y +
          _dominantBaselineOffsetY(
            chunk.baseStyle.dominantBaseline,
            chunk.baseStyle.fontSize,
          );
      final IrNode chunkNode = IrNode(
        id: ctx.comp.nodes.length,
        kind: NodeKind.text,
        parentId: textGroup.id,
        name: chunk.sourceEl?.getAttribute('id'),
        opacity: chunk.sourceEl != null ? chunk.baseStyle.opacity : 1.0,
        visible: chunk.baseStyle.visible,
        blendMode: chunk.baseStyle.blendMode,
        transform: IrTransform(posX: chunk.x, posY: yAdj),
        textConfigId: cfgId,
      );
      ctx.comp.nodes.add(chunkNode);
      if (chunk.sourceEl != null) {
        _attachSmilAnimations(
          chunk.sourceEl!,
          chunkNode,
          null,
          chunk.primaryFillId,
          chunk.primaryStrokeId,
          ctx,
        );
        _attachCssAnimations(
          chunk.sourceEl!,
          chunk.baseStyle,
          chunkNode,
          null,
          chunk.primaryFillId,
          chunk.primaryStrokeId,
          ctx,
        );
      }
    }
    _attachSmilAnimations(el, textGroup, null, null, null, ctx);
    _attachCssAnimations(el, ec.style, textGroup, null, null, null, ctx);
  }

  /// Emits `<marker>` instances for `marker-start`, `marker-mid`, and
  /// `marker-end` along the vertices of [geom].
  void _emitMarkersForShape({
    required IrGeometry geom,
    required int parentNodeId,
    required Affine2D shapeTf,
    required _InheritedStyle style,
    required _SvgContext ctx,
  }) {
    final String? startId = _extractUrlId(style.markerStart);
    final String? midId = _extractUrlId(style.markerMid);
    final String? endId = _extractUrlId(style.markerEnd);
    if (startId == null && midId == null && endId == null) return;

    final List<_MarkerVertex> verts = _extractMarkerVertices(geom);
    for (final _MarkerVertex v in verts) {
      final String? refId = switch ((v.isStart, v.isEnd)) {
        (true, _) => startId,
        (false, true) => endId,
        _ => midId,
      };
      if (refId == null || ctx.activeUseIds.contains('marker:$refId')) continue;
      final XmlElement? markerEl = ctx.elementsById[refId];
      if (markerEl == null || markerEl.name.local != 'marker') continue;

      final Affine2D markerTf = _computeMarkerTransform(
        markerEl,
        v,
        shapeTf,
        style.strokeWidth,
      );
      final int markerGroupId = ctx.comp.nodes.length;
      ctx.comp.nodes.add(
        IrNode(
          id: markerGroupId,
          kind: NodeKind.group,
          parentId: parentNodeId,
          name: 'marker_$refId',
          opacity: style.opacity,
          visible: style.visible,
          blendMode: style.blendMode,
          transform: _affineToIrTransform(markerTf),
        ),
      );
      ctx.activeUseIds.add('marker:$refId');
      try {
        final _InheritedStyle markerStyle = const _InheritedStyle(fill: 'black')
            .merge(markerEl, ctx)
            .forChildren();
        for (final XmlElement child in markerEl.childElements) {
          _visitElement(child, markerGroupId, markerStyle, ctx);
        }
      } finally {
        ctx.activeUseIds.remove('marker:$refId');
      }
    }
  }
}

({CodecImageFormat format, Uint8List bytes})? _decodeInlineSvgImage(
  String? href,
) {
  if (href == null || !href.startsWith('data:')) return null;
  final RegExpMatch? m = RegExp(
    r'^data:image/(png|jpeg|jpg|webp)(?:;[^,]*)?;base64,([\s\S]+)$',
    caseSensitive: false,
  ).firstMatch(href.trim());
  if (m == null) return null;

  final CodecImageFormat fmt = switch (m.group(1)!.toLowerCase()) {
    'jpeg' || 'jpg' => CodecImageFormat.jpeg,
    'webp' => CodecImageFormat.webp,
    _ => CodecImageFormat.png,
  };
  try {
    final Uint8List bytes = base64Decode(
      m.group(2)!.replaceAll(RegExp(r'\s+'), ''),
    );
    return bytes.isEmpty ? null : (format: fmt, bytes: bytes);
  } catch (_) {
    return null;
  }
}

IrNode _buildPatternShapeNode(
  _FastPatternShape s,
  int nodeId,
  int parentId,
  Affine2D cellTf,
) =>
    IrNode(
      id: nodeId,
      kind: NodeKind.shape,
      parentId: parentId,
      opacity: s.op,
      blendMode: s.blend,
      transform: IrTransform(affineMatrix: cellTf.toList()),
      geometryIds: <int>[s.geomId],
      paintIds: List<int>.of(s.paintIds),
    );

typedef _PatternGridSpec = ({
  double px,
  double py,
  double pw,
  double ph,
  int ixStart,
  int iyStart,
  int maxCols,
  int maxRows,
  Affine2D patTf,
});

_PatternGridSpec? _computePatternGrid(
  XmlElement patternEl,
  (double, double, double, double) bbox,
  _SvgContext ctx,
) {
  final (double bx, double by, double bw, double bh) = bbox;
  final bool userSpace =
      patternEl.getAttribute('patternUnits') == 'userSpaceOnUse';
  final double refW = userSpace ? ctx.comp.width : bw;
  final double refH = userSpace ? ctx.comp.height : bh;
  final double px =
      _parseGradientCoord(patternEl.getAttribute('x'), 0.0, refW, userSpace) +
          (userSpace ? 0.0 : bx);
  final double py =
      _parseGradientCoord(patternEl.getAttribute('y'), 0.0, refH, userSpace) +
          (userSpace ? 0.0 : by);
  final double pw = _parseGradientCoord(
    patternEl.getAttribute('width'),
    1.0,
    refW,
    userSpace,
  );
  final double ph = _parseGradientCoord(
    patternEl.getAttribute('height'),
    1.0,
    refH,
    userSpace,
  );
  if (pw <= 1e-3 || ph <= 1e-3 || bw <= 1e-3 || bh <= 1e-3) return null;

  final Affine2D patTf = parseSvgTransform(
    patternEl.getAttribute('patternTransform'),
  );
  double minTileX = bx, maxTileX = bx + bw;
  double minTileY = by, maxTileY = by + bh;
  final Affine2D? invPat = patTf.isIdentity ? null : patTf.invert();
  if (invPat != null) {
    final List<(double, double)> corners = <(double, double)>[
      invPat.apply(bx, by),
      invPat.apply(bx + bw, by),
      invPat.apply(bx + bw, by + bh),
      invPat.apply(bx, by + bh),
    ];
    minTileX = corners.map(((double, double) p) => p.$1).reduce(math.min);
    maxTileX = corners.map(((double, double) p) => p.$1).reduce(math.max);
    minTileY = corners.map(((double, double) p) => p.$2).reduce(math.min);
    maxTileY = corners.map(((double, double) p) => p.$2).reduce(math.max);
  }
  final int ixStart = ((minTileX - px) / pw).floor();
  final int ixEnd = ((maxTileX - px) / pw).ceil();
  final int iyStart = ((minTileY - py) / ph).floor();
  final int iyEnd = ((maxTileY - py) / ph).ceil();
  return (
    px: px,
    py: py,
    pw: pw,
    ph: ph,
    ixStart: ixStart,
    iyStart: iyStart,
    maxCols: math.min(ixEnd - ixStart, 48),
    maxRows: math.min(iyEnd - iyStart, 48),
    patTf: patTf,
  );
}

List<_FastPatternShape>? _collectSimplePatternShapes(
  XmlElement patternEl,
  _InheritedStyle patStyle,
  _SvgContext ctx,
) {
  if (patternEl.childElements.isEmpty) return null;
  // Validate ALL `<pattern>` children first before adding any shared
  // geometries or paints to `ctx.doc` so aborting never leaks orphan resources.
  final List<({IrGeometry geom, _InheritedStyle cs, Affine2D tf})> pending =
      <({IrGeometry geom, _InheritedStyle cs, Affine2D tf})>[];
  for (final XmlElement child in patternEl.childElements) {
    final _InheritedStyle cs = patStyle.merge(child, ctx);
    final IrGeometry? cg = _parseShapeGeometry(
      child,
      cs.fillRule,
      style: cs,
      ctx: ctx,
    );
    if (cg == null ||
        child.childElements.isNotEmpty ||
        _extractUrlId(cs.fill) != null) {
      return null;
    }
    pending.add((
      geom: cg,
      cs: cs,
      tf: parseSvgTransform(child.getAttribute('transform')),
    ));
  }
  return <_FastPatternShape>[
    for (final item in pending)
      () {
        final int cGid = ctx.doc.geometries.length;
        ctx.doc.geometries.add(item.geom);
        final List<int> cPaints = _createPaintsForStyle(
          item.cs,
          ctx,
          geometry: item.geom,
        );
        return (
          geomId: cGid,
          paintIds: cPaints,
          tf: item.tf,
          op: item.cs.opacity,
          blend: item.cs.blendMode,
        );
      }(),
  ];
}

void _emitSharedPatternRows(
  XmlElement patternEl,
  _InheritedStyle patStyle,
  List<_FastPatternShape> fastShapes,
  ({_PatternGridSpec grid, int tileParentId, _SvgContext ctx}) opts,
) {
  final _PatternGridSpec g = opts.grid;
  final _SvgContext ctx = opts.ctx;
  final String patId = patternEl.getAttribute('id') ?? 'pat';
  final String rowKey =
      '$patId|${g.pw.toStringAsFixed(4)}|${g.ph.toStringAsFixed(4)}|'
      '${g.maxCols}|${patStyle.inheritedStyleCacheKey()}';
  int? rowCompIdx = ctx.sharedPatternRowComps[rowKey];
  if (rowCompIdx == null) {
    final IrComposition rowComp = IrComposition(
      name: 'pat_row_$patId',
      width: ctx.viewportWidth,
      height: ctx.viewportHeight,
      clipToBounds: false,
    );
    rowCompIdx = ctx.doc.compositions.length;
    ctx.doc.compositions.add(rowComp);
    ctx.sharedPatternRowComps[rowKey] = rowCompIdx;
    for (int col = 0; col < g.maxCols; col++) {
      final double colX = col * g.pw;
      for (final _FastPatternShape s in fastShapes) {
        rowComp.nodes.add(
          _buildPatternShapeNode(
            s,
            rowComp.nodes.length,
            -1,
            Affine2D.translate(colX, 0.0).multiply(s.tf),
          ),
        );
      }
    }
  }
  final double originX = g.px + g.ixStart * g.pw;
  for (int row = 0; row < g.maxRows; row++) {
    final double ty = g.py + (g.iyStart + row) * g.ph;
    ctx.comp.nodes.add(
      IrNode(
        id: ctx.comp.nodes.length,
        kind: NodeKind.precomp,
        parentId: opts.tileParentId,
        transform: IrTransform(posX: originX, posY: ty),
        precompIndex: rowCompIdx,
      ),
    );
  }
}

double _dominantBaselineOffsetY(String? dominantBaseline, double fontSize) =>
    switch ((dominantBaseline ?? '').trim().toLowerCase()) {
      'middle' || 'central' => fontSize * 0.35,
      'mathematical' => fontSize * 0.4,
      'hanging' => fontSize * 0.72,
      'text-before-edge' || 'text-top' => fontSize * 0.85,
      'text-after-edge' || 'text-bottom' => -fontSize * 0.2,
      _ => 0.0,
    };

bool _isStrokeFirstStyle(_InheritedStyle s) {
  final List<String> order = _parsePaintOrder(s.paintOrder);
  return order.indexOf('stroke') < order.indexOf('fill');
}

void _emitAnchoredTextNode(
  XmlElement el,
  _ElementEmitContext ec,
  ({double x, double y, int cfgId, int? fillId, int? strokeId}) info,
) {
  final double yAdj = info.y +
      _dominantBaselineOffsetY(ec.style.dominantBaseline, ec.style.fontSize);
  final IrNode node = _createStyledNode(
    el,
    NodeKind.text,
    (
      parentNodeId: ec.parentNodeId,
      style: ec.style,
      tf: ec.tf.multiply(Affine2D.translate(info.x, yAdj)),
      masks: ec.masks,
      matteMode: ec.matteMode,
      matteSourceNodeId: ec.matteSourceNodeId,
      effectIds: ec.effectIds,
      ctx: ec.ctx,
    ),
    textConfigId: info.cfgId,
  );
  ec.ctx.comp.nodes.add(node);
  _attachSmilAnimations(el, node, null, info.fillId, info.strokeId, ec.ctx);
  _attachCssAnimations(
    el,
    ec.style,
    node,
    null,
    info.fillId,
    info.strokeId,
    ec.ctx,
  );
}

void _emitSimpleTextNode(
  XmlElement el,
  double baseX,
  double baseY,
  _ElementEmitContext ec,
) {
  final _SvgContext ctx = ec.ctx;
  final (int? fillId, int? strokeId) = _findFillAndStrokePaintIds(
    _createPaintsForStyle(ec.style, ctx),
    ctx,
  );
  final int textCfgId = ctx.doc.textConfigs.length;
  ctx.doc.textConfigs.add(
    IrTextConfig(
      text: el.innerText.trim(),
      fontFamily: ec.style.fontFamily,
      fontSize: ec.style.fontSize,
      fontWeight: ec.style.fontWeight,
      italic: ec.style.italic,
      letterSpacing: ec.style.letterSpacing,
      textAlign: ec.style.textAlign,
      fillPaintId: fillId,
      strokePaintId: strokeId,
      strokeFirst: _isStrokeFirstStyle(ec.style),
    ),
  );
  _emitAnchoredTextNode(el, ec, (
    x: baseX,
    y: baseY,
    cfgId: textCfgId,
    fillId: fillId,
    strokeId: strokeId,
  ));
}

int _addTextConfigForChunk(
  _TextChunk chunk,
  _InheritedStyle fallbackStyle,
  _SvgContext ctx,
) {
  final String combined = chunk.runs.map((IrTextRun r) => r.text).join();
  final IrTextRun firstRun = chunk.runs.first;
  final int cfgId = ctx.doc.textConfigs.length;
  ctx.doc.textConfigs.add(
    IrTextConfig(
      text: combined,
      fontFamily: firstRun.fontFamily ?? fallbackStyle.fontFamily,
      fontSize: firstRun.fontSize,
      fontWeight: firstRun.fontWeight,
      italic: firstRun.italic,
      letterSpacing: firstRun.letterSpacing,
      textAlign: fallbackStyle.textAlign,
      fillPaintId: firstRun.fillPaintId,
      strokePaintId: firstRun.strokePaintId,
      strokeFirst: firstRun.strokeFirst,
      runs: chunk.runs,
    ),
  );
  return cfgId;
}

({double? tx, double? ty, double? dx, double? dy, bool positioned})
    _parseTspanOffsets(XmlElement tspan, _InheritedStyle ts, _SvgContext ctx) {
  final double? tx = _parseCssLength(
    tspan.getAttribute('x'),
    fontSize: ts.fontSize,
    rootFontSize: ctx.rootFontSize,
    percentBase: ctx.viewportWidth,
  );
  final double? ty = _parseCssLength(
    tspan.getAttribute('y'),
    fontSize: ts.fontSize,
    rootFontSize: ctx.rootFontSize,
    percentBase: ctx.viewportHeight,
  );
  final double? dx = _parseCssLength(
    tspan.getAttribute('dx'),
    fontSize: ts.fontSize,
    rootFontSize: ctx.rootFontSize,
    percentBase: ctx.viewportWidth,
  );
  final double? dy = _parseCssLength(
    tspan.getAttribute('dy'),
    fontSize: ts.fontSize,
    rootFontSize: ctx.rootFontSize,
    percentBase: ctx.viewportHeight,
  );
  return (
    tx: tx,
    ty: ty,
    dx: dx,
    dy: dy,
    positioned: tx != null || ty != null || dx != null || dy != null,
  );
}

({IrTextRun run, int? fillId, int? strokeId, double advanceX}) _buildTextRun(
  String collapsed,
  _InheritedStyle st,
  _SvgContext ctx,
) {
  final (int? fillId, int? strokeId) = _findFillAndStrokePaintIds(
    _createPaintsForStyle(st, ctx),
    ctx,
  );
  return (
    run: IrTextRun(
      text: collapsed,
      fontFamily: st.fontFamily,
      fontSize: st.fontSize,
      fontWeight: st.fontWeight,
      italic: st.italic,
      letterSpacing: st.letterSpacing,
      fillPaintId: fillId,
      strokePaintId: strokeId,
      strokeFirst: _isStrokeFirstStyle(st),
    ),
    fillId: fillId,
    strokeId: strokeId,
    advanceX: collapsed.trim().length * st.fontSize * 0.6,
  );
}

sealed class _TextWalkEvent {
  const _TextWalkEvent();
}

final class _TextLiteralEvent extends _TextWalkEvent {
  const _TextLiteralEvent(this.raw, this.style);
  final String raw;
  final _InheritedStyle style;
}

final class _TspanStartEvent extends _TextWalkEvent {
  const _TspanStartEvent({
    required this.tspan,
    required this.style,
    required this.tx,
    required this.ty,
    required this.dx,
    required this.dy,
  });
  final XmlElement tspan;
  final _InheritedStyle style;
  final double? tx;
  final double? ty;
  final double? dx;
  final double? dy;
}

final class _TspanFlushEvent extends _TextWalkEvent {
  const _TspanFlushEvent();
}

void _flattenTextWalkEvents(
  XmlElement container,
  _InheritedStyle containerStyle,
  _SvgContext ctx,
  List<_TextWalkEvent> out,
) {
  for (final XmlNode child in container.nodes) {
    if (child is XmlText) {
      out.add(_TextLiteralEvent(child.value, containerStyle));
      continue;
    }
    if (child is! XmlElement || child.name.local != 'tspan') continue;
    final _InheritedStyle ts = containerStyle.merge(child, ctx);
    final off = _parseTspanOffsets(child, ts, ctx);
    final bool animated = _parseCssAnimations(ts).isNotEmpty ||
        child.childElements
            .any((XmlElement c) => _smilElementTags.contains(c.name.local));
    if (off.positioned || animated) {
      out.add(
        _TspanStartEvent(
          tspan: child,
          style: ts,
          tx: off.tx,
          ty: off.ty,
          dx: off.dx,
          dy: off.dy,
        ),
      );
      _flattenTextWalkEvents(child, ts, ctx, out);
      if (animated) out.add(const _TspanFlushEvent());
    } else {
      _flattenTextWalkEvents(child, ts, ctx, out);
    }
  }
}

void _flushTextChunkInto(
  List<IrTextRun> runs,
  ({
    double x,
    double y,
    _InheritedStyle style,
    XmlElement? sourceEl,
    int? fillId,
    int? strokeId,
  }) meta,
  List<_TextChunk> chunks,
) {
  if (runs.isEmpty) return;
  runs.first.text = runs.first.text.trimLeft();
  runs.last.text = runs.last.text.trimRight();
  runs.removeWhere((IrTextRun r) => r.text.isEmpty);
  if (runs.isEmpty) return;
  chunks.add((
    x: meta.x,
    y: meta.y,
    baseStyle: meta.style,
    sourceEl: meta.sourceEl,
    runs: List<IrTextRun>.of(runs),
    primaryFillId: meta.fillId,
    primaryStrokeId: meta.strokeId,
  ));
}

List<_TextChunk> _collectTextChunks(
  XmlElement root,
  _InheritedStyle rootStyle,
  double baseX,
  double baseY,
  _SvgContext ctx,
) {
  final List<_TextWalkEvent> events = <_TextWalkEvent>[];
  _flattenTextWalkEvents(root, rootStyle.forChildren(), ctx, events);

  final List<_TextChunk> chunks = <_TextChunk>[];
  double curX = baseX, curY = baseY;
  double curChunkX = baseX, curChunkY = baseY;
  List<IrTextRun> curRuns = <IrTextRun>[];
  _InheritedStyle curChunkStyle = rootStyle;
  XmlElement? curChunkEl;
  int? curPrimaryFill;
  int? curPrimaryStroke;

  void flush() {
    _flushTextChunkInto(
      curRuns,
      (
        x: curChunkX,
        y: curChunkY,
        style: curChunkStyle,
        sourceEl: curChunkEl,
        fillId: curPrimaryFill,
        strokeId: curPrimaryStroke,
      ),
      chunks,
    );
    curRuns = <IrTextRun>[];
    curChunkEl = null;
    curPrimaryFill = null;
    curPrimaryStroke = null;
  }

  for (final _TextWalkEvent ev in events) {
    switch (ev) {
      case _TextLiteralEvent(:final raw, :final style):
        final String collapsed = raw.replaceAll(RegExp(r'\s+'), ' ');
        if (collapsed.trim().isEmpty) {
          if (curRuns.isNotEmpty &&
              collapsed.isNotEmpty &&
              !curRuns.last.text.endsWith(' ')) {
            curRuns.last.text = '${curRuns.last.text} ';
          }
          continue;
        }
        if (curRuns.isEmpty) {
          curChunkX = curX;
          curChunkY = curY;
          curChunkStyle = style;
        }
        final built = _buildTextRun(collapsed, style, ctx);
        curPrimaryFill ??= built.fillId;
        curPrimaryStroke ??= built.strokeId;
        curRuns.add(built.run);
        curX += built.advanceX;
      case _TspanStartEvent(
          :final tspan,
          :final style,
          :final tx,
          :final ty,
          :final dx,
          :final dy
        ):
        flush();
        curX = (tx ?? curX) + (dx ?? 0.0);
        curY = (ty ?? curY) + (dy ?? 0.0);
        curChunkX = curX;
        curChunkY = curY;
        curChunkStyle = style;
        curChunkEl = tspan;
      case _TspanFlushEvent():
        flush();
    }
  }
  flush();
  return chunks;
}

double _obbGradCoord(
  String? raw,
  double def,
  double origin,
  double size, {
  required bool hasTf,
}) =>
    hasTf
        ? _parsePercentOrNumber(raw, def)
        : origin + _parseGradientCoord(raw, def, size, false);

int _compileObbLinearGradient(
  _ResolvedGradient g,
  (double, double, double, double) bbox,
  ({
    List<int> colors,
    List<double> stops,
    List<double>? tf,
    _SvgContext ctx
  }) opts,
) {
  final bool hasTf = opts.tf != null;
  final int id = opts.ctx.doc.shaders.length;
  opts.ctx.doc.shaders.add(
    IrShader(
      kind: ShaderKind.linearGradient,
      tileMode: _parseSpreadMethod(g.spreadMethod),
      startX: _obbGradCoord(g.x1, 0.0, bbox.$1, bbox.$3, hasTf: hasTf),
      startY: _obbGradCoord(g.y1, 0.0, bbox.$2, bbox.$4, hasTf: hasTf),
      endX: _obbGradCoord(g.x2, 1.0, bbox.$1, bbox.$3, hasTf: hasTf),
      endY: _obbGradCoord(g.y2, 0.0, bbox.$2, bbox.$4, hasTf: hasTf),
      colors: opts.colors,
      stops: opts.stops,
      transform: opts.tf,
    ),
  );
  return id;
}

int _compileObbRadialGradient(
  _ResolvedGradient g,
  (double, double, double, double) bbox,
  ({
    List<int> colors,
    List<double> stops,
    List<double>? tf,
    _SvgContext ctx
  }) opts,
) {
  final bool hasTf = opts.tf != null;
  final double maxDim = math.max(bbox.$3, bbox.$4);
  final double cx = _obbGradCoord(g.cx, 0.5, bbox.$1, bbox.$3, hasTf: hasTf);
  final double cy = _obbGradCoord(g.cy, 0.5, bbox.$2, bbox.$4, hasTf: hasTf);
  final double r = _obbGradCoord(g.r, 0.5, 0.0, maxDim, hasTf: hasTf);
  final bool hasFocal = g.fx != null || g.fy != null;
  final double? fx = hasFocal
      ? (g.fx == null
          ? cx
          : _obbGradCoord(g.fx, 0.5, bbox.$1, bbox.$3, hasTf: hasTf))
      : null;
  final double? fy = hasFocal
      ? (g.fy == null
          ? cy
          : _obbGradCoord(g.fy, 0.5, bbox.$2, bbox.$4, hasTf: hasTf))
      : null;
  final double fr =
      g.fr == null ? 0.0 : _obbGradCoord(g.fr, 0.0, 0.0, maxDim, hasTf: hasTf);
  final int id = opts.ctx.doc.shaders.length;
  opts.ctx.doc.shaders.add(
    IrShader(
      kind: ShaderKind.radialGradient,
      tileMode: _parseSpreadMethod(g.spreadMethod),
      startX: cx,
      startY: cy,
      radius: r,
      focalX: fx,
      focalY: fy,
      focalRadius: fr,
      colors: opts.colors,
      stops: opts.stops,
      transform: opts.tf,
    ),
  );
  return id;
}

int? _resolveGradientForShape(
  String urlId,
  _InheritedStyle style,
  IrGeometry? geometry,
  _SvgContext ctx,
) {
  final XmlElement? gradEl = ctx.elementsById[urlId];
  final bool isGrad = gradEl != null &&
      (gradEl.name.local == 'linearGradient' ||
          gradEl.name.local == 'radialGradient');
  if (!isGrad || geometry == null) return ctx.shaderIdsById[urlId];

  final _ResolvedGradient g = _resolveGradientChain(gradEl, ctx);
  if (g.gradientUnits == 'userSpaceOnUse') return ctx.shaderIdsById[urlId];
  final (double, double, double, double)? bbox = _geometryBoundingBox(geometry);
  if (bbox == null || (bbox.$3 <= 1e-3 && bbox.$4 <= 1e-3)) {
    return ctx.shaderIdsById[urlId];
  }
  final (List<int> colors, List<double> stops) = _parseGradientStops(
    g.stopsOwner,
    ctx,
    hostStyle: style,
  );
  final Affine2D gradTf = parseSvgTransform(g.gradientTransform);
  final List<double>? tf = gradTf.isIdentity
      ? null
      : Affine2D(bbox.$3, 0.0, 0.0, bbox.$4, bbox.$1, bbox.$2)
          .multiply(gradTf)
          .toList();
  final opts = (colors: colors, stops: stops, tf: tf, ctx: ctx);
  return gradEl.name.local == 'linearGradient'
      ? _compileObbLinearGradient(g, bbox, opts)
      : _compileObbRadialGradient(g, bbox, opts);
}

({int color, int? shaderId}) _resolvePaintColorOrShader(
  String? rawPaint,
  _InheritedStyle style,
  IrGeometry? geometry,
  _SvgContext ctx,
) {
  final String? urlId = _extractUrlId(rawPaint);
  if (urlId != null && ctx.shaderIdsById.containsKey(urlId)) {
    return (
      color: 0xFFFFFFFF,
      shaderId: _resolveGradientForShape(urlId, style, geometry, ctx),
    );
  }
  final int color = rawPaint != null
      ? (_resolveCssColorValue(rawPaint, style.color) ?? 0xFF000000)
      : 0xFF000000;
  return (color: color, shaderId: null);
}

List<int> _createPaintsForStyle(
  _InheritedStyle style,
  _SvgContext ctx, {
  IrGeometry? geometry,
}) {
  int? fillPaintId;
  if (style.fill != 'none') {
    final resolved = _resolvePaintColorOrShader(
      style.fill,
      style,
      geometry,
      ctx,
    );
    fillPaintId = ctx.doc.paints.length;
    ctx.doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.fill,
        color: resolved.color,
        opacity: style.fillOpacity,
        shaderId: resolved.shaderId,
      ),
    );
  }

  int? strokePaintId;
  if (style.stroke != null && style.stroke != 'none') {
    final resolved = _resolvePaintColorOrShader(
      style.stroke,
      style,
      geometry,
      ctx,
    );
    strokePaintId = ctx.doc.paints.length;
    ctx.doc.paints.add(
      IrPaint(
        style: CodecPaintStyle.stroke,
        color: resolved.color,
        opacity: style.strokeOpacity,
        shaderId: resolved.shaderId,
        strokeWidth: style.strokeWidth,
        strokeCap: style.strokeCap,
        strokeJoin: style.strokeJoin,
        miterLimit: style.strokeMiterLimit,
        dashArray: style.dashArray,
        dashOffset: style.dashOffset,
      ),
    );
  }

  return <int>[
    for (final String layer in _parsePaintOrder(style.paintOrder))
      if (layer == 'fill' && fillPaintId != null)
        fillPaintId
      else if (layer == 'stroke' && strokePaintId != null)
        strokePaintId,
  ];
}

double _parseMarkerRefCoord(String? raw, double size, {required bool isX}) {
  if (raw == null) return 0.0;
  return switch (raw.trim().toLowerCase()) {
    'center' => size * 0.5,
    'left' when isX => 0.0,
    'right' when isX => size,
    'top' when !isX => 0.0,
    'bottom' when !isX => size,
    _ => _parseCssLength(raw) ?? 0.0,
  };
}

Affine2D _computeMarkerTransform(
  XmlElement markerEl,
  _MarkerVertex v,
  Affine2D shapeTf,
  double strokeWidth,
) {
  final String orientRaw =
      (markerEl.getAttribute('orient') ?? '0').trim().toLowerCase();
  final double orientRad = switch (orientRaw) {
    'auto' => v.angle,
    'auto-start-reverse' => v.isStart ? v.angle + math.pi : v.angle,
    _ => () {
        final List<double> nums = _parseNumberList(orientRaw);
        return nums.isNotEmpty ? _parseAngleRad(orientRaw, nums.first) : 0.0;
      }(),
  };
  final String markerUnits =
      (markerEl.getAttribute('markerUnits') ?? 'strokeWidth').trim();
  final double unitScale = markerUnits == 'userSpaceOnUse' ? 1.0 : strokeWidth;
  final double markerW =
      _parseCssLength(markerEl.getAttribute('markerWidth')) ?? 3.0;
  final double markerH =
      _parseCssLength(markerEl.getAttribute('markerHeight')) ?? 3.0;
  final (double, double, double, double)? vb =
      SvgAnimationFrontend._parseViewBox(markerEl);

  final double refX = _parseMarkerRefCoord(
    markerEl.getAttribute('refX'),
    vb != null ? vb.$3 : markerW,
    isX: true,
  );
  final double refY = _parseMarkerRefCoord(
    markerEl.getAttribute('refY'),
    vb != null ? vb.$4 : markerH,
    isX: false,
  );

  final Affine2D innerTf;
  if (vb != null) {
    final Affine2D vbTf = SvgAnimationFrontend._computeViewBoxTransform(
      0.0,
      0.0,
      markerW,
      markerH,
      vb.$1,
      vb.$2,
      vb.$3,
      vb.$4,
      markerEl.getAttribute('preserveAspectRatio'),
    );
    final (double rxV, double ryV) = vbTf.apply(refX, refY);
    innerTf = Affine2D.translate(-rxV, -ryV).multiply(vbTf);
  } else {
    innerTf = Affine2D.translate(-refX, -refY);
  }

  return shapeTf
      .multiply(Affine2D.translate(v.x, v.y))
      .multiply(Affine2D.rotate(orientRad))
      .multiply(Affine2D.scale(unitScale, unitScale))
      .multiply(innerTf);
}
