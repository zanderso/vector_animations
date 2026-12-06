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


import 'package:path_parsing/path_parsing.dart';
import 'package:xml/xml.dart';

abstract final class PathVerb {
  static const int moveTo = 0;
  static const int lineTo = 1;
  static const int quadTo = 2;
  static const int cubicTo = 3;
  static const int close = 4;
}

class _SmilPathCollector extends PathProxy {
  final List<int> verbs = <int>[];
  final List<double> coords = <double>[];

  @override
  void moveTo(double x, double y) {
    verbs.add(PathVerb.moveTo);
    coords.addAll(<double>[x, y]);
  }

  @override
  void lineTo(double x, double y) {
    verbs.add(PathVerb.lineTo);
    coords.addAll(<double>[x, y]);
  }

  @override
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    verbs.add(PathVerb.cubicTo);
    coords.addAll(<double>[x1, y1, x2, y2, x3, y3]);
  }

  @override
  void close() {
    verbs.add(PathVerb.close);
  }
}

(List<int>, List<double>) parseSvgPathData(String d) {
  final _SmilPathCollector collector = _SmilPathCollector();
  writeSvgPathDataToPath(d, collector);
  return (collector.verbs, collector.coords);
}

/// Evaluates SMIL animation elements in [svgSource] at [timeSec] seconds and
/// returns an equivalent static SVG XML string.
String evaluateSmilSvgSnapshot(String svgSource, double timeSec) {
  final XmlDocument doc = XmlDocument.parse(svgSource);
  final XmlElement root = doc.rootElement;
  final Map<String, XmlElement> byId = <String, XmlElement>{};
  for (final XmlElement el in root.descendants.whereType<XmlElement>()) {
    final String? id = el.getAttribute('id');
    if (id != null) byId[id] = el;
  }

  double? tryParseTime(String? raw) {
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

  double parseSec(String? raw, double fallback) =>
      tryParseTime(raw) ?? fallback;

  // Pre-resolve SMIL syncbase timings (`begin="id.begin+0.1s"`, `id.end+0.2s`)
  final Map<XmlElement, (double, double)> resolvedTimes =
      <XmlElement, (double, double)>{};
  final Map<String, (double, double)> resolvedById =
      <String, (double, double)>{};
  final List<XmlElement> allSmilEls = root.descendants
      .whereType<XmlElement>()
      .where(
        (XmlElement c) =>
            c.name.local == 'animate' ||
            c.name.local == 'animateTransform' ||
            c.name.local == 'animateMotion' ||
            c.name.local == 'set',
      )
      .toList();
  for (int iter = 0; iter < 16; iter++) {
    bool changed = false;
    for (final XmlElement sEl in allSmilEls) {
      final String? rawB = sEl.getAttribute('begin');
      double? best;
      if (rawB == null || rawB.trim().isEmpty) {
        best = 0.0;
      } else {
        for (final String part in rawB.split(';')) {
          final String p = part.trim();
          final double? direct = tryParseTime(p);
          if (direct != null) {
            if (best == null || direct < best) best = direct;
            continue;
          }
          final RegExpMatch? m = RegExp(
            r'^([A-Za-z_][\w-]*)\.(begin|end)\s*([+-]\s*[\d.]+(?:ms|s)?)?$',
            caseSensitive: false,
          ).firstMatch(p);
          if (m != null) {
            final (double, double)? ref = resolvedById[m.group(1)!];
            if (ref != null) {
              final double base =
                  m.group(2)!.toLowerCase() == 'begin' ? ref.$1 : ref.$2;
              final String? offRaw = m.group(3);
              final double delta = offRaw != null && offRaw.isNotEmpty
                  ? (tryParseTime(offRaw.replaceAll(RegExp(r'\s+'), '')) ?? 0.0)
                  : 0.0;
              final double t = base + delta;
              if (best == null || t < best) best = t;
            }
          }
        }
      }
      if (best == null) continue;
      final double dur = parseSec(sEl.getAttribute('dur'), 1.0);
      final double end = best + dur;
      final (double, double)? prev = resolvedTimes[sEl];
      if (prev == null ||
          (prev.$1 - best).abs() > 1e-6 ||
          (prev.$2 - end).abs() > 1e-6) {
        resolvedTimes[sEl] = (best, end);
        final String? id = sEl.getAttribute('id');
        if (id != null && id.isNotEmpty) resolvedById[id] = (best, end);
        changed = true;
      }
    }
    if (!changed) break;
  }

  double resolveBegin(XmlElement smil) =>
      resolvedTimes[smil]?.$1 ?? parseSec(smil.getAttribute('begin'), 0.0);

  double sampleBezier(double x, double x1, double y1, double x2, double y2) {
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    double lo = 0, hi = 1, t = x;
    for (int i = 0; i < 14; i++) {
      final double mt = 1 - t;
      final double bx =
          3 * mt * mt * t * x1 + 3 * mt * t * t * x2 + t * t * t;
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

  (int seg, double localT, int iterCount)? evalTiming(
    XmlElement smil,
    int numVals,
    List<double>? pacedWeights,
  ) {
    final double begin = resolveBegin(smil);
    final double dur = parseSec(smil.getAttribute('dur'), 1.0);
    final String? rcRaw = smil.getAttribute('repeatCount')?.trim();
    final bool indefinite = rcRaw == 'indefinite';
    final double? repeatCount =
        indefinite ? null : double.tryParse(rcRaw ?? '');
    final double totalDur = indefinite
        ? double.infinity
        : dur * (repeatCount ?? 1.0);
    final bool freeze = smil.getAttribute('fill') == 'freeze';
    final double local = timeSec - begin;
    if (local < 0) return null;
    if (!indefinite && !freeze && dur > 1e-6 && local >= totalDur) return null;

    int iterCount = 0;
    double frac = 0.0;
    if (dur > 1e-6) {
      if (indefinite) {
        iterCount = (local / dur).floor();
        frac = (local % dur) / dur;
      } else if (local >= totalDur) {
        final double totalIters = repeatCount ?? 1.0;
        iterCount = math.max(0, totalIters.ceil() - 1);
        final double rem = totalIters - iterCount;
        frac = rem.clamp(0.0, 1.0);
      } else {
        iterCount = (local / dur).floor();
        frac = ((local - iterCount * dur) / dur).clamp(0.0, 1.0);
      }
    }

    final String calcMode = smil.getAttribute('calcMode') ?? 'linear';
    final List<double> keyTimes = (smil.getAttribute('keyTimes') ?? '')
        .split(';')
        .map((String s) => double.tryParse(s.trim()))
        .whereType<double>()
        .toList();
    List<double> times;
    if (calcMode == 'paced' &&
        pacedWeights != null &&
        pacedWeights.length == numVals) {
      times = pacedWeights;
    } else if (keyTimes.length == numVals) {
      times = keyTimes;
    } else {
      times = List<double>.generate(
        numVals,
        (int i) => numVals > 1 ? i / (numVals - 1) : 0.0,
      );
    }
    final List<List<double>> splines = (smil.getAttribute('keySplines') ?? '')
        .split(';')
        .map(
          (String s) => RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)')
              .allMatches(s)
              .map((RegExpMatch m) => double.parse(m.group(0)!))
              .toList(),
        )
        .where((List<double> l) => l.length == 4)
        .toList();

    for (int i = 0; i + 1 < times.length; i++) {
      if (frac <= times[i + 1] || i == times.length - 2) {
        final double span = times[i + 1] - times[i];
        double lt =
            span > 1e-6 ? ((frac - times[i]) / span).clamp(0.0, 1.0) : 0.0;
        if (calcMode == 'discrete') {
          lt = lt >= 1.0 ? 1.0 : 0.0;
        } else if (calcMode == 'spline' && i < splines.length) {
          final List<double> sp = splines[i];
          lt = sampleBezier(lt, sp[0], sp[1], sp[2], sp[3]);
        }
        return (i, lt, iterCount);
      }
    }
    return (numVals - 2, 1.0, iterCount);
  }

  List<double> nums(String s) => RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)')
      .allMatches(s)
      .map((RegExpMatch m) => double.parse(m.group(0)!))
      .toList();

  String lerpHexColor(String a, String b, double t) {
    final int ca = parseCssColor(a) ?? 0xFFFFFFFF;
    final int cb = parseCssColor(b) ?? 0xFFFFFFFF;
    int ch(int sh) {
      final int va = (ca >>> sh) & 0xFF;
      final int vb = (cb >>> sh) & 0xFF;
      return (va + (vb - va) * t).round().clamp(0, 255);
    }

    final String r = ch(16).toRadixString(16).padLeft(2, '0');
    final String g = ch(8).toRadixString(16).padLeft(2, '0');
    final String bl = ch(0).toRadixString(16).padLeft(2, '0');
    return '#$r$g$bl';
  }

  String lerpPathD(String da, String db, double t) {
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

  final List<XmlElement> allEls =
      root.descendants.whereType<XmlElement>().toList();
  for (final XmlElement el in allEls) {
    final List<XmlElement> smilKids = el.childElements
        .where(
          (XmlElement c) =>
              c.name.local == 'animate' ||
              c.name.local == 'animateTransform' ||
              c.name.local == 'animateMotion' ||
              c.name.local == 'set',
        )
        .toList();

    for (final XmlElement smil in smilKids) {
      final String tag = smil.name.local;
      if (tag == 'set') {
        final double begin = resolveBegin(smil);
        final double dur = parseSec(smil.getAttribute('dur'), double.infinity);
        final String? attr = smil.getAttribute('attributeName');
        final String? to = smil.getAttribute('to');
        if (attr != null &&
            to != null &&
            timeSec >= begin &&
            timeSec < begin + dur) {
          el.setAttribute(attr, to);
        }
      } else if (tag == 'animate') {
        final String attr = smil.getAttribute('attributeName') ?? '';
        final List<String> vals = smil.getAttribute('values') != null
            ? smil
                .getAttribute('values')!
                .split(';')
                .map((String s) => s.trim())
                .where((String s) => s.isNotEmpty)
                .toList()
            : <String>[
                smil.getAttribute('from') ?? '0',
                smil.getAttribute('to') ?? '0',
              ];
        if (vals.length >= 2) {
          List<double>? paced;
          if (smil.getAttribute('calcMode') == 'paced' &&
              attr != 'd' &&
              attr != 'fill' &&
              attr != 'stroke') {
            final List<double> parsed =
                vals.map((String s) => double.tryParse(s) ?? 0.0).toList();
            double totalDist = 0.0;
            final List<double> cum = <double>[0.0];
            for (int i = 0; i + 1 < parsed.length; i++) {
              totalDist += (parsed[i + 1] - parsed[i]).abs();
              cum.add(totalDist);
            }
            if (totalDist > 1e-6) {
              paced = cum.map((double d) => d / totalDist).toList();
            }
          }
          final (int seg, double lt, int iterCount)? timing =
              evalTiming(smil, vals.length, paced);
          if (timing != null) {
            final (int seg, double lt, int iterCount) = timing;
            final String a = vals[seg];
            final String b = vals[seg + 1];
            if (attr == 'd') {
              el.setAttribute('d', lerpPathD(a, b, lt));
            } else if (attr == 'fill' || attr == 'stroke') {
              el.setAttribute(attr, lerpHexColor(a, b, lt));
            } else if (attr == 'stroke-dasharray') {
              final List<double> la = nums(a);
              final List<double> lb = nums(b);
              if (la.isNotEmpty && la.length == lb.length) {
                final List<String> outList = <String>[
                  for (int i = 0; i < la.length; i++)
                    (la[i] + (lb[i] - la[i]) * lt).toStringAsFixed(4),
                ];
                el.setAttribute(attr, outList.join(' '));
              }
            } else {
              final double va = double.tryParse(a) ?? 0.0;
              final double vb = double.tryParse(b) ?? 0.0;
              double outVal = va + (vb - va) * lt;
              if (smil.getAttribute('accumulate') == 'sum' && iterCount > 0) {
                final double lastV = double.tryParse(vals.last) ?? 0.0;
                outVal += lastV * iterCount;
              }
              el.setAttribute(attr, outVal.toStringAsFixed(4));
            }
          }
        }
      } else if (tag == 'animateTransform') {
        final String type = smil.getAttribute('type') ?? 'translate';
        final List<String> vals = smil.getAttribute('values') != null
            ? smil
                .getAttribute('values')!
                .split(';')
                .map((String s) => s.trim())
                .where((String s) => s.isNotEmpty)
                .toList()
            : <String>[
                smil.getAttribute('from') ?? '0',
                smil.getAttribute('to') ?? '0',
              ];
        if (vals.length >= 2) {
          final (int seg, double lt, int iterCount)? timing =
              evalTiming(smil, vals.length, null);
          if (timing != null) {
            final (int seg, double lt, int iterCount) = timing;
            final List<double> va = nums(vals[seg]);
            final List<double> vb = nums(vals[seg + 1]);
            final List<double> vlast = nums(vals.last);
            final bool accSum =
                smil.getAttribute('accumulate') == 'sum' && iterCount > 0;
            final int n = math.min(va.length, vb.length);
            final List<String> interp = <String>[
              for (int i = 0; i < n; i++)
                (va[i] +
                        (vb[i] - va[i]) * lt +
                        (accSum && i < vlast.length ? vlast[i] * iterCount : 0.0))
                    .toStringAsFixed(4),
            ];
            final String tfStr = '$type(${interp.join(' ')})';
            final String existing = el.getAttribute('transform') ?? '';
            el.setAttribute(
              'transform',
              existing.isEmpty ? tfStr : '$existing $tfStr',
            );
          }
        }
      } else if (tag == 'animateMotion') {
        final XmlElement? mpath = smil.childElements
            .where((XmlElement c) => c.name.local == 'mpath')
            .firstOrNull;
        final String? href = mpath?.getAttribute('href');
        final String? d = href != null && href.startsWith('#')
            ? byId[href.substring(1)]?.getAttribute('d')
            : smil.getAttribute('path');
        if (d != null) {
          final (int, double, int)? timing = evalTiming(smil, 2, null);
          if (timing != null) {
            final (_, double lt, _) = timing;
          final (List<int> verbs, List<double> coords) = parseSvgPathData(d);
          final ui.Path path = ui.Path();
          int ci = 0;
          for (final int v in verbs) {
            switch (v) {
              case PathVerb.moveTo:
                path.moveTo(coords[ci], coords[ci + 1]);
                ci += 2;
              case PathVerb.lineTo:
                path.lineTo(coords[ci], coords[ci + 1]);
                ci += 2;
              case PathVerb.quadTo:
                path.quadraticBezierTo(
                  coords[ci],
                  coords[ci + 1],
                  coords[ci + 2],
                  coords[ci + 3],
                );
                ci += 4;
              case PathVerb.cubicTo:
                path.cubicTo(
                  coords[ci],
                  coords[ci + 1],
                  coords[ci + 2],
                  coords[ci + 3],
                  coords[ci + 4],
                  coords[ci + 5],
                );
                ci += 6;
              case PathVerb.close:
                path.close();
            }
          }
          final List<ui.PathMetric> metrics = path.computeMetrics().toList();
          if (metrics.isNotEmpty) {
            final ui.Tangent? tan = metrics.first.getTangentForOffset(
              metrics.first.length * lt,
            );
            if (tan != null) {
              final double deg = -tan.angle * 180.0 / math.pi;
              final bool autoRotate = smil.getAttribute('rotate') == 'auto';
              final String tfStr = autoRotate
                  ? 'translate(${tan.position.dx.toStringAsFixed(3)} '
                      '${tan.position.dy.toStringAsFixed(3)}) '
                      'rotate(${deg.toStringAsFixed(3)})'
                  : 'translate(${tan.position.dx.toStringAsFixed(3)} '
                      '${tan.position.dy.toStringAsFixed(3)})';
              final String existing = el.getAttribute('transform') ?? '';
              el.setAttribute(
                'transform',
                existing.isEmpty ? tfStr : '$existing $tfStr',
              );
            }
          }
          }
        }
      }
      smil.remove();
    }
  }

  return doc.toXmlString();
}

int? parseCssColor(String? raw) {
  if (raw == null) return null;
  final String s = raw.trim().toLowerCase();
  if (s.startsWith('#')) {
    final String h = s.substring(1);
    if (h.length == 3) {
      final int r = int.parse(h[0] * 2, radix: 16);
      final int g = int.parse(h[1] * 2, radix: 16);
      final int b = int.parse(h[2] * 2, radix: 16);
      return 0xFF000000 | (r << 16) | (g << 8) | b;
    }
    if (h.length == 6) return 0xFF000000 | int.parse(h, radix: 16);
  }
  return switch (s) {
    'black' => 0xFF000000,
    'white' => 0xFFFFFFFF,
    'red' => 0xFFFF0000,
    'green' => 0xFF008000,
    'blue' => 0xFF0000FF,
    'yellow' => 0xFFFFFF00,
    'cyan' || 'aqua' => 0xFF00FFFF,
    'magenta' || 'fuchsia' => 0xFFFF00FF,
    'orange' => 0xFFFFA500,
    'purple' => 0xFF800080,
    'transparent' => 0x00000000,
    _ => null,
  };
}
