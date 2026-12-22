// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Evaluates SMIL `<animate>`, `<animateTransform>`, `<animateMotion>`, and
/// `<set>` elements in an SVG document at a given timestamp into a static SVG
/// string so canonical `package:vector_graphics_compiler` +
/// `package:vector_graphics` can render the exact ground-truth reference frame.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:xml/xml.dart';

import 'src/smil_svg_helpers.dart';

final RegExp _kSyncbasePattern = RegExp(
  r'^([A-Za-z_][\w-]*)\.(begin|end)\s*([+-]\s*[\d.]+(?:ms|s)?)?$',
  caseSensitive: false,
);

/// Evaluates SMIL animation elements in [svgSource] at [timeSec] seconds and
/// returns an equivalent static SVG XML string.
String evaluateSmilSvgSnapshot(String svgSource, double timeSec) {
  final XmlDocument doc = XmlDocument.parse(svgSource);
  final XmlElement root = doc.rootElement;
  final Map<String, XmlElement> byId = indexXmlElementsById(root);
  final List<XmlElement> allEls = root.descendants
      .whereType<XmlElement>()
      .toList();
  final List<XmlElement> allSmilEls = allEls
      .where(_isSmilAnimationElement)
      .toList();
  final Map<XmlElement, (double, double)> resolvedTimes = _resolveSmilSyncbases(
    allSmilEls,
  );

  for (final XmlElement el in allEls) {
    final List<XmlElement> smilKids = el.childElements
        .where(_isSmilAnimationElement)
        .toList();
    for (final XmlElement smil in smilKids) {
      final double begin =
          resolvedTimes[smil]?.$1 ??
          _parseSmilSec(smil.getAttribute('begin'), 0.0);
      final double localTime = timeSec - begin;
      switch (smil.name.local) {
        case 'set':
          _applySmilSet(el, smil, localTime);
        case 'animate':
          _applySmilAnimate(el, smil, localTime);
        case 'animateTransform':
          _applySmilAnimateTransform(el, smil, localTime);
        case 'animateMotion':
          _applySmilAnimateMotion(el, smil, localTime, byId);
      }
      smil.remove();
    }
  }

  return doc.toXmlString();
}

bool _isSmilAnimationElement(XmlElement el) => switch (el.name.local) {
  'animate' || 'animateTransform' || 'animateMotion' || 'set' => true,
  _ => false,
};

double? _tryParseSmilTime(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final String s = raw.trim().toLowerCase();
  if (s.endsWith('ms')) {
    final double? v = double.tryParse(s.substring(0, s.length - 2));
    return v == null ? null : v / 1000.0;
  }
  if (s.endsWith('s')) {
    return double.tryParse(s.substring(0, s.length - 1));
  }
  return double.tryParse(s);
}

double _parseSmilSec(String? raw, double fallback) =>
    _tryParseSmilTime(raw) ?? fallback;

double? _resolveBeginExpr(
  String? rawBegin,
  Map<String, (double, double)> resolvedById,
) {
  if (rawBegin == null || rawBegin.trim().isEmpty) return 0.0;
  double? best;
  for (final String part in rawBegin.split(';')) {
    final String p = part.trim();
    final double? candidate =
        _tryParseSmilTime(p) ?? _parseSyncbaseTime(p, resolvedById);
    if (candidate != null && (best == null || candidate < best)) {
      best = candidate;
    }
  }
  return best;
}

double? _parseSyncbaseTime(
  String token,
  Map<String, (double, double)> resolvedById,
) {
  final RegExpMatch? m = _kSyncbasePattern.firstMatch(token);
  if (m == null) return null;
  final (double, double)? ref = resolvedById[m.group(1)!];
  if (ref == null) return null;
  final double base = m.group(2)!.toLowerCase() == 'begin' ? ref.$1 : ref.$2;
  final String? offRaw = m.group(3);
  final double delta = offRaw != null && offRaw.isNotEmpty
      ? (_tryParseSmilTime(offRaw.replaceAll(RegExp(r'\s+'), '')) ?? 0.0)
      : 0.0;
  return base + delta;
}

/// Pre-resolves SMIL syncbase timings (`begin="id.begin+0.1s"`, `id.end+0.2s`).
Map<XmlElement, (double, double)> _resolveSmilSyncbases(
  List<XmlElement> allSmilEls,
) {
  final Map<XmlElement, (double, double)> resolvedTimes =
      <XmlElement, (double, double)>{};
  final Map<String, (double, double)> resolvedById =
      <String, (double, double)>{};

  for (int iter = 0; iter < 16; iter++) {
    bool changed = false;
    for (final XmlElement sEl in allSmilEls) {
      final double? best = _resolveBeginExpr(
        sEl.getAttribute('begin'),
        resolvedById,
      );
      if (best == null) continue;
      final double end = best + _parseSmilSec(sEl.getAttribute('dur'), 1.0);
      final (double, double)? prev = resolvedTimes[sEl];
      if (prev != null &&
          (prev.$1 - best).abs() <= 1e-6 &&
          (prev.$2 - end).abs() <= 1e-6) {
        continue;
      }
      resolvedTimes[sEl] = (best, end);
      final String id = sEl.getAttribute('id') ?? '';
      if (id.isNotEmpty) resolvedById[id] = (best, end);
      changed = true;
    }
    if (!changed) break;
  }
  return resolvedTimes;
}

double _sampleCubicBezier(double x, List<double> sp) {
  if (x <= 0) return 0;
  if (x >= 1) return 1;
  final double x1 = sp[0];
  final double y1 = sp[1];
  final double x2 = sp[2];
  final double y2 = sp[3];
  double lo = 0;
  double hi = 1;
  double t = x;
  for (int i = 0; i < 14; i++) {
    final double mt = 1 - t;
    final double bx = 3 * mt * mt * t * x1 + 3 * mt * t * t * x2 + t * t * t;
    if ((bx - x).abs() < 1e-6) break;
    if (bx < x) {
      lo = t;
    } else {
      hi = t;
    }
    t = (lo + hi) * 0.5;
  }
  final double mt = 1 - t;
  return 3 * mt * mt * t * y1 + 3 * mt * t * t * y2 + t * t * t;
}

({int iterCount, double frac})? _computeCycleProgress(
  XmlElement smil,
  double local,
) {
  if (local < 0) return null;
  final double dur = _parseSmilSec(smil.getAttribute('dur'), 1.0);
  final String? rcRaw = smil.getAttribute('repeatCount')?.trim();
  final bool indefinite = rcRaw == 'indefinite';
  final double? repeatCount = indefinite ? null : double.tryParse(rcRaw ?? '');
  final double totalDur = indefinite
      ? double.infinity
      : dur * (repeatCount ?? 1.0);
  final bool freeze = smil.getAttribute('fill') == 'freeze';
  if (!indefinite && !freeze && dur > 1e-6 && local >= totalDur) return null;
  if (dur <= 1e-6) return (iterCount: 0, frac: 0.0);

  if (indefinite) {
    return (iterCount: (local / dur).floor(), frac: (local % dur) / dur);
  }
  if (local >= totalDur) {
    final double totalIters = repeatCount ?? 1.0;
    final int iterCount = math.max(0, totalIters.ceil() - 1);
    return (
      iterCount: iterCount,
      frac: (totalIters - iterCount).clamp(0.0, 1.0),
    );
  }
  final int iterCount = (local / dur).floor();
  return (
    iterCount: iterCount,
    frac: ((local - iterCount * dur) / dur).clamp(0.0, 1.0),
  );
}

List<double> _resolveKeyTimes(
  XmlElement smil,
  String calcMode,
  int numVals,
  List<double>? pacedWeights,
) {
  if (calcMode == 'paced' &&
      pacedWeights != null &&
      pacedWeights.length == numVals) {
    return pacedWeights;
  }
  final List<double> keyTimes = (smil.getAttribute('keyTimes') ?? '')
      .split(';')
      .map((String s) => double.tryParse(s.trim()))
      .whereType<double>()
      .toList();
  if (keyTimes.length == numVals) return keyTimes;
  return List<double>.generate(
    numVals,
    (int i) => numVals > 1 ? i / (numVals - 1) : 0.0,
  );
}

(int seg, double localT, int iterCount)? _evalSmilTiming(
  XmlElement smil,
  double localTime,
  int numVals,
  List<double>? pacedWeights,
) {
  final ({int iterCount, double frac})? cycle = _computeCycleProgress(
    smil,
    localTime,
  );
  if (cycle == null) return null;

  final String calcMode = smil.getAttribute('calcMode') ?? 'linear';
  final List<double> times = _resolveKeyTimes(
    smil,
    calcMode,
    numVals,
    pacedWeights,
  );
  final List<List<double>> splines = (smil.getAttribute('keySplines') ?? '')
      .split(';')
      .map(parseSvgNumberList)
      .where((List<double> l) => l.length == 4)
      .toList();

  for (int i = 0; i + 1 < times.length; i++) {
    if (cycle.frac > times[i + 1] && i != times.length - 2) continue;
    final double span = times[i + 1] - times[i];
    double lt = span > 1e-6
        ? ((cycle.frac - times[i]) / span).clamp(0.0, 1.0)
        : 0.0;
    if (calcMode == 'discrete') {
      lt = lt >= 1.0 ? 1.0 : 0.0;
    } else if (calcMode == 'spline' && i < splines.length) {
      lt = _sampleCubicBezier(lt, splines[i]);
    }
    return (i, lt, cycle.iterCount);
  }
  return (numVals - 2, 1.0, cycle.iterCount);
}

List<String> _parseSmilKeyframeValues(XmlElement smil) {
  final String? rawValues = smil.getAttribute('values');
  if (rawValues != null) {
    return parseSemicolonValues(rawValues);
  }
  return <String>[
    smil.getAttribute('from') ?? '0',
    smil.getAttribute('to') ?? '0',
  ];
}

List<double>? _computePacedWeights(List<String> vals) {
  final List<double> parsed = vals
      .map((String s) => double.tryParse(s) ?? 0.0)
      .toList();
  double totalDist = 0.0;
  final List<double> cum = <double>[0.0];
  for (int i = 0; i + 1 < parsed.length; i++) {
    totalDist += (parsed[i + 1] - parsed[i]).abs();
    cum.add(totalDist);
  }
  if (totalDist <= 1e-6) return null;
  return cum.map((double d) => d / totalDist).toList();
}

String _lerpHexColor(String a, String b, double t) {
  final int ca = parseCssColor(a) ?? 0xFFFFFFFF;
  final int cb = parseCssColor(b) ?? 0xFFFFFFFF;
  String hexChannel(int shift) {
    final int va = (ca >>> shift) & 0xFF;
    final int vb = (cb >>> shift) & 0xFF;
    return (va + (vb - va) * t)
        .round()
        .clamp(0, 255)
        .toRadixString(16)
        .padLeft(2, '0');
  }

  return '#${hexChannel(16)}${hexChannel(8)}${hexChannel(0)}';
}

String _lerpPathD(String da, String db, double t) {
  final (List<int> va, List<double> ca) = parseSvgPathData(da);
  final (List<int> vb, List<double> cb) = parseSvgPathData(db);
  if (va.length != vb.length || ca.length != cb.length) {
    return t < 0.5 ? da : db;
  }
  final StringBuffer out = StringBuffer();
  int ci = 0;
  double l(int i) => ca[i] + (cb[i] - ca[i]) * t;
  for (final int v in va) {
    switch (v) {
      case PathVerb.moveTo:
        out.write('M ${l(ci)} ${l(ci + 1)} ');
        ci += 2;
      case PathVerb.lineTo:
        out.write('L ${l(ci)} ${l(ci + 1)} ');
        ci += 2;
      case PathVerb.quadTo:
        out.write('Q ${l(ci)} ${l(ci + 1)} ${l(ci + 2)} ${l(ci + 3)} ');
        ci += 4;
      case PathVerb.cubicTo:
        out.write(
          'C ${l(ci)} ${l(ci + 1)} ${l(ci + 2)} ${l(ci + 3)} '
          '${l(ci + 4)} ${l(ci + 5)} ',
        );
        ci += 6;
      case PathVerb.close:
        out.write('Z ');
    }
  }
  return out.toString();
}

void _appendSvgTransform(XmlElement el, String tfStr) {
  final String existing = el.getAttribute('transform') ?? '';
  el.setAttribute('transform', existing.isEmpty ? tfStr : '$existing $tfStr');
}

void _applySmilSet(XmlElement el, XmlElement smil, double localTime) {
  final double dur = _parseSmilSec(smil.getAttribute('dur'), double.infinity);
  final String? attr = smil.getAttribute('attributeName');
  final String? to = smil.getAttribute('to');
  if (attr != null && to != null && localTime >= 0.0 && localTime < dur) {
    el.setAttribute(attr, to);
  }
}

void _applySmilAnimate(XmlElement el, XmlElement smil, double localTime) {
  final String attr = smil.getAttribute('attributeName') ?? '';
  final List<String> vals = _parseSmilKeyframeValues(smil);
  if (vals.length < 2) return;

  final bool wantsPaced =
      smil.getAttribute('calcMode') == 'paced' &&
      attr != 'd' &&
      attr != 'fill' &&
      attr != 'stroke';
  final List<double>? paced = wantsPaced ? _computePacedWeights(vals) : null;
  final (int seg, double lt, int iterCount)? timing = _evalSmilTiming(
    smil,
    localTime,
    vals.length,
    paced,
  );
  if (timing == null) return;

  final (int seg, double lt, int iterCount) = timing;
  final String a = vals[seg];
  final String b = vals[seg + 1];
  switch (attr) {
    case 'd':
      el.setAttribute('d', _lerpPathD(a, b, lt));
    case 'fill' || 'stroke':
      el.setAttribute(attr, _lerpHexColor(a, b, lt));
    case 'stroke-dasharray':
      final List<double> la = parseSvgNumberList(a);
      final List<double> lb = parseSvgNumberList(b);
      if (la.isNotEmpty && la.length == lb.length) {
        final List<String> outList = <String>[
          for (int i = 0; i < la.length; i++)
            (la[i] + (lb[i] - la[i]) * lt).toStringAsFixed(4),
        ];
        el.setAttribute(attr, outList.join(' '));
      }
    default:
      final double va = double.tryParse(a) ?? 0.0;
      final double vb = double.tryParse(b) ?? 0.0;
      double outVal = va + (vb - va) * lt;
      if (smil.getAttribute('accumulate') == 'sum' && iterCount > 0) {
        outVal += (double.tryParse(vals.last) ?? 0.0) * iterCount;
      }
      el.setAttribute(attr, outVal.toStringAsFixed(4));
  }
}

void _applySmilAnimateTransform(
  XmlElement el,
  XmlElement smil,
  double localTime,
) {
  final String type = smil.getAttribute('type') ?? 'translate';
  final List<String> vals = _parseSmilKeyframeValues(smil);
  if (vals.length < 2) return;
  final (int seg, double lt, int iterCount)? timing = _evalSmilTiming(
    smil,
    localTime,
    vals.length,
    null,
  );
  if (timing == null) return;

  final (int seg, double lt, int iterCount) = timing;
  final List<double> va = parseSvgNumberList(vals[seg]);
  final List<double> vb = parseSvgNumberList(vals[seg + 1]);
  final List<double> vlast = parseSvgNumberList(vals.last);
  final bool accSum = smil.getAttribute('accumulate') == 'sum' && iterCount > 0;
  final int n = math.min(va.length, vb.length);
  final List<String> interp = <String>[
    for (int i = 0; i < n; i++)
      (va[i] +
              (vb[i] - va[i]) * lt +
              (accSum && i < vlast.length ? vlast[i] * iterCount : 0.0))
          .toStringAsFixed(4),
  ];
  _appendSvgTransform(el, '$type(${interp.join(' ')})');
}

void _applySmilAnimateMotion(
  XmlElement el,
  XmlElement smil,
  double localTime,
  Map<String, XmlElement> byId,
) {
  final String? d = resolveAnimateMotionPathD(smil, byId);
  if (d == null) return;
  final (int, double, int)? timing = _evalSmilTiming(smil, localTime, 2, null);
  if (timing == null) return;

  final List<ui.PathMetric> metrics = buildSvgUiPath(d)
      .computeMetrics()
      .toList();
  if (metrics.isEmpty) return;
  final ui.Tangent? tan = metrics.first.getTangentForOffset(
    metrics.first.length * timing.$2,
  );
  if (tan == null) return;

  final String translate =
      'translate(${tan.position.dx.toStringAsFixed(3)} '
      '${tan.position.dy.toStringAsFixed(3)})';
  final bool autoRotate = smil.getAttribute('rotate') == 'auto';
  final String tfStr = autoRotate
      ? '$translate rotate(${(-tan.angle * 180.0 / math.pi).toStringAsFixed(3)})'
      : translate;
  _appendSvgTransform(el, tfStr);
}
