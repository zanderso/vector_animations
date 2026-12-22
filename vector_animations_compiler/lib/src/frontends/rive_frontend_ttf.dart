// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'rive_frontend.dart';

typedef _SfntTableDir = ({
  int headOff,
  int hheaOff,
  int hmtxOff,
  int hmtxLen,
  int cmapOff,
  int fvarOff,
  int fvarLen,
  int avarOff,
  int avarLen,
  int hvarOff,
  int hvarLen,
  int gposOff,
  int gposLen,
});

_SfntTableDir _scanSfntTables(ByteData bd, int numTables) {
  int headOff = -1, hheaOff = -1, hmtxOff = -1, hmtxLen = 0, cmapOff = -1;
  int fvarOff = -1, fvarLen = 0, avarOff = -1, avarLen = 0;
  int hvarOff = -1, hvarLen = 0, gposOff = -1, gposLen = 0;
  final int byteLen = bd.lengthInBytes;
  for (int i = 0; i < numTables; i++) {
    final int rec = 12 + i * 16;
    final int tag = bd.getUint32(rec, Endian.big);
    final int off = bd.getUint32(rec + 8, Endian.big);
    final int len = bd.getUint32(rec + 12, Endian.big);
    if (off + len > byteLen) continue;
    switch (tag) {
      case 0x68656164: // 'head'
        headOff = off;
      case 0x68686561: // 'hhea'
        hheaOff = off;
      case 0x686D7478: // 'hmtx'
        hmtxOff = off;
        hmtxLen = len;
      case 0x636D6170: // 'cmap'
        cmapOff = off;
      case 0x66766172: // 'fvar'
        fvarOff = off;
        fvarLen = len;
      case 0x61766172: // 'avar'
        avarOff = off;
        avarLen = len;
      case 0x48564152: // 'HVAR'
        hvarOff = off;
        hvarLen = len;
      case 0x47504F53: // 'GPOS'
        gposOff = off;
        gposLen = len;
    }
  }
  return (
    headOff: headOff,
    hheaOff: hheaOff,
    hmtxOff: hmtxOff,
    hmtxLen: hmtxLen,
    cmapOff: cmapOff,
    fvarOff: fvarOff,
    fvarLen: fvarLen,
    avarOff: avarOff,
    avarLen: avarLen,
    hvarOff: hvarOff,
    hvarLen: hvarLen,
    gposOff: gposOff,
    gposLen: gposLen,
  );
}

({int subOff, int fmt}) _findBestCmapSubtable(ByteData bd, int cmapOff) {
  final int byteLen = bd.lengthInBytes;
  if (cmapOff + 4 > byteLen) return (subOff: -1, fmt: -1);
  final int subCount = bd.getUint16(cmapOff + 2, Endian.big);
  int bestSub = -1;
  int bestFmt = -1;
  for (int i = 0; i < subCount; i++) {
    final int rec = cmapOff + 4 + i * 8;
    if (rec + 8 > byteLen) break;
    final int plat = bd.getUint16(rec, Endian.big);
    final int enc = bd.getUint16(rec + 2, Endian.big);
    final int subOff = cmapOff + bd.getUint32(rec + 4, Endian.big);
    if (subOff + 4 > byteLen) continue;
    final int fmt = bd.getUint16(subOff, Endian.big);
    switch ((fmt, plat, enc)) {
      case (12, 0, _) || (12, 3, 10):
        return (subOff: subOff, fmt: 12);
      case (4, 0, _) || (4, 3, 1) when bestFmt < 4:
        bestSub = subOff;
        bestFmt = 4;
      default:
        break;
    }
  }
  return (subOff: bestSub, fmt: bestFmt);
}

({Uint32List starts, Uint32List ends, Uint32List glyphs})? _parseCmapFormat12(
  ByteData bd,
  int subOff,
) {
  if (subOff + 16 > bd.lengthInBytes) return null;
  final int nGroups = bd.getUint32(subOff + 12, Endian.big);
  final int maxGroups = (bd.lengthInBytes - (subOff + 16)) ~/ 12;
  final int count = nGroups < maxGroups ? nGroups : maxGroups;
  if (count <= 0) return null;
  final Uint32List starts = Uint32List(count);
  final Uint32List ends = Uint32List(count);
  final Uint32List glyphs = Uint32List(count);
  for (int g = 0; g < count; g++) {
    final int go = subOff + 16 + g * 12;
    starts[g] = bd.getUint32(go, Endian.big);
    ends[g] = bd.getUint32(go + 4, Endian.big);
    glyphs[g] = bd.getUint32(go + 8, Endian.big);
  }
  return (starts: starts, ends: ends, glyphs: glyphs);
}

({
  Uint16List starts,
  Uint16List ends,
  Int16List deltas,
  Uint16List rangeOffsets,
  int rangeOff,
})? _parseCmapFormat4(ByteData bd, int subOff) {
  if (subOff + 14 > bd.lengthInBytes) return null;
  final int segCount = bd.getUint16(subOff + 6, Endian.big) >> 1;
  final int endOff = subOff + 14;
  final int startOff = endOff + segCount * 2 + 2;
  final int deltaOff = startOff + segCount * 2;
  final int rangeOff = deltaOff + segCount * 2;
  if (segCount <= 0 || rangeOff + segCount * 2 > bd.lengthInBytes) return null;
  final Uint16List starts = Uint16List(segCount);
  final Uint16List ends = Uint16List(segCount);
  final Int16List deltas = Int16List(segCount);
  final Uint16List rangeOffsets = Uint16List(segCount);
  for (int s = 0; s < segCount; s++) {
    ends[s] = bd.getUint16(endOff + s * 2, Endian.big);
    starts[s] = bd.getUint16(startOff + s * 2, Endian.big);
    deltas[s] = bd.getInt16(deltaOff + s * 2, Endian.big);
    rangeOffsets[s] = bd.getUint16(rangeOff + s * 2, Endian.big);
  }
  return (
    starts: starts,
    ends: ends,
    deltas: deltas,
    rangeOffsets: rangeOffsets,
    rangeOff: rangeOff,
  );
}

/// Lightweight OpenType/TrueType horizontal advance-width reader (`head`,
/// `hhea`, `hmtx`, `cmap` format 4 & 12) for exact compile-time Flexbox text
/// measurement from embedded Rive font assets across the full Unicode range
/// (ASCII, Latin, Greek, Cyrillic, Arabic, CJK, Korean, and typographic
/// punctuation).
final class _TtfMetrics {
  _TtfMetrics._fmt12(
    this._unitsPerEm,
    this.ascentRatio,
    this.descentRatio,
    this._advances,
    this._f12Starts,
    this._f12Ends,
    this._f12StartGlyphs,
    this._hvar,
    this._gposKern,
  )   : _f4Starts = null,
        _f4Ends = null,
        _f4Deltas = null,
        _f4RangeOffsets = null,
        _f4RangeOffBase = 0,
        _f4Bytes = null;

  _TtfMetrics._fmt4(
    this._unitsPerEm,
    this.ascentRatio,
    this.descentRatio,
    this._advances,
    this._f4Starts,
    this._f4Ends,
    this._f4Deltas,
    this._f4RangeOffsets,
    this._f4RangeOffBase,
    this._f4Bytes,
    this._hvar,
    this._gposKern,
  )   : _f12Starts = null,
        _f12Ends = null,
        _f12StartGlyphs = null;

  final int _unitsPerEm;
  final double ascentRatio;
  final double descentRatio;
  final Uint16List _advances;
  final _TtfHvar? _hvar;
  final _TtfGposKern? _gposKern;

  // Format 12 sorted sequential map groups (full Unicode 0..0x10FFFF)
  final Uint32List? _f12Starts;
  final Uint32List? _f12Ends;
  final Uint32List? _f12StartGlyphs;

  // Format 4 sorted BMP segments (full BMP 0..0xFFFF)
  final Uint16List? _f4Starts;
  final Uint16List? _f4Ends;
  final Int16List? _f4Deltas;
  final Uint16List? _f4RangeOffsets;
  final int _f4RangeOffBase;
  final ByteData? _f4Bytes;

  static ({
    int upem,
    double ascRatio,
    double descRatio,
    Uint16List advances,
  })? _parseTtfHeaderAndAdvances(ByteData bd, _SfntTableDir dir) {
    final int byteLen = bd.lengthInBytes;
    if (dir.headOff < 0 ||
        dir.hheaOff < 0 ||
        dir.hmtxOff < 0 ||
        dir.cmapOff < 0) {
      return null;
    }
    if (dir.headOff + 20 > byteLen || dir.hheaOff + 36 > byteLen) return null;
    final int upem = bd.getUint16(dir.headOff + 18, Endian.big);
    final int hheaAsc = bd.getInt16(dir.hheaOff + 4, Endian.big);
    final int hheaDesc = bd.getInt16(dir.hheaOff + 6, Endian.big);
    final int numHMetrics = bd.getUint16(dir.hheaOff + 34, Endian.big);
    if (upem <= 0 || numHMetrics <= 0 || numHMetrics * 4 > dir.hmtxLen) {
      return null;
    }
    final Uint16List advances = Uint16List(numHMetrics);
    for (int i = 0; i < numHMetrics; i++) {
      advances[i] = bd.getUint16(dir.hmtxOff + i * 4, Endian.big);
    }
    return (
      upem: upem,
      ascRatio: hheaAsc > 0 ? hheaAsc / upem : 0.0,
      descRatio: hheaDesc < 0 ? (-hheaDesc) / upem : 0.0,
      advances: advances,
    );
  }

  static _TtfMetrics? tryParse(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final ByteData bd = ByteData.sublistView(bytes);
    final int sfnt = bd.getUint32(0, Endian.big);
    if (sfnt != 0x00010000 && sfnt != 0x4F54544F && sfnt != 0x74727565) {
      return null;
    }
    final int numTables = bd.getUint16(4, Endian.big);
    if (12 + numTables * 16 > bytes.length) return null;
    final _SfntTableDir dir = _scanSfntTables(bd, numTables);
    final header = _parseTtfHeaderAndAdvances(bd, dir);
    if (header == null) return null;
    final (:int subOff, :int fmt) = _findBestCmapSubtable(bd, dir.cmapOff);
    if (subOff < 0) return null;

    final _TtfHvar? hvar = (dir.fvarOff >= 0 && dir.hvarOff >= 0)
        ? _TtfHvar.tryParse(bd, dir)
        : null;
    final _TtfGposKern? gposKern = dir.gposOff >= 0
        ? _TtfGposKern.tryParse(bd, gposOff: dir.gposOff, gposLen: dir.gposLen)
        : null;

    if (fmt == 12) {
      final parsed = _parseCmapFormat12(bd, subOff);
      if (parsed == null) return null;
      return _TtfMetrics._fmt12(
        header.upem,
        header.ascRatio,
        header.descRatio,
        header.advances,
        parsed.starts,
        parsed.ends,
        parsed.glyphs,
        hvar,
        gposKern,
      );
    }
    if (fmt == 4) {
      final parsed = _parseCmapFormat4(bd, subOff);
      if (parsed == null) return null;
      return _TtfMetrics._fmt4(
        header.upem,
        header.ascRatio,
        header.descRatio,
        header.advances,
        parsed.starts,
        parsed.ends,
        parsed.deltas,
        parsed.rangeOffsets,
        parsed.rangeOff,
        bd,
        hvar,
        gposKern,
      );
    }
    return null;
  }

  /// Resolves the glyph ID for Unicode code point [cp] via O(log N) binary search.
  int glyphIdForCodePoint(int cp) {
    if (_f12Ends != null) return _lookupFmt12Glyph(cp);
    if (_f4Ends != null && cp >= 0 && cp <= 0xFFFF) return _lookupFmt4Glyph(cp);
    return 0;
  }

  static int _binarySearchSegment(List<int> starts, List<int> ends, int cp) {
    int lo = 0;
    int hi = ends.length - 1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      if (cp < starts[mid]) {
        hi = mid - 1;
      } else if (cp > ends[mid]) {
        lo = mid + 1;
      } else {
        return mid;
      }
    }
    return -1;
  }

  int _lookupFmt12Glyph(int cp) {
    final int mid = _binarySearchSegment(_f12Starts!, _f12Ends!, cp);
    return mid < 0 ? 0 : _f12StartGlyphs![mid] + (cp - _f12Starts[mid]);
  }

  int _lookupFmt4Glyph(int cp) {
    final int mid = _binarySearchSegment(_f4Starts!, _f4Ends!, cp);
    if (mid < 0) return 0;
    return _resolveFmt4SegmentGlyph(
      cp,
      mid,
      _f4Starts[mid],
      _f4Ends[mid],
      _f4Deltas![mid],
      _f4RangeOffsets![mid],
    );
  }

  int _resolveFmt4SegmentGlyph(
    int cp,
    int mid,
    int start,
    int end,
    int delta,
    int rangeOffset,
  ) {
    if (start == 0xFFFF && end == 0xFFFF) return 0;
    if (rangeOffset == 0) return (cp + delta) & 0xFFFF;
    final int idxOff =
        _f4RangeOffBase + mid * 2 + rangeOffset + (cp - start) * 2;
    final ByteData bd = _f4Bytes!;
    if (idxOff < 0 || idxOff + 2 > bd.lengthInBytes) return 0;
    final int rawGid = bd.getUint16(idxOff, Endian.big);
    return rawGid == 0 ? 0 : (rawGid + delta) & 0xFFFF;
  }

  double measureLineWidth(
    String line,
    double fontSize,
    double letterSpacing, {
    int fontWeight = 400,
    Map<int, double>? axisValues,
  }) {
    if (line.isEmpty) return 0.0;
    final double scale = fontSize / _unitsPerEm;
    final _TtfHvar? hvar = _hvar;
    final Float64List? regionScalars = hvar?.computeRegionScalars(
      wght: fontWeight.toDouble(),
      axisValues: axisValues,
    );
    final double weightBoost = (hvar == null && fontWeight > 400)
        ? (1.0 + ((fontWeight - 400).clamp(0, 500) / 500.0) * 0.085)
        : 1.0;
    final _TtfGposKern? gposKern = _gposKern;
    double total = 0.0;
    int count = 0;
    int prevGid = -1;
    for (final int cp in line.runes) {
      final int gid = glyphIdForCodePoint(cp);
      double adv =
          (gid < _advances.length ? _advances[gid] : _advances.last).toDouble();
      if (hvar != null && regionScalars != null) {
        adv += hvar.advanceDelta(gid, regionScalars);
      }
      if (prevGid >= 0 && gposKern != null) {
        total += gposKern.kernPair(prevGid, gid) * scale;
      }
      total += adv * scale * weightBoost;
      prevGid = gid;
      count++;
    }
    if (count > 1) {
      total += (count - 1) * letterSpacing;
    }
    return math.max(0.0, total);
  }
}

({List<int> tags, List<double> mins, List<double> defs, List<double> maxs})?
    _parseFvarAxes(ByteData bd, int fvarOff, int fvarLen) {
  if (fvarLen < 16) return null;
  final int axesRel = bd.getUint16(fvarOff + 4, Endian.big);
  final int axisCount = bd.getUint16(fvarOff + 8, Endian.big);
  final int axisSize = bd.getUint16(fvarOff + 10, Endian.big);
  if (axisCount == 0 || axisSize < 20) return null;
  if (fvarOff + axesRel + axisCount * axisSize > bd.lengthInBytes) return null;
  final List<int> tags = <int>[];
  final List<double> mins = <double>[];
  final List<double> defs = <double>[];
  final List<double> maxs = <double>[];
  for (int i = 0; i < axisCount; i++) {
    final int a = fvarOff + axesRel + i * axisSize;
    tags.add(bd.getUint32(a, Endian.big));
    mins.add(bd.getInt32(a + 4, Endian.big) / 65536.0);
    defs.add(bd.getInt32(a + 8, Endian.big) / 65536.0);
    maxs.add(bd.getInt32(a + 12, Endian.big) / 65536.0);
  }
  return (tags: tags, mins: mins, defs: defs, maxs: maxs);
}

({List<List<double>?> from, List<List<double>?> to}) _parseAvarSegments(
  ByteData bd,
  int avarOff,
  int avarLen,
  int axisCount,
) {
  final List<List<double>?> avarFrom =
      List<List<double>?>.filled(axisCount, null);
  final List<List<double>?> avarTo =
      List<List<double>?>.filled(axisCount, null);
  if (avarOff < 0 || avarLen < 8) return (from: avarFrom, to: avarTo);
  final int avAxisCount = bd.getUint16(avarOff + 6, Endian.big);
  int pos = avarOff + 8;
  final int avEnd = avarOff + avarLen;
  for (int i = 0; i < avAxisCount && i < axisCount; i++) {
    if (pos + 2 > avEnd) break;
    final int pairCount = bd.getUint16(pos, Endian.big);
    pos += 2;
    if (pos + pairCount * 4 > avEnd) break;
    if (pairCount < 2) {
      pos += pairCount * 4;
      continue;
    }
    final List<double> fm = <double>[];
    final List<double> to = <double>[];
    for (int p = 0; p < pairCount; p++) {
      fm.add(bd.getInt16(pos, Endian.big) / 16384.0);
      to.add(bd.getInt16(pos + 2, Endian.big) / 16384.0);
      pos += 4;
    }
    avarFrom[i] = fm;
    avarTo[i] = to;
  }
  return (from: avarFrom, to: avarTo);
}

double _remapAvarCoord(double norm, List<double> fm, List<double> to) {
  if (norm <= fm.first) return to.first;
  if (norm >= fm.last) return to.last;
  for (int i = 0; i + 1 < fm.length; i++) {
    if (norm >= fm[i] && norm <= fm[i + 1]) {
      final double span = fm[i + 1] - fm[i];
      return span > 1e-9
          ? to[i] + (to[i + 1] - to[i]) * ((norm - fm[i]) / span)
          : to[i];
    }
  }
  return norm;
}

/// OpenType `fvar` + `avar` + `HVAR` reader for exact variable-font horizontal
/// advance deltas (e.g. `Inter` `wght=600` matching HarfBuzz / `package:rive`).
final class _TtfHvar {
  _TtfHvar._(
    this._bd,
    this._axisTags,
    this._axisMin,
    this._axisDef,
    this._axisMax,
    this._avarFrom,
    this._avarTo,
    this._ivsOff,
    this._advMapOff,
    this._regionAxisCount,
    this._regionCount,
    this._regionListOff,
    this._subtableOffs,
  );

  final ByteData _bd;
  final List<int> _axisTags;
  final List<double> _axisMin;
  final List<double> _axisDef;
  final List<double> _axisMax;
  final List<List<double>?> _avarFrom;
  final List<List<double>?> _avarTo;
  final int _ivsOff;
  final int _advMapOff;
  final int _regionAxisCount;
  final int _regionCount;
  final int _regionListOff;
  final List<int> _subtableOffs;

  static _TtfHvar? tryParse(ByteData bd, _SfntTableDir dir) {
    if (dir.hvarLen < 20) return null;
    final axes = _parseFvarAxes(bd, dir.fvarOff, dir.fvarLen);
    if (axes == null) return null;
    final avar =
        _parseAvarSegments(bd, dir.avarOff, dir.avarLen, axes.tags.length);

    final int hvarOff = dir.hvarOff;
    final int ivsOff = hvarOff + bd.getUint32(hvarOff + 4, Endian.big);
    final int advMapRel = bd.getUint32(hvarOff + 8, Endian.big);
    if (ivsOff + 8 > bd.lengthInBytes) return null;
    final int regListOff = ivsOff + bd.getUint32(ivsOff + 2, Endian.big);
    if (regListOff + 4 > bd.lengthInBytes) return null;
    final int regAxisCount = bd.getUint16(regListOff, Endian.big);
    final int regCount = bd.getUint16(regListOff + 2, Endian.big);
    if (regListOff + 4 + regCount * regAxisCount * 6 > bd.lengthInBytes) {
      return null;
    }
    final int subCount = bd.getUint16(ivsOff + 6, Endian.big);
    if (ivsOff + 8 + subCount * 4 > bd.lengthInBytes) return null;
    final List<int> subOffs = <int>[
      for (int s = 0; s < subCount; s++)
        ivsOff + bd.getUint32(ivsOff + 8 + s * 4, Endian.big),
    ];
    final int advMapOff = advMapRel != 0 ? hvarOff + advMapRel : -1;
    return _TtfHvar._(
      bd,
      axes.tags,
      axes.mins,
      axes.defs,
      axes.maxs,
      avar.from,
      avar.to,
      ivsOff,
      advMapOff,
      regAxisCount,
      regCount,
      regListOff,
      subOffs,
    );
  }

  Float64List computeRegionScalars({
    required double wght,
    Map<int, double>? axisValues,
  }) {
    final Float64List coords = Float64List(_regionAxisCount);
    final int count = math.min(_regionAxisCount, _axisTags.length);
    for (int a = 0; a < count; a++) {
      coords[a] = _normalizeAxisCoord(a, wght, axisValues);
    }
    final Float64List scalars = Float64List(_regionCount);
    for (int r = 0; r < _regionCount; r++) {
      scalars[r] = _evalRegionScalar(r, coords);
    }
    return scalars;
  }

  double _normalizeAxisCoord(
    int a,
    double wght,
    Map<int, double>? axisValues,
  ) {
    final int tag = _axisTags[a];
    final double? userVal =
        axisValues?[tag] ?? (tag == 0x77676874 ? wght : null);
    if (userVal == null) return 0.0;
    final double minV = _axisMin[a];
    final double defV = _axisDef[a];
    final double maxV = _axisMax[a];
    final double clamped = userVal.clamp(minV, maxV);
    double norm = 0.0;
    if (clamped < defV && defV > minV) {
      norm = (clamped - defV) / (defV - minV);
    } else if (clamped > defV && maxV > defV) {
      norm = (clamped - defV) / (maxV - defV);
    }
    final List<double>? fm = _avarFrom[a];
    final List<double>? to = _avarTo[a];
    if (fm != null && to != null && fm.length >= 2) {
      return _remapAvarCoord(norm, fm, to);
    }
    return norm;
  }

  double _evalRegionScalar(int r, Float64List coords) {
    double s = 1.0;
    for (int a = 0; a < _regionAxisCount; a++) {
      final int p = _regionListOff + 4 + (r * _regionAxisCount + a) * 6;
      final double start = _bd.getInt16(p, Endian.big) / 16384.0;
      final double peak = _bd.getInt16(p + 2, Endian.big) / 16384.0;
      final double end = _bd.getInt16(p + 4, Endian.big) / 16384.0;
      final double c = coords[a];
      if (peak == 0.0 || c == peak) continue;
      if (start > peak || peak > end || (start < 0.0 && end > 0.0)) continue;
      if (c <= start || c >= end) return 0.0;
      s *= c < peak ? (c - start) / (peak - start) : (end - c) / (end - peak);
    }
    return s;
  }

  ({int outerIdx, int innerIdx})? _resolveDeltaSetIndices(int gid) {
    if (_advMapOff < 0 || _advMapOff + 4 > _bd.lengthInBytes) {
      return (outerIdx: 0, innerIdx: gid);
    }
    final int fmt = _bd.getUint8(_advMapOff);
    final int entryFmt = _bd.getUint8(_advMapOff + 1);
    final int innerBits = (entryFmt & 0x0F) + 1;
    final int entrySize = ((entryFmt >> 4) & 0x03) + 1;
    final int mapCount;
    final int dataStart;
    if (fmt == 0) {
      mapCount = _bd.getUint16(_advMapOff + 2, Endian.big);
      dataStart = _advMapOff + 4;
    } else if (fmt == 1 && _advMapOff + 6 <= _bd.lengthInBytes) {
      mapCount = _bd.getUint32(_advMapOff + 2, Endian.big);
      dataStart = _advMapOff + 6;
    } else {
      return null;
    }
    if (mapCount <= 0) return null;
    final int idx = gid < mapCount ? gid : mapCount - 1;
    final int eOff = dataStart + idx * entrySize;
    if (eOff + entrySize > _bd.lengthInBytes) return null;
    int packed = 0;
    for (int b = 0; b < entrySize; b++) {
      packed = (packed << 8) | _bd.getUint8(eOff + b);
    }
    return (
      outerIdx: packed >> innerBits,
      innerIdx: packed & ((1 << innerBits) - 1),
    );
  }

  double advanceDelta(int gid, Float64List regionScalars) {
    final indices = _resolveDeltaSetIndices(gid);
    if (indices == null) return 0.0;
    final int outerIdx = indices.outerIdx;
    final int innerIdx = indices.innerIdx;
    if (outerIdx < 0 || outerIdx >= _subtableOffs.length) return 0.0;
    final int sub = _subtableOffs[outerIdx];
    if (sub + 6 > _bd.lengthInBytes || sub < _ivsOff) return 0.0;
    final int itemCount = _bd.getUint16(sub, Endian.big);
    if (innerIdx < 0 || innerIdx >= itemCount) return 0.0;
    return _sumDeltaRow(sub, innerIdx, regionScalars);
  }

  double _sumDeltaRow(int sub, int innerIdx, Float64List regionScalars) {
    final int wordDeltaField = _bd.getUint16(sub + 2, Endian.big);
    final bool longWords = (wordDeltaField & 0x8000) != 0;
    final int shortCount = wordDeltaField & 0x7FFF;
    final int regIdxCount = _bd.getUint16(sub + 4, Endian.big);
    final int regArrOff = sub + 6;
    final int deltaStart = regArrOff + regIdxCount * 2;
    final int wideBytes = longWords ? 4 : 2;
    final int narrowBytes = longWords ? 2 : 1;
    final int rowBytes =
        shortCount * wideBytes + (regIdxCount - shortCount) * narrowBytes;
    final int rowOff = deltaStart + innerIdx * rowBytes;
    if (rowOff + rowBytes > _bd.lengthInBytes) return 0.0;

    double delta = 0.0;
    int pos = rowOff;
    for (int k = 0; k < regIdxCount; k++) {
      final int regIdx = _bd.getUint16(regArrOff + k * 2, Endian.big);
      final int d;
      if (k < shortCount) {
        d = longWords
            ? _bd.getInt32(pos, Endian.big)
            : _bd.getInt16(pos, Endian.big);
        pos += wideBytes;
      } else {
        d = longWords ? _bd.getInt16(pos, Endian.big) : _bd.getInt8(pos);
        pos += narrowBytes;
      }
      if (regIdx < regionScalars.length) {
        delta += d * regionScalars[regIdx];
      }
    }
    return delta;
  }
}

List<int>? _collectScriptKernLookups(
  ByteData bd,
  int scriptOff,
  int featureListOff,
  ({int featCount, int lookupCount}) limits,
) {
  if (scriptOff + 2 > bd.lengthInBytes) return null;
  final int defLangRel = bd.getUint16(scriptOff, Endian.big);
  if (defLangRel == 0) return null;
  final int lOff = scriptOff + defLangRel;
  if (lOff + 6 > bd.lengthInBytes) return null;
  final int fCount = bd.getUint16(lOff + 4, Endian.big);
  final Set<int> lkSet = <int>{};
  for (int j = 0; j < fCount; j++) {
    if (lOff + 6 + j * 2 + 2 > bd.lengthInBytes) break;
    final int fi = bd.getUint16(lOff + 6 + j * 2, Endian.big);
    if (fi >= limits.featCount) continue;
    _collectFeatureKernLookups(
      bd,
      featureListOff,
      fi,
      limits.lookupCount,
      lkSet,
    );
  }
  if (lkSet.isEmpty) return null;
  return lkSet.toList()..sort();
}

void _collectFeatureKernLookups(
  ByteData bd,
  int featureListOff,
  int fi,
  int lookupCount,
  Set<int> lkSet,
) {
  final int frec = featureListOff + 2 + fi * 6;
  if (frec + 6 > bd.lengthInBytes) return;
  if (bd.getUint32(frec, Endian.big) != 0x6B65726E) return; // 'kern'
  final int fOff = featureListOff + bd.getUint16(frec + 4, Endian.big);
  if (fOff + 4 > bd.lengthInBytes) return;
  final int lc = bd.getUint16(fOff + 2, Endian.big);
  for (int k = 0; k < lc; k++) {
    if (fOff + 4 + k * 2 + 2 > bd.lengthInBytes) break;
    final int li = bd.getUint16(fOff + 4 + k * 2, Endian.big);
    if (li < lookupCount) lkSet.add(li);
  }
}

({int start, int value})? _binarySearchRangeRecord(
  ByteData bd,
  int baseOff,
  int count,
  int gid,
) {
  int lo = 0;
  int hi = count - 1;
  while (lo <= hi) {
    final int mid = (lo + hi) >> 1;
    final int o = baseOff + mid * 6;
    if (o + 6 > bd.lengthInBytes) return null;
    final int s = bd.getUint16(o, Endian.big);
    final int e = bd.getUint16(o + 2, Endian.big);
    if (gid < s) {
      hi = mid - 1;
    } else if (gid > e) {
      lo = mid + 1;
    } else {
      return (start: s, value: bd.getUint16(o + 4, Endian.big));
    }
  }
  return null;
}

/// Minimal OpenType `GPOS` `kern` (PairPos Format 1 & Format 2, plus
/// ExtensionPos Type 9) reader for exact horizontal pair kerning matching
/// HarfBuzz / `package:rive`.
final class _TtfGposKern {
  _TtfGposKern._(this._bd, this._lookupListOff, this._kernLookupIndices);

  final ByteData _bd;
  final int _lookupListOff;
  final List<int> _kernLookupIndices;

  static _TtfGposKern? tryParse(
    ByteData bd, {
    required int gposOff,
    required int gposLen,
  }) {
    if (gposLen < 10 || gposOff + 10 > bd.lengthInBytes) return null;
    final int scriptListOff = gposOff + bd.getUint16(gposOff + 4, Endian.big);
    final int featureListOff = gposOff + bd.getUint16(gposOff + 6, Endian.big);
    final int lookupListOff = gposOff + bd.getUint16(gposOff + 8, Endian.big);
    if (scriptListOff + 2 > bd.lengthInBytes ||
        featureListOff + 2 > bd.lengthInBytes ||
        lookupListOff + 2 > bd.lengthInBytes) {
      return null;
    }
    final int scriptCount = bd.getUint16(scriptListOff, Endian.big);
    final limits = (
      featCount: bd.getUint16(featureListOff, Endian.big),
      lookupCount: bd.getUint16(lookupListOff, Endian.big),
    );
    final Map<int, List<int>> found = <int, List<int>>{};
    for (int i = 0; i < scriptCount; i++) {
      final int rec = scriptListOff + 2 + i * 6;
      if (rec + 6 > bd.lengthInBytes) break;
      final int tag = bd.getUint32(rec, Endian.big);
      if (tag != 0x44464C54 && tag != 0x6C61746E) continue; // 'DFLT' / 'latn'
      final int sOff = scriptListOff + bd.getUint16(rec + 4, Endian.big);
      final List<int>? lookups =
          _collectScriptKernLookups(bd, sOff, featureListOff, limits);
      if (lookups != null) found[tag] = lookups;
    }
    final List<int>? active = found[0x44464C54] ?? found[0x6C61746E];
    if (active == null || active.isEmpty) return null;
    return _TtfGposKern._(bd, lookupListOff, active);
  }

  int kernPair(int g1, int g2) {
    int total = 0;
    for (final int li in _kernLookupIndices) {
      final int? delta = _evalLookup(li, g1, g2);
      if (delta != null) total += delta;
    }
    return total;
  }

  int? _evalLookup(int li, int g1, int g2) {
    final int lPtrOff = _lookupListOff + 2 + li * 2;
    if (lPtrOff + 2 > _bd.lengthInBytes) return null;
    final int lOff = _lookupListOff + _bd.getUint16(lPtrOff, Endian.big);
    if (lOff + 6 > _bd.lengthInBytes) return null;
    final int lType = _bd.getUint16(lOff, Endian.big);
    final int stCount = _bd.getUint16(lOff + 4, Endian.big);
    for (int s = 0; s < stCount; s++) {
      final int sPtrOff = lOff + 6 + s * 2;
      if (sPtrOff + 2 > _bd.lengthInBytes) break;
      final int? delta = _evalPairPosSubtable(
          lOff + _bd.getUint16(sPtrOff, Endian.big), lType, g1, g2);
      if (delta != null) return delta;
    }
    return null;
  }

  int? _evalPairPosSubtable(int rawStOff, int lType, int g1, int g2) {
    int stOff = rawStOff;
    int actualType = lType;
    if (lType == 9) {
      if (stOff + 8 > _bd.lengthInBytes) return null;
      actualType = _bd.getUint16(stOff + 2, Endian.big);
      stOff = stOff + _bd.getUint32(stOff + 4, Endian.big);
    }
    if (actualType != 2 || stOff + 10 > _bd.lengthInBytes) return null;
    final int fmt = _bd.getUint16(stOff, Endian.big);
    final int covOff = stOff + _bd.getUint16(stOff + 2, Endian.big);
    final int? covIdx = _lookupCoverage(covOff, g1);
    if (covIdx == null) return null;
    final int vf1 = _bd.getUint16(stOff + 4, Endian.big);
    final int vf2 = _bd.getUint16(stOff + 6, Endian.big);
    final int s1 = _valueRecordSize(vf1);
    final int s2 = _valueRecordSize(vf2);
    if (fmt == 1) {
      return _evalPairPosFormat1(stOff, covIdx, g2, (vf1: vf1, s1: s1, s2: s2));
    }
    if (fmt == 2) {
      return _evalPairPosFormat2(stOff, g1, g2, (vf1: vf1, s1: s1, s2: s2));
    }
    return null;
  }

  int? _evalPairPosFormat1(
    int stOff,
    int covIdx,
    int g2,
    ({int vf1, int s1, int s2}) rec,
  ) {
    final int psPtrOff = stOff + 10 + covIdx * 2;
    if (psPtrOff + 2 > _bd.lengthInBytes) return null;
    final int psOff = stOff + _bd.getUint16(psPtrOff, Endian.big);
    if (psOff + 2 > _bd.lengthInBytes) return null;
    final int pvCount = _bd.getUint16(psOff, Endian.big);
    final int stride = 2 + rec.s1 + rec.s2;
    int lo = 0;
    int hi = pvCount - 1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      final int po = psOff + 2 + mid * stride;
      if (po + stride > _bd.lengthInBytes) break;
      final int sec = _bd.getUint16(po, Endian.big);
      if (g2 < sec) {
        hi = mid - 1;
      } else if (g2 > sec) {
        lo = mid + 1;
      } else {
        return _readXAdvance(po + 2, rec.vf1);
      }
    }
    return null;
  }

  int? _evalPairPosFormat2(
    int stOff,
    int g1,
    int g2,
    ({int vf1, int s1, int s2}) rec,
  ) {
    if (stOff + 16 > _bd.lengthInBytes) return null;
    final int cd1Off = stOff + _bd.getUint16(stOff + 8, Endian.big);
    final int cd2Off = stOff + _bd.getUint16(stOff + 10, Endian.big);
    final int c1Cnt = _bd.getUint16(stOff + 12, Endian.big);
    final int c2Cnt = _bd.getUint16(stOff + 14, Endian.big);
    final int c1 = _lookupClass(cd1Off, g1);
    final int c2 = _lookupClass(cd2Off, g2);
    if (c1 >= c1Cnt || c2 >= c2Cnt) return null;
    final int recOff = stOff + 16 + (c1 * c2Cnt + c2) * (rec.s1 + rec.s2);
    if (recOff + rec.s1 > _bd.lengthInBytes) return null;
    return _readXAdvance(recOff, rec.vf1);
  }

  int? _lookupCoverage(int covOff, int gid) {
    if (covOff + 4 > _bd.lengthInBytes) return null;
    final int fmt = _bd.getUint16(covOff, Endian.big);
    final int cnt = _bd.getUint16(covOff + 2, Endian.big);
    if (fmt == 1) {
      int lo = 0;
      int hi = cnt - 1;
      while (lo <= hi) {
        final int mid = (lo + hi) >> 1;
        final int o = covOff + 4 + mid * 2;
        if (o + 2 > _bd.lengthInBytes) return null;
        final int g = _bd.getUint16(o, Endian.big);
        if (gid < g) {
          hi = mid - 1;
        } else if (gid > g) {
          lo = mid + 1;
        } else {
          return mid;
        }
      }
      return null;
    }
    if (fmt == 2) {
      final hit = _binarySearchRangeRecord(_bd, covOff + 4, cnt, gid);
      return hit == null ? null : hit.value + (gid - hit.start);
    }
    return null;
  }

  int _lookupClass(int cdOff, int gid) {
    if (cdOff + 4 > _bd.lengthInBytes) return 0;
    final int fmt = _bd.getUint16(cdOff, Endian.big);
    if (fmt == 1) {
      if (cdOff + 6 > _bd.lengthInBytes) return 0;
      final int startGid = _bd.getUint16(cdOff + 2, Endian.big);
      final int cnt = _bd.getUint16(cdOff + 4, Endian.big);
      if (gid < startGid || gid >= startGid + cnt) return 0;
      final int o = cdOff + 6 + (gid - startGid) * 2;
      return o + 2 <= _bd.lengthInBytes ? _bd.getUint16(o, Endian.big) : 0;
    }
    if (fmt == 2) {
      final int cnt = _bd.getUint16(cdOff + 2, Endian.big);
      return _binarySearchRangeRecord(_bd, cdOff + 4, cnt, gid)?.value ?? 0;
    }
    return 0;
  }

  static int _valueRecordSize(int vf) {
    int bits = 0;
    for (int i = 0; i < 8; i++) {
      if ((vf & (1 << i)) != 0) bits++;
    }
    return bits * 2;
  }

  int _readXAdvance(int off, int vf) {
    if ((vf & 0x04) == 0) return 0;
    int p = off;
    if ((vf & 0x01) != 0) p += 2;
    if ((vf & 0x02) != 0) p += 2;
    if (p + 2 > _bd.lengthInBytes) return 0;
    return _bd.getInt16(p, Endian.big);
  }
}
