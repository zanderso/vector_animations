// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'svg_frontend.dart';

typedef _FilterShadowExtract = ({
  double dx,
  double dy,
  double sigma,
  int color,
  Set<_FilterPrimNode> used,
});

List<XmlElement> _collectGradientChain(XmlElement el, _SvgContext ctx) {
  final List<XmlElement> chain = <XmlElement>[];
  final Set<String> visitedIds = <String>{};
  XmlElement? cur = el;
  int guard = 0;
  while (cur != null && guard++ < 16) {
    final String? curId = cur.getAttribute('id');
    if (curId != null && curId.isNotEmpty && !visitedIds.add(curId)) break;
    chain.add(cur);
    final String? href =
        cur.getAttribute('href') ?? cur.getAttribute('xlink:href');
    final String? refId =
        href != null && href.startsWith('#') ? href.substring(1) : null;
    if (refId == null || visitedIds.contains(refId)) break;
    final XmlElement? next = ctx.elementsById[refId];
    if (next == null ||
        (next.name.local != 'linearGradient' &&
            next.name.local != 'radialGradient')) {
      break;
    }
    cur = next;
  }
  return chain;
}

String? _firstChainAttr(List<XmlElement> chain, String name) {
  for (final XmlElement e in chain) {
    final String? v = e.getAttribute(name);
    if (v != null && v.trim().isNotEmpty) return v;
  }
  return null;
}

/// Resolves a `<linearGradient>` or `<radialGradient>` element along with any
/// `href`/`xlink:href` template inheritance chain (with cycle protection).
_ResolvedGradient _resolveGradientChain(XmlElement el, _SvgContext ctx) {
  final List<XmlElement> chain = _collectGradientChain(el, ctx);
  XmlElement stopsOwner = el;
  for (final XmlElement e in chain) {
    if (e.childElements.any((XmlElement c) => c.name.local == 'stop')) {
      stopsOwner = e;
      break;
    }
  }
  return _ResolvedGradient(
    element: el,
    stopsOwner: stopsOwner,
    gradientUnits: _firstChainAttr(chain, 'gradientUnits'),
    spreadMethod: _firstChainAttr(chain, 'spreadMethod'),
    gradientTransform: _firstChainAttr(chain, 'gradientTransform'),
    x1: _firstChainAttr(chain, 'x1'),
    y1: _firstChainAttr(chain, 'y1'),
    x2: _firstChainAttr(chain, 'x2'),
    y2: _firstChainAttr(chain, 'y2'),
    cx: _firstChainAttr(chain, 'cx'),
    cy: _firstChainAttr(chain, 'cy'),
    r: _firstChainAttr(chain, 'r'),
    fx: _firstChainAttr(chain, 'fx'),
    fy: _firstChainAttr(chain, 'fy'),
    fr: _firstChainAttr(chain, 'fr'),
  );
}

int _compileLinearGradient(
  XmlElement el,
  _SvgContext ctx, {
  _InheritedStyle? hostStyle,
}) =>
    _compileGradient(el, ctx, radial: false, hostStyle: hostStyle);

int _compileRadialGradient(
  XmlElement el,
  _SvgContext ctx, {
  _InheritedStyle? hostStyle,
}) =>
    _compileGradient(el, ctx, radial: true, hostStyle: hostStyle);

int _compileGradient(
  XmlElement el,
  _SvgContext ctx, {
  required bool radial,
  _InheritedStyle? hostStyle,
}) {
  final _ResolvedGradient g = _resolveGradientChain(el, ctx);
  final bool userSpace = g.gradientUnits == 'userSpaceOnUse';
  final double refW = ctx.viewportWidth;
  final double refH = ctx.viewportHeight;
  final Affine2D gt = parseSvgTransform(g.gradientTransform);
  final (List<int> colors, List<double> stops) = _parseGradientStops(
    g.stopsOwner,
    ctx,
    hostStyle: hostStyle,
  );
  final CodecTileMode tileMode = _parseSpreadMethod(g.spreadMethod);
  final List<double>? tf = gt.isIdentity ? null : gt.toList();

  final int id = ctx.doc.shaders.length;
  if (!radial) {
    ctx.doc.shaders.add(
      IrShader(
        kind: ShaderKind.linearGradient,
        tileMode: tileMode,
        startX: _parseGradientCoord(g.x1, 0.0, refW, userSpace),
        startY: _parseGradientCoord(g.y1, 0.0, refH, userSpace),
        endX: _parseGradientCoord(g.x2, 1.0, refW, userSpace),
        endY: _parseGradientCoord(g.y2, 0.0, refH, userSpace),
        colors: colors,
        stops: stops,
        transform: tf,
      ),
    );
    return id;
  }
  final double refR = math.max(refW, refH);
  final double cx = _parseGradientCoord(g.cx, 0.5, refW, userSpace);
  final double cy = _parseGradientCoord(g.cy, 0.5, refH, userSpace);
  final bool hasFocal = g.fx != null || g.fy != null;
  ctx.doc.shaders.add(
    IrShader(
      kind: ShaderKind.radialGradient,
      tileMode: tileMode,
      startX: cx,
      startY: cy,
      radius: _parseGradientCoord(g.r, 0.5, refR, userSpace),
      focalX: hasFocal
          ? (g.fx != null
              ? _parseGradientCoord(g.fx, 0.5, refW, userSpace)
              : cx)
          : null,
      focalY: hasFocal
          ? (g.fy != null
              ? _parseGradientCoord(g.fy, 0.5, refH, userSpace)
              : cy)
          : null,
      focalRadius:
          g.fr != null ? _parseGradientCoord(g.fr, 0.0, refR, userSpace) : 0.0,
      colors: colors,
      stops: stops,
      transform: tf,
    ),
  );
  return id;
}

(List<int>, List<double>) _parseGradientStops(
  XmlElement el,
  _SvgContext ctx, {
  _InheritedStyle? hostStyle,
}) {
  final List<int> colors = <int>[];
  final List<double> stops = <double>[];
  final _InheritedStyle gradBase =
      (hostStyle ?? const _InheritedStyle()).merge(el, ctx).forChildren();
  double maxOffset = 0.0;
  for (final XmlElement stop in el.childElements) {
    if (stop.name.local != 'stop') continue;
    final Map<String, String> cascaded = _computeElementCascadedCss(
      stop,
      gradBase.customProps,
      ctx,
    );
    final String? colorAttr = cascaded['color'] ?? stop.getAttribute('color');
    final int curColor = switch (colorAttr?.trim().toLowerCase()) {
      null || 'inherit' || 'currentcolor' => gradBase.color,
      _ => parseCssColor(colorAttr!) ?? gradBase.color,
    };
    double offset =
        _parsePercentOrNumber(stop.getAttribute('offset'), 0.0).clamp(0.0, 1.0);
    if (offset < maxOffset) offset = maxOffset;
    maxOffset = offset;
    final String? rawStopColor =
        cascaded['stop-color'] ?? stop.getAttribute('stop-color');
    final int baseColor =
        _resolveCssColorValue(rawStopColor, curColor) ?? 0xFF000000;
    final String? rawStopOp =
        cascaded['stop-opacity'] ?? stop.getAttribute('stop-opacity');
    final double op = _parseOpacityValue(rawStopOp, 1.0);
    final int alpha = (((baseColor >>> 24) & 0xFF) * op).round().clamp(0, 255);
    colors.add((alpha << 24) | (baseColor & 0x00FFFFFF));
    stops.add(offset);
  }
  if (colors.isEmpty) {
    colors.addAll(<int>[0xFF000000, 0xFFFFFFFF]);
    stops.addAll(<double>[0.0, 1.0]);
  }
  return (colors, stops);
}

({int argb, int baseColor, double opacity}) _parseFilterFloodColor(
  XmlElement prim,
  int filterColor,
) {
  final Map<String, String> st = _parseStyleAttr(prim);
  final int primColor =
      parseCssColor(st['color'] ?? prim.getAttribute('color')) ?? filterColor;
  final int baseColor = _resolveCssColorValue(
        st['flood-color'] ?? prim.getAttribute('flood-color'),
        primColor,
      ) ??
      0xFF000000;
  final double opacity = _parseOpacityValue(
    st['flood-opacity'] ?? prim.getAttribute('flood-opacity'),
    1.0,
  );
  final int alpha =
      (((baseColor >>> 24) & 0xFF) * opacity).round().clamp(0, 255);
  return (
    argb: (alpha << 24) | (baseColor & 0x00FFFFFF),
    baseColor: baseColor,
    opacity: opacity,
  );
}

_FilterPrimNode? _resolveFilterInput(
  String? name,
  _FilterPrimNode? fallbackPrev,
  Map<String, _FilterPrimNode> byResult,
) {
  if (name == null || name.isEmpty) return fallbackPrev;
  if (name == 'SourceGraphic' || name == 'SourceAlpha') return null;
  return byResult[name];
}

int? _extractColorMatrixShadowTint(XmlElement el) {
  final List<double> vals = _parseNumberList(el.getAttribute('values') ?? '');
  if (vals.length != 20) return null;
  final int a = (vals[18] * 255.0).round().clamp(0, 255);
  if (a <= 0) return null;
  final int r = (vals[4] * 255.0).round().clamp(0, 255);
  final int g = (vals[9] * 255.0).round().clamp(0, 255);
  final int b = (vals[14] * 255.0).round().clamp(0, 255);
  return (a << 24) | (r << 16) | (g << 8) | b;
}

/// Walks backwards through a shadow branch (`feGaussianBlur` / `feOffset` /
/// `feFlood` / `feColorMatrix` / `feComposite`) to extract `(dx, dy, sigma, color)`
/// and verify it originates from `SourceAlpha` or `flood` + `SourceAlpha`.
_FilterShadowExtract? _tryExtractFilterShadowBranch(
  _FilterPrimNode start,
  Map<String, _FilterPrimNode> byResult,
  int filterColor,
) {
  double dx = 0.0, dy = 0.0, sigma = 0.0;
  int color = 0xFF000000;
  bool sawAlphaOrFlood = false;
  final Set<_FilterPrimNode> used = <_FilterPrimNode>{};
  _FilterPrimNode? cur = start;
  int guard = 0;

  while (cur != null && guard++ < 16) {
    used.add(cur);
    switch (cur.tag) {
      case 'feGaussianBlur':
        final List<double> stdDev = _parseNumberList(
          cur.el.getAttribute('stdDeviation') ?? '2',
        );
        if (stdDev.isNotEmpty) sigma = math.max(sigma, stdDev[0]);
        sawAlphaOrFlood |= cur.inName == 'SourceAlpha';
        cur = _resolveFilterInput(cur.inName, cur.prev, byResult);
      case 'feOffset':
        dx += _parseLength(cur.el.getAttribute('dx')) ?? 0.0;
        dy += _parseLength(cur.el.getAttribute('dy')) ?? 0.0;
        sawAlphaOrFlood |= cur.inName == 'SourceAlpha';
        cur = _resolveFilterInput(cur.inName, cur.prev, byResult);
      case 'feFlood':
        color = _parseFilterFloodColor(cur.el, filterColor).argb;
        sawAlphaOrFlood = true;
        cur = null;
      case 'feComposite'
          when (cur.el.getAttribute('operator') ?? 'over').toLowerCase() ==
              'in':
        final _FilterPrimNode? aNode = _resolveFilterInput(
          cur.inName,
          cur.prev,
          byResult,
        );
        if (aNode != null && aNode.tag == 'feFlood') {
          used.add(aNode);
          color = _parseFilterFloodColor(aNode.el, filterColor).argb;
          sawAlphaOrFlood = true;
        }
        sawAlphaOrFlood |= cur.in2Name == 'SourceAlpha';
        cur = _resolveFilterInput(cur.in2Name, null, byResult);
      case 'feColorMatrix':
        color = _extractColorMatrixShadowTint(cur.el) ?? color;
        sawAlphaOrFlood |= cur.inName == 'SourceAlpha';
        cur = _resolveFilterInput(cur.inName, cur.prev, byResult);
      default:
        cur = null;
    }
  }
  if (!sawAlphaOrFlood && dx == 0.0 && dy == 0.0) return null;
  return (dx: dx, dy: dy, sigma: sigma, color: color, used: used);
}

typedef _FilterCompositeState = ({
  Map<String, _FilterPrimNode> byResult,
  int filterColor,
  Set<_FilterPrimNode> consumed,
  List<int> ids,
  _SvgContext ctx,
});

void _tryConsumeShadowBranch(
  _FilterPrimNode branch,
  _FilterPrimNode owner,
  _FilterCompositeState state,
) {
  final _FilterShadowExtract? extracted = _tryExtractFilterShadowBranch(
    branch,
    state.byResult,
    state.filterColor,
  );
  if (extracted == null) return;
  state.consumed
    ..addAll(extracted.used)
    ..add(owner);
  state.ids.add(state.ctx.doc.effects.length);
  state.ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.dropShadow,
      params: <double>[extracted.dx, extracted.dy, extracted.sigma],
      intParams: <int>[extracted.color],
    ),
  );
}

void _extractMergeShadowBranches(
  _FilterPrimNode node,
  _FilterCompositeState state,
) {
  final List<String> mergeIns = <String>[
    for (final XmlElement mn in node.el.childElements)
      if (mn.name.local == 'feMergeNode' &&
          (mn.getAttribute('in') ?? '').isNotEmpty)
        mn.getAttribute('in')!,
  ];
  final int sgIdx = mergeIns.indexOf('SourceGraphic');
  for (int i = 0; i < sgIdx; i++) {
    final _FilterPrimNode? branch = state.byResult[mergeIns[i]];
    if (branch != null) _tryConsumeShadowBranch(branch, node, state);
  }
}

void _extractFloodOverlay(
  _FilterPrimNode node,
  _FilterCompositeState state,
) {
  final _FilterPrimNode? flood = _resolveFilterInput(
    node.inName,
    node.prev,
    state.byResult,
  );
  if (flood == null || flood.tag != 'feFlood') return;
  if (node.in2Name != 'SourceGraphic' && node.in2Name != 'SourceAlpha') return;
  final parsed = _parseFilterFloodColor(flood.el, state.filterColor);
  state.consumed
    ..add(flood)
    ..add(node);
  state.ids.add(state.ctx.doc.effects.length);
  state.ctx.doc.effects.add(
    IrEffect(
      kind: EffectKind.fillOverlay,
      params: <double>[parsed.opacity.clamp(0.0, 1.0)],
      intParams: <int>[parsed.baseColor],
    ),
  );
}

void _extractCompositeFilterNode(
  _FilterPrimNode node,
  _FilterCompositeState state,
) {
  final String op = (node.el.getAttribute('operator') ?? 'over').toLowerCase();
  switch ((node.tag, op)) {
    case ('feMerge', _):
      _extractMergeShadowBranches(node, state);
    case ('feComposite', 'over') || ('feBlend', _):
      final _FilterPrimNode? under = switch ((node.inName, node.in2Name)) {
        ('SourceGraphic', _) => _resolveFilterInput(
            node.in2Name,
            null,
            state.byResult,
          ),
        (_, 'SourceGraphic') => _resolveFilterInput(
            node.inName,
            node.prev,
            state.byResult,
          ),
        _ => null,
      };
      if (under != null) _tryConsumeShadowBranch(under, node, state);
    case ('feComposite', 'in'):
      _extractFloodOverlay(node, state);
  }
}

IrEffect? _compileStandaloneFilterPrim(_FilterPrimNode node, int filterColor) {
  final XmlElement prim = node.el;
  switch (node.tag) {
    case 'feGaussianBlur':
      final List<double> stdDev = _parseNumberList(
        prim.getAttribute('stdDeviation') ?? '2',
      );
      final double sx = _argAt(stdDev, 0, 2.0);
      final double sy = _argAt(stdDev, 1, sx);
      return IrEffect(kind: EffectKind.gaussianBlur, params: <double>[sx, sy]);
    case 'feDropShadow':
      final double dx = _parseCssLength(prim.getAttribute('dx')) ?? 2.0;
      final double dy = _parseCssLength(prim.getAttribute('dy')) ?? 2.0;
      final List<double> stdDev = _parseNumberList(
        prim.getAttribute('stdDeviation') ?? '2',
      );
      final double sx = _argAt(stdDev, 0, 2.0);
      final double sy = _argAt(stdDev, 1, sx);
      final int argb = _parseFilterFloodColor(prim, filterColor).argb;
      return IrEffect(
        kind: EffectKind.dropShadow,
        params: stdDev.length > 1
            ? <double>[dx, dy, 0.5 * (sx + sy), sx, sy]
            : <double>[dx, dy, sx],
        intParams: <int>[argb],
      );
    case 'feColorMatrix':
      final List<double>? matrix = _parseColorMatrixPrimitive(prim);
      if (matrix != null && matrix.length == 20) {
        return IrEffect(kind: EffectKind.colorMatrix, params: matrix);
      }
      return null;
    default:
      return null;
  }
}

/// Compiles single- or multi-primitive SVG `<filter>` DAGs (`feGaussianBlur`,
/// `feDropShadow`, `feOffset`, `feFlood`, `feColorMatrix`, `feMerge`, `feBlend`,
/// `feComposite`) into ordered `IrEffect` entries (`H-SVG-7`).
List<int> _compileFilter(
  XmlElement el,
  _SvgContext ctx, {
  int currentColor = 0xFF000000,
}) {
  final Map<String, String> filterCss = _parseStyleAttr(el);
  final int filterColor =
      parseCssColor(filterCss['color'] ?? el.getAttribute('color')) ??
          currentColor;
  final List<_FilterPrimNode> nodes = <_FilterPrimNode>[];
  final Map<String, _FilterPrimNode> byResult = <String, _FilterPrimNode>{};
  _FilterPrimNode? lastNode;

  for (final XmlElement prim in el.childElements) {
    final String? resultAttr = prim.getAttribute('result');
    final _FilterPrimNode node = _FilterPrimNode(
      tag: prim.name.local,
      el: prim,
      inName: prim.getAttribute('in'),
      in2Name: prim.getAttribute('in2'),
      resultName: resultAttr,
      prev: lastNode,
    );
    nodes.add(node);
    if (resultAttr != null && resultAttr.isNotEmpty) {
      byResult[resultAttr] = node;
    }
    lastNode = node;
  }

  final List<int> ids = <int>[];
  final Set<_FilterPrimNode> consumed = <_FilterPrimNode>{};
  final compositeState = (
    byResult: byResult,
    filterColor: filterColor,
    consumed: consumed,
    ids: ids,
    ctx: ctx,
  );

  // Pass A: Detect composite drop-shadow & flood-in DAGs.
  for (final _FilterPrimNode node in nodes) {
    _extractCompositeFilterNode(node, compositeState);
  }

  // Pass B: Emit remaining unconsumed filter primitives in document order.
  for (final _FilterPrimNode node in nodes) {
    if (consumed.contains(node)) continue;
    final IrEffect? fx = _compileStandaloneFilterPrim(node, filterColor);
    if (fx != null) {
      ids.add(ctx.doc.effects.length);
      ctx.doc.effects.add(fx);
    }
  }
  return ids;
}

List<double> _saturateColorMatrix(double s) {
  final double inv = 1.0 - s;
  return <double>[
    0.213 * inv + s, 0.715 * inv, 0.072 * inv, 0, 0, //
    0.213 * inv, 0.715 * inv + s, 0.072 * inv, 0, 0, //
    0.213 * inv, 0.715 * inv, 0.072 * inv + s, 0, 0, //
    0, 0, 0, 1, 0,
  ];
}

List<double> _hueRotateColorMatrix(double rad) {
  final double c = math.cos(rad);
  final double s = math.sin(rad);
  return <double>[
    0.213 + c * 0.787 - s * 0.213,
    0.715 - c * 0.715 - s * 0.715,
    0.072 - c * 0.072 + s * 0.928,
    0,
    0,
    0.213 - c * 0.213 + s * 0.143,
    0.715 + c * 0.285 + s * 0.140,
    0.072 - c * 0.072 - s * 0.283,
    0,
    0,
    0.213 - c * 0.213 - s * 0.787,
    0.715 - c * 0.715 + s * 0.715,
    0.072 + c * 0.928 + s * 0.072,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];
}

List<double>? _parseColorMatrixPrimitive(XmlElement prim) {
  final String type = (prim.getAttribute('type') ?? 'matrix').toLowerCase();
  final List<double> vals = _parseNumberList(prim.getAttribute('values') ?? '');
  return switch (type) {
    'matrix' => vals.length == 20 ? vals : null,
    'saturate' => _saturateColorMatrix(_argAt(vals, 0, 1.0)),
    'huerotate' =>
      _hueRotateColorMatrix(_argAt(vals, 0, 0.0) * math.pi / 180.0),
    'luminancetoalpha' => <double>[
        0, 0, 0, 0, 0, //
        0, 0, 0, 0, 0, //
        0, 0, 0, 0, 0, //
        0.2126, 0.7152, 0.0722, 0, 0,
      ],
    _ => null,
  };
}

String? _extractClipRule(XmlElement el) {
  final String? attr = el.getAttribute('clip-rule')?.trim().toLowerCase();
  if (attr != null && attr.isNotEmpty) return attr;
  final String? style = el.getAttribute('style');
  if (style == null) return null;
  for (final String decl in style.split(';')) {
    final int idx = decl.indexOf(':');
    if (idx > 0 && decl.substring(0, idx).trim().toLowerCase() == 'clip-rule') {
      return decl.substring(idx + 1).trim().toLowerCase();
    }
  }
  return null;
}

/// Resolves SVG `filter="url(#id)"` and CSS `filter:` functions (`blur()`,
/// `drop-shadow()`, `grayscale()`, `sepia()`, `saturate()`, `hue-rotate()`,
/// `brightness()`, `contrast()`, `invert()`, `opacity()`).
List<int> _resolveFilters(
  XmlElement el,
  _InheritedStyle style,
  _SvgContext ctx,
) {
  final String? rawFilter = (style.filter ?? el.getAttribute('filter'))?.trim();
  if (rawFilter == null ||
      rawFilter.isEmpty ||
      rawFilter.toLowerCase() == 'none') {
    return <int>[];
  }

  final List<int> ids = <int>[];
  // Parse top-level filter function calls `name(args...)`, handling nested
  // parentheses (e.g. `drop-shadow(2px 4px 6px rgba(0, 0, 0, 0.5))`).
  int i = 0;
  while (i < rawFilter.length) {
    final int openParen = rawFilter.indexOf('(', i);
    if (openParen < 0) break;
    final int closeParen = _findMatchingCloseParen(rawFilter, openParen);
    if (closeParen < 0) break;
    final String fnName =
        rawFilter.substring(i, openParen).trim().toLowerCase();
    final String body = rawFilter.substring(openParen + 1, closeParen).trim();
    i = closeParen + 1;

    if (fnName == 'url') {
      final String? filterId = _extractUrlId('url($body)');
      if (filterId != null) {
        ids.addAll(ctx.filterEffectIdsById[filterId] ?? const <int>[]);
      }
      continue;
    }

    final IrEffect? fx = _compileCssFilterFunction(fnName, body, style, ctx);
    if (fx != null) {
      ids.add(ctx.doc.effects.length);
      ctx.doc.effects.add(fx);
    }
  }
  return ids;
}

double _parseCssFilterAmount(String body, double fallback, {double? maxVal}) {
  if (body.isEmpty) return fallback;
  final double v = _parsePercentOrNumber(body, fallback);
  if (v < 0.0) return 0.0;
  return maxVal != null ? math.min(v, maxVal) : v;
}

IrEffect _compileCssDropShadow(
  String body,
  _InheritedStyle style,
  _SvgContext ctx,
) {
  final List<double> lengths = <double>[];
  int? color;
  for (final String tok in _tokenizeCssValue(body)) {
    final String low = tok.toLowerCase();
    final bool isColorToken =
        tok.startsWith('#') || low.startsWith('rgb') || low.startsWith('hsl');
    final double? len = isColorToken
        ? null
        : _parseCssLength(
            tok,
            fontSize: style.fontSize,
            rootFontSize: ctx.rootFontSize,
          );
    if (len != null) {
      lengths.add(len);
    } else {
      color ??= _resolveCssColorValue(tok, style.color);
    }
  }
  return IrEffect(
    kind: EffectKind.dropShadow,
    params: <double>[
      _argAt(lengths, 0, 0.0),
      _argAt(lengths, 1, 0.0),
      math.max(0.0, _argAt(lengths, 2, 0.0)),
    ],
    intParams: <int>[color ?? style.color],
  );
}

IrEffect? _compileCssFilterFunction(
  String fnName,
  String body,
  _InheritedStyle style,
  _SvgContext ctx,
) {
  switch (fnName) {
    case 'blur':
      final double sigma = math.max(
        0.0,
        _parseCssLength(
              body,
              fontSize: style.fontSize,
              rootFontSize: ctx.rootFontSize,
            ) ??
            0.0,
      );
      return IrEffect(
        kind: EffectKind.gaussianBlur,
        params: <double>[sigma, sigma],
      );
    case 'drop-shadow':
      return _compileCssDropShadow(body, style, ctx);
    case 'grayscale':
      final double s = 1.0 - _parseCssFilterAmount(body, 1.0, maxVal: 1.0);
      return IrEffect(
        kind: EffectKind.colorMatrix,
        params: <double>[
          0.2126 + 0.7874 * s,
          0.7152 - 0.7152 * s,
          0.0722 - 0.0722 * s,
          0,
          0,
          0.2126 - 0.2126 * s,
          0.7152 + 0.2848 * s,
          0.0722 - 0.0722 * s,
          0,
          0,
          0.2126 - 0.2126 * s,
          0.7152 - 0.7152 * s,
          0.0722 + 0.9278 * s,
          0,
          0,
          0,
          0,
          0,
          1,
          0,
        ],
      );
    case 'sepia':
      final double s = 1.0 - _parseCssFilterAmount(body, 1.0, maxVal: 1.0);
      return IrEffect(
        kind: EffectKind.colorMatrix,
        params: <double>[
          0.393 + 0.607 * s,
          0.769 - 0.769 * s,
          0.189 - 0.189 * s,
          0,
          0,
          0.349 - 0.349 * s,
          0.686 + 0.314 * s,
          0.168 - 0.168 * s,
          0,
          0,
          0.272 - 0.272 * s,
          0.534 - 0.534 * s,
          0.131 + 0.869 * s,
          0,
          0,
          0,
          0,
          0,
          1,
          0,
        ],
      );
    case 'saturate':
      return IrEffect(
        kind: EffectKind.colorMatrix,
        params: _saturateColorMatrix(_parseCssFilterAmount(body, 1.0)),
      );
    case 'hue-rotate':
      final List<double> nums = _parseNumberList(body);
      final double rad =
          nums.isNotEmpty ? _parseAngleRad(body, nums.first) : 0.0;
      return IrEffect(
        kind: EffectKind.colorMatrix,
        params: _hueRotateColorMatrix(rad),
      );
    case 'brightness':
      final double b = _parseCssFilterAmount(body, 1.0);
      return IrEffect(
        kind: EffectKind.colorMatrix,
        params: <double>[
          b, 0, 0, 0, 0, //
          0, b, 0, 0, 0, //
          0, 0, b, 0, 0, //
          0, 0, 0, 1, 0,
        ],
      );
    case 'contrast':
      final double c = _parseCssFilterAmount(body, 1.0);
      final double t = 0.5 * (1.0 - c) * 255.0;
      return IrEffect(
        kind: EffectKind.colorMatrix,
        params: <double>[
          c, 0, 0, 0, t, //
          0, c, 0, 0, t, //
          0, 0, c, 0, t, //
          0, 0, 0, 1, 0,
        ],
      );
    case 'invert':
      final double amt = _parseCssFilterAmount(body, 1.0, maxVal: 1.0);
      final double sc = 1.0 - 2.0 * amt;
      final double off = amt * 255.0;
      return IrEffect(
        kind: EffectKind.colorMatrix,
        params: <double>[
          sc, 0, 0, 0, off, //
          0, sc, 0, 0, off, //
          0, 0, sc, 0, off, //
          0, 0, 0, 1, 0,
        ],
      );
    case 'opacity':
      final double op = _parseCssFilterAmount(body, 1.0, maxVal: 1.0);
      return IrEffect(
        kind: EffectKind.colorMatrix,
        params: <double>[
          1, 0, 0, 0, 0, //
          0, 1, 0, 0, 0, //
          0, 0, 1, 0, 0, //
          0, 0, 0, op, 0,
        ],
      );
    default:
      return null;
  }
}

List<IrMask> _buildSvgMaskRegionClip(
  XmlElement maskEl,
  (double, double, double, double)? bbox,
  _SvgContext ctx,
) {
  final bool hasExplicitBounds = const <String>['x', 'y', 'width', 'height']
      .any((String a) => maskEl.getAttribute(a) != null);
  if (!hasExplicitBounds) return <IrMask>[];

  final bool userSpace = maskEl.getAttribute('maskUnits') == 'userSpaceOnUse';
  final double refX = userSpace ? 0.0 : (bbox?.$1 ?? 0.0);
  final double refY = userSpace ? 0.0 : (bbox?.$2 ?? 0.0);
  final double refW =
      userSpace ? ctx.viewportWidth : (bbox?.$3 ?? ctx.viewportWidth);
  final double refH =
      userSpace ? ctx.viewportHeight : (bbox?.$4 ?? ctx.viewportHeight);
  final double mx = refX +
      _parseGradientCoord(maskEl.getAttribute('x'), -0.1, refW, userSpace);
  final double my = refY +
      _parseGradientCoord(maskEl.getAttribute('y'), -0.1, refH, userSpace);
  final double mw =
      _parseGradientCoord(maskEl.getAttribute('width'), 1.2, refW, userSpace);
  final double mh =
      _parseGradientCoord(maskEl.getAttribute('height'), 1.2, refH, userSpace);
  if (mw <= 0.0 || mh <= 0.0) return <IrMask>[];

  final int clipGid = ctx.doc.geometries.length;
  ctx.doc.geometries.add(
    IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[mx, my, mw, mh, 0.0, 0.0],
    ),
  );
  return <IrMask>[IrMask(geometryId: clipGid, mode: MaskMode.intersect)];
}

extension _SvgFrontendMasksAndClips on SvgAnimationFrontend {
  /// Resolves `mask="url(#id)"` into a sibling matte-source group subtree
  /// (`MatteMode.luma` default per SVG spec, `MatteMode.alpha` when
  /// `mask-type="alpha"`), honoring `maskUnits` and `maskContentUnits`.
  (MatteMode, int) _resolveSvgMask(
    XmlElement el,
    _InheritedStyle style,
    int parentNodeId,
    Affine2D hostTransform,
    _SvgContext ctx, {
    IrGeometry? hostGeom,
  }) {
    final String? maskId = _extractUrlId(style.mask ?? el.getAttribute('mask'));
    if (maskId == null) return (MatteMode.none, -1);
    final XmlElement? maskEl = ctx.elementsById[maskId];
    if (maskEl == null || maskEl.name.local != 'mask') {
      return (MatteMode.none, -1);
    }

    final Map<String, String> maskCss = _parseStyleAttr(maskEl);
    final String maskType = (maskCss['mask-type'] ??
            maskEl.getAttribute('mask-type') ??
            'luminance')
        .trim()
        .toLowerCase();
    final MatteMode mode =
        maskType == 'alpha' ? MatteMode.alpha : MatteMode.luma;

    final (double, double, double, double)? bbox =
        hostGeom != null ? _geometryBoundingBox(hostGeom) : null;
    final List<IrMask> maskRegionClip = _buildSvgMaskRegionClip(
      maskEl,
      bbox,
      ctx,
    );

    final int sourceNodeId = ctx.comp.nodes.length;
    ctx.comp.nodes.add(
      IrNode(
        id: sourceNodeId,
        kind: NodeKind.group,
        parentId: parentNodeId,
        name: 'svg_mask_$maskId',
        isMatteSource: true,
        transform: hostTransform.isIdentity
            ? IrTransform()
            : IrTransform(affineMatrix: hostTransform.toList()),
        masks: maskRegionClip,
      ),
    );

    int contentParentId = sourceNodeId;
    final bool contentUnitsObb =
        maskEl.getAttribute('maskContentUnits') == 'objectBoundingBox';
    if (contentUnitsObb && bbox != null && bbox.$3 > 1e-6 && bbox.$4 > 1e-6) {
      final int obbNodeId = ctx.comp.nodes.length;
      final Affine2D obbTf = Affine2D(
        bbox.$3,
        0.0,
        0.0,
        bbox.$4,
        bbox.$1,
        bbox.$2,
      );
      ctx.comp.nodes.add(
        IrNode(
          id: obbNodeId,
          kind: NodeKind.group,
          parentId: sourceNodeId,
          transform: IrTransform(affineMatrix: obbTf.toList()),
        ),
      );
      contentParentId = obbNodeId;
    }

    final _InheritedStyle maskRootStyle =
        const _InheritedStyle(fill: 'black').merge(maskEl, ctx).forChildren();
    for (final XmlElement child in maskEl.childElements) {
      _visitElement(child, contentParentId, maskRootStyle, ctx);
    }
    return (mode, sourceNodeId);
  }

  void _collectClipUseChild(
    XmlElement child,
    Affine2D childTf,
    String? ruleStr,
    ({List<IrMask> masks, _InheritedStyle style, _SvgContext ctx}) state,
  ) {
    final String? href =
        child.getAttribute('href') ?? child.getAttribute('xlink:href');
    final String? refId =
        href != null && href.startsWith('#') ? href.substring(1) : null;
    if (refId == null || state.ctx.activeUseIds.contains('clip:$refId')) return;
    final XmlElement? target = state.ctx.elementsById[refId];
    if (target == null) return;
    final double ux = _parseCssLength(child.getAttribute('x')) ?? 0.0;
    final double uy = _parseCssLength(child.getAttribute('y')) ?? 0.0;
    final Affine2D useTf = childTf.multiply(Affine2D.translate(ux, uy));
    state.ctx.activeUseIds.add('clip:$refId');
    try {
      if (target.name.local == 'symbol' || target.name.local == 'g') {
        final Affine2D gTf = useTf.multiply(
          parseSvgTransform(target.getAttribute('transform')),
        );
        for (final XmlElement sub in target.childElements) {
          _collectClipPathChild(sub, gTf, ruleStr, state);
        }
      } else {
        _collectClipPathChild(target, useTf, ruleStr, state);
      }
    } finally {
      state.ctx.activeUseIds.remove('clip:$refId');
    }
  }

  void _collectClipPathChild(
    XmlElement child,
    Affine2D parentTf,
    String? inheritedRule,
    ({List<IrMask> masks, _InheritedStyle style, _SvgContext ctx}) state,
  ) {
    final String? ruleStr = _extractClipRule(child) ?? inheritedRule;
    final Affine2D childTf = parentTf.multiply(
      parseSvgTransform(child.getAttribute('transform')),
    );
    if (child.name.local == 'use') {
      _collectClipUseChild(child, childTf, ruleStr, state);
      return;
    }

    final PathFillRule fillRule =
        ruleStr == 'evenodd' ? PathFillRule.evenOdd : PathFillRule.nonZero;
    IrGeometry? g = _parseShapeGeometry(
      child,
      fillRule,
      style: state.style,
      ctx: state.ctx,
    );
    if (g == null) return;
    if (!childTf.isIdentity) {
      final IrGeometry baked = bakeParametricToPath(g);
      final List<double> coords = List<double>.of(baked.coordinates);
      childTf.applyToCoordinates(coords);
      g = IrGeometry(
        kind: GeometryKind.staticPath,
        fillRule: baked.fillRule,
        verbs: List<int>.of(baked.verbs),
        coordinates: coords,
      );
    }
    final int gid = state.ctx.doc.geometries.length;
    state.ctx.doc.geometries.add(g);
    // Per SVG spec, multiple shape children inside a single `<clipPath>`
    // combine via UNION (`MaskMode.add`), not intersection!
    state.masks.add(
      IrMask(
        geometryId: gid,
        mode: state.masks.isEmpty ? MaskMode.intersect : MaskMode.add,
      ),
    );
  }

  List<IrMask> _resolveClipMasks(
    XmlElement el,
    _InheritedStyle style,
    _SvgContext ctx, {
    IrGeometry? hostGeom,
  }) {
    final String? clipId = _extractUrlId(
      style.clipPath ?? el.getAttribute('clip-path'),
    );
    if (clipId == null) return <IrMask>[];
    final XmlElement? clipEl = ctx.elementsById[clipId];
    if (clipEl == null) return <IrMask>[];

    final bool obb =
        clipEl.getAttribute('clipPathUnits') == 'objectBoundingBox';
    Affine2D baseTf = Affine2D.identity;
    if (obb && hostGeom != null) {
      final (double, double, double, double)? bbox = _geometryBoundingBox(
        hostGeom,
      );
      if (bbox != null && (bbox.$3 > 1e-6 || bbox.$4 > 1e-6)) {
        baseTf = Affine2D(bbox.$3, 0.0, 0.0, bbox.$4, bbox.$1, bbox.$2);
      }
    }
    baseTf =
        baseTf.multiply(parseSvgTransform(clipEl.getAttribute('transform')));

    final String? parentClipRule = _extractClipRule(clipEl);
    final List<IrMask> masks = <IrMask>[];
    final state = (masks: masks, style: style, ctx: ctx);
    for (final XmlElement child in clipEl.childElements) {
      _collectClipPathChild(child, baseTf, parentClipRule, state);
    }
    return masks;
  }
}
