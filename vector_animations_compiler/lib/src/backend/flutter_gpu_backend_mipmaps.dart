// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'flutter_gpu_backend.dart';

// -----------------------------------------------------------------------------
// COMPILE-TIME LANCZOS-3 MIPMAP PYRAMID GENERATION (`L-ENG-3`)
// -----------------------------------------------------------------------------

const int _kLanczosRadius = 3;
const int _kInlineRgbaMipMaxBytes = 256;

typedef _LanczosAxisTable = ({
  Int32List starts,
  Int32List counts,
  Int32List weightOffsets,
  Float32List weights,
});

/// Builds `.vgpu` [VgpuImageAsset] entries from [images], optionally attaching
/// compile-time Lanczos-3 premultiplied mipmap chains when [generateMipmaps]
/// is `true`.
List<VgpuImageAsset> _buildVgpuImages(
  List<IrImageAsset> images, {
  required bool generateMipmaps,
}) =>
    images
        .map(
          (IrImageAsset asset) => VgpuImageAsset(
            format: asset.format,
            width: asset.width,
            height: asset.height,
            bytes: asset.bytes,
            mipLevels: generateMipmaps
                ? _generateLanczosMipChain(asset)
                : const <VgpuImageAsset>[],
          ),
        )
        .toList(growable: false);

/// Matches Flutter GPU's `Texture.fullMipCount(width, height)` upper bound:
/// `floor(log2(min(width, height)))`, clamped to `[1, 16]`.
int _vgpuFullMipCount(int width, int height) {
  if (width < 2 || height < 2) return 1;
  final int smallest = math.min(width, height);
  final int count = smallest.bitLength - 1;
  return count.clamp(1, 16);
}

List<VgpuImageAsset> _generateLanczosMipChain(IrImageAsset asset) {
  final ({Float32List premul, int width, int height})? decoded =
      _decodePremulFloatRgba(asset);
  if (decoded == null) return const <VgpuImageAsset>[];

  final int srcW = decoded.width;
  final int srcH = decoded.height;
  final int fullCount = _vgpuFullMipCount(srcW, srcH);
  if (fullCount <= 1) return const <VgpuImageAsset>[];

  final List<VgpuImageAsset> levels = <VgpuImageAsset>[];
  for (int level = 1; level < fullCount; level++) {
    final int dstW = math.max(1, srcW >> level);
    final int dstH = math.max(1, srcH >> level);
    final Float32List mipPremul = _downsampleLanczos3Premul(
      decoded.premul,
      srcW,
      srcH,
      dstW,
      dstH,
    );
    levels.add(_encodeMipLevel(mipPremul, dstW, dstH, asset.format));
  }
  return levels;
}

({Float32List premul, int width, int height})? _decodePremulFloatRgba(
  IrImageAsset asset,
) {
  if (asset.format == CodecImageFormat.rgba8888) {
    final int expected = asset.width * asset.height * 4;
    if (asset.width <= 0 ||
        asset.height <= 0 ||
        asset.bytes.length < expected) {
      return null;
    }
    final Float32List premul = Float32List(expected);
    for (int i = 0; i < expected; i++) {
      premul[i] = asset.bytes[i] / 255.0;
    }
    return (premul: premul, width: asset.width, height: asset.height);
  }
  if (asset.bytes.isEmpty) return null;
  final img.Image? raw;
  try {
    raw = img.decodeImage(asset.bytes);
  } on Object {
    return null;
  }
  if (raw == null || raw.width <= 0 || raw.height <= 0) return null;
  final img.Image rgbaImg = raw.convert(
    format: img.Format.uint8,
    numChannels: 4,
  );
  final Uint8List straight = rgbaImg.getBytes(order: img.ChannelOrder.rgba);
  final int pxCount = rgbaImg.width * rgbaImg.height;
  if (straight.length < pxCount * 4) return null;
  final Float32List premul = Float32List(pxCount * 4);
  for (int i = 0; i < pxCount; i++) {
    final int o = i * 4;
    final double a = straight[o + 3] / 255.0;
    premul[o + 0] = (straight[o + 0] / 255.0) * a;
    premul[o + 1] = (straight[o + 1] / 255.0) * a;
    premul[o + 2] = (straight[o + 2] / 255.0) * a;
    premul[o + 3] = a;
  }
  return (premul: premul, width: rgbaImg.width, height: rgbaImg.height);
}

double _lanczos3Weight(double x) {
  final double ax = x.abs();
  if (ax < 1e-6) return 1.0;
  if (ax >= _kLanczosRadius) return 0.0;
  final double px = math.pi * ax;
  final double px3 = px / _kLanczosRadius;
  return (math.sin(px) / px) * (math.sin(px3) / px3);
}

_LanczosAxisTable _buildLanczosAxisTable(int srcLen, int dstLen) {
  final double scale = srcLen / dstLen;
  final double radius = _kLanczosRadius * scale;
  final Int32List starts = Int32List(dstLen);
  final Int32List counts = Int32List(dstLen);
  final Int32List offsets = Int32List(dstLen);
  final List<double> weights = <double>[];

  for (int dst = 0; dst < dstLen; dst++) {
    final double center = (dst + 0.5) * scale - 0.5;
    final int left = (center - radius).floor().clamp(0, srcLen - 1);
    final int right = (center + radius).ceil().clamp(0, srcLen - 1);
    final int count = right - left + 1;
    starts[dst] = left;
    counts[dst] = count;
    offsets[dst] = weights.length;

    double wSum = 0.0;
    for (int src = left; src <= right; src++) {
      final double w = _lanczos3Weight((src - center) / scale);
      weights.add(w);
      wSum += w;
    }
    final double inv = wSum.abs() > 1e-8 ? 1.0 / wSum : 1.0 / count;
    final int baseOff = offsets[dst];
    for (int k = 0; k < count; k++) {
      weights[baseOff + k] *= inv;
    }
  }
  return (
    starts: starts,
    counts: counts,
    weightOffsets: offsets,
    weights: Float32List.fromList(weights),
  );
}

Float32List _downsampleLanczos3Premul(
  Float32List src,
  int srcW,
  int srcH,
  int dstW,
  int dstH,
) {
  final _LanczosAxisTable xTab = _buildLanczosAxisTable(srcW, dstW);
  final _LanczosAxisTable yTab = _buildLanczosAxisTable(srcH, dstH);

  // Horizontal pass: (srcW x srcH) -> (dstW x srcH)
  final Float32List horiz = Float32List(dstW * srcH * 4);
  for (int y = 0; y < srcH; y++) {
    final int srcRow = y * srcW * 4;
    final int dstRow = y * dstW * 4;
    for (int x = 0; x < dstW; x++) {
      final int start = xTab.starts[x];
      final int count = xTab.counts[x];
      final int wOff = xTab.weightOffsets[x];
      double r = 0.0, g = 0.0, b = 0.0, a = 0.0;
      for (int k = 0; k < count; k++) {
        final double w = xTab.weights[wOff + k];
        final int so = srcRow + (start + k) * 4;
        r += src[so + 0] * w;
        g += src[so + 1] * w;
        b += src[so + 2] * w;
        a += src[so + 3] * w;
      }
      final int dstOff = dstRow + x * 4;
      horiz[dstOff + 0] = r;
      horiz[dstOff + 1] = g;
      horiz[dstOff + 2] = b;
      horiz[dstOff + 3] = a;
    }
  }

  // Vertical pass: (dstW x srcH) -> (dstW x dstH)
  final Float32List out = Float32List(dstW * dstH * 4);
  for (int y = 0; y < dstH; y++) {
    final int start = yTab.starts[y];
    final int count = yTab.counts[y];
    final int wOff = yTab.weightOffsets[y];
    final int dstRow = y * dstW * 4;
    for (int x = 0; x < dstW; x++) {
      double r = 0.0, g = 0.0, b = 0.0, a = 0.0;
      for (int k = 0; k < count; k++) {
        final double w = yTab.weights[wOff + k];
        final int so = ((start + k) * dstW + x) * 4;
        r += horiz[so + 0] * w;
        g += horiz[so + 1] * w;
        b += horiz[so + 2] * w;
        a += horiz[so + 3] * w;
      }
      final double clampedA = a.clamp(0.0, 1.0);
      final int dstOff = dstRow + x * 4;
      out[dstOff + 0] = r.clamp(0.0, clampedA);
      out[dstOff + 1] = g.clamp(0.0, clampedA);
      out[dstOff + 2] = b.clamp(0.0, clampedA);
      out[dstOff + 3] = clampedA;
    }
  }
  return out;
}

VgpuImageAsset _encodeMipLevel(
  Float32List premul,
  int width,
  int height,
  CodecImageFormat baseFormat,
) {
  final int byteLen = width * height * 4;
  if (baseFormat == CodecImageFormat.rgba8888 ||
      byteLen <= _kInlineRgbaMipMaxBytes) {
    final Uint8List rgba = Uint8List(byteLen);
    for (int i = 0; i < byteLen; i++) {
      rgba[i] = (premul[i] * 255.0).round().clamp(0, 255);
    }
    return VgpuImageAsset(
      format: CodecImageFormat.rgba8888,
      width: width,
      height: height,
      bytes: rgba,
    );
  }

  final Uint8List straight = Uint8List(byteLen);
  final int pxCount = width * height;
  for (int i = 0; i < pxCount; i++) {
    final int o = i * 4;
    final double a = premul[o + 3];
    if (a <= 1e-6) {
      straight[o + 0] = 0;
      straight[o + 1] = 0;
      straight[o + 2] = 0;
      straight[o + 3] = 0;
    } else {
      final double invA = 255.0 / a;
      straight[o + 0] = (premul[o + 0] * invA).round().clamp(0, 255);
      straight[o + 1] = (premul[o + 1] * invA).round().clamp(0, 255);
      straight[o + 2] = (premul[o + 2] * invA).round().clamp(0, 255);
      straight[o + 3] = (a * 255.0).round().clamp(0, 255);
    }
  }
  final img.Image mipImg = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: straight.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return VgpuImageAsset(
    format: CodecImageFormat.png,
    width: width,
    height: height,
    bytes: Uint8List.fromList(img.encodePng(mipImg, level: 6)),
  );
}
