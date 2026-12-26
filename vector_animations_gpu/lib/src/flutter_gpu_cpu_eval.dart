// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_animation.dart';

typedef _Mat2D = (double, double, double, double, double, double);

@pragma('vm:prefer-inline')
_Mat2D _premulNodeLocal(Float32List nodeLocals, int lo, _Mat2D w) {
  final double l00 = nodeLocals[lo + 0];
  final double l01 = nodeLocals[lo + 1];
  final double l02 = nodeLocals[lo + 2];
  final double l10 = nodeLocals[lo + 4];
  final double l11 = nodeLocals[lo + 5];
  final double l12 = nodeLocals[lo + 6];
  return (
    l00 * w.$1 + l01 * w.$4,
    l00 * w.$2 + l01 * w.$5,
    l00 * w.$3 + l01 * w.$6 + l02,
    l10 * w.$1 + l11 * w.$4,
    l10 * w.$2 + l11 * w.$5,
    l10 * w.$3 + l11 * w.$6 + l12,
  );
}

@pragma('vm:prefer-inline')
double _repeaterAxisScale(double base, double k) => (base - 1.0).abs() > 1e-6
    ? math.pow(math.max(base, 1e-5), k).toDouble()
    : 1.0;

@pragma('vm:prefer-inline')
int _packRgba(double r, double g, double b, double a) {
  final int ia = (a * 255.0).round().clamp(0, 255);
  final int ir = (r * 255.0).round().clamp(0, 255);
  final int ig = (g * 255.0).round().clamp(0, 255);
  final int ib = (b * 255.0).round().clamp(0, 255);
  return (ia << 24) | (ir << 16) | (ig << 8) | ib;
}

@pragma('vm:prefer-inline')
int _clipTrackIndex(VgpuData d, int cid, int trackIdx) {
  if (cid < 0 || cid >= d.clipCount) return -1;
  final int ti = cid * d.clipTrackStride + trackIdx;
  return ti * 4 + 1 < d.trackHeaders.length && d.trackHeaders[ti * 4 + 1] > 0
      ? ti
      : -1;
}

(int idx0, int idx1, double u) _findMorphKeySpanCpu(
  VgpuData d,
  int trackIdx,
  double frame,
) {
  final int base = d.trackHeaders[trackIdx * 4];
  final int cnt = d.trackHeaders[trackIdx * 4 + 1];
  final int stride = d.trackHeaders[trackIdx * 4 + 3];
  final Float32List kf = d.keyframeFloats;
  if (cnt <= 1 || frame <= kf[base]) return (0, 0, 0.0);
  if (frame >= kf[base + (cnt - 1) * stride]) return (cnt - 1, cnt - 1, 0.0);
  int lo = 0;
  int hi = cnt - 1;
  while (lo + 1 < hi) {
    final int mid = (lo + hi) >> 1;
    if (kf[base + mid * stride] <= frame) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final int k0 = base + lo * stride;
  final int k1 = base + hi * stride;
  final double mode = kf[k0 + 1];
  if (mode < 0.5) return (lo, hi, 0.0);
  final double t0 = kf[k0];
  final double t1 = kf[k1];
  double u = t1 > t0 ? ((frame - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
  if (mode > 1.5) {
    u = _solveCubicEase(u, kf[k0 + 2], kf[k0 + 3], kf[k0 + 4], kf[k0 + 5]);
  }
  return (lo, hi, u);
}

(int k0, int k1, double u) _findKeyframeSpanCpu(
  VgpuData d,
  int trackIdx,
  double frame,
) {
  final int base = d.trackHeaders[trackIdx * 4];
  final int stride = d.trackHeaders[trackIdx * 4 + 3];
  final (int lo, int hi, double u) = _findMorphKeySpanCpu(d, trackIdx, frame);
  return (base + lo * stride, base + hi * stride, u);
}

(int k0, int k1, double u)? _resolveTrackKeySpan(
  VgpuData d,
  int trackIdx,
  double frame,
  int minOffset,
) {
  if (trackIdx < 0 || trackIdx * 4 + 3 >= d.trackHeaders.length) return null;
  final int base = d.trackHeaders[trackIdx * 4];
  final int cnt = d.trackHeaders[trackIdx * 4 + 1];
  if (cnt <= 0 || base + minOffset >= d.keyframeFloats.length) return null;
  return _findKeyframeSpanCpu(d, trackIdx, frame);
}

double _evalScalarTrack(
  VgpuData d,
  int trackIdx,
  double frame,
  double fallback,
) {
  final (int k0, int k1, double u)? span =
      _resolveTrackKeySpan(d, trackIdx, frame, 6);
  if (span == null) return fallback;
  final (int k0, int k1, double u) = span;
  final Float32List kf = d.keyframeFloats;
  return u == 0.0 ? kf[k0 + 6] : kf[k0 + 6] + (kf[k1 + 6] - kf[k0 + 6]) * u;
}

(double, double) _evalVec2Track(
  VgpuData d,
  int trackIdx,
  double frame,
  double fallbackX,
  double fallbackY,
) {
  final (int k0, int k1, double u)? span =
      _resolveTrackKeySpan(d, trackIdx, frame, 7);
  if (span == null) return (fallbackX, fallbackY);
  final (int k0, int k1, double u) = span;
  final Float32List kf = d.keyframeFloats;
  final double p0x = kf[k0 + 6];
  final double p0y = kf[k0 + 7];
  if (u == 0.0) return (p0x, p0y);
  final double p1x = kf[k1 + 6];
  final double p1y = kf[k1 + 7];
  final int vtype = d.trackHeaders[trackIdx * 4 + 2];
  if (vtype == 5 && k0 + 11 < kf.length) {
    final double outX = kf[k0 + 8];
    final double outY = kf[k0 + 9];
    final double inX = kf[k0 + 10];
    final double inY = kf[k0 + 11];
    if (outX * outX + outY * outY + inX * inX + inY * inY > 1e-8) {
      final double su = u.clamp(0.0, 1.0);
      final double mu = 1.0 - su;
      final double c1x = p0x + outX;
      final double c1y = p0y + outY;
      final double c2x = p1x + inX;
      final double c2y = p1y + inY;
      final double b0 = mu * mu * mu;
      final double b1 = 3.0 * mu * mu * su;
      final double b2 = 3.0 * mu * su * su;
      final double b3 = su * su * su;
      return (
        b0 * p0x + b1 * c1x + b2 * c2x + b3 * p1x,
        b0 * p0y + b1 * c1y + b2 * c2y + b3 * p1y,
      );
    }
  }
  return (p0x + (p1x - p0x) * u, p0y + (p1y - p0y) * u);
}

int _evalColorTrack(
  VgpuData d,
  int trackIdx,
  double frame,
  int fallbackArgb,
) {
  final (int k0, int k1, double u)? span =
      _resolveTrackKeySpan(d, trackIdx, frame, 9);
  if (span == null) return fallbackArgb;
  final (int k0, int k1, double u) = span;
  final Float32List kf = d.keyframeFloats;
  if (u == 0.0) {
    return _packRgba(kf[k0 + 6], kf[k0 + 7], kf[k0 + 8], kf[k0 + 9]);
  }
  return _packRgba(
    kf[k0 + 6] + (kf[k1 + 6] - kf[k0 + 6]) * u,
    kf[k0 + 7] + (kf[k1 + 7] - kf[k0 + 7]) * u,
    kf[k0 + 8] + (kf[k1 + 8] - kf[k0 + 8]) * u,
    kf[k0 + 9] + (kf[k1 + 9] - kf[k0 + 9]) * u,
  );
}

double _solveCubicEase(
  double x,
  double x1,
  double y1,
  double x2,
  double y2,
) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  if ((x1 - y1).abs() < 1e-5 && (x2 - y2).abs() < 1e-5) return x;
  final double ax = 3.0 * x1 - 3.0 * x2 + 1.0;
  final double bx = 3.0 * x2 - 6.0 * x1;
  final double cx = 3.0 * x1;
  double t = x;
  for (int i = 0; i < 6; i++) {
    final double xt = ((ax * t + bx) * t + cx) * t - x;
    final double dxt = (3.0 * ax * t + 2.0 * bx) * t + cx;
    if (dxt.abs() < 1e-6) break;
    t = (t - xt / dxt).clamp(0.0, 1.0);
  }
  final double mt = 1.0 - t;
  return 3.0 * mt * mt * t * y1 + 3.0 * mt * t * t * y2 + t * t * t;
}

extension _FlutterGpuCpuEvalExt on FlutterGpuRenderer {
  bool _hasMultiClipTrack(VgpuData d, int trackIdx) =>
      d.clipCount > 1 &&
      d.clipTrackStride > 0 &&
      trackIdx < d.clipTrackStride &&
      _activeClips.isNotEmpty;

  double _resolveTimeRemapFrame(
    VgpuData d,
    double mainFrame,
    int trTimeRemap,
    double timeSlot, {
    bool multiClip = true,
  }) {
    if (trTimeRemap < 0) return mainFrame - timeSlot;
    final double raw = (multiClip
            ? _evalMultiClipScalarTrack(d, trTimeRemap, mainFrame, 0.0)
            : _evalScalarTrack(d, trTimeRemap, mainFrame, 0.0)) *
        timeSlot;
    final double nearInt = raw.roundToDouble();
    return (raw - nearInt).abs() < 1e-3 ? nearInt : raw;
  }

  /// CPU host-buffer fallback mirroring `node_eval.comp`, `instance_eval.comp`,
  /// `morph_eval.comp`, and `skin_eval.comp` when `supportsCompute == false`.
  void _evaluateOnCpuAndUpload(
    VgpuData d,
    double mainFrame,
    _FrameViewport vp,
  ) {
    _evalNodesCpu(d, mainFrame);
    _evalInstancesCpu(d, mainFrame, vp);
    if (d.instanceCount > 0) {
      _instanceOutBuf!.overwrite(_cpuInstanceOut!.buffer.asByteData());
      _instanceOutBuf!.flush();
    }
    final int morphDispatchCount = d.morphVertMap.length ~/ 2;
    if (morphDispatchCount > 0) {
      _evalMorphVertsCpu(d, mainFrame, morphDispatchCount);
    }
    if (d.skinVertCount > 0) {
      _evalSkinVertsCpu(d);
    }
    if (morphDispatchCount > 0 || d.skinVertCount > 0) {
      _dynamicMorphVertBuf!.overwrite(_cpuMorphVerts!.buffer.asByteData());
      _dynamicMorphVertBuf!.flush();
    }
  }

  // cognitive_complexity:ignore Hot per-node CPU compute fallback kernel mirroring node_eval.comp; keep inline to avoid per-node call overhead.
  void _evalNodesCpu(VgpuData d, double mainFrame) {
    final Float32List nodeLocals = _cpuNodeLocals!;
    final Float32List nodes = d.nodeStatics;
    final Float32List motion = d.motionSamples;

    for (int ni = 0; ni < d.nodeCount; ni++) {
      final int nb = ni * 40;
      final int flags = _f2i(nodes[nb + 21]);
      final int motionCount = _f2i(nodes[nb + 22]);

      final int trPos = _f2i(nodes[nb + 24]);
      final int trPosX = _f2i(nodes[nb + 25]);
      final int trPosY = _f2i(nodes[nb + 26]);
      final int trAnchor = _f2i(nodes[nb + 27]);
      final int trScale = _f2i(nodes[nb + 28]);
      final int trScaleX = _f2i(nodes[nb + 29]);
      final int trScaleY = _f2i(nodes[nb + 30]);
      final int trRot = _f2i(nodes[nb + 31]);
      final int trSkew = _f2i(nodes[nb + 32]);
      final int trSkewAxis = _f2i(nodes[nb + 33]);
      final int trOpacity = _f2i(nodes[nb + 34]);
      final int trVisible = _f2i(nodes[nb + 35]);
      final int trAffine = _f2i(nodes[nb + 36]);
      final int trMotion = _f2i(nodes[nb + 37]);
      final int trSolo = _f2i(nodes[nb + 38]);
      final int trTimeRemap = _f2i(nodes[nb + 39]);

      final double f = _resolveTimeRemapFrame(
        d,
        mainFrame,
        trTimeRemap,
        nodes[nb + 18],
      );

      final double inFrame = nodes[nb + 10];
      final double outFrame = nodes[nb + 11];
      final double defaultVis = (flags & 1) != 0 ? 1.0 : 0.0;
      final bool baseVis = trVisible >= 0
          ? _evalMultiClipScalarTrack(d, trVisible, f, defaultVis) >= 0.5
          : ((flags & 1) != 0);
      final bool vis = baseVis && f >= inFrame && f < outFrame;

      final double opacity =
          _evalMultiClipScalarTrack(d, trOpacity, f, nodes[nb + 9])
              .clamp(0.0, 1.0);
      int soloChild = _f2i(nodes[nb + 23]);
      if (trSolo >= 0) {
        soloChild =
            _evalMultiClipScalarTrack(d, trSolo, f, soloChild.toDouble())
                .round();
      }

      double r00 = 1.0, r01 = 0.0, r02 = 0.0;
      double r10 = 0.0, r11 = 1.0, r12 = 0.0;

      if (motionCount > 0 && trMotion >= 0) {
        final double mp =
            _evalMultiClipScalarTrack(d, trMotion, f, 0.0).clamp(0.0, 1.0);
        final double fIdx = mp * (motionCount - 1);
        final int i0 = fIdx.floor().clamp(0, motionCount - 1);
        final int i1 = math.min(i0 + 1, motionCount - 1);
        final double frac = fIdx - i0;
        final int mBase = nodes[nb + 19].round();
        final int o0 = (mBase + i0) * 4;
        final int o1 = (mBase + i1) * 4;
        r02 = motion[o0] + (motion[o1] - motion[o0]) * frac;
        r12 = motion[o0 + 1] + (motion[o1 + 1] - motion[o0 + 1]) * frac;
        if ((flags & 4) != 0) {
          final double a0 = motion[o0 + 2];
          double da = motion[o1 + 2] - a0;
          if (da > math.pi) da -= 2.0 * math.pi;
          if (da < -math.pi) da += 2.0 * math.pi;
          final double ang = -(a0 + da * frac);
          final double c = math.cos(ang);
          final double s = math.sin(ang);
          r00 = c;
          r01 = -s;
          r10 = s;
          r11 = c;
        }
      }

      final bool hasAffine = ((flags & 2) != 0) || trAffine >= 0;
      if (hasAffine) {
        double a = nodes[nb + 12];
        double b = nodes[nb + 13];
        double c = nodes[nb + 14];
        double dd = nodes[nb + 15];
        double tx = nodes[nb + 16];
        double ty = nodes[nb + 17];
        if (trAffine >= 0 && trAffine * 4 + 3 < d.trackHeaders.length) {
          final (int k0, int k1, double u) =
              _findKeyframeSpanCpu(d, trAffine, f);
          final Float32List kf = d.keyframeFloats;
          a = kf[k0 + 6] + (kf[k1 + 6] - kf[k0 + 6]) * u;
          b = kf[k0 + 7] + (kf[k1 + 7] - kf[k0 + 7]) * u;
          c = kf[k0 + 8] + (kf[k1 + 8] - kf[k0 + 8]) * u;
          dd = kf[k0 + 9] + (kf[k1 + 9] - kf[k0 + 9]) * u;
          tx = kf[k0 + 10] + (kf[k1 + 10] - kf[k0 + 10]) * u;
          ty = kf[k0 + 11] + (kf[k1 + 11] - kf[k0 + 11]) * u;
        }
        final double n00 = r00 * a + r01 * b;
        final double n01 = r00 * c + r01 * dd;
        final double n02 = r00 * tx + r01 * ty + r02;
        final double n10 = r10 * a + r11 * b;
        final double n11 = r10 * c + r11 * dd;
        final double n12 = r10 * tx + r11 * ty + r12;
        r00 = n00;
        r01 = n01;
        r02 = n02;
        r10 = n10;
        r11 = n11;
        r12 = n12;
      } else {
        var (double px, double py) =
            _evalMultiClipVec2Track(d, trPos, f, nodes[nb + 0], nodes[nb + 1]);
        if (trPosX >= 0) px = _evalMultiClipScalarTrack(d, trPosX, f, px);
        if (trPosY >= 0) py = _evalMultiClipScalarTrack(d, trPosY, f, py);
        final (double ax, double ay) = _evalMultiClipVec2Track(
            d, trAnchor, f, nodes[nb + 2], nodes[nb + 3]);
        var (double sx, double sy) = _evalMultiClipVec2Track(
            d, trScale, f, nodes[nb + 4], nodes[nb + 5]);
        if (trScaleX >= 0) sx = _evalMultiClipScalarTrack(d, trScaleX, f, sx);
        if (trScaleY >= 0) sy = _evalMultiClipScalarTrack(d, trScaleY, f, sy);
        final double rot =
            _evalMultiClipScalarTrack(d, trRot, f, nodes[nb + 6]);
        final double skw =
            _evalMultiClipScalarTrack(d, trSkew, f, nodes[nb + 7]);
        final double skwAx =
            _evalMultiClipScalarTrack(d, trSkewAxis, f, nodes[nb + 8]);

        final double cr = math.cos(rot);
        final double sr = math.sin(rot);
        double m00 = cr, m01 = -sr, m02 = px;
        double m10 = sr, m11 = cr, m12 = py;

        if (skw.abs() > 1e-6) {
          final double ca = math.cos(skwAx);
          final double sa = math.sin(skwAx);
          final double t = math.tan(skw);
          final double s00 = 1.0 - ca * sa * t;
          final double s01 = ca * ca * t;
          final double s10 = -sa * sa * t;
          final double s11 = 1.0 + ca * sa * t;
          final double t00 = m00 * s00 + m01 * s10;
          final double t01 = m00 * s01 + m01 * s11;
          final double t10 = m10 * s00 + m11 * s10;
          final double t11 = m10 * s01 + m11 * s11;
          m00 = t00;
          m01 = t01;
          m10 = t10;
          m11 = t11;
        }

        // * S(sx, sy) * T(-ax, -ay)
        final double o00 = m00 * sx;
        final double o01 = m01 * sy;
        final double o02 = m00 * (-sx * ax) + m01 * (-sy * ay) + m02;
        final double o10 = m10 * sx;
        final double o11 = m11 * sy;
        final double o12 = m10 * (-sx * ax) + m11 * (-sy * ay) + m12;

        final double n00 = r00 * o00 + r01 * o10;
        final double n01 = r00 * o01 + r01 * o11;
        final double n02 = r00 * o02 + r01 * o12 + r02;
        final double n10 = r10 * o00 + r11 * o10;
        final double n11 = r10 * o01 + r11 * o11;
        final double n12 = r10 * o02 + r11 * o12 + r12;
        r00 = n00;
        r01 = n01;
        r02 = n02;
        r10 = n10;
        r11 = n11;
        r12 = n12;
      }

      final int packedFlags = (vis ? 1 : 0) | ((soloChild & 0x7FFF) << 1);
      final int lo = ni * 8;
      nodeLocals[lo + 0] = r00;
      nodeLocals[lo + 1] = r01;
      nodeLocals[lo + 2] = r02;
      nodeLocals[lo + 3] = opacity;
      nodeLocals[lo + 4] = r10;
      nodeLocals[lo + 5] = r11;
      nodeLocals[lo + 6] = r12;
      nodeLocals[lo + 7] = _i2f(packedFlags);
    }
  }

  // cognitive_complexity:ignore Hot per-instance CPU compute fallback kernel mirroring instance_eval.comp; keep inline to avoid per-instance call overhead.
  void _evalInstancesCpu(VgpuData d, double mainFrame, _FrameViewport vp) {
    final Float32List nodeLocals = _cpuNodeLocals!;
    final Float32List instOut = _cpuInstanceOut!;
    final Float32List nodes = d.nodeStatics;
    final Float32List draws = d.drawDefs;
    final Float32List reps = d.repeaterDefs;

    for (int di = 0; di < d.instanceCount; di++) {
      final int ob = di * 24;
      if (di == 0) {
        instOut.fillRange(0, 24, 0.0);
        instOut[0] = vp.scaleX;
        instOut[2] = vp.offsetX;
        instOut[3] = 1.0;
        instOut[5] = vp.scaleY;
        instOut[6] = vp.offsetY;
        instOut[7] = 1.0;
        instOut.fillRange(8, 12, 1.0);
        instOut[17] = 1.0;
        instOut[20] = -1.0;
        continue;
      }

      final int db = di * 36;
      final int nodeIdx = _f2i(draws[db + 16]);
      final int repIdx = _f2i(draws[db + 17]);
      final int copyIdx = _f2i(draws[db + 18]);
      final int packedMeta = _f2i(draws[db + 19]);

      _Mat2D w = (1.0, 0.0, 0.0, 0.0, 1.0, 0.0);
      double alpha = 1.0;
      bool visible = true;
      double f = mainFrame;

      if (repIdx >= 0 && repIdx * 16 + 15 < reps.length) {
        final int rb = repIdx * 16;
        final double copies =
            _evalMultiClipScalarTrack(d, _f2i(reps[rb + 11]), f, reps[rb + 0])
                .roundToDouble();
        final double off =
            _evalMultiClipScalarTrack(d, _f2i(reps[rb + 12]), f, reps[rb + 1]);
        if (copyIdx >= copies || copies <= 0.0) {
          visible = false;
        } else {
          final double k = copyIdx + off;
          final double frac = copyIdx / math.max(copies, 1.0);
          alpha *= reps[rb + 2] + (reps[rb + 3] - reps[rb + 2]) * frac;
          final double sx = _repeaterAxisScale(reps[rb + 8], k);
          final double sy = _repeaterAxisScale(reps[rb + 9], k);
          final double rot = reps[rb + 10] * k;
          final double cr = math.cos(rot);
          final double sr = math.sin(rot);
          final double ax = reps[rb + 4];
          final double ay = reps[rb + 5];
          final double px = reps[rb + 6];
          final double py = reps[rb + 7];
          w = (
            cr * sx,
            -sr * sy,
            px * k + ax - (cr * sx * ax - sr * sy * ay),
            sr * sx,
            cr * sy,
            py * k + ay - (sr * sx * ax + cr * sy * ay),
          );
        }
      }

      if (nodeIdx >= 0 && nodeIdx < d.nodeCount) {
        final int nb = nodeIdx * 40;
        f = _resolveTimeRemapFrame(
          d,
          mainFrame,
          _f2i(nodes[nb + 39]),
          nodes[nb + 18],
        );
      }

      int cur = nodeIdx;
      int childOrdinal = -1;
      bool childNeedsSoloCheck = false;
      for (int depth = 0;
          depth < 24 && cur >= 0 && cur < d.nodeCount;
          depth++) {
        final int lo = cur * 8;
        final int lflags = _f2i(nodeLocals[lo + 7]);
        if ((lflags & 1) == 0) {
          visible = false;
          break;
        }
        if (childNeedsSoloCheck && childOrdinal != ((lflags >> 1) & 0x7FFF)) {
          visible = false;
          break;
        }
        alpha *= nodeLocals[lo + 3];
        w = _premulNodeLocal(nodeLocals, lo, w);

        final int nb = cur * 40;
        childNeedsSoloCheck = (_f2i(nodes[nb + 21]) & 16) != 0;
        childOrdinal = _f2i(nodes[nb + 23]);
        cur = _f2i(nodes[nb + 20]);
      }

      final int trColor = _f2i(draws[db + 20]);
      final int trPaintOp = _f2i(draws[db + 21]);
      final int trStrokeW = _f2i(draws[db + 22]);
      final int trDashOff = _f2i(draws[db + 23]);
      final int trGradStart = _f2i(draws[db + 24]);
      final int trGradEnd = _f2i(draws[db + 25]);
      final int trTrimStart = _f2i(draws[db + 26]);
      final int trTrimEnd = _f2i(draws[db + 27]);
      final int trTrimOff = _f2i(draws[db + 28]);

      final double paintOp =
          _evalMultiClipScalarTrack(d, trPaintOp, f, draws[db + 8])
              .clamp(0.0, 1.0);
      alpha *= paintOp;

      final double baseStrokeW = draws[db + 9];
      final double strokeW =
          _evalMultiClipScalarTrack(d, trStrokeW, f, baseStrokeW);
      final double strokeScale =
          baseStrokeW > 1e-5 ? (strokeW / baseStrokeW) : 1.0;
      if (baseStrokeW > 0.0 && strokeW <= 1e-4) {
        visible = false;
      }

      if (!visible || alpha <= 1e-4) {
        instOut.fillRange(ob, ob + 24, 0.0);
        instOut[ob + 2] = 2.0;
        instOut[ob + 3] = -1.0;
        instOut[ob + 6] = 2.0;
        instOut[ob + 20] = -1.0;
        continue;
      }

      double colR = draws[db + 0];
      double colG = draws[db + 1];
      double colB = draws[db + 2];
      double colA = draws[db + 3];
      if (trColor >= 0) {
        final int fb = _packRgba(colR, colG, colB, colA);
        final int evalC = _evalMultiClipColorTrack(d, trColor, f, fb);
        colA = ((evalC >>> 24) & 0xFF) / 255.0;
        colR = ((evalC >>> 16) & 0xFF) / 255.0;
        colG = ((evalC >>> 8) & 0xFF) / 255.0;
        colB = (evalC & 0xFF) / 255.0;
      }

      final (double gsx, double gsy) = _evalMultiClipVec2Track(
          d, trGradStart, f, draws[db + 4], draws[db + 5]);
      final (double gex, double gey) = _evalMultiClipVec2Track(
          d, trGradEnd, f, draws[db + 6], draws[db + 7]);
      double gRad = draws[db + 11];
      final int gradKind = (packedMeta >> 12) & 7;
      if (gradKind == 1 && (trGradStart >= 0 || trGradEnd >= 0)) {
        final double dx = gex - gsx;
        final double dy = gey - gsy;
        gRad = math.sqrt(dx * dx + dy * dy);
      }
      final double focalOffX = draws[db + 34];
      final double focalOffY = draws[db + 35];

      final double trimS =
          _evalMultiClipScalarTrack(d, trTrimStart, f, draws[db + 12]);
      final double trimE =
          _evalMultiClipScalarTrack(d, trTrimEnd, f, draws[db + 13]);
      final double trimO =
          _evalMultiClipScalarTrack(d, trTrimOff, f, draws[db + 14]);
      final double tMin = math.min(trimS, trimE).clamp(0.0, 1.0);
      final double tMax = math.max(trimS, trimE).clamp(0.0, 1.0);
      final double trimSpan = tMax - tMin;
      double outTrimS = 0.0;
      double outTrimE = 1.0;
      if ((packedMeta & (1 << 18)) != 0) {
        if (trimSpan <= 1e-4) {
          outTrimS = 1.0;
          outTrimE = 0.0;
        } else if (trimSpan >= 0.9999) {
          outTrimS = 0.0;
          outTrimE = 1.0;
        } else {
          double ns = tMin + trimO;
          double ne = tMax + trimO;
          final double shift = ns.floorToDouble();
          ns -= shift;
          ne -= shift;
          outTrimS = ns;
          outTrimE = ne <= 1.00001 ? math.min(ne, 1.0) : (ne - 1.0);
        }
      }

      final int trDashArray = _f2i(draws[db + 32]);
      final int trGradRowV = _f2i(draws[db + 33]);
      final double dashOff =
          _evalMultiClipScalarTrack(d, trDashOff, f, draws[db + 10]);
      final (double rawDashOn, double rawDashPer) = _evalMultiClipVec2Track(
        d,
        trDashArray,
        f,
        draws[db + 29],
        draws[db + 15],
      );
      final double dashOn = math.max(rawDashOn, 0.0);
      final double dashPeriod = math.max(rawDashPer, 0.0);

      double gradRowV = draws[db + 30];
      if (gradRowV >= 0.0) {
        if (trGradRowV >= 0 && _hasMultiClipTrack(d, trGradRowV)) {
          double rowA = gradRowV;
          double rowB = -1.0;
          double mixW = 0.0;
          final int nClips = math.min(_activeClips.length, 8);
          for (int i = 0; i < nClips; i++) {
            final (int cid, double cFrame, double cw) = _activeClips[i];
            if (cw <= 1e-4) continue;
            final int ti = _clipTrackIndex(d, cid, trGradRowV);
            if (ti < 0) continue;
            final double cv = _evalScalarTrack(d, ti, cFrame, gradRowV);
            if (cw >= 0.9999) {
              rowA = cv;
              rowB = -1.0;
              mixW = 0.0;
            } else {
              rowB = cv;
              mixW = cw.clamp(0.0, 1.0);
            }
          }
          gradRowV = rowA;
          colR = rowA;
          colG = rowB;
          colB = mixW;
          colA = gradKind == 1 ? focalOffY : 0.0;
        } else {
          gradRowV = _evalMultiClipScalarTrack(d, trGradRowV, f, gradRowV);
          colR = gradRowV;
          colG = -1.0;
          colB = 0.0;
          colA = gradKind == 1 ? focalOffY : 0.0;
        }
      }

      final double tileMode = ((packedMeta >> 15) & 3).toDouble();
      final double gradKindAndTile = gradKind + tileMode * 8.0;
      final double capFlag = draws[db + 31];
      final double capSignedHalfW = capFlag > 0.5
          ? (strokeW * 0.5)
          : (capFlag < -0.5 ? (-strokeW * 0.5) : 0.0);

      instOut[ob + 0] = w.$1 * vp.scaleX;
      instOut[ob + 1] = w.$2 * vp.scaleX;
      instOut[ob + 2] = w.$3 * vp.scaleX + vp.offsetX;
      instOut[ob + 3] = alpha;
      instOut[ob + 4] = w.$4 * vp.scaleY;
      instOut[ob + 5] = w.$5 * vp.scaleY;
      instOut[ob + 6] = w.$6 * vp.scaleY + vp.offsetY;
      instOut[ob + 7] = strokeScale;
      instOut[ob + 8] = colR;
      instOut[ob + 9] = colG;
      instOut[ob + 10] = colB;
      instOut[ob + 11] = colA;
      instOut[ob + 12] = gsx;
      instOut[ob + 13] = gsy;
      instOut[ob + 14] = gradKind == 1 ? gRad : gex;
      instOut[ob + 15] = gradKind == 1 ? focalOffX : gey;
      instOut[ob + 16] = outTrimS;
      instOut[ob + 17] = outTrimE;
      instOut[ob + 18] = dashOff;
      instOut[ob + 19] = dashPeriod;
      instOut[ob + 20] = gradRowV;
      instOut[ob + 21] = gradKindAndTile;
      instOut[ob + 22] = dashOn;
      instOut[ob + 23] = capSignedHalfW;
    }
  }

  // cognitive_complexity:ignore Hot per-vertex CPU compute fallback kernel mirroring morph_eval.comp; keep inline to avoid per-vertex call overhead.
  void _evalMorphVertsCpu(
    VgpuData d,
    double mainFrame,
    int morphDispatchCount,
  ) {
    final Float32List morphVerts = _cpuMorphVerts!;
    final Uint32List groups = d.morphGroups;
    final Uint32List vmap = d.morphVertMap;
    final Float32List poses = d.morphPoses;
    final Uint32List? posesHalf = d.morphPosesHalf;
    final Uint32List mclips = d.morphClipEntries;

    (double, double) loadPose(int idx) {
      if (posesHalf != null) {
        final int w = posesHalf[idx];
        return (halfToFloat(w & 0xFFFF), halfToFloat(w >>> 16));
      }
      final int o = idx * 2;
      return (poses[o], poses[o + 1]);
    }

    (double, double) evalMorphPose(
      int trackIdx,
      int poseBase,
      int poseVertCount,
      int localV,
      double f,
    ) {
      final (int idx0, int idx1, double u) =
          _findMorphKeySpanCpu(d, trackIdx, f);
      final (double x0, double y0) =
          loadPose(poseBase + idx0 * poseVertCount + localV);
      if (idx0 == idx1 || u == 0.0) return (x0, y0);
      final (double x1, double y1) =
          loadPose(poseBase + idx1 * poseVertCount + localV);
      return (x0 + (x1 - x0) * u, y0 + (y1 - y0) * u);
    }

    final bool hasMultiClips = d.clipCount > 1 && _activeClips.isNotEmpty;
    final int nClips = hasMultiClips ? math.min(_activeClips.length, 8) : 0;

    for (int gi = 0; gi < morphDispatchCount; gi++) {
      final int grpIdx = vmap[gi * 2];
      final int localV = vmap[gi * 2 + 1];
      final int gb = grpIdx * 8;
      final int trackIdx = groups[gb + 0];
      final int poseVertCount = groups[gb + 1];
      final int poseBase = groups[gb + 2];
      final int outBase = groups[gb + 3];
      final int rawTrRemap = groups[gb + 4];
      final int trTimeRemap =
          rawTrRemap >= 0x80000000 ? rawTrRemap - 0x100000000 : rawTrRemap;
      final double timeSlot = _u2f(groups[gb + 5]);
      final int restPoseOrClipBase = groups[gb + 6];
      final int ownerClip = groups[gb + 7];

      double vx;
      double vy;
      final bool isMultiTable = ownerClip == 0xFFFFFFFE;
      final bool isOwnedRest = !isMultiTable &&
          restPoseOrClipBase > 0 &&
          (hasMultiClips || ownerClip > 0);
      if (isMultiTable || isOwnedRest) {
        final int rpIdx = isMultiTable
            ? (poseBase + localV)
            : (poseBase + restPoseOrClipBase * poseVertCount + localV);
        (vx, vy) = loadPose(rpIdx);
        if (hasMultiClips) {
          for (int ci = 0; ci < nClips; ci++) {
            final (int cid, double cFrame, double cw) = _activeClips[ci];
            if (cw <= 1e-4) continue;
            final int ceTrack;
            final int cePoseBase;
            if (isMultiTable) {
              if (cid < 0 || cid >= d.clipCount) continue;
              final int ceIdx = (restPoseOrClipBase + cid) * 2;
              ceTrack = mclips[ceIdx];
              if (ceTrack == 0xFFFFFFFF) continue;
              cePoseBase = mclips[ceIdx + 1];
            } else {
              if (cid != ownerClip) continue;
              ceTrack = trackIdx;
              cePoseBase = poseBase;
            }
            final (double mx, double my) = evalMorphPose(
              ceTrack,
              cePoseBase,
              poseVertCount,
              localV,
              cFrame,
            );
            final double w = cw.clamp(0.0, 1.0);
            vx += (mx - vx) * w;
            vy += (my - vy) * w;
          }
        } else if (isMultiTable) {
          final int ceIdx = restPoseOrClipBase * 2;
          final int ceTrack = mclips[ceIdx];
          if (ceTrack != 0xFFFFFFFF) {
            final double f0 = _resolveTimeRemapFrame(
              d,
              mainFrame,
              trTimeRemap,
              timeSlot,
              multiClip: false,
            );
            (vx, vy) = evalMorphPose(
              ceTrack,
              mclips[ceIdx + 1],
              poseVertCount,
              localV,
              f0,
            );
          }
        }
      } else {
        final double f0 = _resolveTimeRemapFrame(
          d,
          mainFrame,
          trTimeRemap,
          timeSlot,
          multiClip: false,
        );
        (vx, vy) = evalMorphPose(trackIdx, poseBase, poseVertCount, localV, f0);
      }

      final int outOff = (outBase + localV) * 2;
      morphVerts[outOff] = vx;
      morphVerts[outOff + 1] = vy;
    }
  }

  // cognitive_complexity:ignore Hot per-vertex 4-bone skinning CPU fallback kernel mirroring skin_eval.comp; keep inline to avoid per-vertex call overhead.
  void _evalSkinVertsCpu(VgpuData d) {
    final Float32List nodeLocals = _cpuNodeLocals!;
    final Float32List morphVerts = _cpuMorphVerts!;
    final Float32List nodes = d.nodeStatics;
    final Uint32List sGroups = d.skinGroups;
    final Float32List sTendons = d.skinTendons;
    final Float32List sVerts = d.skinVertices;
    final Uint32List sVmap = d.skinVertMap;

    _Mat2D computeWorld(int nodeIdx) {
      _Mat2D w = (1.0, 0.0, 0.0, 0.0, 1.0, 0.0);
      int cur = nodeIdx;
      for (int depth = 0;
          depth < 24 && cur >= 0 && cur < d.nodeCount;
          depth++) {
        w = _premulNodeLocal(nodeLocals, cur * 8, w);
        cur = _f2i(nodes[cur * 40 + 20]);
      }
      return w;
    }

    for (int si = 0; si < d.skinVertCount; si++) {
      final int grpIdx = sVmap[si * 2];
      final int localV = sVmap[si * 2 + 1];
      final int gb = grpIdx * 4;
      final int rawShapeNode = sGroups[gb + 0];
      final int shapeNodeIdx = rawShapeNode >= 0x80000000
          ? rawShapeNode - 0x100000000
          : rawShapeNode;
      final int tendonOff = sGroups[gb + 1];
      final int tendonCnt = sGroups[gb + 2];
      final int outIdx = (sGroups[gb + 3] + localV) * 2;

      final double baseX = sVerts[si * 4 + 0];
      final double baseY = sVerts[si * 4 + 1];
      final int pIdxs = _f2u(sVerts[si * 4 + 2]);
      final int pVals = _f2u(sVerts[si * 4 + 3]);

      double is00 = 1.0, is01 = 0.0, is02 = 0.0;
      double is10 = 0.0, is11 = 1.0, is12 = 0.0;
      if (shapeNodeIdx >= 0) {
        final _Mat2D sw = computeWorld(shapeNodeIdx);
        final double det = sw.$1 * sw.$5 - sw.$2 * sw.$4;
        if (det.abs() > 1e-12) {
          final double invDet = 1.0 / det;
          final double ia = sw.$5 * invDet;
          final double ic = -sw.$2 * invDet;
          final double ib = -sw.$4 * invDet;
          final double id = sw.$1 * invDet;
          is00 = ia;
          is01 = ic;
          is02 = -(ia * sw.$3 + ic * sw.$6);
          is10 = ib;
          is11 = id;
          is12 = -(ib * sw.$3 + id * sw.$6);
        }
      }

      double acc00 = 0.0, acc01 = 0.0, acc02 = 0.0;
      double acc10 = 0.0, acc11 = 0.0, acc12 = 0.0;
      double wSum = 0.0;
      for (int k = 0; k < 4; k++) {
        final int shift = k * 8;
        final int wByte = (pVals >>> shift) & 0xFF;
        if (wByte == 0) continue;
        final int bIdx = (pIdxs >>> shift) & 0xFF;
        if (bIdx >= tendonCnt) continue;
        final double w = wByte / 255.0;
        final int tb = (tendonOff + bIdx) * 8;
        final double t00 = sTendons[tb + 0];
        final double t01 = sTendons[tb + 1];
        final double t02 = sTendons[tb + 2];
        final int boneNode = _f2i(sTendons[tb + 3]);
        final double t10 = sTendons[tb + 4];
        final double t11 = sTendons[tb + 5];
        final double t12 = sTendons[tb + 6];
        double bm00 = t00, bm01 = t01, bm02 = t02;
        double bm10 = t10, bm11 = t11, bm12 = t12;
        if (boneNode >= 0) {
          final _Mat2D bw = computeWorld(boneNode);
          bm00 = bw.$1 * t00 + bw.$2 * t10;
          bm01 = bw.$1 * t01 + bw.$2 * t11;
          bm02 = bw.$1 * t02 + bw.$2 * t12 + bw.$3;
          bm10 = bw.$4 * t00 + bw.$5 * t10;
          bm11 = bw.$4 * t01 + bw.$5 * t11;
          bm12 = bw.$4 * t02 + bw.$5 * t12 + bw.$6;
        }
        acc00 += bm00 * w;
        acc01 += bm01 * w;
        acc02 += bm02 * w;
        acc10 += bm10 * w;
        acc11 += bm11 * w;
        acc12 += bm12 * w;
        wSum += w;
      }

      if (wSum < 1e-4) {
        morphVerts[outIdx] = baseX;
        morphVerts[outIdx + 1] = baseY;
      } else {
        final double wx = acc00 * baseX + acc01 * baseY + acc02;
        final double wy = acc10 * baseX + acc11 * baseY + acc12;
        morphVerts[outIdx] = is00 * wx + is01 * wy + is02;
        morphVerts[outIdx + 1] = is10 * wx + is11 * wy + is12;
      }
    }
  }

  void _forEachClipTrack(
    VgpuData d,
    int trackIdx,
    void Function(int ti, double cFrame, double w) visit,
  ) {
    for (final (int cid, double cFrame, double cw) in _activeClips) {
      if (cw <= 1e-4) continue;
      final int ti = _clipTrackIndex(d, cid, trackIdx);
      if (ti < 0) continue;
      visit(ti, cFrame, cw.clamp(0.0, 1.0));
    }
  }

  double _evalMultiClipScalarTrack(
    VgpuData d,
    int trackIdx,
    double frame,
    double fallback,
  ) {
    if (trackIdx < 0) return fallback;
    if (!_hasMultiClipTrack(d, trackIdx)) {
      return _evalScalarTrack(d, trackIdx, frame, fallback);
    }
    double val = fallback;
    _forEachClipTrack(d, trackIdx, (int ti, double cFrame, double w) {
      final double cv = _evalScalarTrack(d, ti, cFrame, fallback);
      val += (cv - val) * w;
    });
    return val;
  }

  (double, double) _evalMultiClipVec2Track(
    VgpuData d,
    int trackIdx,
    double frame,
    double fallbackX,
    double fallbackY,
  ) {
    if (trackIdx < 0) return (fallbackX, fallbackY);
    if (!_hasMultiClipTrack(d, trackIdx)) {
      return _evalVec2Track(d, trackIdx, frame, fallbackX, fallbackY);
    }
    double vx = fallbackX;
    double vy = fallbackY;
    _forEachClipTrack(d, trackIdx, (int ti, double cFrame, double w) {
      final (double cx, double cy) =
          _evalVec2Track(d, ti, cFrame, fallbackX, fallbackY);
      vx += (cx - vx) * w;
      vy += (cy - vy) * w;
    });
    return (vx, vy);
  }

  int _evalDashPatternSingle(
    VgpuData d,
    int trackIdx,
    double frame,
    Float32List dst,
    int baseSegCount,
  ) {
    if (trackIdx < 0 || trackIdx * 4 + 3 >= d.trackHeaders.length) {
      return baseSegCount;
    }
    final int vtype = d.trackHeaders[trackIdx * 4 + 2];
    if (vtype == 1) {
      final (double dashOn, double dashPer) = _evalVec2Track(
        d,
        trackIdx,
        frame,
        dst[0],
        dst[0] + dst[1],
      );
      dst.fillRange(0, 8, 0.0);
      dst[0] = math.max(0.0, dashOn);
      dst[1] = math.max(0.0, dashPer - dashOn);
      return 2;
    }
    if (vtype != 7) return baseSegCount;
    final (int k0, int k1, double u)? span =
        _resolveTrackKeySpan(d, trackIdx, frame, 14);
    if (span == null) return baseSegCount;
    final (int k0, int k1, double u) = span;
    final Float32List kf = d.keyframeFloats;
    final int cnt0 = kf[k0 + 6].round().clamp(0, 8);
    final int cnt1 = kf[k1 + 6].round().clamp(0, 8);
    dst.fillRange(0, 8, 0.0);
    if (u == 0.0 || cnt0 != cnt1) {
      for (int i = 0; i < cnt0; i++) {
        dst[i] = math.max(0.0, kf[k0 + 7 + i]);
      }
      return cnt0;
    }
    for (int i = 0; i < cnt0; i++) {
      final double a = kf[k0 + 7 + i];
      final double b = kf[k1 + 7 + i];
      dst[i] = math.max(0.0, a + (b - a) * u);
    }
    return cnt0;
  }

  int _evalMultiClipDashPatternTrack(
    VgpuData d,
    int trackIdx,
    double frame,
    Float32List dst,
    int baseSegCount,
  ) {
    if (trackIdx < 0) return baseSegCount;
    if (!_hasMultiClipTrack(d, trackIdx)) {
      return _evalDashPatternSingle(d, trackIdx, frame, dst, baseSegCount);
    }
    int segCount = baseSegCount;
    _forEachClipTrack(d, trackIdx, (int ti, double cFrame, double w) {
      _dashClipScratch.setRange(0, 8, dst);
      final int cCount = _evalDashPatternSingle(
        d,
        ti,
        cFrame,
        _dashClipScratch,
        segCount,
      );
      if (w >= 0.9999 || segCount != cCount) {
        dst.setRange(0, 8, _dashClipScratch);
        segCount = cCount;
        return;
      }
      for (int i = 0; i < segCount; i++) {
        dst[i] = math.max(0.0, dst[i] + (_dashClipScratch[i] - dst[i]) * w);
      }
    });
    return segCount;
  }

  int _evalMultiClipColorTrack(
    VgpuData d,
    int trackIdx,
    double frame,
    int fallbackArgb,
  ) {
    if (trackIdx < 0) return fallbackArgb;
    if (!_hasMultiClipTrack(d, trackIdx)) {
      return _evalColorTrack(d, trackIdx, frame, fallbackArgb);
    }
    double a = ((fallbackArgb >>> 24) & 0xFF).toDouble();
    double r = ((fallbackArgb >>> 16) & 0xFF).toDouble();
    double g = ((fallbackArgb >>> 8) & 0xFF).toDouble();
    double b = (fallbackArgb & 0xFF).toDouble();
    _forEachClipTrack(d, trackIdx, (int ti, double cFrame, double w) {
      final int c = _evalColorTrack(d, ti, cFrame, fallbackArgb);
      a += (((c >>> 24) & 0xFF) - a) * w;
      r += (((c >>> 16) & 0xFF) - r) * w;
      g += (((c >>> 8) & 0xFF) - g) * w;
      b += ((c & 0xFF) - b) * w;
    });
    return (a.round().clamp(0, 255) << 24) |
        (r.round().clamp(0, 255) << 16) |
        (g.round().clamp(0, 255) << 8) |
        b.round().clamp(0, 255);
  }
}
