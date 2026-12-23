// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

typedef _EncodedGradientTheme = ({
  List<double> packed,
  int stopCount,
  bool hasAlpha,
});

typedef _ThemeRuleTables = ({
  Map<String, Map<String, Object?>> propBySid,
  Map<String, Map<String, Object?>> gradientBySid,
  Map<String, Map<String, Object?>> imageBySid,
  Map<String, Map<String, Object?>> textBySid,
});

/// Parses a dotLottie theme color (`[r, g, b]`, `[r, g, b, a]`, or hex string
/// `"#RGB"`/`"#RRGGBB"`/`"#RRGGBBAA"`) into normalized `[r, g, b, a]` doubles.
List<double>? _parseThemeColor(Object? raw) {
  if (raw is List<Object?> && raw.length >= 3) {
    double r = _num(raw[0], 0.0);
    double g = _num(raw[1], 0.0);
    double b = _num(raw[2], 0.0);
    double a = raw.length >= 4 ? _num(raw[3], 1.0) : 1.0;
    if (r > 1.0 || g > 1.0 || b > 1.0) {
      r /= 255.0;
      g /= 255.0;
      b /= 255.0;
      if (raw.length >= 4 && a > 1.0) a /= 255.0;
    }
    return <double>[
      r.clamp(0.0, 1.0),
      g.clamp(0.0, 1.0),
      b.clamp(0.0, 1.0),
      a.clamp(0.0, 1.0),
    ];
  }
  if (raw is String) return _parseHexThemeColor(raw);
  return null;
}

List<double>? _parseHexThemeColor(String raw) {
  String hex = raw.trim();
  if (hex.startsWith('#')) hex = hex.substring(1);
  if (hex.length == 3 || hex.length == 4) {
    hex = hex.split('').map((String c) => '$c$c').join();
  }
  if (hex.length != 6 && hex.length != 8) return null;
  final int? parsed = int.tryParse(hex, radix: 16);
  if (parsed == null) return null;
  if (hex.length == 6) {
    return <double>[
      ((parsed >> 16) & 0xFF) / 255.0,
      ((parsed >> 8) & 0xFF) / 255.0,
      (parsed & 0xFF) / 255.0,
      1.0,
    ];
  }
  return <double>[
    ((parsed >> 24) & 0xFF) / 255.0,
    ((parsed >> 16) & 0xFF) / 255.0,
    ((parsed >> 8) & 0xFF) / 255.0,
    (parsed & 0xFF) / 255.0,
  ];
}

_EncodedGradientTheme? _encodeGradientThemeValue(
  Object? rawVal, {
  bool forceAlpha = false,
}) {
  final Object? stopsObj = rawVal is Map<String, Object?>
      ? (rawVal['stops'] ?? rawVal['colors'] ?? rawVal['value'])
      : rawVal;
  if (stopsObj is! List<Object?> || stopsObj.isEmpty) return null;

  // Flat Lottie numeric stop array `[t0, r0, g0, b0, ...]`
  if (stopsObj.first is num) {
    final List<double> flat =
        stopsObj.map((Object? e) => _num(e, 0.0)).toList();
    final int p = flat.length >= 4 ? flat.length ~/ 4 : 0;
    if (p <= 0) return null;
    return (packed: flat, stopCount: p, hasAlpha: false);
  }

  return _encodeGradientStopList(stopsObj, forceAlpha: forceAlpha);
}

_EncodedGradientTheme? _encodeGradientStopList(
  List<Object?> stopsObj, {
  required bool forceAlpha,
}) {
  // dotLottie v2 stop list: `[{"color": [r,g,b(,a)], "offset": 0.0}, ...]`
  final List<double> rgbPart = <double>[];
  final List<double> alphaPart = <double>[];
  bool hasAlpha = forceAlpha;
  int count = 0;
  for (int i = 0; i < stopsObj.length; i++) {
    final Object? item = stopsObj[i];
    if (item is! Map<String, Object?>) continue;
    final List<double>? rgba = _parseThemeColor(item['color']);
    if (rgba == null) continue;
    final double fallbackOffset =
        stopsObj.length > 1 ? i / (stopsObj.length - 1) : 0.0;
    final double offset =
        _num(item['offset'] ?? item['stop'], fallbackOffset).clamp(0.0, 1.0);
    if (_hasExplicitSubOpaqueAlpha(item['color'], rgba[3])) {
      hasAlpha = true;
    }
    rgbPart
      ..add(offset)
      ..add(rgba[0])
      ..add(rgba[1])
      ..add(rgba[2]);
    alphaPart
      ..add(offset)
      ..add(rgba[3]);
    count++;
  }
  if (count == 0) return null;
  final List<double> packed =
      hasAlpha ? <double>[...rgbPart, ...alphaPart] : rgbPart;
  return (packed: packed, stopCount: count, hasAlpha: hasAlpha);
}

bool _hasExplicitSubOpaqueAlpha(Object? colorRaw, double alpha) {
  if (alpha >= 1.0 - 1e-4) return false;
  return (colorRaw is List<Object?> && colorRaw.length >= 4) ||
      (colorRaw is String &&
          (colorRaw.trim().length == 5 || colorRaw.trim().length == 9)) ||
      alpha < 1.0 - 1e-4;
}

Map<String, Object?> _buildThemeLottieKeyframe(
  Map<String, Object?> rawKf,
  Object? sVal, {
  bool includeSpatial = false,
}) {
  final Map<String, Object?> kf = <String, Object?>{
    't': _num(rawKf['frame'], 0.0),
    's': sVal,
  };
  if (rawKf['hold'] == true || rawKf['hold'] == 1) kf['h'] = 1;
  if (rawKf['outTangent'] case final Map<String, Object?> outT) {
    kf['o'] = <String, Object?>{
      'x': outT['x'] ?? 0.0,
      'y': outT['y'] ?? 0.0,
    };
  }
  if (rawKf['inTangent'] case final Map<String, Object?> inT) {
    kf['i'] = <String, Object?>{
      'x': inT['x'] ?? 1.0,
      'y': inT['y'] ?? 1.0,
    };
  }
  if (includeSpatial) {
    if (rawKf['valueOutTangent'] case final List<Object?> valOutT) {
      kf['to'] = valOutT;
    }
    if (rawKf['valueInTangent'] case final List<Object?> valInT) {
      kf['ti'] = valInT;
    }
  }
  return kf;
}

Map<String, Object?>? _gradientRuleToOverride(Map<String, Object?> rule) {
  final Map<String, Object?> out = <String, Object?>{};
  _applyGradientRuleMetadata(rule, out);

  if (rule['keyframes'] case final List<Object?> kfsRaw
      when kfsRaw.isNotEmpty) {
    if (_applyAnimatedGradientRule(kfsRaw, rule, out)) return out;
  }
  if (rule.containsKey('value')) {
    final _EncodedGradientTheme? enc = _encodeGradientThemeValue(rule['value']);
    if (enc != null) {
      out['a'] = 0;
      out['k'] = enc.packed;
      out['p'] = rule['p'] is num ? (rule['p']! as num).round() : enc.stopCount;
      return out;
    }
  }
  return null;
}

void _applyGradientRuleMetadata(
  Map<String, Object?> rule,
  Map<String, Object?> out,
) {
  final Map<String, Object?>? vMap = rule['value'] is Map<String, Object?>
      ? rule['value']! as Map<String, Object?>
      : null;
  final Object? gTypeRaw =
      rule['gradientType'] ?? rule['t'] ?? vMap?['type'] ?? vMap?['t'];
  if (gTypeRaw is num) {
    out['t'] = gTypeRaw.round();
  } else if (gTypeRaw is String) {
    final int? mapped = switch (gTypeRaw.toLowerCase()) {
      'radial' => 2,
      'linear' => 1,
      _ => null,
    };
    if (mapped != null) out['t'] = mapped;
  }
  if (vMap == null) return;
  final Object? startPt = vMap['start'] ?? vMap['s'];
  if (startPt is List<Object?>) {
    out['s'] = <String, Object?>{'a': 0, 'k': _deepCloneJson(startPt)};
  }
  final Object? endPt = vMap['end'] ?? vMap['e'];
  if (endPt is List<Object?>) {
    out['e'] = <String, Object?>{'a': 0, 'k': _deepCloneJson(endPt)};
  }
}

bool _applyAnimatedGradientRule(
  List<Object?> kfsRaw,
  Map<String, Object?> rule,
  Map<String, Object?> out,
) {
  final bool anyAlpha = kfsRaw.any(
    (Object? rawKf) =>
        rawKf is Map<String, Object?> &&
        (_encodeGradientThemeValue(rawKf['value'])?.hasAlpha ?? false),
  );
  final List<Object?> lottieKfs = <Object?>[];
  int? stopCount;
  for (final Object? rawKf in kfsRaw) {
    if (rawKf is! Map<String, Object?>) continue;
    final _EncodedGradientTheme? enc =
        _encodeGradientThemeValue(rawKf['value'], forceAlpha: anyAlpha);
    if (enc == null) continue;
    stopCount ??= enc.stopCount;
    lottieKfs.add(_buildThemeLottieKeyframe(rawKf, enc.packed));
  }
  if (lottieKfs.isEmpty || stopCount == null) return false;
  out['a'] = 1;
  out['k'] = lottieKfs;
  out['p'] = rule['p'] is num ? (rule['p']! as num).round() : stopCount;
  return true;
}

int? _parseTextJustify(Object? raw) {
  if (raw is num) return raw.round();
  if (raw is String) {
    return switch (raw.toLowerCase()) {
      'left' => 0,
      'right' => 1,
      'center' => 2,
      'justifylastleft' => 3,
      'justifylastright' => 4,
      'justifylastcenter' => 5,
      'justifylastfull' || 'justify' => 6,
      _ => null,
    };
  }
  return null;
}

const List<(String, List<String>)> _kTextNumOverrideFields =
    <(String, List<String>)>[
  ('s', <String>['fontSize', 'size', 's']),
  ('sw', <String>['strokeWidth', 'sw']),
  ('lh', <String>['lineHeight', 'lh']),
  ('tr', <String>['tracking', 'tr']),
  ('ls', <String>['baselineShift', 'ls']),
];

Map<String, Object?> _mergeTextDocOverride(
  Map<String, Object?> baseDoc,
  Object? overrideVal,
) {
  final Map<String, Object?> out = Map<String, Object?>.of(
    _deepCloneJson(baseDoc)! as Map<String, Object?>,
  );
  if (overrideVal is String) {
    out['t'] = overrideVal;
    return out;
  }
  if (overrideVal is! Map<String, Object?>) return out;

  final Object? textRaw = overrideVal['text'] ?? overrideVal['t'];
  if (textRaw is String) out['t'] = textRaw;

  final Object? fontRaw = overrideVal['fontName'] ??
      overrideVal['font'] ??
      overrideVal['fontFamily'] ??
      overrideVal['f'];
  if (fontRaw is String && fontRaw.isNotEmpty) out['f'] = fontRaw;

  for (final (String outKey, List<String> srcKeys) in _kTextNumOverrideFields) {
    final Object? raw = _firstPresent(overrideVal, srcKeys);
    if (raw is num) out[outKey] = raw.toDouble();
  }
  _applyTextDocStyleOverrides(out, overrideVal);
  return out;
}

void _applyTextDocStyleOverrides(
  Map<String, Object?> out,
  Map<String, Object?> overrideVal,
) {
  for (final (String outKey, String altKey) in <(String, String)>[
    ('fc', 'fillColor'),
    ('sc', 'strokeColor'),
  ]) {
    final Object? raw = overrideVal[altKey] ?? overrideVal[outKey];
    final List<double>? parsed = raw != null ? _parseThemeColor(raw) : null;
    if (parsed != null) out[outKey] = parsed;
  }
  final int? j = _parseTextJustify(
    overrideVal['justify'] ?? overrideVal['textAlign'] ?? overrideVal['j'],
  );
  if (j != null) out['j'] = j;

  final Object? ofRaw = overrideVal['strokeOverFill'] ?? overrideVal['of'];
  if (ofRaw is bool) {
    out['of'] = ofRaw;
  } else if (ofRaw is num) {
    out['of'] = ofRaw != 0;
  }

  for (final (String outKey, String altKey) in <(String, String)>[
    ('ps', 'textWrapPosition'),
    ('sz', 'textWrapSize'),
  ]) {
    final Object? raw = overrideVal[altKey] ?? overrideVal[outKey];
    if (raw is List<Object?> && raw.length >= 2) {
      out[outKey] = <double>[_num(raw[0], 0.0), _num(raw[1], 0.0)];
    }
  }
}

Object? _firstPresent(Map<String, Object?> map, List<String> keys) {
  for (final String k in keys) {
    final Object? v = map[k];
    if (v != null) return v;
  }
  return null;
}

void _applyTextRuleToDocProp(
  Map<String, Object?> dMap,
  Map<String, Object?> rule,
) {
  final List<Object?> existingK = _list(dMap['k']);
  final Map<String, Object?> baseDoc = _extractBaseTextDoc(existingK);

  if (rule['keyframes'] case final List<Object?> kfsRaw
      when kfsRaw.isNotEmpty) {
    final List<Object?> newK = <Object?>[
      for (final Object? rawKf in kfsRaw)
        if (rawKf is Map<String, Object?>)
          <String, Object?>{
            't': _num(rawKf['frame'], 0.0),
            's': _mergeTextDocOverride(baseDoc, rawKf['value']),
          },
    ];
    if (newK.isNotEmpty) dMap['k'] = newK;
    return;
  }
  if (!rule.containsKey('value')) return;
  final Object? value = rule['value'];
  if (existingK.isEmpty) {
    dMap['k'] = <Object?>[
      <String, Object?>{
        't': 0.0,
        's': _mergeTextDocOverride(baseDoc, value),
      },
    ];
    return;
  }
  dMap['k'] = <Object?>[
    for (final Object? rawKf in existingK)
      if (rawKf is Map<String, Object?>)
        _mergeTextDocIntoKeyframe(rawKf, baseDoc, value),
  ];
}

Map<String, Object?> _mergeTextDocIntoKeyframe(
  Map<String, Object?> rawKf,
  Map<String, Object?> baseDoc,
  Object? value,
) {
  final Map<String, Object?> curS = rawKf['s'] is Map<String, Object?>
      ? rawKf['s']! as Map<String, Object?>
      : baseDoc;
  return <String, Object?>{
    ...rawKf,
    's': _mergeTextDocOverride(curS, value),
  };
}

Map<String, Object?> _extractBaseTextDoc(List<Object?> existingK) {
  if (existingK.isNotEmpty && existingK.first is Map<String, Object?>) {
    final Object? firstS = (existingK.first! as Map<String, Object?>)['s'];
    if (firstS is Map<String, Object?>) return firstS;
  }
  return const <String, Object?>{};
}

void _applyImageRuleToAsset(
  Map<String, Object?> asset,
  Map<String, Object?> rule,
) {
  final Object? val = rule['value'];
  if (val is String && val.isNotEmpty) {
    asset['p'] = val;
    asset['u'] = '';
    asset['e'] = val.startsWith('data:') ? 1 : 0;
    asset
      ..remove('w')
      ..remove('h');
    return;
  }
  if (val is! Map<String, Object?>) return;

  final String uStr = (val['u'] as String?) ?? '';
  final String? urlOrPath = _nonEmptyString(
    val['url'] ??
        val['uri'] ??
        val['dataUri'] ??
        val['src'] ??
        val['p'] ??
        val['path'] ??
        val['file'],
  );
  final String? idStr = _nonEmptyString(val['id']);
  if (urlOrPath != null) {
    asset['p'] = urlOrPath;
    asset['u'] = uStr;
    asset['e'] = urlOrPath.startsWith('data:') ? 1 : 0;
  } else if (idStr != null) {
    asset['p'] = idStr;
    asset['u'] = uStr;
    asset['e'] = 0;
  }

  for (final (String outKey, String altKey) in <(String, String)>[
    ('w', 'width'),
    ('h', 'height'),
  ]) {
    final Object? raw = val[altKey] ?? val[outKey];
    if (raw is num && raw > 0) {
      asset[outKey] = raw.toDouble();
    } else {
      asset.remove(outKey);
    }
  }
}

/// Applies dotLottie v2 theme `rules` onto matching `sid` properties inside
/// the parsed Lottie JSON tree before IR lowering.
///
/// Supports `Color`, `Scalar`, `Vector`, `Position`, `Gradient`, `Image`,
/// and `Text` rule types (both static `value` and animated `keyframes`).
void _applyDotLottieTheme(
  Map<String, Object?> lottieRoot,
  Map<String, Object?> themeJson, {
  String? animationId,
  Map<String, Uint8List>? archiveImages,
}) {
  final List<Object?> rules = _list(themeJson['rules']);
  if (rules.isEmpty) return;

  final _ThemeRuleTables tables = _collectThemeRuleTables(rules, animationId);
  if (tables.propBySid.isEmpty &&
      tables.gradientBySid.isEmpty &&
      tables.imageBySid.isEmpty &&
      tables.textBySid.isEmpty) {
    return;
  }

  final Map<String, Map<String, Object?>> imageAssetsById =
      _applyImageThemeRulesToAssets(lottieRoot, tables.imageBySid);
  _walkApplyTheme(lottieRoot, tables, imageAssetsById);
}

_ThemeRuleTables _collectThemeRuleTables(
  List<Object?> rules,
  String? animationId,
) {
  final Map<String, Map<String, Object?>> propBySid =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> gradientBySid =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> imageBySid =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> textBySid =
      <String, Map<String, Object?>>{};

  for (final Object? rawRule in rules) {
    if (rawRule is! Map<String, Object?>) continue;
    final String sid = (rawRule['id'] ?? '').toString();
    if (sid.isEmpty || !_themeRuleMatchesAnim(rawRule, animationId)) continue;
    final String type = (rawRule['type'] ?? '').toString();
    switch (type.toLowerCase()) {
      case 'gradient':
        if (_gradientRuleToOverride(rawRule)
            case final Map<String, Object?> g) {
          gradientBySid[sid] = g;
        }
      case 'image':
        imageBySid[sid] = rawRule;
      case 'text':
        textBySid[sid] = rawRule;
      default:
        if (_themeRuleToLottieProperty(type, rawRule)
            case final Map<String, Object?> p) {
          propBySid[sid] = p;
        }
    }
  }
  return (
    propBySid: propBySid,
    gradientBySid: gradientBySid,
    imageBySid: imageBySid,
    textBySid: textBySid,
  );
}

bool _themeRuleMatchesAnim(Map<String, Object?> rawRule, String? animationId) {
  if (animationId == null) return true;
  final List<Object?> scopedAnims = _list(rawRule['animations']);
  return scopedAnims.isEmpty ||
      scopedAnims.any((Object? a) => a.toString() == animationId);
}

Map<String, Map<String, Object?>> _applyImageThemeRulesToAssets(
  Map<String, Object?> lottieRoot,
  Map<String, Map<String, Object?>> imageRuleBySid,
) {
  final Map<String, Map<String, Object?>> imageAssetsById =
      <String, Map<String, Object?>>{};
  if (imageRuleBySid.isEmpty) return imageAssetsById;

  for (final Object? rawAsset in _list(lottieRoot['assets'])) {
    if (rawAsset is! Map<String, Object?>) continue;
    if (rawAsset['layers'] is List<Object?>) continue; // precomp, not image
    final String assetId = (rawAsset['id'] ?? '').toString();
    if (assetId.isNotEmpty) imageAssetsById[assetId] = rawAsset;
    final Object? assetSid = rawAsset['sid'];
    final Map<String, Object?>? rule =
        (assetSid is String ? imageRuleBySid[assetSid] : null) ??
            (assetId.isNotEmpty ? imageRuleBySid[assetId] : null);
    if (rule != null) _applyImageRuleToAsset(rawAsset, rule);
  }
  return imageAssetsById;
}

void _walkApplyTheme(
  Object? node,
  _ThemeRuleTables tables,
  Map<String, Map<String, Object?>> imageAssetsById,
) {
  if (node is List<Object?>) {
    for (final Object? item in node) {
      _walkApplyTheme(item, tables, imageAssetsById);
    }
    return;
  }
  if (node is! Map<String, Object?>) return;

  _applyThemeToNodeMap(node, tables, imageAssetsById);
  for (final Object? v in node.values) {
    _walkApplyTheme(v, tables, imageAssetsById);
  }
}

void _applyThemeToNodeMap(
  Map<String, Object?> node,
  _ThemeRuleTables tables,
  Map<String, Map<String, Object?>> imageAssetsById,
) {
  // 1. Gradient rules targeting `gf`/`gs`, `g`, or `g.k`
  if (tables.gradientBySid.isNotEmpty) {
    _applyGradientThemeToNode(node, tables.gradientBySid);
  }

  final Object? sid = node['sid'];
  if (sid is! String) return;

  // 2. Text rules targeting text layer (`ty == 5`), `t`, or `t.d`
  final Map<String, Object?>? textRule = tables.textBySid[sid];
  if (textRule != null) {
    _applyTextThemeToNode(node, textRule);
  }

  // 3. Image rules targeting an image layer (`ty == 2`) directly by `sid`
  final Map<String, Object?>? imgRule = tables.imageBySid[sid];
  if (imgRule != null && _int(node['ty'], -1) == 2) {
    final Map<String, Object?>? targetAsset =
        imageAssetsById[(node['refId'] ?? '').toString()];
    if (targetAsset != null) _applyImageRuleToAsset(targetAsset, imgRule);
  }

  // 4. Standard property rules (`Color`, `Scalar`, `Vector`, `Position`)
  final Map<String, Object?>? propOv = tables.propBySid[sid];
  if (propOv != null) {
    node['a'] = propOv['a'];
    node['k'] = _deepCloneJson(propOv['k']);
    node
      ..remove('s')
      ..remove('x')
      ..remove('y');
  }
}

void _applyGradientThemeToNode(
  Map<String, Object?> node,
  Map<String, Map<String, Object?>> gradientOverrideBySid,
) {
  final Object? gChild = node['g'];
  if (gChild is! Map<String, Object?>) return;
  final Object? shapeSid = node['sid'];
  final Object? gSid = gChild['sid'];
  final Object? gkChild = gChild['k'];
  final Object? gkSid = gkChild is Map<String, Object?> ? gkChild['sid'] : null;
  final Map<String, Object?>? ov =
      (shapeSid is String ? gradientOverrideBySid[shapeSid] : null) ??
          (gSid is String ? gradientOverrideBySid[gSid] : null) ??
          (gkSid is String ? gradientOverrideBySid[gkSid] : null);
  if (ov == null) return;

  if (ov.containsKey('p')) gChild['p'] = ov['p'];
  final Map<String, Object?> kProp = gChild['k'] is Map<String, Object?>
      ? (gChild['k']! as Map<String, Object?>)
      : (gChild['k'] = <String, Object?>{});
  kProp['a'] = ov['a'];
  kProp['k'] = _deepCloneJson(ov['k']);
  if (ov.containsKey('t')) node['t'] = ov['t'];
  if (ov.containsKey('s')) node['s'] = _deepCloneJson(ov['s']);
  if (ov.containsKey('e')) node['e'] = _deepCloneJson(ov['e']);
}

void _applyTextThemeToNode(
  Map<String, Object?> node,
  Map<String, Object?> textRule,
) {
  final Map<String, Object?> targetDoc;
  if (_int(node['ty'], -1) == 5 &&
      node['t'] is Map<String, Object?> &&
      (node['t']! as Map<String, Object?>)['d'] is Map<String, Object?>) {
    targetDoc =
        (node['t']! as Map<String, Object?>)['d']! as Map<String, Object?>;
  } else if (node['d'] is Map<String, Object?>) {
    targetDoc = node['d']! as Map<String, Object?>;
  } else {
    targetDoc = node;
  }
  _applyTextRuleToDocProp(targetDoc, textRule);
}

Map<String, Object?>? _themeRuleToLottieProperty(
  String type,
  Map<String, Object?> rule,
) {
  final String lowerType = type.toLowerCase();
  final Object? kfsRaw = rule['keyframes'];
  if (kfsRaw is List<Object?> && kfsRaw.isNotEmpty) {
    final List<Object?> lottieKfs = <Object?>[
      for (final Object? rawKf in kfsRaw)
        if (rawKf is Map<String, Object?>)
          _buildThemeLottieKeyframe(
            rawKf,
            _normalizeThemeKeyframeValue(lowerType, rawKf['value']),
            includeSpatial: true,
          ),
    ];
    if (lottieKfs.isNotEmpty) {
      return <String, Object?>{'a': 1, 'k': lottieKfs};
    }
  }
  if (rule.containsKey('value')) {
    return <String, Object?>{
      'a': 0,
      'k': _normalizeThemePropValue(lowerType, rule['value']),
    };
  }
  return null;
}

List<Object?> _normalizeThemeKeyframeValue(String lowerType, Object? rawVal) {
  final Object? nv = _normalizeThemePropValue(lowerType, rawVal);
  if (nv is List<Object?>) return nv;
  return <Object?>[nv is num ? nv.toDouble() : 0.0];
}

Object? _normalizeThemePropValue(String lowerType, Object? v) {
  if (lowerType == 'color') {
    final List<double>? parsed = _parseThemeColor(v);
    if (parsed != null) return parsed;
    if (v is List<Object?> && v.length == 3) {
      return <Object?>[v[0], v[1], v[2], 1.0];
    }
    return v;
  }
  if (lowerType == 'scalar' && v is num) {
    return v.toDouble();
  }
  return v;
}
