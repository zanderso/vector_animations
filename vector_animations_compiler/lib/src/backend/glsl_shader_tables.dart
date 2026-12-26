// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'glsl_shader_backend.dart';

// ---------------------------------------------------------------------------
// Emit compact `const` GPU data tables & shared dynamic evaluators
// ---------------------------------------------------------------------------

void _emitGlslArray<T>(
  StringBuffer out,
  String glslType,
  String name,
  List<T> rows,
  String Function(T row) formatRow, {
  bool trailingBlankLine = true,
  int perLine = 1,
}) {
  if (rows.isEmpty) return;
  out.writeln(
      'const $glslType $name[${rows.length}] = $glslType[${rows.length}](');
  for (int i = 0; i < rows.length; i++) {
    out.write(formatRow(rows[i]));
    if (i + 1 < rows.length) {
      out.write((i + 1) % perLine == 0 ? ',\n' : ',');
    } else {
      out.writeln(');');
    }
  }
  if (trailingBlankLine) out.writeln();
}

void _emitIvec2Table(StringBuffer out, String name, List<(int, int)> rows) {
  _emitGlslArray<(int, int)>(
    out,
    'ivec2',
    name,
    rows,
    ((int, int) r) => 'ivec2(${r.$1},${r.$2})',
    perLine: 4,
  );
}

void _emitVec4Table(
  StringBuffer out,
  String name,
  List<(double, double, double, double)> rows, {
  bool trailingBlankLine = true,
}) {
  _emitGlslArray<(double, double, double, double)>(
    out,
    'vec4',
    name,
    rows,
    ((double, double, double, double) r) =>
        'vec4(${_f(r.$1)},${_f(r.$2)},${_f(r.$3)},${_f(r.$4)})',
    trailingBlankLine: trailingBlankLine,
    perLine: 3,
  );
}

void _emitVec3Table(
  StringBuffer out,
  String name,
  List<(double, double, double)> rows, {
  bool trailingBlankLine = true,
}) {
  _emitGlslArray<(double, double, double)>(
    out,
    'vec3',
    name,
    rows,
    ((double, double, double) r) => 'vec3(${_f(r.$1)},${_f(r.$2)},${_f(r.$3)})',
    trailingBlankLine: trailingBlankLine,
    perLine: 4,
  );
}

void _emitVec2Table(
  StringBuffer out,
  String name,
  List<(double, double)> rows, {
  bool trailingBlankLine = true,
}) {
  _emitGlslArray<(double, double)>(
    out,
    'vec2',
    name,
    rows,
    ((double, double) r) => 'vec2(${_f(r.$1)},${_f(r.$2)})',
    trailingBlankLine: trailingBlankLine,
    perLine: 4,
  );
}

void _emitPackedIntTable(
  StringBuffer out,
  ({String glslType, String name, int perLine, String suffix}) spec,
  List<int> items,
) {
  out.writeln(
    'const ${spec.glslType} ${spec.name}[${items.length}] = '
    '${spec.glslType}[${items.length}](',
  );
  for (int i = 0; i < items.length; i++) {
    out.write('${items[i]}${spec.suffix}');
    if (i + 1 < items.length) {
      out.write((i + 1) % spec.perLine == 0 ? ',\n' : ',');
    } else {
      out.writeln(');');
    }
  }
}

void _emitConstTables(
  StringBuffer out,
  _EmitState st,
  List<int>? tileRanges,
  List<int>? tileItems,
) {
  _emitGeometryConstTables(out, st);
  _emitKeyframeConstTables(out, st);
  _emitVec4Table(out, 'MOTION_SAMP', st.motionSamples);
  if (tileRanges != null && tileItems != null && tileItems.isNotEmpty) {
    _emitPackedIntTable(
      out,
      (glslType: 'uint', name: 'TILE_RANGE', perLine: 16, suffix: 'u'),
      tileRanges,
    );
    _emitPackedIntTable(
      out,
      (glslType: 'int', name: 'TILE_ITEMS', perLine: 24, suffix: ''),
      tileItems,
    );
    out.writeln();
  }
}

bool _isAllLinearScalar(_EmitState st) => st.kfScalar.every(
      ((double, double, double, double) r) => r.$3 == 0.0 && r.$4 < 0.0,
    );

bool _isNoEaseScalar(_EmitState st) => st.kfScalar.every(
      ((double, double, double, double) r) => r.$4 < 0.0,
    );

bool _hasVec2Meta(_EmitState st) => st.kfVec2Meta.any(
      ((double, double) r) => r.$1 >= 0.0 || r.$2 >= 0.0,
    );

bool _isAllLinearMat(_EmitState st) => st.kfMatB.every(
      ((double, double, double, double) r) => r.$4 == 0.0,
    );

void _emitGeometryConstTables(StringBuffer out, _EmitState st) {
  _emitVec4Table(out, 'SEGS', st.segs);
  _emitVec2Table(out, 'SEG_LENS', st.segLens);
  if (st.usesPathTable && st.pathBBox.isNotEmpty) {
    _emitVec4Table(out, 'PATH_BBOX', st.pathBBox, trailingBlankLine: false);
    _emitGlslArray<(int, int, int, int)>(
      out,
      'ivec4',
      'PATH_META',
      st.pathMeta,
      ((int, int, int, int) r) => 'ivec4(${r.$1},${r.$2},${r.$3},${r.$4})',
      perLine: 3,
    );
  }
  _emitVec4Table(out, 'EASE', st.easeTable);
  _emitVec4Table(out, 'SPATIAL', st.spatialTable);
  _emitVec2Table(out, 'DASH_SPANS', st.dashSpans);
}

void _emitKeyframeConstTables(StringBuffer out, _EmitState st) {
  _emitScalarKeyframeTables(out, st);
  _emitVec2AndColorKeyframeTables(out, st);
  _emitMatAndMorphKeyframeTables(out, st);
}

void _emitScalarKeyframeTables(StringBuffer out, _EmitState st) {
  if (st.kfScalar.isEmpty) return;
  if (_isAllLinearScalar(st)) {
    _emitVec2Table(
      out,
      'KF_SCALAR',
      <(double, double)>[
        for (final (double f, double v, double _, double _) in st.kfScalar)
          (f, v),
      ],
    );
  } else if (_isNoEaseScalar(st)) {
    _emitVec3Table(
      out,
      'KF_SCALAR',
      <(double, double, double)>[
        for (final (double f, double v, double m, double _) in st.kfScalar)
          (f, v, m),
      ],
    );
  } else {
    _emitVec4Table(out, 'KF_SCALAR', st.kfScalar);
  }
  if (st.usedHoistedOpTr) {
    _emitIvec2Table(out, 'TR_SCALAR', st.scalarTrackRanges);
  }
  _emitIvec2Table(out, 'TR_PRE_S', st.preambleScalarRanges);
}

void _emitVec2AndColorKeyframeTables(StringBuffer out, _EmitState st) {
  if (st.kfVec2.isNotEmpty) {
    final bool hasMeta = _hasVec2Meta(st);
    _emitVec4Table(out, 'KF_VEC2', st.kfVec2, trailingBlankLine: !hasMeta);
    if (hasMeta) {
      _emitVec2Table(out, 'KF_VEC2_META', st.kfVec2Meta);
    }
    _emitIvec2Table(out, 'TR_PRE_V', st.preambleVec2Ranges);
  }
  if (st.kfColMeta.isNotEmpty) {
    _emitVec4Table(out, 'KF_COL_META', st.kfColMeta, trailingBlankLine: false);
    _emitGlslArray<int>(
      out,
      'vec4',
      'KF_COL_VAL',
      st.kfColVal,
      _argbVec4,
      perLine: 3,
    );
    _emitIvec2Table(out, 'TR_PRE_C', st.preambleColorRanges);
  }
}

void _emitMatAndMorphKeyframeTables(StringBuffer out, _EmitState st) {
  if (st.kfMatA.isNotEmpty) {
    _emitVec4Table(out, 'KF_MAT_A', st.kfMatA, trailingBlankLine: false);
    if (_isAllLinearMat(st)) {
      _emitVec3Table(
        out,
        'KF_MAT_B',
        <(double, double, double)>[
          for (final (double d, double tx, double ty, double _) in st.kfMatB)
            (d, tx, ty),
        ],
      );
    } else {
      _emitVec4Table(out, 'KF_MAT_B', st.kfMatB);
    }
    if (st.usedHoistedMatTr) {
      _emitIvec2Table(out, 'TR_MAT', st.matTrackRanges);
    }
  }
  if (st.kfMorph.isNotEmpty) {
    _emitVec4Table(out, 'KF_MORPH', st.kfMorph, trailingBlankLine: false);
    _emitVec2Table(out, 'MORPH_V', st.morphVerts);
  }
}

void _emitDynamicEvaluators(StringBuffer out, _EmitState st) {
  _emitTrackEvaluators(out, st);
  _emitPathEvaluators(out, st);
}

int _bsearchIters(int maxCount) {
  if (maxCount <= 2) return 1;
  return (maxCount - 1).bitLength.clamp(1, 12);
}

int _maxRangeLength(List<(int, int)> ranges, int fallbackLen) {
  if (ranges.isEmpty) return fallbackLen;
  int maxLen = 2;
  for (final (int _, int c) in ranges) {
    if (c > maxLen) maxLen = c;
  }
  return maxLen;
}

void _emitTrackEvaluators(StringBuffer out, _EmitState st) {
  _emitApplyInterpEvaluator(out, st);
  _emitScalarEvaluator(out, st);
  _emitVec2Evaluator(out, st);
  _emitColorEvaluator(out, st);
  _emitMatEvaluator(out, st);
  _emitMotionEvaluator(out, st);
}

void _emitApplyInterpEvaluator(StringBuffer out, _EmitState st) {
  final bool scalarUsesInterp =
      st.needsEvalScalar && !_isAllLinearScalar(st) && !_isNoEaseScalar(st);
  final bool vec2UsesInterp = st.needsEvalVec2 && _hasVec2Meta(st);
  final bool matUsesInterp = st.needsEvalMat && !_isAllLinearMat(st);
  final bool needsApplyInterp = scalarUsesInterp ||
      vec2UsesInterp ||
      st.needsEvalColor ||
      matUsesInterp ||
      st.needsEvalMorph ||
      st.needsEvalMorphStroke;
  if (!needsApplyInterp) return;
  if (st.easeTable.isNotEmpty) {
    out.writeln('''
float applyInterp(float rawT, int mode, int easeIdx) {
  if (mode == 1) return 0.0;
  if (mode == 2 && easeIdx >= 0) {
    vec4 e = EASE[easeIdx];
    return solveCubicY(rawT, e.x, e.y, e.z, e.w);
  }
  return rawT;
}
''');
  } else {
    out.writeln('''
float applyInterp(float rawT, int mode, int easeIdx) {
  return mode == 1 ? 0.0 : rawT;
}
''');
  }
}

void _emitScalarEvaluator(StringBuffer out, _EmitState st) {
  if (!st.needsEvalScalar) return;
  final int sIters = _bsearchIters(
    _maxRangeLength(st.scalarTrackRanges, st.kfScalar.length),
  );
  final bool allLinear = _isAllLinearScalar(st);
  final bool noEase = _isNoEaseScalar(st);
  final String rowType = allLinear ? 'vec2' : (noEase ? 'vec3' : 'vec4');
  final String interpStep = allLinear
      ? 't = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);'
      : (noEase
          ? 't = a.z > 0.5 ? 0.0 : clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);'
          : 'float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);\n'
              '    t = applyInterp(rawT, int(a.z + 0.5), int(floor(a.w + 0.5)));');
  out.writeln('''
float evalScalar(float f, int start, int count) {
  int lo = start;
  int hi = start + count - 1;
  for (int it = 0; it < $sIters; it++) {
    if (lo + 1 >= hi) break;
    int mid = (lo + hi) >> 1;
    if (KF_SCALAR[mid].x <= f) lo = mid; else hi = mid;
  }
  $rowType a = KF_SCALAR[lo];
  $rowType b = KF_SCALAR[hi];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    $interpStep
  }
  return mix(a.y, b.y, t);
}
''');
}

void _emitVec2Evaluator(StringBuffer out, _EmitState st) {
  if (!st.needsEvalVec2) return;
  final int vIters = _bsearchIters(st.kfVec2.length);
  final bool hasMeta = _hasVec2Meta(st);
  final String metaDecl = hasMeta ? '\n  vec2 meta = KF_VEC2_META[lo];' : '';
  final String vec2Interp = hasMeta
      ? 'float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);\n'
          '    t = applyInterp(rawT, int(a.w + 0.5), int(floor(meta.x + 0.5)));'
      : 't = a.w > 0.5 ? 0.0 : clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);';
  final String spatialBranch = hasMeta && st.spatialTable.isNotEmpty
      ? '''
  int spIdx = int(floor(meta.y + 0.5));
  if (spIdx >= 0 && t > 0.0 && t < 1.0) {
    vec4 sp = SPATIAL[spIdx];
    return evalSpatialCubic(a.yz, b.yz, sp.xy, sp.zw, t);
  }'''
      : '';
  out.writeln('''
vec2 evalVec2(float f, int start, int count) {
  int lo = start;
  int hi = start + count - 1;
  for (int it = 0; it < $vIters; it++) {
    if (lo + 1 >= hi) break;
    int mid = (lo + hi) >> 1;
    if (KF_VEC2[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_VEC2[lo];
  vec4 b = KF_VEC2[hi];$metaDecl
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    $vec2Interp
  }$spatialBranch
  return mix(a.yz, b.yz, t);
}
''');
}

void _emitColorEvaluator(StringBuffer out, _EmitState st) {
  if (!st.needsEvalColor) return;
  final int cIters = _bsearchIters(st.kfColMeta.length);
  out.writeln('''
vec4 evalColor(float f, int start, int count) {
  int lo = start;
  int hi = start + count - 1;
  for (int it = 0; it < $cIters; it++) {
    if (lo + 1 >= hi) break;
    int mid = (lo + hi) >> 1;
    if (KF_COL_META[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_COL_META[lo];
  vec4 b = KF_COL_META[hi];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, int(a.y + 0.5), int(floor(a.z + 0.5)));
  }
  return mix(KF_COL_VAL[lo], KF_COL_VAL[hi], t);
}
''');
}

void _emitMatEvaluator(StringBuffer out, _EmitState st) {
  if (!st.needsEvalMat) return;
  final int mIters = _bsearchIters(
    _maxRangeLength(st.matTrackRanges, st.kfMatA.length),
  );
  final bool allLinear = _isAllLinearMat(st);
  final String matBType = allLinear ? 'vec3' : 'vec4';
  final String matInterp = allLinear
      ? 't = clamp((f - aa.x) / max(ba.x - aa.x, 1e-5), 0.0, 1.0);'
      : 'int packed = int(floor(ab.w + 0.5));\n'
          '    int mode = packed & 3;\n'
          '    int easeIdx = (packed >> 2) - 1;\n'
          '    float rawT = clamp((f - aa.x) / max(ba.x - aa.x, 1e-5), 0.0, 1.0);\n'
          '    t = applyInterp(rawT, mode, easeIdx);';
  out.writeln('''
mat3 toMat3(vec4 a, vec2 tr) {
  return mat3(a.x, a.y, 0.0, a.z, a.w, 0.0, tr.x, tr.y, 1.0);
}
void evalMatOut(float f, int start, int count, out vec4 outA, out vec2 outB) {
  int lo = start;
  int hi = start + count - 1;
  for (int it = 0; it < $mIters; it++) {
    if (lo + 1 >= hi) break;
    int mid = (lo + hi) >> 1;
    if (KF_MAT_A[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 aa = KF_MAT_A[lo];
  $matBType ab = KF_MAT_B[lo];
  vec4 ba = KF_MAT_A[hi];
  $matBType bb = KF_MAT_B[hi];
  float t = 0.0;
  if (f >= ba.x) {
    t = 1.0;
  } else if (f > aa.x) {
    $matInterp
  }
  outA = mix(vec4(aa.y, aa.z, aa.w, ab.x), vec4(ba.y, ba.z, ba.w, bb.x), t);
  outB = mix(ab.yz, bb.yz, t);
}
mat3 evalMat(float f, int start, int count) {
  vec4 a;
  vec2 b;
  evalMatOut(f, start, count, a, b);
  return toMat3(a, b);
}
''');
}

void _emitMotionEvaluator(StringBuffer out, _EmitState st) {
  if (!st.needsEvalMotion) return;
  out.writeln('''
mat3 evalMotionMat(float progress, int start, int kSamples, bool autoOrient) {
  float s = clamp(progress, 0.0, 1.0) * float(kSamples);
  int idx = clamp(int(floor(s)), 0, kSamples - 1);
  float frac = clamp(s - float(idx), 0.0, 1.0);
  vec4 s0 = MOTION_SAMP[start + idx];
  vec4 s1 = MOTION_SAMP[start + idx + 1];
  vec2 pos = mix(s0.xy, s1.xy, frac);
  if (autoOrient) {
    vec2 tv = mix(s0.zw, s1.zw, frac);
    vec2 tanV = length(tv) > 1e-4 ? normalize(tv) : s0.zw;
    return mat3(tanV.x, tanV.y, 0.0, -tanV.y, tanV.x, 0.0, pos.x, pos.y, 1.0);
  }
  return mat3(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, pos.x, pos.y, 1.0);
}
''');
}

void _emitPathEvaluators(StringBuffer out, _EmitState st) {
  if (st.needsEvalFillSegs) {
    out.writeln('''
float evalFillSegs(vec2 p, int s, int e, bool evenOdd) {
  float d2 = 1e12;
  int wn = 0;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    segFillStep(p, sg.xy, sg.zw, d2, wn);
  }
  float sn = evenOdd ? (((wn & 1) != 0) ? -1.0 : 1.0) : ((wn != 0) ? -1.0 : 1.0);
  return sn * sqrt(d2);
}
''');
  }

  if (st.needsEvalStrokeSegs) {
    out.writeln('''
float evalStrokeSegs(vec2 p, int s, int e) {
  float d2 = 1e12;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    d2 = min(d2, segDist2(p, sg.xy, sg.zw));
  }
  return sqrt(d2);
}
''');
  }

  if (st.needsEvalStrokeSegsCap) {
    out.writeln('''
float evalStrokeSegsCap(vec2 p, int s, int e, float hw, int cap) {
  float sd = 1e5;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 d1 = sg.zw - sg.xy;
    float l1 = length(d1);
    if (l1 < 1e-3) continue;
    sd = min(sd, segCapSd(p, sg.xy, sg.zw, hw, cap));
    if (i + 1 < e) {
      vec4 nxt = SEGS[i + 1];
      vec2 d2 = nxt.zw - nxt.xy;
      float l2 = length(d2);
      if (length(nxt.xy - sg.zw) < 1e-2 && l2 > 1e-3) {
        if (dot(d1, d2) > -0.98 * l1 * l2) {
          sd = min(sd, length(p - sg.zw) - hw);
        }
      }
    }
  }
  return sd;
}
''');
  }

  if (st.needsEvalStrokeSegsMiter) {
    out.writeln('''
float evalStrokeSegsMiter(vec2 p, int s, int e, float hw, int cap, float miterLim) {
  float sd = 1e5;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    sd = min(sd, segCapSd(p, sg.xy, sg.zw, hw, cap));
    vec4 nxt = (i + 1 < e) ? SEGS[i + 1] : SEGS[s];
    if (length(sg.zw - nxt.xy) < 1e-2) {
      vec2 v = sg.zw;
      vec2 d1 = sg.zw - sg.xy;
      vec2 d2 = nxt.zw - nxt.xy;
      float l1 = length(d1);
      float l2 = length(d2);
      if (l1 > 1e-4 && l2 > 1e-4) {
        vec2 t1 = d1 / l1;
        vec2 t2 = d2 / l2;
        float cz = t1.x * t2.y - t1.y * t2.x;
        if (abs(cz) < 1e-3) {
          sd = min(sd, length(p - v) - hw);
        } else {
          float side = cz > 0.0 ? -1.0 : 1.0;
          vec2 n1 = vec2(-t1.y, t1.x) * side;
          vec2 n2 = vec2(-t2.y, t2.x) * side;
          vec2 bis = n1 + n2;
          float bLen = length(bis);
          float sinHalf = bLen * 0.5;
          float ratio = 1.0 / max(sinHalf, 1e-4);
          vec2 o1 = v + n1 * hw;
          vec2 o2 = v + n2 * hw;
          float backClip = max(-dot(p - v, t1), dot(p - v, t2));
          if (ratio <= miterLim) {
            float mSd = max(max(dot(p - o1, n1), dot(p - o2, n2)), backClip);
            sd = min(sd, mSd);
          } else if (bLen > 1e-4) {
            vec2 bn = bis / bLen;
            float bevSd = max(dot(p - o1, bn), backClip);
            sd = min(sd, bevSd);
          }
        }
      }
    }
  }
  return sd;
}
''');
  }

  if (st.needsEvalTrimSegs) {
    out.writeln('''
float evalTrimSegs(vec2 p, int s, int e, int lBase, float ts, float te, float toff) {
  float lo = clamp(min(ts, te), 0.0, 1.0);
  float hi = clamp(max(ts, te), 0.0, 1.0);
  if (hi - lo < 1e-4) return 1e5;
  float ns = lo + toff;
  float ne = hi + toff;
  float shift = floor(ns);
  ns -= shift;
  ne -= shift;
  float sw = ns;
  float ew = (ne <= 1.00001) ? min(ne, 1.0) : (ne - 1.0);
  bool full = (hi - lo) >= 0.999;
  float d2 = 1e12;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    d2 = min(d2, trimSegDist2(p, sg.xy, sg.zw, ln.x, ln.y, sw, ew, full));
  }
  return sqrt(d2);
}
''');
  }

  if (st.needsEvalDashSegs) {
    out.writeln('''
float evalDashSegs(vec2 p, int s, int e, int lBase, float dashLen, float period, float offset) {
  float d2 = 1e12;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    d2 = min(d2, dashSegDist2(p, sg.xy, sg.zw, ln.x, ln.y, dashLen, period, offset));
  }
  return sqrt(d2);
}
''');
  }

  if (st.needsEvalDashSegsButt) {
    out.writeln('''
float evalDashSegsButt(vec2 p, int s, int e, int lBase, float dashLen, float period, float offset, float hw) {
  float sd = 1e5;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    sd = min(sd, dashSegSdButt(p, sg.xy, sg.zw, ln.x, ln.y, dashLen, period, offset, hw));
  }
  return sd;
}
''');
  }

  _emitMultiDashEvaluators(out, st);

  if (st.needsEvalMorph) {
    out.writeln('''
float evalMorphPath(vec2 p, float f, int kfStart, int kfCount, int nVerts, bool evenOdd) {
  int lo = kfStart;
  int hi = kfStart + kfCount - 1;
  while (lo + 1 < hi) {
    int mid = (lo + hi) >> 1;
    if (KF_MORPH[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_MORPH[lo];
  vec4 b = KF_MORPH[hi];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, int(a.y + 0.5), int(floor(a.z + 0.5)));
  }
  int offA = int(a.w + 0.5);
  int offB = int(b.w + 0.5);
  float d2 = 1e12;
  int wn = 0;
  vec2 firstPt = mix(MORPH_V[offA], MORPH_V[offB], t);
  vec2 prev = firstPt;
  for (int vi = 1; vi < nVerts; vi++) {
    vec2 curr = mix(MORPH_V[offA + vi], MORPH_V[offB + vi], t);
    segFillStep(p, prev, curr, d2, wn);
    prev = curr;
  }
  if (nVerts > 2 && length(prev - firstPt) > 1e-3) {
    segFillStep(p, prev, firstPt, d2, wn);
  }
  float sn = evenOdd ? (((wn & 1) != 0) ? -1.0 : 1.0) : ((wn != 0) ? -1.0 : 1.0);
  return sn * sqrt(d2);
}
''');
  }

  if (st.needsEvalMorphStroke) {
    out.writeln('''
float evalMorphStroke(vec2 p, float f, int kfStart, int kfCount, int nVerts, bool closed, float hw, int cap) {
  int lo = kfStart;
  int hi = kfStart + kfCount - 1;
  while (lo + 1 < hi) {
    int mid = (lo + hi) >> 1;
    if (KF_MORPH[mid].x <= f) lo = mid; else hi = mid;
  }
  vec4 a = KF_MORPH[lo];
  vec4 b = KF_MORPH[hi];
  float t = 0.0;
  if (f >= b.x) {
    t = 1.0;
  } else if (f > a.x) {
    float rawT = clamp((f - a.x) / max(b.x - a.x, 1e-5), 0.0, 1.0);
    t = applyInterp(rawT, int(a.y + 0.5), int(floor(a.z + 0.5)));
  }
  int offA = int(a.w + 0.5);
  int offB = int(b.w + 0.5);
  float sd = 1e5;
  vec2 firstPt = mix(MORPH_V[offA], MORPH_V[offB], t);
  vec2 prev = firstPt;
  vec2 firstDir = vec2(0.0);
  vec2 lastDir = vec2(0.0);
  for (int vi = 1; vi < nVerts; vi++) {
    vec2 curr = mix(MORPH_V[offA + vi], MORPH_V[offB + vi], t);
    vec2 segD = curr - prev;
    float l1 = length(segD);
    if (l1 > 1e-3) {
      vec2 u1 = segD / l1;
      if (length(firstDir) < 0.5) firstDir = u1;
      if (cap != 1 && length(lastDir) > 0.5 && dot(lastDir, u1) > -0.95) {
        sd = min(sd, length(p - prev) - hw);
      }
      if (cap == 1) {
        sd = min(sd, sqrt(segDist2(p, prev, curr)) - hw);
      } else {
        sd = min(sd, segCapSd(p, prev, curr, hw, cap));
      }
      lastDir = u1;
      prev = curr;
    }
  }
  if (closed && nVerts > 2) {
    vec2 closeD = firstPt - prev;
    float cl = length(closeD);
    if (cl > 1e-3) {
      vec2 uc = closeD / cl;
      if (cap != 1 && length(lastDir) > 0.5 && dot(lastDir, uc) > -0.95) {
        sd = min(sd, length(p - prev) - hw);
      }
      if (cap == 1) {
        sd = min(sd, sqrt(segDist2(p, prev, firstPt)) - hw);
      } else {
        sd = min(sd, segCapSd(p, prev, firstPt, hw, cap));
      }
      lastDir = uc;
    }
    if (cap != 1 && length(lastDir) > 0.5 && length(firstDir) > 0.5 && dot(lastDir, firstDir) > -0.95) {
      sd = min(sd, length(p - firstPt) - hw);
    }
  }
  return sd;
}
''');
  }
}

void _emitMultiDashEvaluators(StringBuffer out, _EmitState st) {
  if (st.needsEvalDashMultiSegs) {
    out.writeln('''
float dashMultiSegDist2(vec2 p, vec2 a, vec2 b, float l0, float l1, int dStart, int dCount, float period, float offset) {
  float segLen = max(l1 - l0, 1e-5);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  float sProj = l0 + h * segLen;
  float kBase = floor((sProj + offset) / period);
  float best = 1e12;
  for (int dk = -1; dk <= 1; dk++) {
    float base = (kBase + float(dk)) * period - offset;
    for (int di = 0; di < dCount; di++) {
      vec2 sp = DASH_SPANS[dStart + di];
      float c0 = max(l0, base + sp.x);
      float c1 = min(l1, base + sp.y);
      if (c1 > c0) {
        vec2 qa = mix(a, b, (c0 - l0) / segLen);
        vec2 qb = mix(a, b, (c1 - l0) / segLen);
        best = min(best, segDist2(p, qa, qb));
      }
    }
  }
  return best;
}
float evalDashMultiSegs(vec2 p, int s, int e, int lBase, int dStart, int dCount, float period, float offset) {
  float d2 = 1e12;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    d2 = min(d2, dashMultiSegDist2(p, sg.xy, sg.zw, ln.x, ln.y, dStart, dCount, period, offset));
  }
  return sqrt(d2);
}
''');
  }

  if (st.needsEvalDashMultiSegsButt) {
    out.writeln('''
float dashMultiSegSdButt(vec2 p, vec2 a, vec2 b, float l0, float l1, int dStart, int dCount, float period, float offset, float hw) {
  float segLen = max(l1 - l0, 1e-5);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  float sProj = l0 + h * segLen;
  float kBase = floor((sProj + offset) / period);
  float best = 1e5;
  for (int dk = -1; dk <= 1; dk++) {
    float base = (kBase + float(dk)) * period - offset;
    for (int di = 0; di < dCount; di++) {
      vec2 sp = DASH_SPANS[dStart + di];
      float c0 = max(l0, base + sp.x);
      float c1 = min(l1, base + sp.y);
      if (c1 > c0) {
        vec2 qa = mix(a, b, (c0 - l0) / segLen);
        vec2 qb = mix(a, b, (c1 - l0) / segLen);
        best = min(best, segCapSd(p, qa, qb, hw, 0));
      }
    }
  }
  return best;
}
float evalDashMultiSegsButt(vec2 p, int s, int e, int lBase, int dStart, int dCount, float period, float offset, float hw) {
  float sd = 1e5;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    sd = min(sd, dashMultiSegSdButt(p, sg.xy, sg.zw, ln.x, ln.y, dStart, dCount, period, offset, hw));
  }
  return sd;
}
''');
  }

  if (st.needsEvalDashAnimSegs || st.needsEvalDashAnimSegsButt) {
    out.writeln('''
vec2 _animDashSpan(vec4 s01, vec4 s23, int idx) {
  if (idx == 0) return s01.xy;
  if (idx == 1) return s01.zw;
  if (idx == 2) return s23.xy;
  return s23.zw;
}
''');
  }

  if (st.needsEvalDashAnimSegs) {
    out.writeln('''
float dashAnimSegDist2(vec2 p, vec2 a, vec2 b, float l0, float l1, vec4 s01, vec4 s23, int nSpans, float period, float offset) {
  float segLen = max(l1 - l0, 1e-5);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  float sProj = l0 + h * segLen;
  float kBase = floor((sProj + offset) / period);
  float best = 1e12;
  for (int dk = -1; dk <= 1; dk++) {
    float base = (kBase + float(dk)) * period - offset;
    for (int di = 0; di < nSpans; di++) {
      vec2 sp = _animDashSpan(s01, s23, di);
      float c0 = max(l0, base + sp.x);
      float c1 = min(l1, base + sp.y);
      if (c1 > c0) {
        vec2 qa = mix(a, b, (c0 - l0) / segLen);
        vec2 qb = mix(a, b, (c1 - l0) / segLen);
        best = min(best, segDist2(p, qa, qb));
      }
    }
  }
  return best;
}
float evalDashAnimSegs(vec2 p, int s, int e, int lBase, vec4 s01, vec4 s23, int nSpans, float period, float offset) {
  float d2 = 1e12;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    d2 = min(d2, dashAnimSegDist2(p, sg.xy, sg.zw, ln.x, ln.y, s01, s23, nSpans, period, offset));
  }
  return sqrt(d2);
}
''');
  }

  if (st.needsEvalDashAnimSegsButt) {
    out.writeln('''
float dashAnimSegSdButt(vec2 p, vec2 a, vec2 b, float l0, float l1, vec4 s01, vec4 s23, int nSpans, float period, float offset, float hw) {
  float segLen = max(l1 - l0, 1e-5);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  float sProj = l0 + h * segLen;
  float kBase = floor((sProj + offset) / period);
  float best = 1e5;
  for (int dk = -1; dk <= 1; dk++) {
    float base = (kBase + float(dk)) * period - offset;
    for (int di = 0; di < nSpans; di++) {
      vec2 sp = _animDashSpan(s01, s23, di);
      float c0 = max(l0, base + sp.x);
      float c1 = min(l1, base + sp.y);
      if (c1 > c0) {
        vec2 qa = mix(a, b, (c0 - l0) / segLen);
        vec2 qb = mix(a, b, (c1 - l0) / segLen);
        best = min(best, segCapSd(p, qa, qb, hw, 0));
      }
    }
  }
  return best;
}
float evalDashAnimSegsButt(vec2 p, int s, int e, int lBase, vec4 s01, vec4 s23, int nSpans, float period, float offset, float hw) {
  float sd = 1e5;
  for (int i = s; i < e; i++) {
    vec4 sg = SEGS[i];
    vec2 ln = SEG_LENS[lBase + (i - s)];
    sd = min(sd, dashAnimSegSdButt(p, sg.xy, sg.zw, ln.x, ln.y, s01, s23, nSpans, period, offset, hw));
  }
  return sd;
}
''');
  }
}

typedef _GlslHelperDef = ({String name, List<String> deps, String code});

const Map<int, String> _kBlendCodeToFn = <int, String>{
  1: 'blendMultiply',
  2: 'blendScreen',
  3: 'blendPlus',
  4: 'blendOverlay',
  5: 'blendDarken',
  6: 'blendLighten',
  7: 'blendColorDodge',
  8: 'blendColorBurn',
  9: 'blendHardLight',
  10: 'blendSoftLight',
  11: 'blendDifference',
  12: 'blendExclusion',
  13: 'blendHue',
  14: 'blendSaturation',
  15: 'blendColor',
  16: 'blendLuminosity',
};

final RegExp _kGlslIdentRe = RegExp(r'\b[A-Za-z_]\w*\b');

String _buildBlendByModeGlsl(_EmitState st) {
  final List<int> codes = st.usedBlendModes.toList()..sort();
  final StringBuffer sb = StringBuffer()
    ..writeln('vec4 blendByMode(vec4 dst, vec4 src, float cov, int m) {');
  for (final int code in codes) {
    final String? fn = _kBlendCodeToFn[code];
    if (fn != null) {
      sb.writeln('  if (m == $code) return $fn(dst, src, cov);');
    }
  }
  sb
    ..writeln('  return blendOver(dst, src, cov);')
    ..writeln('}');
  return sb.toString();
}

void _expandActiveHelperDeps(Set<String> active) {
  bool changed = true;
  while (changed) {
    changed = false;
    for (final _GlslHelperDef h in _kGlslHelperDefs) {
      if (!active.contains(h.name)) continue;
      for (final String dep in h.deps) {
        if (active.add(dep)) changed = true;
      }
    }
  }
}

void _emitUsedCoreHelpers(
  StringBuffer out,
  String usedCode,
  _EmitState st,
) {
  final bool emitBlendDispatch =
      st.usedAdvancedBlends && usedCode.contains('blendByMode(');
  final String blendByModeCode =
      emitBlendDispatch ? _buildBlendByModeGlsl(st) : '';
  final String scanSrc =
      emitBlendDispatch ? '$usedCode\n$blendByModeCode' : usedCode;
  final Set<String> active = <String>{
    for (final RegExpMatch m in _kGlslIdentRe.allMatches(scanSrc)) m.group(0)!,
  };
  _expandActiveHelperDeps(active);

  for (final _GlslHelperDef h in _kGlslHelperDefs) {
    if (active.contains(h.name)) {
      out
        ..write(h.code)
        ..writeln();
    }
  }
  if (emitBlendDispatch) {
    out
      ..write(blendByModeCode)
      ..writeln();
  }
}

const List<_GlslHelperDef> _kGlslHelperDefs = <_GlslHelperDef>[
  (
    name: 'solveCubicY',
    deps: <String>[],
    code: r'''
float solveCubicY(float x, float x1, float y1, float x2, float y2) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  float cx = 3.0 * x1;
  float bx = 3.0 * (x2 - x1) - cx;
  float ax = 1.0 - cx - bx;
  float cy = 3.0 * y1;
  float by = 3.0 * (y2 - y1) - cy;
  float ay = 1.0 - cy - by;
  float t = x;
  for (int i = 0; i < 6; i++) {
    float ex = ((ax * t + bx) * t + cx) * t - x;
    float dx = (3.0 * ax * t + 2.0 * bx) * t + cx;
    if (abs(dx) < 1e-5) break;
    t = clamp(t - ex / dx, 0.0, 1.0);
  }
  return ((ay * t + by) * t + cy) * t;
}''',
  ),
  (
    name: 'evalSpatialCubic',
    deps: <String>[],
    code: r'''
vec2 evalSpatialCubic(vec2 p0, vec2 p3, vec2 outT, vec2 inT, float t) {
  float u = 1.0 - t;
  vec2 p1 = p0 + outT;
  vec2 p2 = p3 + inT;
  return u*u*u*p0 + 3.0*u*u*t*p1 + 3.0*u*t*t*p2 + t*t*t*p3;
}''',
  ),
  (
    name: 'trsMat',
    deps: <String>[],
    code: r'''
mat3 trsMat(vec2 pos, vec2 anc, vec2 scl, float rot) {
  float c = cos(rot);
  float s = sin(rot);
  float a = c * scl.x;
  float b = s * scl.x;
  float c2 = -s * scl.y;
  float d = c * scl.y;
  float tx = pos.x - (a * anc.x + c2 * anc.y);
  float ty = pos.y - (b * anc.x + d * anc.y);
  return mat3(a, b, 0.0, c2, d, 0.0, tx, ty, 1.0);
}''',
  ),
  (
    name: 'trsSkewMat',
    deps: <String>[],
    code: r'''
mat3 trsSkewMat(vec2 pos, vec2 anc, vec2 scl, float rot, float sk, float skAxis) {
  mat3 tPos = mat3(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, pos.x, pos.y, 1.0);
  float cr = cos(rot), sr = sin(rot);
  mat3 mRot = mat3(cr, sr, 0.0, -sr, cr, 0.0, 0.0, 0.0, 1.0);
  float ang = skAxis;
  float ca = cos(ang), sa = sin(ang);
  mat3 rA = mat3(ca, sa, 0.0, -sa, ca, 0.0, 0.0, 0.0, 1.0);
  mat3 rNegA = mat3(ca, -sa, 0.0, sa, ca, 0.0, 0.0, 0.0, 1.0);
  mat3 mSk = mat3(1.0, 0.0, 0.0, tan(sk), 1.0, 0.0, 0.0, 0.0, 1.0);
  mat3 mScl = mat3(scl.x, 0.0, 0.0, 0.0, scl.y, 0.0, 0.0, 0.0, 1.0);
  mat3 tAnc = mat3(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, -anc.x, -anc.y, 1.0);
  return tPos * mRot * rA * mSk * rNegA * mScl * tAnc;
}''',
  ),
  (
    name: 'invAffine',
    deps: <String>[],
    code: r'''
mat3 invAffine(mat3 m) {
  float a = m[0][0], b = m[0][1];
  float c = m[1][0], d = m[1][1];
  float tx = m[2][0], ty = m[2][1];
  float det = a * d - b * c;
  if (abs(det) < 1e-7) return mat3(0.0);
  float inv = 1.0 / det;
  float ia = d * inv;
  float ib = -b * inv;
  float ic = -c * inv;
  float id = a * inv;
  return mat3(ia, ib, 0.0, ic, id, 0.0, -(ia * tx + ic * ty), -(ib * tx + id * ty), 1.0);
}''',
  ),
  (
    name: 'sdRRect',
    deps: <String>[],
    code: r'''
float sdRRect(vec2 p, vec2 ctr, vec2 hs, float r) {
  vec2 q = abs(p - ctr) - hs + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}''',
  ),
  (
    name: 'sdEllipse',
    deps: <String>[],
    code: r'''
float sdEllipse(vec2 p, vec2 ab) {
  vec2 s = max(abs(ab), vec2(1e-4));
  vec2 q = p / s;
  float k0 = length(q);
  float k1 = length(q / s);
  return k0 * (k0 - 1.0) / max(k1, 1e-5);
}''',
  ),
  (
    name: 'sdPolystar',
    deps: <String>[],
    code: r'''
float sdPolystar(vec2 p, vec2 ctr, float pts, float outerR, float innerR, float rotRad, bool isStar) {
  float n = max(3.0, floor(pts + 0.5));
  vec2 d = p - ctr;
  float cr = cos(-rotRad), sr = sin(-rotRad);
  vec2 q = vec2(cr * d.x - sr * d.y, sr * d.x + cr * d.y);
  float sector = 6.2831853 / n;
  float halfSec = 0.5 * sector;
  float a = abs(mod(atan(q.x, -q.y) + halfSec, sector) - halfSec);
  vec2 fp = length(q) * vec2(sin(a), -cos(a));
  vec2 v0 = vec2(0.0, -outerR);
  float r1 = isStar ? innerR : (outerR * cos(halfSec));
  vec2 v1 = vec2(r1 * sin(halfSec), -r1 * cos(halfSec));
  vec2 e = v1 - v0;
  vec2 w = fp - v0;
  vec2 b = w - e * clamp(dot(w, e) / max(dot(e, e), 1e-6), 0.0, 1.0);
  float side = e.x * w.y - e.y * w.x;
  return (side >= 0.0 ? -1.0 : 1.0) * length(b);
}''',
  ),
  (
    name: 'sdTrimCircle',
    deps: <String>[],
    code: r'''
float sdTrimCircle(vec2 p, vec2 ctr, float r, float ts, float te, float toff) {
  float lo = clamp(min(ts, te), 0.0, 1.0);
  float hi = clamp(max(ts, te), 0.0, 1.0);
  if (hi - lo < 1e-4) return 1e5;
  vec2 q = p - ctr;
  float radial = abs(length(q) - r);
  if (hi - lo >= 0.999) return radial;
  float ns = lo + toff;
  float ne = hi + toff;
  float shift = floor(ns);
  ns -= shift;
  ne -= shift;
  float sw = ns;
  float ew = (ne <= 1.00001) ? min(ne, 1.0) : (ne - 1.0);
  float u = fract(atan(q.x, -q.y) / 6.2831853);
  bool inside = sw <= ew ? (u >= sw && u <= ew) : (u >= sw || u <= ew);
  if (inside) return radial;
  float a0 = sw * 6.2831853;
  float a1 = ew * 6.2831853;
  vec2 p0 = r * vec2(sin(a0), -cos(a0));
  vec2 p1 = r * vec2(sin(a1), -cos(a1));
  return min(length(q - p0), length(q - p1));
}''',
  ),
  (
    name: 'segDist2',
    deps: <String>[],
    code: r'''
float segDist2(vec2 p, vec2 a, vec2 b) {
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  vec2 d = pa - ba * h;
  return dot(d, d);
}''',
  ),
  (
    name: 'segCapSd',
    deps: <String>['segDist2'],
    code: r'''
float segCapSd(vec2 p, vec2 a, vec2 b, float hw, int cap) {
  if (cap == 1) return sqrt(segDist2(p, a, b)) - hw;
  vec2 ba = b - a;
  float len = length(ba);
  if (len < 1e-5) {
    return cap == 0 ? 1e5 : (max(abs(p.x - a.x), abs(p.y - a.y)) - hw);
  }
  vec2 dir = ba / len;
  vec2 rel = p - 0.5 * (a + b);
  float ext = cap == 2 ? hw : 0.0;
  vec2 q = abs(vec2(dot(rel, dir), dot(rel, vec2(-dir.y, dir.x)))) - vec2(0.5 * len + ext, hw);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
}''',
  ),
  (
    name: 'segFillStep',
    deps: <String>['segDist2'],
    code: r'''
void segFillStep(vec2 p, vec2 a, vec2 b, inout float d2, inout int wn) {
  d2 = min(d2, segDist2(p, a, b));
  if (a.y <= p.y) {
    if (b.y > p.y && ((b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)) > 0.0) {
      wn += 1;
    }
  } else {
    if (b.y <= p.y && ((b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)) < 0.0) {
      wn -= 1;
    }
  }
}''',
  ),
  (
    name: 'trimSegDist2',
    deps: <String>['segDist2'],
    code: r'''
float trimSegDist2(vec2 p, vec2 a, vec2 b, float l0, float l1, float s, float e, bool full) {
  if (full) return segDist2(p, a, b);
  float span = max(l1 - l0, 1e-5);
  float best = 1e12;
  if (s <= e) {
    float c0 = max(l0, s);
    float c1 = min(l1, e);
    if (c1 > c0) {
      vec2 pa = mix(a, b, (c0 - l0) / span);
      vec2 pb = mix(a, b, (c1 - l0) / span);
      best = min(best, segDist2(p, pa, pb));
    }
  } else {
    float c0 = max(l0, s);
    float c1 = min(l1, 1.0);
    if (c1 > c0) {
      vec2 pa = mix(a, b, (c0 - l0) / span);
      vec2 pb = mix(a, b, (c1 - l0) / span);
      best = min(best, segDist2(p, pa, pb));
    }
    float d0 = max(l0, 0.0);
    float d1 = min(l1, e);
    if (d1 > d0) {
      vec2 pa = mix(a, b, (d0 - l0) / span);
      vec2 pb = mix(a, b, (d1 - l0) / span);
      best = min(best, segDist2(p, pa, pb));
    }
  }
  return best;
}''',
  ),
  (
    name: 'dashSegDist2',
    deps: <String>['segDist2'],
    code: r'''
float dashSegDist2(vec2 p, vec2 a, vec2 b, float l0, float l1, float dashLen, float period, float offset) {
  float segLen = max(l1 - l0, 1e-5);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  float sProj = l0 + h * segLen;
  float kBase = floor((sProj + offset) / period);
  float best = 1e12;
  for (int dk = -1; dk <= 1; dk++) {
    float k = kBase + float(dk);
    float dStart = k * period - offset;
    float dEnd = dStart + dashLen;
    float c0 = max(l0, dStart);
    float c1 = min(l1, dEnd);
    if (c1 > c0) {
      vec2 qa = mix(a, b, (c0 - l0) / segLen);
      vec2 qb = mix(a, b, (c1 - l0) / segLen);
      best = min(best, segDist2(p, qa, qb));
    }
  }
  return best;
}''',
  ),
  (
    name: 'dashSegSdButt',
    deps: <String>['segCapSd'],
    code: r'''
float dashSegSdButt(vec2 p, vec2 a, vec2 b, float l0, float l1, float dashLen, float period, float offset, float hw) {
  float segLen = max(l1 - l0, 1e-5);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  float sProj = l0 + h * segLen;
  float kBase = floor((sProj + offset) / period);
  float best = 1e5;
  for (int dk = -1; dk <= 1; dk++) {
    float k = kBase + float(dk);
    float dStart = k * period - offset;
    float dEnd = dStart + dashLen;
    float c0 = max(l0, dStart);
    float c1 = min(l1, dEnd);
    if (c1 > c0) {
      vec2 qa = mix(a, b, (c0 - l0) / segLen);
      vec2 qb = mix(a, b, (c1 - l0) / segLen);
      best = min(best, segCapSd(p, qa, qb, hw, 0));
    }
  }
  return best;
}''',
  ),
  (
    name: 'covFill',
    deps: <String>[],
    code: r'''
float covFill(float sd, float aa) {
  float r = 0.75 * aa;
  return smoothstep(r, -r, sd);
}''',
  ),
  (
    name: 'covStroke',
    deps: <String>[],
    code: r'''
float covStroke(float dist, float hw, float aa) {
  float r = 0.75 * aa;
  return clamp(smoothstep(r, -r, dist - hw) - smoothstep(r, -r, dist + hw), 0.0, 1.0);
}''',
  ),
  (
    name: 'blendOver',
    deps: <String>[],
    code: r'''
vec4 blendOver(vec4 dst, vec4 src, float cov) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  vec3 sp = src.rgb * a;
  return vec4(sp + dst.rgb * (1.0 - a), a + dst.a * (1.0 - a));
}''',
  ),
  (
    name: 'blendMultiply',
    deps: <String>[],
    code: r'''
vec4 blendMultiply(vec4 dst, vec4 src, float cov) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  vec3 dstUnpremul = dst.a > 1e-4 ? dst.rgb / dst.a : vec3(0.0);
  vec3 blended = src.rgb * dstUnpremul;
  vec3 rgb = blended * a * dst.a + src.rgb * a * (1.0 - dst.a) + dst.rgb * (1.0 - a);
  return vec4(rgb, a + dst.a * (1.0 - a));
}''',
  ),
  (
    name: 'blendScreen',
    deps: <String>[],
    code: r'''
vec4 blendScreen(vec4 dst, vec4 src, float cov) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  vec3 sp = src.rgb * a;
  vec3 rgb = sp + dst.rgb - sp * dst.rgb;
  return vec4(rgb, a + dst.a * (1.0 - a));
}''',
  ),
  (
    name: 'blendPlus',
    deps: <String>[],
    code: r'''
vec4 blendPlus(vec4 dst, vec4 src, float cov) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  return clamp(vec4(dst.rgb + src.rgb * a, dst.a + a), 0.0, 1.0);
}''',
  ),
  (
    name: '_w3cComp',
    deps: <String>[],
    code: r'''
vec4 _w3cComp(vec4 dst, vec4 src, float cov, vec3 b) {
  float a = clamp(src.a * cov, 0.0, 1.0);
  vec3 rgb = b * a * dst.a + src.rgb * a * (1.0 - dst.a) + dst.rgb * (1.0 - a);
  return vec4(rgb, a + dst.a * (1.0 - a));
}''',
  ),
  (
    name: '_unpremul',
    deps: <String>[],
    code: r'''
vec3 _unpremul(vec4 c) {
  return c.a > 1e-4 ? clamp(c.rgb / c.a, 0.0, 1.0) : vec3(0.0);
}''',
  ),
  (
    name: '_blendHardLightCh',
    deps: <String>[],
    code: r'''
float _blendHardLightCh(float cb, float cs) {
  return cs <= 0.5 ? (cb * 2.0 * cs) : (1.0 - 2.0 * (1.0 - cb) * (1.0 - cs));
}''',
  ),
  (
    name: '_blendColorDodgeCh',
    deps: <String>[],
    code: r'''
float _blendColorDodgeCh(float cb, float cs) {
  if (cb <= 0.0) return 0.0;
  if (cs >= 1.0) return 1.0;
  return min(1.0, cb / max(1.0 - cs, 1e-5));
}''',
  ),
  (
    name: '_blendColorBurnCh',
    deps: <String>[],
    code: r'''
float _blendColorBurnCh(float cb, float cs) {
  if (cb >= 1.0) return 1.0;
  if (cs <= 0.0) return 0.0;
  return 1.0 - min(1.0, (1.0 - cb) / max(cs, 1e-5));
}''',
  ),
  (
    name: '_blendSoftLightCh',
    deps: <String>[],
    code: r'''
float _blendSoftLightCh(float cb, float cs) {
  if (cs <= 0.5) {
    return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb);
  }
  float d = cb <= 0.25 ? (((16.0 * cb - 12.0) * cb + 4.0) * cb) : sqrt(cb);
  return cb + (2.0 * cs - 1.0) * (d - cb);
}''',
  ),
  (
    name: '_w3cLum',
    deps: <String>[],
    code: 'float _w3cLum(vec3 c) { return dot(c, vec3(0.3, 0.59, 0.11)); }',
  ),
  (
    name: '_w3cSat',
    deps: <String>[],
    code:
        'float _w3cSat(vec3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }',
  ),
  (
    name: '_w3cClipColor',
    deps: <String>['_w3cLum'],
    code: r'''
vec3 _w3cClipColor(vec3 c) {
  float l = _w3cLum(c);
  float n = min(c.r, min(c.g, c.b));
  float x = max(c.r, max(c.g, c.b));
  if (n < 0.0) c = l + ((c - l) * l) / max(l - n, 1e-5);
  if (x > 1.0) c = l + ((c - l) * (1.0 - l)) / max(x - l, 1e-5);
  return clamp(c, 0.0, 1.0);
}''',
  ),
  (
    name: '_w3cSetLum',
    deps: <String>['_w3cLum', '_w3cClipColor'],
    code: r'''
vec3 _w3cSetLum(vec3 c, float l) {
  float d = l - _w3cLum(c);
  return _w3cClipColor(c + vec3(d));
}''',
  ),
  (
    name: '_w3cSetSat',
    deps: <String>[],
    code: r'''
vec3 _w3cSetSat(vec3 c, float s) {
  float mn = min(c.r, min(c.g, c.b));
  float mx = max(c.r, max(c.g, c.b));
  float delta = mx - mn;
  if (delta <= 1e-5) return vec3(0.0);
  return (c - vec3(mn)) * (s / delta);
}''',
  ),
  (
    name: 'blendOverlay',
    deps: <String>['_unpremul', '_blendHardLightCh', '_w3cComp'],
    code: r'''
vec4 blendOverlay(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  vec3 b = vec3(_blendHardLightCh(cs.r, cb.r), _blendHardLightCh(cs.g, cb.g), _blendHardLightCh(cs.b, cb.b));
  return _w3cComp(dst, src, cov, b);
}''',
  ),
  (
    name: 'blendDarken',
    deps: <String>['_w3cComp', '_unpremul'],
    code: r'''
vec4 blendDarken(vec4 dst, vec4 src, float cov) {
  return _w3cComp(dst, src, cov, min(_unpremul(dst), src.rgb));
}''',
  ),
  (
    name: 'blendLighten',
    deps: <String>['_w3cComp', '_unpremul'],
    code: r'''
vec4 blendLighten(vec4 dst, vec4 src, float cov) {
  return _w3cComp(dst, src, cov, max(_unpremul(dst), src.rgb));
}''',
  ),
  (
    name: 'blendColorDodge',
    deps: <String>['_unpremul', '_w3cComp', '_blendColorDodgeCh'],
    code: r'''
vec4 blendColorDodge(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  return _w3cComp(dst, src, cov, vec3(_blendColorDodgeCh(cb.r, cs.r), _blendColorDodgeCh(cb.g, cs.g), _blendColorDodgeCh(cb.b, cs.b)));
}''',
  ),
  (
    name: 'blendColorBurn',
    deps: <String>['_unpremul', '_w3cComp', '_blendColorBurnCh'],
    code: r'''
vec4 blendColorBurn(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  return _w3cComp(dst, src, cov, vec3(_blendColorBurnCh(cb.r, cs.r), _blendColorBurnCh(cb.g, cs.g), _blendColorBurnCh(cb.b, cs.b)));
}''',
  ),
  (
    name: 'blendHardLight',
    deps: <String>['_unpremul', '_w3cComp', '_blendHardLightCh'],
    code: r'''
vec4 blendHardLight(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  return _w3cComp(dst, src, cov, vec3(_blendHardLightCh(cb.r, cs.r), _blendHardLightCh(cb.g, cs.g), _blendHardLightCh(cb.b, cs.b)));
}''',
  ),
  (
    name: 'blendSoftLight',
    deps: <String>['_unpremul', '_w3cComp', '_blendSoftLightCh'],
    code: r'''
vec4 blendSoftLight(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  vec3 cs = src.rgb;
  return _w3cComp(dst, src, cov, vec3(_blendSoftLightCh(cb.r, cs.r), _blendSoftLightCh(cb.g, cs.g), _blendSoftLightCh(cb.b, cs.b)));
}''',
  ),
  (
    name: 'blendDifference',
    deps: <String>['_w3cComp', '_unpremul'],
    code: r'''
vec4 blendDifference(vec4 dst, vec4 src, float cov) {
  return _w3cComp(dst, src, cov, abs(_unpremul(dst) - src.rgb));
}''',
  ),
  (
    name: 'blendExclusion',
    deps: <String>['_unpremul', '_w3cComp'],
    code: r'''
vec4 blendExclusion(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, cb + src.rgb - 2.0 * cb * src.rgb);
}''',
  ),
  (
    name: 'blendHue',
    deps: <String>[
      '_unpremul',
      '_w3cComp',
      '_w3cSetLum',
      '_w3cSetSat',
      '_w3cSat',
      '_w3cLum',
    ],
    code: r'''
vec4 blendHue(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, _w3cSetLum(_w3cSetSat(src.rgb, _w3cSat(cb)), _w3cLum(cb)));
}''',
  ),
  (
    name: 'blendSaturation',
    deps: <String>[
      '_unpremul',
      '_w3cComp',
      '_w3cSetLum',
      '_w3cSetSat',
      '_w3cSat',
      '_w3cLum',
    ],
    code: r'''
vec4 blendSaturation(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, _w3cSetLum(_w3cSetSat(cb, _w3cSat(src.rgb)), _w3cLum(cb)));
}''',
  ),
  (
    name: 'blendColor',
    deps: <String>['_unpremul', '_w3cComp', '_w3cSetLum', '_w3cLum'],
    code: r'''
vec4 blendColor(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, _w3cSetLum(src.rgb, _w3cLum(cb)));
}''',
  ),
  (
    name: 'blendLuminosity',
    deps: <String>['_unpremul', '_w3cComp', '_w3cSetLum', '_w3cLum'],
    code: r'''
vec4 blendLuminosity(vec4 dst, vec4 src, float cov) {
  vec3 cb = _unpremul(dst);
  return _w3cComp(dst, src, cov, _w3cSetLum(cb, _w3cLum(src.rgb)));
}''',
  ),
];
