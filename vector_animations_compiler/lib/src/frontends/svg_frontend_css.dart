// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'svg_frontend.dart';

const css_parser.PreprocessorOptions _cssOptions =
    css_parser.PreprocessorOptions(
  useColors: false,
  checked: false,
  warningsAsErrors: false,
  throwOnErrors: false,
  polyfill: false,
  inputFile: 'memory',
);

/// Parses all `<style>` elements in the SVG into CSS selector rules and
/// `@keyframes` animation definitions (`H-SVG-4`) using `package:csslib`.
void _parseStylesheets(XmlElement el, _SvgContext ctx) {
  if (el.name.local == 'style') {
    _parseCssText(el.innerText, ctx);
    return;
  }
  for (final XmlElement child in el.childElements) {
    _parseStylesheets(child, ctx);
  }
}

void _parseCssText(String rawCss, _SvgContext ctx) {
  if (rawCss.trim().isEmpty) return;
  try {
    final List<css_parser.Message> errors = <css_parser.Message>[];
    final css.StyleSheet sheet = css_parser.parse(
      rawCss,
      errors: errors,
      options: _cssOptions,
    );
    _SvgCssAstCollector(ctx).visitStyleSheet(sheet);
  } on Object {
    // Guard against unhandled csslib 1.0.2 parser errors on malformed CSS.
  }
  // Extract inline `@font-face` blocks directly as well in case csslib
  // drops or splits long `data:font/...;base64,...` URIs inside `url(...)`.
  _extractInlineFontFacesFromRawCss(rawCss, ctx);
}

void _extractInlineFontFacesFromRawCss(String rawCss, _SvgContext ctx) {
  final RegExp blockRe = RegExp(
    r'@font-face\s*\{([^}]*)\}',
    caseSensitive: false,
    dotAll: true,
  );
  for (final RegExpMatch m in blockRe.allMatches(rawCss)) {
    final String body = m.group(1)!;
    final RegExpMatch? famM = RegExp(
      r'''font-family\s*:\s*([^;]+)''',
      caseSensitive: false,
    ).firstMatch(body);
    final RegExpMatch? srcM = RegExp(
      r'''src\s*:\s*([\s\S]+?)(?:;|$)''',
      caseSensitive: false,
    ).firstMatch(body);
    if (famM != null && srcM != null) {
      _registerInlineFontFace(famM.group(1)!, srcM.group(1)!, ctx);
    }
  }
}

void _registerInlineFontFace(
  String rawFamily,
  String rawSrc,
  _SvgContext ctx,
) {
  final String family =
      rawFamily.trim().replaceAll(RegExp('''^['"]|['"]\$'''), '').trim();
  if (family.isEmpty) return;
  if (ctx.doc.fonts.any((IrFontAsset f) => f.name == family)) return;
  final RegExpMatch? dataM = RegExp(
    r'''url\(\s*['"]?data:(?:font/[a-z0-9.+-]+|application/(?:x-font-[a-z0-9.+-]+|font-[a-z0-9.+-]+|octet-stream))(?:;[^,)]*)?;base64,([^)'"\s]+)['"]?\s*\)''',
    caseSensitive: false,
  ).firstMatch(rawSrc);
  if (dataM == null) return;
  try {
    final Uint8List bytes = base64Decode(
      dataM.group(1)!.replaceAll(RegExp(r'\s+'), ''),
    );
    if (bytes.isEmpty) return;
    ctx.doc.fonts.add(IrFontAsset(name: family, bytes: bytes));
  } catch (_) {
    // Ignore malformed base64 font data.
  }
}

String _printCssNode(css.TreeNode node) {
  try {
    final _IdentPreservingCssPrinter printer = _IdentPreservingCssPrinter();
    node.visit(printer);
    return printer.toString();
  } on Object {
    // Guard against csslib 1.0.2 CssPrinter null-derefs on malformed ASTs.
    return '';
  }
}

List<_CssDecl> _extractCssDecls(css.DeclarationGroup group) {
  final List<_CssDecl> out = <_CssDecl>[];
  for (final css.Declaration item
      in group.declarations.whereType<css.Declaration>()) {
    final String rawProp = item.property.trim();
    // CSS custom properties (`--*`) are case-sensitive per CSS Variables L1.
    final String def = item is css.VarDefinition ? item.definedName.trim() : '';
    final String key = switch ((
      def.isNotEmpty,
      def.startsWith('--'),
      rawProp.startsWith('--'),
    )) {
      (true, true, _) => def,
      (true, false, _) => '--$def',
      (false, _, true) => rawProp,
      (false, _, false) => rawProp.toLowerCase(),
    };
    final css.Expression? expr = item.expression;
    if (key.isEmpty || expr == null) continue;
    final String val = _printCssNode(expr).trim();
    if (val.isEmpty) continue;
    out.add(_CssDecl(key, val, important: item.important));
  }
  return out;
}

/// Resolves CSS `var(--name[, fallback])` references against [customProps].
String _resolveCssVars(String raw, Map<String, String> customProps) {
  if (!raw.contains('var(')) return raw;
  String cur = raw;
  for (int depth = 0; depth < 8 && cur.contains('var('); depth++) {
    final String next = _replaceOneVarPass(cur, customProps);
    if (next == cur) break;
    cur = next;
  }
  return cur;
}

int _findMatchingCloseParen(String input, int openIndex) {
  int depth = 0;
  for (int j = openIndex; j < input.length; j++) {
    final int c = input.codeUnitAt(j);
    if (c == 0x28) {
      depth++;
    } else if (c == 0x29) {
      depth--;
      if (depth == 0) return j;
    }
  }
  return -1;
}

String _replaceOneVarPass(String input, Map<String, String> customProps) {
  final StringBuffer out = StringBuffer();
  int i = 0;
  while (i < input.length) {
    final int idx = input.indexOf('var(', i);
    if (idx < 0) {
      out.write(input.substring(i));
      break;
    }
    out.write(input.substring(i, idx));
    final int close = _findMatchingCloseParen(input, idx + 3);
    if (close < 0) {
      out.write(input.substring(idx));
      break;
    }
    final String inside = input.substring(idx + 4, close).trim();
    final int comma = _findTopLevelComma(inside);
    // Preserve case: CSS custom property names are case-sensitive.
    final String varName =
        (comma >= 0 ? inside.substring(0, comma) : inside).trim();
    final String? fallback =
        comma >= 0 ? inside.substring(comma + 1).trim() : null;
    final String? resolved = customProps[varName] ??
        (varName.startsWith('--') ? null : customProps['--$varName']);
    out.write(resolved ?? fallback ?? input.substring(idx, close + 1));
    i = close + 1;
  }
  return out.toString();
}

int _findTopLevelComma(String s) {
  int depth = 0;
  for (int i = 0; i < s.length; i++) {
    final int c = s.codeUnitAt(i);
    if (c == 0x28) {
      depth++;
    } else if (c == 0x29) {
      depth = math.max(0, depth - 1);
    } else if (c == 0x2C && depth == 0) {
      return i;
    }
  }
  return -1;
}

/// Parses SMIL clock values: full (`hh:mm:ss(.fff)`), partial
/// (`mm:ss(.fff)`), and timecount (`h`, `min`, `s`, `ms`, or bare seconds).
double? _parseTimeSeconds(String? raw) {
  if (raw == null) return null;
  final String s = raw.trim().toLowerCase();
  if (s.isEmpty) return null;
  if (s.contains(':')) return _parseClockValueSeconds(s);

  for (final (String suffix, double factor) in const <(String, double)>[
    ('ms', 0.001),
    ('min', 60.0),
    ('h', 3600.0),
    ('s', 1.0),
  ]) {
    if (s.endsWith(suffix)) {
      final double? v =
          double.tryParse(s.substring(0, s.length - suffix.length));
      return v == null ? null : v * factor;
    }
  }
  return double.tryParse(s);
}

double? _parseClockValueSeconds(String s) {
  double sign = 1.0;
  String body = s;
  if (body.startsWith('-')) {
    sign = -1.0;
    body = body.substring(1).trim();
  } else if (body.startsWith('+')) {
    body = body.substring(1).trim();
  }
  final List<String> parts = body.split(':');
  if (parts.length != 2 && parts.length != 3) return null;
  double total = 0.0;
  for (final String p in parts) {
    final double? v = double.tryParse(p);
    if (v == null) return null;
    total = total * 60.0 + v;
  }
  return sign * total;
}

CodecTileMode _parseSpreadMethod(String? raw) => switch (raw) {
      'reflect' => CodecTileMode.mirror,
      'repeat' => CodecTileMode.repeated,
      _ => CodecTileMode.clamp,
    };

String? _extractUrlId(String? raw) {
  if (raw == null) return null;
  final RegExpMatch? m =
      RegExp('''url\\(\\s*['"]?#([^)'"\\s]+)['"]?\\s*\\)''').firstMatch(raw);
  return m?.group(1);
}

double _parseAngleRad(String raw, double numVal) {
  final String low = raw.toLowerCase();
  if (low.contains('grad')) return numVal * math.pi / 200.0;
  if (low.contains('rad')) return numVal;
  if (low.contains('turn')) return numVal * 2.0 * math.pi;
  return numVal * math.pi / 180.0;
}

/// Parses a CSS/SVG length value into logical pixels at 96 DPI, supporting
/// `px`, `pt`, `pc`, `in`, `cm`, `mm`, `q`, `em`, `rem`, and `%`.
double? _parseCssLength(
  String? raw, {
  double fontSize = 16.0,
  double rootFontSize = 16.0,
  double? percentBase,
}) {
  if (raw == null) return null;
  final String s = raw.trim();
  if (s.isEmpty) return null;
  final RegExpMatch? m = RegExp(
    r'^([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)\s*(px|pt|pc|in|cm|mm|q|rem|em|%)?$',
    caseSensitive: false,
  ).firstMatch(s);
  if (m == null) return null;
  final double? v = double.tryParse(m.group(1)!);
  if (v == null) return null;
  final String unit = (m.group(2) ?? '').toLowerCase();
  return switch (unit) {
    '' || 'px' => v,
    'pt' => v * 96.0 / 72.0,
    'pc' => v * 16.0,
    'in' => v * 96.0,
    'cm' => v * 96.0 / 2.54,
    'mm' => v * 96.0 / 25.4,
    'q' => v * 96.0 / 101.6,
    'em' => v * fontSize,
    'rem' => v * rootFontSize,
    '%' => percentBase != null ? (v / 100.0) * percentBase : v,
    _ => v,
  };
}

double? _parseLength(String? raw) => _parseCssLength(raw);

/// Parses a CSS/SVG opacity value (`0..1` or `0%..100%`), clamped to `[0, 1]`.
double _parseOpacityValue(String? raw, double fallback) {
  if (raw == null) return fallback;
  final String s = raw.trim();
  if (s.isEmpty) return fallback;
  if (s.endsWith('%')) {
    final double? v = double.tryParse(s.substring(0, s.length - 1).trim());
    return v != null ? (v / 100.0).clamp(0.0, 1.0) : fallback;
  }
  final double? v = double.tryParse(s);
  return v != null ? v.clamp(0.0, 1.0) : fallback;
}

/// Resolves a CSS color string, substituting [currentColor] for `currentColor`.
int? _resolveCssColorValue(String? raw, int currentColor) {
  if (raw == null) return null;
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.toLowerCase() == 'currentcolor') return currentColor;
  return parseCssColor(trimmed);
}

/// Parses CSS `mix-blend-mode` into [CodecBlendMode].
CodecBlendMode _parseBlendMode(String? raw) {
  if (raw == null) return CodecBlendMode.srcOver;
  return switch (raw.trim().toLowerCase()) {
    'multiply' => CodecBlendMode.multiply,
    'screen' => CodecBlendMode.screen,
    'overlay' => CodecBlendMode.overlay,
    'darken' => CodecBlendMode.darken,
    'lighten' => CodecBlendMode.lighten,
    'color-dodge' => CodecBlendMode.colorDodge,
    'color-burn' => CodecBlendMode.colorBurn,
    'hard-light' => CodecBlendMode.hardLight,
    'soft-light' => CodecBlendMode.softLight,
    'difference' => CodecBlendMode.difference,
    'exclusion' => CodecBlendMode.exclusion,
    'hue' => CodecBlendMode.hue,
    'saturation' => CodecBlendMode.saturation,
    'color' => CodecBlendMode.color,
    'luminosity' => CodecBlendMode.luminosity,
    'plus-lighter' => CodecBlendMode.plus,
    _ => CodecBlendMode.srcOver,
  };
}

/// Parses a static `stroke-dasharray` list supporting CSS length units, `%`
/// (relative to [viewportDiag]), and SVG spec odd-length doubling.
List<double>? _parseStaticDashArray(
  String raw, {
  required double fontSize,
  required double rootFontSize,
  required double viewportDiag,
}) {
  final List<String> tokens = raw
      .trim()
      .split(RegExp(r'[\s,]+'))
      .where((String t) => t.isNotEmpty)
      .toList();
  final List<double> out = <double>[];
  for (final String tok in tokens) {
    final double? v = _parseCssLength(
      tok,
      fontSize: fontSize,
      rootFontSize: rootFontSize,
      percentBase: viewportDiag,
    );
    if (v != null && v >= 0.0) {
      out.add(v);
    }
  }
  if (out.isEmpty) return null;
  return out.length.isOdd ? <double>[...out, ...out] : out;
}

List<_CssDecl> _collectOrderedCssDecls(XmlElement el, List<_CssRule> cssRules) {
  final List<_CssDecl> inlineDecls = _parseStyleAttrDecls(el);
  final List<_CssRule> matched = <_CssRule>[
    for (final _CssRule rule in cssRules)
      if (rule.selector.matches(el)) rule,
  ];
  if (matched.length > 1) {
    matched.sort((_CssRule a, _CssRule b) {
      final int sp = a.selector.specificity.compareTo(b.selector.specificity);
      return sp != 0 ? sp : a.order.compareTo(b.order);
    });
  }
  final List<_CssDecl> allDecls = <_CssDecl>[
    for (final _CssRule r in matched) ...r.declarations,
    ...inlineDecls,
  ];
  return <_CssDecl>[
    for (final _CssDecl d in allDecls)
      if (!d.important) d,
    for (final _CssDecl d in allDecls)
      if (d.important) d,
  ];
}

/// Resolves W3C CSS Cascade for [el] in exact priority order:
/// 1. normal stylesheet declarations (sorted by specificity, source order)
/// 2. normal inline `style="..."` declarations
/// 3. `!important` stylesheet declarations
/// 4. `!important` inline `style="..."` declarations
({Map<String, String> cascaded, Map<String, String> mergedVars})
    _resolveElementCascade(
  XmlElement el,
  Map<String, String> inheritedVars,
  _SvgContext ctx,
) {
  final List<_CssDecl> ordered = _collectOrderedCssDecls(el, ctx.cssRules);

  // Phase 1: Collect custom properties (`--*`) first so `var(...)` resolves
  // before shorthand expansion.
  final Map<String, String> mergedVars = <String, String>{...inheritedVars};
  for (final _CssDecl d in ordered) {
    if (d.name.startsWith('--')) mergedVars[d.name] = d.value;
  }
  if (mergedVars.isNotEmpty) {
    mergedVars.updateAll(
      (String _, String v) =>
          v.contains('var(') ? _resolveCssVars(v, mergedVars) : v,
    );
  }

  // Phase 2: Resolve `var(...)` in regular declarations before shorthands.
  final Map<String, String> cascaded = <String, String>{};
  for (final _CssDecl d in ordered) {
    if (d.name.startsWith('--')) continue;
    final String val = d.value.contains('var(')
        ? _resolveCssVars(d.value, mergedVars)
        : d.value;
    _applyCssDeclaration(cascaded, d.name, val);
  }
  return (cascaded: cascaded, mergedVars: mergedVars);
}

/// Computes cascaded stylesheet + inline CSS declarations for [el] with
/// custom-property `var(...)` resolution BEFORE shorthand expansion.
Map<String, String> _computeElementCascadedCss(
  XmlElement el,
  Map<String, String> inheritedVars,
  _SvgContext ctx,
) =>
    _resolveElementCascade(el, inheritedVars, ctx).cascaded;

double _parseGradientCoord(
  String? raw,
  double defaultFraction,
  double dimension,
  bool userSpace,
) {
  if (raw == null) return defaultFraction * dimension;
  final String s = raw.trim();
  if (s.endsWith('%')) {
    final double? v = double.tryParse(s.substring(0, s.length - 1));
    return v != null ? (v / 100.0) * dimension : defaultFraction * dimension;
  }
  final double? v = userSpace ? _parseCssLength(s) : double.tryParse(s);
  if (v == null) return defaultFraction * dimension;
  return userSpace ? v : v * dimension;
}

double _parsePercentOrNumber(String? raw, double fallback) {
  if (raw == null) return fallback;
  final String s = raw.trim();
  if (s.endsWith('%')) {
    final double? v = double.tryParse(s.substring(0, s.length - 1));
    return v != null ? v / 100.0 : fallback;
  }
  return double.tryParse(s) ?? fallback;
}

List<double> _parseNumberList(String raw) {
  final RegExp re = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');
  return re
      .allMatches(raw)
      .map((RegExpMatch m) => double.parse(m.group(0)!))
      .toList();
}

List<_CssDecl> _parseStyleAttrDecls(XmlElement el) {
  final String? style = el.getAttribute('style');
  if (style == null || style.trim().isEmpty) return const <_CssDecl>[];
  try {
    final List<css_parser.Message> errors = <css_parser.Message>[];
    final css.StyleSheet sheet = css_parser.parse(
      '* { $style }',
      errors: errors,
      options: _cssOptions,
    );
    for (final css.TreeNode node in sheet.topLevels) {
      if (node is css.RuleSet) {
        return _extractCssDecls(node.declarationGroup);
      }
    }
  } on Object {
    // Guard against unhandled csslib 1.0.2 parser errors on malformed inline styles.
  }
  return const <_CssDecl>[];
}

Map<String, String> _parseStyleAttr(XmlElement el) {
  final List<_CssDecl> decls = _parseStyleAttrDecls(el);
  if (decls.isEmpty) return const <String, String>{};
  final Map<String, String> map = <String, String>{};
  for (final _CssDecl d in decls) {
    map[d.name] = d.value;
  }
  return map;
}

/// `package:csslib` AST visitor that extracts the SVG path string argument
/// from a CSS `path([<fill-rule>,] <string>)` function value.
final class _CssPathFunctionVisitor extends css.Visitor {
  String? pathData;
  bool _inPathFunc = false;
  final List<css.Expression> _args = <css.Expression>[];

  @override
  void visitFunctionTerm(css.FunctionTerm node) {
    if (pathData != null) return;
    if (node.text.trim().toLowerCase() != 'path') return;
    _inPathFunc = true;
    _args.clear();
    super.visitFunctionTerm(node);
    _inPathFunc = false;

    int idx = 0;
    if (_args.length >= 2 &&
        _args[0] is css.LiteralTerm &&
        _args[1] is css.OperatorComma) {
      final String rule =
          (_args[0] as css.LiteralTerm).text.trim().toLowerCase();
      if (rule != 'nonzero' && rule != 'evenodd') return;
      idx = 2;
    }
    if (_args.length != idx + 1) return;
    final css.Expression arg = _args[idx];
    if (arg is! css.LiteralTerm) return;
    final String text = arg.text.trim();
    if (text.length < 2) return;
    final String quote = text[0];
    if ((quote != "'" && quote != '"') || text[text.length - 1] != quote) {
      return;
    }
    final String inner = text
        .substring(1, text.length - 1)
        .replaceAll(r"\'", "'")
        .replaceAll(r'\"', '"')
        .replaceAll(r'\\', r'\')
        .trim();
    if (inner.isNotEmpty) {
      pathData = inner;
    }
  }

  @override
  void visitExpressions(css.Expressions node) {
    if (_inPathFunc) {
      _args.addAll(node.expressions);
      return;
    }
    super.visitExpressions(node);
  }
}

/// Custom `csslib` printer that preserves color-named identifiers (e.g.,
/// `gold`, `red`, `cyan` in `animation: gold 1s;`) instead of printing the
/// synthesized `#rrggbb` hex that `csslib`'s parser creates for named colors.
final class _IdentPreservingCssPrinter extends css.CssPrinter {
  @override
  void visitHexColorTerm(css.HexColorTerm node) {
    final String? raw = node.span?.text.trim();
    if (raw != null &&
        raw.isNotEmpty &&
        !raw.startsWith('#') &&
        RegExp(r'^[A-Za-z_][\w-]*$').hasMatch(raw)) {
      emit(raw);
      return;
    }
    super.visitHexColorTerm(node);
  }
}

/// `package:csslib` AST visitor that collects stylesheet [css.RuleSet]s,
/// `@font-face` rules, `@media screen`/`all` rules, and `@keyframes` directives
/// into [_SvgContext].
final class _SvgCssAstCollector extends css.Visitor {
  _SvgCssAstCollector(this.ctx);

  final _SvgContext ctx;
  List<_CssKeyframeStop>? _activeKeyframeStops;
  bool _inKeyframeBlock = false;
  bool _collectingBlockSelectors = false;
  bool _inFontFace = false;
  final List<double> _currentBlockOffsets = <double>[];
  final Map<String, String> _currentBlockDecls = <String, String>{};
  final Map<String, String> _currentFontFaceDecls = <String, String>{};

  @override
  void visitMediaDirective(css.MediaDirective node) {
    // Apply `@media screen`, `@media all`, `@media only screen`, and
    // `@media not print` blocks while skipping `@media print` and conditional
    // media-feature queries (such as `prefers-reduced-motion`).
    bool matches = node.mediaQueries.isEmpty;
    for (final css.MediaQuery q in node.mediaQueries) {
      if (q.expressions.isNotEmpty) continue;
      final String type =
          q.hasMediaType ? q.mediaType.trim().toLowerCase() : 'all';
      final bool isNot = q.hasUnary && q.unary.toLowerCase() == 'not';
      final bool baseMatch = type == 'all' || type == 'screen';
      if (isNot ? !baseMatch : baseMatch) {
        matches = true;
        break;
      }
    }
    if (!matches) return;
    for (final css.TreeNode rule in node.rules) {
      rule.visit(this);
    }
  }

  @override
  void visitSupportsDirective(css.SupportsDirective node) {}

  @override
  void visitFontFaceDirective(css.FontFaceDirective node) {
    _inFontFace = true;
    _currentFontFaceDecls.clear();
    super.visitFontFaceDirective(node);
    _inFontFace = false;
    final String? rawFamily = _currentFontFaceDecls['font-family'];
    final String? rawSrc = _currentFontFaceDecls['src'];
    if (rawFamily != null && rawSrc != null) {
      _registerInlineFontFace(rawFamily, rawSrc, ctx);
    }
  }

  @override
  void visitKeyFrameDirective(css.KeyFrameDirective node) {
    final String name = (node.name?.name ?? '').trim();
    if (name.isEmpty) return;
    final List<_CssKeyframeStop> rawStops = <_CssKeyframeStop>[];
    _activeKeyframeStops = rawStops;
    super.visitKeyFrameDirective(node);
    _activeKeyframeStops = null;
    if (rawStops.isNotEmpty) {
      // Merge duplicate keyframe offsets in source order so properties from
      // earlier blocks at the same offset are preserved rather than overwritten.
      final List<_CssKeyframeStop> merged = <_CssKeyframeStop>[];
      for (final _CssKeyframeStop s in rawStops) {
        final int idx = merged.indexWhere(
          (_CssKeyframeStop m) => (m.offset - s.offset).abs() < 1e-6,
        );
        if (idx >= 0) {
          merged[idx].declarations.addAll(s.declarations);
        } else {
          merged.add(
            _CssKeyframeStop(s.offset, Map<String, String>.of(s.declarations)),
          );
        }
      }
      merged.sort(
        (_CssKeyframeStop a, _CssKeyframeStop b) =>
            a.offset.compareTo(b.offset),
      );
      ctx.cssKeyframes[name] = merged;
    }
  }

  @override
  void visitKeyFrameBlock(css.KeyFrameBlock node) {
    if (_activeKeyframeStops == null) return;
    _inKeyframeBlock = true;
    _collectingBlockSelectors = true;
    _currentBlockOffsets.clear();
    _currentBlockDecls.clear();
    super.visitKeyFrameBlock(node);
    _inKeyframeBlock = false;
    _collectingBlockSelectors = false;
    if (_currentBlockDecls.isNotEmpty) {
      for (final double off in _currentBlockOffsets) {
        _activeKeyframeStops!.add(
          _CssKeyframeStop(off, Map<String, String>.of(_currentBlockDecls)),
        );
      }
    }
  }

  @override
  void visitExpressions(css.Expressions node) {
    if (!_inKeyframeBlock || !_collectingBlockSelectors) {
      super.visitExpressions(node);
      return;
    }
    for (final css.Expression expr in node.expressions) {
      final double? offset = switch (expr) {
        css.PercentageTerm(value: final num v) =>
          (v.toDouble() / 100.0).clamp(0.0, 1.0),
        css.PercentageTerm(:final String text) => switch (double.tryParse(
            text,
          )) {
            final double pct => (pct / 100.0).clamp(0.0, 1.0),
            null => null,
          },
        css.LiteralTerm(:final String text) => switch (
              text.trim().toLowerCase()) {
            'from' => 0.0,
            'to' => 1.0,
            _ => null,
          },
        _ => null,
      };
      if (offset != null) _currentBlockOffsets.add(offset);
    }
  }

  @override
  void visitDeclarationGroup(css.DeclarationGroup node) {
    if (_inFontFace) {
      for (final _CssDecl d in _extractCssDecls(node)) {
        _currentFontFaceDecls[d.name] = d.value;
      }
      return;
    }
    if (_inKeyframeBlock) {
      _collectingBlockSelectors = false;
      for (final _CssDecl d in _extractCssDecls(node)) {
        _currentBlockDecls[d.name] = d.value;
      }
      return;
    }
    super.visitDeclarationGroup(node);
  }

  @override
  void visitRuleSet(css.RuleSet node) {
    final css.SelectorGroup? group = node.selectorGroup;
    if (group == null) return;
    final List<_CssDecl> decls = _extractCssDecls(node.declarationGroup);
    if (decls.isEmpty) return;
    for (final css.Selector sel in group.selectors) {
      final _CssSelector? compiled = _CssSelector.fromAst(sel);
      if (compiled != null) {
        ctx.cssRules.add(
          _CssRule(
            selector: compiled,
            declarations: decls,
            order: ctx.cssRules.length,
          ),
        );
      }
    }
  }
}

final class _CssSelector {
  const _CssSelector({
    required this.compounds,
    required this.combinators,
    required this.specificity,
  });

  final List<List<css.SimpleSelector>> compounds;
  // combinators[i] links compounds[i] to compounds[i + 1].
  final List<_CssCombinator> combinators;
  final int specificity;

  static _CssSelector? fromAst(css.Selector selector) {
    final List<css.SimpleSelectorSequence> seqs =
        selector.simpleSelectorSequences;
    if (seqs.isEmpty) return null;

    final List<List<css.SimpleSelector>> compounds =
        <List<css.SimpleSelector>>[];
    final List<_CssCombinator> combinators = <_CssCombinator>[];
    List<css.SimpleSelector> current = <css.SimpleSelector>[];
    int totalSpec = 0;

    for (int i = 0; i < seqs.length; i++) {
      final css.SimpleSelectorSequence seq = seqs[i];
      if (i > 0 && !seq.isCombinatorNone) {
        if (current.isEmpty) return null;
        compounds.add(current);
        current = <css.SimpleSelector>[];
        combinators.add(switch ((
          seq.isCombinatorGreater,
          seq.isCombinatorPlus,
          seq.isCombinatorTilde,
        )) {
          (true, _, _) => _CssCombinator.child,
          (_, true, _) => _CssCombinator.adjacentSibling,
          (_, _, true) => _CssCombinator.generalSibling,
          _ => _CssCombinator.descendant,
        });
      }
      current.add(seq.simpleSelector);
      totalSpec += _simpleSpecificity(seq.simpleSelector);
    }
    if (current.isEmpty) return null;
    compounds.add(current);
    if (combinators.length != compounds.length - 1) return null;

    return _CssSelector(
      compounds: compounds,
      combinators: combinators,
      specificity: totalSpec,
    );
  }

  static int _simpleSpecificity(css.SimpleSelector s) => switch (s) {
        css.IdSelector() => 10000,
        css.ClassSelector() ||
        css.AttributeSelector() ||
        css.PseudoClassSelector() =>
          100,
        css.NegationSelector(:final css.SimpleSelector? negationArg) =>
          negationArg != null ? _simpleSpecificity(negationArg) : 0,
        css.NamespaceSelector(
          :final css.SimpleSelector? nameAsSimpleSelector
        ) =>
          nameAsSimpleSelector != null
              ? _simpleSpecificity(nameAsSimpleSelector)
              : 0,
        css.ElementSelector(:final bool isWildcard) => isWildcard ? 0 : 1,
        _ => 0,
      };

  static bool _matchesNthExpr(int index1Based, String exprRaw) {
    final String expr = exprRaw.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    if (expr == 'odd') return index1Based.isOdd;
    if (expr == 'even') return index1Based.isEven;
    final int? exact = int.tryParse(expr);
    if (exact != null) return index1Based == exact;
    final RegExpMatch? m = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(expr);
    if (m == null) return false;
    final String aStr = m.group(1)!;
    final int a = switch (aStr) {
      '' || '+' => 1,
      '-' => -1,
      _ => int.parse(aStr),
    };
    final int b = m.group(2) != null ? int.parse(m.group(2)!) : 0;
    if (a == 0) return index1Based == b;
    final int diff = index1Based - b;
    if (a > 0) return diff >= 0 && diff % a == 0;
    return diff <= 0 && (-diff) % (-a) == 0;
  }

  static bool _matchesAttribute(css.AttributeSelector sel, XmlElement el) {
    final String? attrVal = el.getAttribute(sel.name);
    if (attrVal == null) return false;
    final int op = sel.operatorKind;
    if (op == css_parser.TokenKind.NO_MATCH) return true;
    final Object? rawVal = sel.value;
    if (rawVal == null) return false;
    final String target =
        rawVal is css.Identifier ? rawVal.name : rawVal.toString();
    return switch (op) {
      css_parser.TokenKind.EQUALS => attrVal == target,
      css_parser.TokenKind.INCLUDES =>
        attrVal.trim().split(RegExp(r'\s+')).contains(target),
      css_parser.TokenKind.DASH_MATCH =>
        attrVal == target || attrVal.startsWith('$target-'),
      css_parser.TokenKind.PREFIX_MATCH =>
        target.isNotEmpty && attrVal.startsWith(target),
      css_parser.TokenKind.SUFFIX_MATCH =>
        target.isNotEmpty && attrVal.endsWith(target),
      css_parser.TokenKind.SUBSTRING_MATCH =>
        target.isNotEmpty && attrVal.contains(target),
      _ => false,
    };
  }

  static bool _matchesPseudoClassFunction(
    css.PseudoClassFunctionSelector s,
    XmlElement el,
  ) {
    final List<XmlElement>? siblings = el.parentElement?.childElements.toList();
    if (siblings == null) return false;
    final String name = s.name.toLowerCase();
    final (bool ofType, bool fromEnd)? spec = switch (name) {
      'nth-child' => (false, false),
      'nth-last-child' => (false, true),
      'nth-of-type' => (true, false),
      'nth-last-of-type' => (true, true),
      _ => null,
    };
    if (spec == null) return false;
    final List<XmlElement> pool = spec.$1
        ? siblings
            .where((XmlElement sib) => sib.name.local == el.name.local)
            .toList()
        : siblings;
    final int idx0 = pool.indexOf(el);
    if (idx0 < 0) return false;
    final int index1Based = spec.$2 ? pool.length - idx0 : idx0 + 1;
    return _matchesNthExpr(index1Based, _printCssNode(s.argument));
  }

  static bool _matchesPseudoClass(css.PseudoClassSelector s, XmlElement el) {
    final String name = s.name.toLowerCase();
    if (name == 'root') return el.parentElement == null;
    if (name == 'empty') return _isElementEmpty(el);
    final List<XmlElement>? siblings = el.parentElement?.childElements.toList();
    if (siblings == null) return false;
    return switch (name) {
      'first-child' => siblings.indexOf(el) == 0,
      'last-child' => siblings.indexOf(el) == siblings.length - 1,
      'only-child' => siblings.length == 1 && siblings.indexOf(el) == 0,
      'first-of-type' || 'last-of-type' || 'only-of-type' => _matchesOfType(
          name,
          siblings,
          el,
        ),
      // Unsupported dynamic pseudo-class (e.g. :hover) does not match static.
      _ => false,
    };
  }

  static bool _isElementEmpty(XmlElement el) {
    for (final XmlNode child in el.nodes) {
      if (child is XmlElement) return false;
      if (child is XmlText && child.value.isNotEmpty) return false;
      if (child is XmlCDATA && child.value.isNotEmpty) return false;
    }
    return true;
  }

  static bool _matchesOfType(
    String name,
    List<XmlElement> siblings,
    XmlElement el,
  ) {
    final List<XmlElement> sameTag = siblings
        .where((XmlElement sib) => sib.name.local == el.name.local)
        .toList();
    if (sameTag.isEmpty) return false;
    return switch (name) {
      'first-of-type' => identical(sameTag.first, el),
      'last-of-type' => identical(sameTag.last, el),
      _ => sameTag.length == 1 && identical(sameTag.first, el),
    };
  }

  static bool _matchesSimple(css.SimpleSelector s, XmlElement el) =>
      switch (s) {
        css.ElementSelector(:final bool isWildcard, :final String name) =>
          isWildcard || el.name.local.toLowerCase() == name.toLowerCase(),
        css.NamespaceSelector(
          :final css.SimpleSelector? nameAsSimpleSelector
        ) =>
          nameAsSimpleSelector != null &&
              _matchesSimple(nameAsSimpleSelector, el),
        css.IdSelector(:final String name) => el.getAttribute('id') == name,
        css.ClassSelector(:final String name) =>
          (el.getAttribute('class') ?? '')
              .trim()
              .split(RegExp(r'\s+'))
              .contains(name),
        css.AttributeSelector() => _matchesAttribute(s, el),
        css.NegationSelector(:final css.SimpleSelector? negationArg) =>
          negationArg != null && !_matchesSimple(negationArg, el),
        css.PseudoClassFunctionSelector() => _matchesPseudoClassFunction(s, el),
        css.PseudoClassSelector() => _matchesPseudoClass(s, el),
        _ => false,
      };

  static bool _matchesCompound(
    List<css.SimpleSelector> compound,
    XmlElement el,
  ) {
    for (final css.SimpleSelector s in compound) {
      if (!_matchesSimple(s, el)) return false;
    }
    return true;
  }

  bool _matchAt(XmlElement el, int idx) {
    if (!_matchesCompound(compounds[idx], el)) return false;
    if (idx == 0) return true;
    final _CssCombinator comb = combinators[idx - 1];
    switch (comb) {
      case _CssCombinator.child:
        final XmlElement? p = el.parentElement;
        return p != null && _matchAt(p, idx - 1);
      case _CssCombinator.descendant:
        XmlElement? p = el.parentElement;
        while (p != null) {
          if (_matchAt(p, idx - 1)) return true;
          p = p.parentElement;
        }
        return false;
      case _CssCombinator.adjacentSibling:
        final XmlElement? prev = _prevElementSibling(el);
        return prev != null && _matchAt(prev, idx - 1);
      case _CssCombinator.generalSibling:
        XmlElement? prev = _prevElementSibling(el);
        while (prev != null) {
          if (_matchAt(prev, idx - 1)) return true;
          prev = _prevElementSibling(prev);
        }
        return false;
    }
  }

  static XmlElement? _prevElementSibling(XmlElement el) {
    final XmlElement? parent = el.parentElement;
    if (parent == null) return null;
    XmlElement? prev;
    for (final XmlElement sib in parent.childElements) {
      if (identical(sib, el)) return prev;
      prev = sib;
    }
    return null;
  }

  bool matches(XmlElement el) => _matchAt(el, compounds.length - 1);
}

bool _isCssInherit(String? v) =>
    v != null && v.trim().toLowerCase() == 'inherit';

String? _cssOrAttr(XmlElement el, Map<String, String> cascaded, String name) =>
    cascaded[name] ?? el.getAttribute(name);

String? _resolveInheritedString(
  XmlElement el,
  Map<String, String> cascaded,
  String name,
  String? inherited,
) {
  final String? raw = _cssOrAttr(el, cascaded, name);
  return (raw == null || _isCssInherit(raw)) ? inherited : raw;
}

double _resolveInheritedOpacity(
  String? raw,
  double inherited, {
  required double fallback,
}) =>
    _isCssInherit(raw) ? inherited : _parseOpacityValue(raw, fallback);

String? _resolveMarkerRef(
  XmlElement el,
  Map<String, String> cascaded,
  String prop,
  String? markerAll,
  String? inheritedVal,
) {
  final String? v = _cssOrAttr(el, cascaded, prop) ?? markerAll;
  if (v == null || _isCssInherit(v)) return inheritedVal;
  if (v.trim().toLowerCase() == 'none') return null;
  return v;
}

typedef _StyleMergeInput = ({
  XmlElement el,
  Map<String, String> cascaded,
  _InheritedStyle current,
  double fontSize,
  _SvgContext ctx,
});

({
  double strokeWidth,
  CodecStrokeCap strokeCap,
  CodecStrokeJoin strokeJoin,
  double strokeMiterLimit,
  List<double>? dashArray,
  double dashOffset,
}) _resolveStrokeStyle(_StyleMergeInput input) {
  final (:el, :cascaded, :current, :fontSize, :ctx) = input;
  final String? swRaw = _cssOrAttr(el, cascaded, 'stroke-width');
  final double sw = (swRaw == null || _isCssInherit(swRaw))
      ? current.strokeWidth
      : (_parseCssLength(
            swRaw,
            fontSize: fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportDiag,
          ) ??
          current.strokeWidth);

  final String? capRaw =
      _cssOrAttr(el, cascaded, 'stroke-linecap')?.trim().toLowerCase();
  final CodecStrokeCap cap = switch (capRaw) {
    'round' => CodecStrokeCap.round,
    'square' => CodecStrokeCap.square,
    'butt' => CodecStrokeCap.butt,
    _ => current.strokeCap,
  };

  final String? joinRaw =
      _cssOrAttr(el, cascaded, 'stroke-linejoin')?.trim().toLowerCase();
  final CodecStrokeJoin join = switch (joinRaw) {
    'round' => CodecStrokeJoin.round,
    'bevel' => CodecStrokeJoin.bevel,
    'miter' => CodecStrokeJoin.miter,
    _ => current.strokeJoin,
  };

  final String? miterRaw = _cssOrAttr(el, cascaded, 'stroke-miterlimit');
  final double miter = (miterRaw == null || _isCssInherit(miterRaw))
      ? current.strokeMiterLimit
      : (double.tryParse(miterRaw.trim()) ?? current.strokeMiterLimit);

  final String? dashRaw = _cssOrAttr(el, cascaded, 'stroke-dasharray');
  List<double>? dash = current.dashArray;
  if (dashRaw != null && !_isCssInherit(dashRaw)) {
    if (dashRaw.trim().toLowerCase() == 'none') {
      dash = null;
    } else {
      dash = _parseStaticDashArray(
            dashRaw,
            fontSize: fontSize,
            rootFontSize: ctx.rootFontSize,
            viewportDiag: ctx.viewportDiag,
          ) ??
          dash;
    }
  }

  final String? dashOffRaw = _cssOrAttr(el, cascaded, 'stroke-dashoffset');
  final double dashOff = (dashOffRaw == null || _isCssInherit(dashOffRaw))
      ? current.dashOffset
      : (_parseCssLength(
            dashOffRaw,
            fontSize: fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportDiag,
          ) ??
          current.dashOffset);

  return (
    strokeWidth: sw,
    strokeCap: cap,
    strokeJoin: join,
    strokeMiterLimit: miter,
    dashArray: dash,
    dashOffset: dashOff,
  );
}

({
  String? fontFamily,
  int fontWeight,
  bool italic,
  double letterSpacing,
  int textAlign,
}) _resolveTypographyStyle(_StyleMergeInput input) {
  final (:el, :cascaded, :current, :fontSize, :ctx) = input;
  final String? ffRaw = _cssOrAttr(el, cascaded, 'font-family');
  final String? nextFontFamily = (ffRaw == null || _isCssInherit(ffRaw))
      ? current.fontFamily
      : ffRaw.trim().replaceAll(RegExp('''^['"]|['"]\$'''), '').trim();

  final String? fwRaw =
      _cssOrAttr(el, cascaded, 'font-weight')?.trim().toLowerCase();
  final int fw = switch (fwRaw) {
    null || 'inherit' => current.fontWeight,
    'bold' => 700,
    'normal' => 400,
    _ => int.tryParse(fwRaw) ?? current.fontWeight,
  };

  final String? fsRaw =
      _cssOrAttr(el, cascaded, 'font-style')?.trim().toLowerCase();
  final bool isItalic = switch (fsRaw) {
    'italic' || 'oblique' => true,
    'normal' => false,
    _ => current.italic,
  };

  final String? lsRaw = _cssOrAttr(el, cascaded, 'letter-spacing');
  final double ls = (lsRaw == null || _isCssInherit(lsRaw))
      ? current.letterSpacing
      : (_parseCssLength(
            lsRaw,
            fontSize: fontSize,
            rootFontSize: ctx.rootFontSize,
          ) ??
          current.letterSpacing);

  final String? taRaw =
      _cssOrAttr(el, cascaded, 'text-anchor')?.trim().toLowerCase();
  final int tAlign = switch (taRaw) {
    'middle' => 1,
    'end' => 2,
    'start' => 0,
    _ => current.textAlign,
  };

  return (
    fontFamily: nextFontFamily,
    fontWeight: fw,
    italic: isItalic,
    letterSpacing: ls,
    textAlign: tAlign,
  );
}

final class _InheritedStyle {
  const _InheritedStyle({
    this.fill = '#000000',
    this.stroke,
    this.color = 0xFF000000,
    this.opacity = 1.0,
    this.parentOpacity = 1.0,
    this.fillOpacity = 1.0,
    this.strokeOpacity = 1.0,
    this.strokeWidth = 1.0,
    this.strokeCap = CodecStrokeCap.butt,
    this.strokeJoin = CodecStrokeJoin.miter,
    this.strokeMiterLimit = 4.0,
    this.dashArray,
    this.dashOffset = 0.0,
    this.fillRule = PathFillRule.nonZero,
    this.visible = true,
    this.displayNone = false,
    this.visibilityHidden = false,
    this.blendMode = CodecBlendMode.srcOver,
    this.paintOrder,
    this.dominantBaseline,
    this.overflow,
    this.markerStart,
    this.markerMid,
    this.markerEnd,
    this.fontFamily,
    this.fontSize = 16.0,
    this.fontWeight = 400,
    this.italic = false,
    this.letterSpacing = 0.0,
    this.textAlign = 0,
    this.customProps = const <String, String>{},
    this.mask,
    this.filter,
    this.clipPath,
    this.animationName,
    this.animationDuration,
    this.animationDelay,
    this.animationTimingFunction,
    this.animationIterationCount,
    this.animationDirection,
    this.animationFillMode,
    this.animationPlayState,
    this.transform,
    this.transformOrigin,
    this.transformBox,
    this.pathData,
  });

  final String? fill;
  final String? stroke;
  final int color;
  final double opacity;
  final double parentOpacity;
  final double fillOpacity;
  final double strokeOpacity;
  final double strokeWidth;
  final CodecStrokeCap strokeCap;
  final CodecStrokeJoin strokeJoin;
  final double strokeMiterLimit;
  final List<double>? dashArray;
  final double dashOffset;
  final PathFillRule fillRule;
  final bool visible;
  final bool displayNone;
  final bool visibilityHidden;
  final CodecBlendMode blendMode;
  final String? paintOrder;
  final String? dominantBaseline;
  final String? overflow;
  final String? markerStart;
  final String? markerMid;
  final String? markerEnd;
  final String? fontFamily;
  final double fontSize;
  final int fontWeight;
  final bool italic;
  final double letterSpacing;
  final int textAlign;
  final Map<String, String> customProps;
  // Non-inherited element-level CSS properties
  final String? mask;
  final String? filter;
  final String? clipPath;
  final String? animationName;
  final String? animationDuration;
  final String? animationDelay;
  final String? animationTimingFunction;
  final String? animationIterationCount;
  final String? animationDirection;
  final String? animationFillMode;
  final String? animationPlayState;
  final String? transform;
  final String? transformOrigin;
  final String? transformBox;
  final String? pathData;

  _InheritedStyle copyWith({
    String? fill,
    List<double>? dashArray,
    double? dashOffset,
  }) =>
      _InheritedStyle(
        fill: fill ?? this.fill,
        stroke: stroke,
        color: color,
        opacity: opacity,
        parentOpacity: parentOpacity,
        fillOpacity: fillOpacity,
        strokeOpacity: strokeOpacity,
        strokeWidth: strokeWidth,
        strokeCap: strokeCap,
        strokeJoin: strokeJoin,
        strokeMiterLimit: strokeMiterLimit,
        dashArray: dashArray ?? this.dashArray,
        dashOffset: dashOffset ?? this.dashOffset,
        fillRule: fillRule,
        visible: visible,
        displayNone: displayNone,
        visibilityHidden: visibilityHidden,
        blendMode: blendMode,
        paintOrder: paintOrder,
        dominantBaseline: dominantBaseline,
        overflow: overflow,
        markerStart: markerStart,
        markerMid: markerMid,
        markerEnd: markerEnd,
        fontFamily: fontFamily,
        fontSize: fontSize,
        fontWeight: fontWeight,
        italic: italic,
        letterSpacing: letterSpacing,
        textAlign: textAlign,
        customProps: customProps,
        mask: mask,
        filter: filter,
        clipPath: clipPath,
        animationName: animationName,
        animationDuration: animationDuration,
        animationDelay: animationDelay,
        animationTimingFunction: animationTimingFunction,
        animationIterationCount: animationIterationCount,
        animationDirection: animationDirection,
        animationFillMode: animationFillMode,
        animationPlayState: animationPlayState,
        transform: transform,
        transformOrigin: transformOrigin,
        transformBox: transformBox,
        pathData: pathData,
      );

  _InheritedStyle merge(XmlElement el, _SvgContext ctx) {
    final (:Map<String, String> cascaded, :Map<String, String> mergedVars) =
        _resolveElementCascade(el, customProps, ctx);

    // Resolve `font-size` first so `em` units use this element's font size.
    final String? fSizeRaw = _cssOrAttr(el, cascaded, 'font-size');
    final double fSize = (fSizeRaw == null || _isCssInherit(fSizeRaw))
        ? fontSize
        : (_parseCssLength(
              fSizeRaw,
              fontSize: fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: fontSize,
            ) ??
            fontSize);

    // Resolve inherited `color` (for `currentColor`).
    final String? colorRaw = _cssOrAttr(el, cascaded, 'color');
    final int resolvedColor = switch (colorRaw?.trim().toLowerCase()) {
      null || 'inherit' || 'currentcolor' => color,
      _ => parseCssColor(colorRaw!) ?? color,
    };

    final double op = _resolveInheritedOpacity(
      _cssOrAttr(el, cascaded, 'opacity'),
      parentOpacity,
      fallback: 1.0,
    );
    final _StyleMergeInput mergeInput = (
      el: el,
      cascaded: cascaded,
      current: this,
      fontSize: fSize,
      ctx: ctx,
    );
    final strokeStyle = _resolveStrokeStyle(mergeInput);
    final typo = _resolveTypographyStyle(mergeInput);

    final PathFillRule rule =
        switch (_cssOrAttr(el, cascaded, 'fill-rule')?.trim().toLowerCase()) {
      'evenodd' => PathFillRule.evenOdd,
      'nonzero' => PathFillRule.nonZero,
      _ => fillRule,
    };

    final bool nextDisplayNone = displayNone ||
        _cssOrAttr(el, cascaded, 'display')?.trim().toLowerCase() == 'none';
    final bool nextVisHidden =
        switch (_cssOrAttr(el, cascaded, 'visibility')?.trim().toLowerCase()) {
      'visible' => false,
      'hidden' || 'collapse' => true,
      _ => visibilityHidden,
    };

    final String? blendRaw = _cssOrAttr(el, cascaded, 'mix-blend-mode');
    final CodecBlendMode blend =
        _isCssInherit(blendRaw) ? blendMode : _parseBlendMode(blendRaw);

    final String? markerAll = _cssOrAttr(el, cascaded, 'marker');

    return _InheritedStyle(
      fill: _resolveInheritedString(el, cascaded, 'fill', fill),
      stroke: _resolveInheritedString(el, cascaded, 'stroke', stroke),
      color: resolvedColor,
      opacity: op,
      parentOpacity: op,
      fillOpacity: _resolveInheritedOpacity(
        _cssOrAttr(el, cascaded, 'fill-opacity'),
        fillOpacity,
        fallback: fillOpacity,
      ),
      strokeOpacity: _resolveInheritedOpacity(
        _cssOrAttr(el, cascaded, 'stroke-opacity'),
        strokeOpacity,
        fallback: strokeOpacity,
      ),
      strokeWidth: strokeStyle.strokeWidth,
      strokeCap: strokeStyle.strokeCap,
      strokeJoin: strokeStyle.strokeJoin,
      strokeMiterLimit: strokeStyle.strokeMiterLimit,
      dashArray: strokeStyle.dashArray,
      dashOffset: strokeStyle.dashOffset,
      fillRule: rule,
      visible: !nextDisplayNone && !nextVisHidden,
      displayNone: nextDisplayNone,
      visibilityHidden: nextVisHidden,
      blendMode: blend,
      paintOrder:
          _resolveInheritedString(el, cascaded, 'paint-order', paintOrder),
      dominantBaseline: _resolveInheritedString(
        el,
        cascaded,
        'dominant-baseline',
        dominantBaseline,
      ),
      overflow: _cssOrAttr(el, cascaded, 'overflow'),
      markerStart: _resolveMarkerRef(
          el, cascaded, 'marker-start', markerAll, markerStart),
      markerMid:
          _resolveMarkerRef(el, cascaded, 'marker-mid', markerAll, markerMid),
      markerEnd:
          _resolveMarkerRef(el, cascaded, 'marker-end', markerAll, markerEnd),
      fontFamily: typo.fontFamily,
      fontSize: fSize,
      fontWeight: typo.fontWeight,
      italic: typo.italic,
      letterSpacing: typo.letterSpacing,
      textAlign: typo.textAlign,
      customProps: mergedVars,
      mask: _cssOrAttr(el, cascaded, 'mask'),
      filter: _cssOrAttr(el, cascaded, 'filter'),
      clipPath: _cssOrAttr(el, cascaded, 'clip-path'),
      animationName: cascaded['animation-name'],
      animationDuration: cascaded['animation-duration'],
      animationDelay: cascaded['animation-delay'],
      animationTimingFunction: cascaded['animation-timing-function'],
      animationIterationCount: cascaded['animation-iteration-count'],
      animationDirection: cascaded['animation-direction'],
      animationFillMode: cascaded['animation-fill-mode'],
      animationPlayState: cascaded['animation-play-state'],
      transform: cascaded['transform'],
      transformOrigin: _cssOrAttr(el, cascaded, 'transform-origin'),
      transformBox: _cssOrAttr(el, cascaded, 'transform-box'),
      pathData: cascaded['d'],
    );
  }

  _InheritedStyle forChildren() => _InheritedStyle(
        fill: fill,
        stroke: stroke,
        color: color,
        opacity: 1.0, // group opacity applies at the group node itself
        parentOpacity: opacity,
        fillOpacity: fillOpacity,
        strokeOpacity: strokeOpacity,
        strokeWidth: strokeWidth,
        strokeCap: strokeCap,
        strokeJoin: strokeJoin,
        strokeMiterLimit: strokeMiterLimit,
        dashArray: dashArray,
        dashOffset: dashOffset,
        fillRule: fillRule,
        visible: visible,
        displayNone: displayNone,
        visibilityHidden: visibilityHidden,
        blendMode: CodecBlendMode.srcOver,
        paintOrder: paintOrder,
        dominantBaseline: dominantBaseline,
        markerStart: markerStart,
        markerMid: markerMid,
        markerEnd: markerEnd,
        fontFamily: fontFamily,
        fontSize: fontSize,
        fontWeight: fontWeight,
        italic: italic,
        letterSpacing: letterSpacing,
        textAlign: textAlign,
        customProps: customProps,
      );

  /// Canonical cache key capturing every inherited property propagated by
  /// [forChildren], ensuring shared `<use>` sub-compositions never bleed
  /// inherited styles across distinct instances.
  String inheritedStyleCacheKey() {
    final StringBuffer sb = StringBuffer()
      ..write(fill ?? '')
      ..write('|')
      ..write(stroke ?? '')
      ..write('|')
      ..write(color)
      ..write('|')
      ..write(parentOpacity.toStringAsFixed(4))
      ..write('|')
      ..write(fillOpacity.toStringAsFixed(4))
      ..write('|')
      ..write(strokeOpacity.toStringAsFixed(4))
      ..write('|')
      ..write(strokeWidth.toStringAsFixed(4))
      ..write('|')
      ..write(strokeCap.index)
      ..write('|')
      ..write(strokeJoin.index)
      ..write('|')
      ..write(strokeMiterLimit.toStringAsFixed(3))
      ..write('|');
    if (dashArray != null) {
      for (int i = 0; i < dashArray!.length; i++) {
        if (i > 0) sb.write(',');
        sb.write(dashArray![i].toStringAsFixed(3));
      }
    }
    sb
      ..write('|')
      ..write(dashOffset.toStringAsFixed(3))
      ..write('|')
      ..write(fillRule.index)
      ..write('|')
      ..write(visible ? '1' : '0')
      ..write(displayNone ? '1' : '0')
      ..write(visibilityHidden ? '1' : '0')
      ..write('|')
      ..write(paintOrder ?? '')
      ..write('|')
      ..write(dominantBaseline ?? '')
      ..write('|')
      ..write(markerStart ?? '')
      ..write('|')
      ..write(markerMid ?? '')
      ..write('|')
      ..write(markerEnd ?? '')
      ..write('|')
      ..write(fontFamily ?? '')
      ..write('|')
      ..write(fontSize.toStringAsFixed(3))
      ..write('|')
      ..write(fontWeight)
      ..write('|')
      ..write(italic ? '1' : '0')
      ..write('|')
      ..write(letterSpacing.toStringAsFixed(3))
      ..write('|')
      ..write(textAlign);
    if (customProps.isNotEmpty) {
      final List<String> keys = customProps.keys.toList()..sort();
      for (final String k in keys) {
        sb
          ..write('|')
          ..write(k)
          ..write('=')
          ..write(customProps[k]);
      }
    }
    return sb.toString();
  }
}
