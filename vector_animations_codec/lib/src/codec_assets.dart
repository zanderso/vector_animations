// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'codec.dart';

void _writeStringsSection(AnimationWriteBuffer out, List<String> strings) {
  if (strings.isEmpty) return;
  out
    ..putUint8(SectionTag.strings)
    ..putVarUint(strings.length);
  for (final String s in strings) {
    out.putString(s);
  }
}

List<String> _readStringsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 1);
  return List<String>.generate(count, (_) => buf.getString());
}

void _writeImagesSection(
  AnimationWriteBuffer out,
  List<ImageAssetData> images,
  BytesBuilder trailerBytes, {
  required bool useRawImageTrailer,
}) {
  if (images.isEmpty) return;
  out
    ..putUint8(SectionTag.images)
    ..putVarUint(images.length);
  for (final ImageAssetData img in images) {
    out
      ..putUint8(img.format.index)
      ..putVarUint(img.width)
      ..putVarUint(img.height)
      ..putUint16(img.nameId);
    if (useRawImageTrailer && _isPrecompressedImageFormat(img.format)) {
      out.putVarUint(img.bytes.length);
      trailerBytes.add(img.bytes);
    } else {
      out.putLengthPrefixedBytes(img.bytes);
    }
  }
}

({List<ImageAssetData> images, int trailerCursor}) _readImagesSection(
  AnimationReadBuffer buf,
  Uint8List bytes,
  int trailerCursor, {
  required bool useRawImageTrailer,
}) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 6);
  int cursor = trailerCursor;
  final List<ImageAssetData> images = <ImageAssetData>[];
  for (int i = 0; i < count; i++) {
    final CodecImageFormat fmt =
        _readEnum(buf, CodecImageFormat.values, 'CodecImageFormat');
    final int w = buf.getVarUint();
    final int h = buf.getVarUint();
    final int nameId = buf.getUint16();
    final Uint8List data;
    if (useRawImageTrailer && _isPrecompressedImageFormat(fmt)) {
      final (:Uint8List slice, :int nextCursor) = _readTrailerSlice(
        buf,
        bytes,
        cursor,
        'VANIM rawImageTrailer image slice exceeds stream bounds.',
      );
      data = slice;
      cursor = nextCursor;
    } else {
      data = Uint8List.fromList(buf.getLengthPrefixedBytes());
    }
    images.add(
      ImageAssetData(
        format: fmt,
        width: w,
        height: h,
        nameId: nameId,
        bytes: data,
      ),
    );
  }
  return (images: images, trailerCursor: cursor);
}

void _writeGeometriesSection(
  AnimationWriteBuffer out,
  List<GeometryData> geometries, {
  required bool fp16Paths,
  required bool deltaPaths,
}) {
  if (geometries.isEmpty) return;
  out
    ..putUint8(SectionTag.geometries)
    ..putVarUint(geometries.length);
  for (final GeometryData geom in geometries) {
    out
      ..putUint8(geom.kind.index)
      ..putUint8(geom.fillRule.index);
    switch (geom.kind) {
      case GeometryKind.staticPath:
      case GeometryKind.morphPath:
        final bool isStatic = geom.kind == GeometryKind.staticPath;
        out
          ..putLengthPrefixedBytes(geom.verbs ?? Uint8List(0))
          ..putFloatList(
            geom.coordinates ?? Float32List(0),
            halfPrecision: fp16Paths && isStatic,
            deltaEncode: deltaPaths && isStatic,
          );
      case GeometryKind.rect:
      case GeometryKind.ellipse:
      case GeometryKind.polystar:
        out.putFloatList(
          geom.params ?? Float32List(0),
          halfPrecision: fp16Paths,
        );
      case GeometryKind.uvMesh:
        final Uint16List idx = geom.indices ?? Uint16List(0);
        out
          ..putFloatList(geom.coordinates ?? Float32List(0))
          ..putFloatList(geom.params ?? Float32List(0))
          ..putVarUint(idx.length);
        for (int ii = 0; ii < idx.length; ii++) {
          out.putVarUint(idx[ii]);
        }
    }
  }
}

List<GeometryData> _readGeometriesSection(
  AnimationReadBuffer buf, {
  required bool fp16Paths,
  required bool deltaPaths,
}) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 3);
  final List<GeometryData> geometries = <GeometryData>[];
  for (int i = 0; i < count; i++) {
    final GeometryKind kind =
        _readEnum(buf, GeometryKind.values, 'GeometryKind');
    final PathFillRule fillRule =
        _readEnum(buf, PathFillRule.values, 'PathFillRule');
    geometries.add(
      switch (kind) {
        GeometryKind.staticPath || GeometryKind.morphPath => GeometryData(
            kind: kind,
            fillRule: fillRule,
            verbs: Uint8List.fromList(buf.getLengthPrefixedBytes()),
            coordinates: buf.getFloatList(
              halfPrecision: fp16Paths && kind == GeometryKind.staticPath,
              deltaEncode: deltaPaths && kind == GeometryKind.staticPath,
            ),
          ),
        GeometryKind.rect ||
        GeometryKind.ellipse ||
        GeometryKind.polystar =>
          GeometryData(
            kind: kind,
            fillRule: fillRule,
            params: buf.getFloatList(halfPrecision: fp16Paths),
          ),
        GeometryKind.uvMesh => _readUvMeshGeometry(buf, kind, fillRule),
      },
    );
  }
  return geometries;
}

GeometryData _readUvMeshGeometry(
  AnimationReadBuffer buf,
  GeometryKind kind,
  PathFillRule fillRule,
) {
  final Float32List coords = buf.getFloatList();
  final Float32List uvs = buf.getFloatList();
  final int idxCount = buf.getVarUint();
  buf.requireCount(idxCount, minBytesPerItem: 1);
  final Uint16List idx = Uint16List(idxCount);
  for (int ii = 0; ii < idxCount; ii++) {
    idx[ii] = buf.getVarUint();
  }
  return GeometryData(
    kind: kind,
    fillRule: fillRule,
    coordinates: coords,
    params: uvs,
    indices: idx,
  );
}

void _writeShadersSection(AnimationWriteBuffer out, List<ShaderData> shaders) {
  if (shaders.isEmpty) return;
  out
    ..putUint8(SectionTag.shaders)
    ..putVarUint(shaders.length);
  for (final ShaderData shader in shaders) {
    out
      ..putUint8(shader.kind.index)
      ..putUint8(shader.tileMode.index);
    switch (shader.kind) {
      case ShaderKind.linearGradient:
      case ShaderKind.radialGradient:
      case ShaderKind.sweepGradient:
        _writeGradientShader(out, shader);
      case ShaderKind.customGlsl:
        out
          ..putUint16(shader.customShaderNameId)
          ..putFloatList(shader.customUniforms ?? Float32List(0));
    }
  }
}

void _writeGradientShader(AnimationWriteBuffer out, ShaderData shader) {
  out
    ..putFloat32(shader.startX)
    ..putFloat32(shader.startY)
    ..putFloat32(shader.endX)
    ..putFloat32(shader.endY);
  if (shader.kind == ShaderKind.radialGradient) {
    out.putFloat32(shader.radius);
    final bool hasFocal = shader.focalX != null && shader.focalY != null;
    out.putBool(hasFocal);
    if (hasFocal) {
      out
        ..putFloat32(shader.focalX!)
        ..putFloat32(shader.focalY!)
        ..putFloat32(shader.focalRadius);
    }
  }
  _writeUint32List(out, shader.colors ?? Uint32List(0));
  out.putFloatList(shader.stops ?? Float32List(0));
  final Float32List? transform = shader.transform;
  final bool hasTransform = transform != null && transform.length == 6;
  out.putBool(hasTransform);
  if (hasTransform) {
    for (int i = 0; i < 6; i++) {
      out.putFloat32(transform[i]);
    }
  }
}

List<ShaderData> _readShadersSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 5);
  return List<ShaderData>.generate(count, (_) {
    final ShaderKind kind = _readEnum(buf, ShaderKind.values, 'ShaderKind');
    final CodecTileMode tileMode =
        _readEnum(buf, CodecTileMode.values, 'CodecTileMode');
    return switch (kind) {
      ShaderKind.linearGradient ||
      ShaderKind.radialGradient ||
      ShaderKind.sweepGradient =>
        _readGradientShader(buf, kind, tileMode),
      ShaderKind.customGlsl => ShaderData(
          kind: kind,
          tileMode: tileMode,
          customShaderNameId: buf.getUint16(),
          customUniforms: buf.getFloatList(),
        ),
    };
  });
}

ShaderData _readGradientShader(
  AnimationReadBuffer buf,
  ShaderKind kind,
  CodecTileMode tileMode,
) {
  final double sx = buf.getFloat32();
  final double sy = buf.getFloat32();
  final double ex = buf.getFloat32();
  final double ey = buf.getFloat32();
  double radius = 0.0;
  double? fx;
  double? fy;
  double fRadius = 0.0;
  if (kind == ShaderKind.radialGradient) {
    radius = buf.getFloat32();
    if (buf.getBool()) {
      fx = buf.getFloat32();
      fy = buf.getFloat32();
      fRadius = buf.getFloat32();
    }
  }
  final Uint32List colors = _readUint32List(buf);
  final Float32List stops = buf.getFloatList();
  Float32List? transform;
  if (buf.getBool()) {
    transform = Float32List(6);
    for (int i = 0; i < 6; i++) {
      transform[i] = buf.getFloat32();
    }
  }
  return ShaderData(
    kind: kind,
    tileMode: tileMode,
    startX: sx,
    startY: sy,
    endX: ex,
    endY: ey,
    radius: radius,
    focalX: fx,
    focalY: fy,
    focalRadius: fRadius,
    colors: colors,
    stops: stops,
    transform: transform,
  );
}

void _writePaintsSection(AnimationWriteBuffer out, List<PaintData> paints) {
  if (paints.isEmpty) return;
  out
    ..putUint8(SectionTag.paints)
    ..putVarUint(paints.length);
  for (final PaintData paint in paints) {
    out
      ..putUint8(paint.style.index)
      ..putUint32(paint.color)
      ..putFloat32(paint.opacity)
      ..putUint8(paint.blendMode.index)
      ..putUint16(paint.shaderId);
    if (paint.style == CodecPaintStyle.stroke) {
      out
        ..putFloat32(paint.strokeWidth)
        ..putUint8(paint.strokeCap.index)
        ..putUint8(paint.strokeJoin.index)
        ..putFloat32(paint.miterLimit)
        ..putFloatList(paint.dashArray ?? Float32List(0))
        ..putFloat32(paint.dashOffset);
    }
  }
}

List<PaintData> _readPaintsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 12);
  return List<PaintData>.generate(count, (_) {
    final CodecPaintStyle style =
        _readEnum(buf, CodecPaintStyle.values, 'CodecPaintStyle');
    final int color = buf.getUint32();
    final double opacity = buf.getFloat32();
    final CodecBlendMode blendMode =
        _readEnum(buf, CodecBlendMode.values, 'CodecBlendMode');
    final int shaderId = buf.getUint16();
    if (style != CodecPaintStyle.stroke) {
      return PaintData(
        style: style,
        color: color,
        opacity: opacity,
        blendMode: blendMode,
        shaderId: shaderId,
      );
    }
    final double strokeWidth = buf.getFloat32();
    final CodecStrokeCap cap =
        _readEnum(buf, CodecStrokeCap.values, 'CodecStrokeCap');
    final CodecStrokeJoin join =
        _readEnum(buf, CodecStrokeJoin.values, 'CodecStrokeJoin');
    final double miterLimit = buf.getFloat32();
    final Float32List dashArray = buf.getFloatList();
    final double dashOffset = buf.getFloat32();
    return PaintData(
      style: style,
      color: color,
      opacity: opacity,
      blendMode: blendMode,
      shaderId: shaderId,
      strokeWidth: strokeWidth,
      strokeCap: cap,
      strokeJoin: join,
      miterLimit: miterLimit,
      dashArray: dashArray.isEmpty ? null : dashArray,
      dashOffset: dashOffset,
    );
  });
}

void _writeTextConfigsSection(
  AnimationWriteBuffer out,
  List<TextConfigData> textConfigs,
) {
  if (textConfigs.isEmpty) return;
  out
    ..putUint8(SectionTag.textConfigs)
    ..putVarUint(textConfigs.length);
  for (final TextConfigData tc in textConfigs) {
    out
      ..putUint16(tc.textId)
      ..putUint16(tc.fontFamilyId)
      ..putFloat32(tc.fontSize)
      ..putUint16(tc.fontWeight)
      ..putBool(tc.italic)
      ..putFloat32(tc.letterSpacing)
      ..putFloat32(tc.lineHeight)
      ..putUint8(tc.textAlign)
      ..putUint16(tc.fillPaintId)
      ..putUint16(tc.strokePaintId)
      ..putFloat32(tc.boxWidth);
  }
  final bool hasTextRunExtras = textConfigs.any(
    (TextConfigData tc) =>
        tc.baselineMode != 0 ||
        tc.boxHeight > 0.0 ||
        tc.verticalAlign != 0 ||
        tc.overflow != 0 ||
        tc.strokeFirst ||
        tc.runs.isNotEmpty,
  );
  if (hasTextRunExtras) {
    _writeTextRunsSection(out, textConfigs);
  }
}

void _writeTextRunsSection(
  AnimationWriteBuffer out,
  List<TextConfigData> textConfigs,
) {
  out
    ..putUint8(SectionTag.textRuns)
    ..putVarUint(textConfigs.length);
  for (final TextConfigData tc in textConfigs) {
    final bool hasBoxH = tc.boxHeight > 0.0;
    final int bmByte = (tc.baselineMode & 0x03) |
        ((tc.verticalAlign & 0x03) << 2) |
        (hasBoxH ? 0x10 : 0) |
        ((tc.overflow & 0x03) << 5) |
        (tc.strokeFirst ? 0x80 : 0);
    out.putUint8(bmByte);
    if (hasBoxH) {
      out.putFloat32(tc.boxHeight);
    }
    out.putVarUint(tc.runs.length);
    for (final TextRunData r in tc.runs) {
      _writeTextRun(out, r);
    }
  }
}

void _writeTextRun(AnimationWriteBuffer out, TextRunData r) {
  final bool hasExtraFills = r.extraFillPaintIds.isNotEmpty;
  final int runFlags = (r.italic ? 0x01 : 0) |
      (hasExtraFills ? 0x02 : 0) |
      (r.strokeFirst ? 0x04 : 0);
  out
    ..putUint16(r.textId)
    ..putUint16(r.fontFamilyId)
    ..putFloat32(r.fontSize)
    ..putUint16(r.fontWeight)
    ..putUint8(runFlags)
    ..putFloat32(r.letterSpacing)
    ..putUint16(r.fillPaintId)
    ..putUint16(r.strokePaintId)
    ..putFloat32(r.blurSigma);
  if (!hasExtraFills) return;
  out.putVarUint(r.extraFillPaintIds.length);
  for (int ei = 0; ei < r.extraFillPaintIds.length; ei++) {
    out
      ..putUint16(r.extraFillPaintIds[ei])
      ..putFloat32(
        ei < r.extraFillBlurSigmas.length ? r.extraFillBlurSigmas[ei] : 0.0,
      );
  }
}

List<TextConfigData> _readTextConfigsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 28);
  return List<TextConfigData>.generate(
    count,
    (_) => TextConfigData(
      textId: buf.getUint16(),
      fontFamilyId: buf.getUint16(),
      fontSize: buf.getFloat32(),
      fontWeight: buf.getUint16(),
      italic: buf.getBool(),
      letterSpacing: buf.getFloat32(),
      lineHeight: buf.getFloat32(),
      textAlign: buf.getUint8(),
      fillPaintId: buf.getUint16(),
      strokePaintId: buf.getUint16(),
      boxWidth: buf.getFloat32(),
    ),
  );
}

List<TextConfigData> _readTextRunsSection(
  AnimationReadBuffer buf,
  List<TextConfigData> textConfigs,
) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 2);
  final List<(int, int, int, double, bool, List<TextRunData>)> extras =
      List<(int, int, int, double, bool, List<TextRunData>)>.generate(
    count,
    (_) {
      final int bmByte = buf.getUint8();
      final double boxHeight = (bmByte & 0x10) != 0 ? buf.getFloat32() : 0.0;
      final int runCount = buf.getVarUint();
      buf.requireCount(runCount, minBytesPerItem: 23);
      final List<TextRunData> runs =
          List<TextRunData>.generate(runCount, (_) => _readTextRun(buf));
      return (
        bmByte & 0x03,
        (bmByte >> 2) & 0x03,
        (bmByte >> 5) & 0x03,
        boxHeight,
        (bmByte & 0x80) != 0,
        runs,
      );
    },
  );
  if (textConfigs.isEmpty) return textConfigs;
  return List<TextConfigData>.generate(textConfigs.length, (int i) {
    final TextConfigData tc = textConfigs[i];
    if (i >= extras.length) return tc;
    final (
      int bm,
      int vAlign,
      int overflow,
      double boxH,
      bool strokeFirst,
      List<TextRunData> runs,
    ) = extras[i];
    return TextConfigData(
      textId: tc.textId,
      fontFamilyId: tc.fontFamilyId,
      fontSize: tc.fontSize,
      fontWeight: tc.fontWeight,
      italic: tc.italic,
      letterSpacing: tc.letterSpacing,
      lineHeight: tc.lineHeight,
      textAlign: tc.textAlign,
      fillPaintId: tc.fillPaintId,
      strokePaintId: tc.strokePaintId,
      boxWidth: tc.boxWidth,
      boxHeight: boxH,
      verticalAlign: vAlign,
      baselineMode: bm,
      overflow: overflow,
      strokeFirst: strokeFirst,
      runs: runs,
    );
  });
}

TextRunData _readTextRun(AnimationReadBuffer buf) {
  final int rTextId = buf.getUint16();
  final int rFontFamId = buf.getUint16();
  final double rFontSize = buf.getFloat32();
  final int rFontWeight = buf.getUint16();
  final int runFlags = buf.getUint8();
  final double rLetterSpacing = buf.getFloat32();
  final int rFillPaintId = buf.getUint16();
  final int rStrokePaintId = buf.getUint16();
  final double rBlurSigma = buf.getFloat32();
  List<int> extraFillPids = const <int>[];
  List<double> extraFillBlurs = const <double>[];
  if ((runFlags & 0x02) != 0) {
    final int efCount = buf.getVarUint();
    buf.requireCount(efCount, minBytesPerItem: 6);
    extraFillPids = List<int>.filled(efCount, kNoResourceId);
    extraFillBlurs = List<double>.filled(efCount, 0.0);
    for (int ei = 0; ei < efCount; ei++) {
      extraFillPids[ei] = buf.getUint16();
      extraFillBlurs[ei] = buf.getFloat32();
    }
  }
  return TextRunData(
    textId: rTextId,
    fontFamilyId: rFontFamId,
    fontSize: rFontSize,
    fontWeight: rFontWeight,
    italic: (runFlags & 0x01) != 0,
    letterSpacing: rLetterSpacing,
    fillPaintId: rFillPaintId,
    strokePaintId: rStrokePaintId,
    blurSigma: rBlurSigma,
    strokeFirst: (runFlags & 0x04) != 0,
    extraFillPaintIds: extraFillPids,
    extraFillBlurSigmas: extraFillBlurs,
  );
}

void _writeFontsSection(
  AnimationWriteBuffer out,
  List<FontAssetData> fonts,
  BytesBuilder trailerBytes, {
  required bool useCompressedFontTrailer,
}) {
  if (fonts.isEmpty) return;
  out
    ..putUint8(SectionTag.fonts)
    ..putVarUint(fonts.length);
  for (final FontAssetData font in fonts) {
    out.putUint16(font.nameId);
    if (useCompressedFontTrailer) {
      final double ascent =
          font.ascentRatio ?? _parseTtfAscentRatio(font.bytes) ?? 0.0;
      final bool varWght =
          font.isVariableWght ?? _hasTtfVariableWght(font.bytes);
      final Uint8List compressedFont =
          font.isCompressed ? font.compressedBytes! : zlibCompress(font.bytes);
      out
        ..putFloat32(ascent)
        ..putUint8(varWght ? 1 : 0)
        ..putVarUint(compressedFont.length);
      trailerBytes.add(compressedFont);
    } else {
      out.putLengthPrefixedBytes(font.bytes);
    }
  }
}

({List<FontAssetData> fonts, int trailerCursor}) _readFontsSection(
  AnimationReadBuffer buf,
  Uint8List bytes,
  int trailerCursor, {
  required bool useCompressedFontTrailer,
}) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 3);
  int cursor = trailerCursor;
  final List<FontAssetData> fonts = <FontAssetData>[];
  for (int i = 0; i < count; i++) {
    final int nameId = buf.getUint16();
    if (!useCompressedFontTrailer) {
      fonts.add(
        FontAssetData(nameId: nameId, bytes: buf.getLengthPrefixedBytes()),
      );
      continue;
    }
    final double rawAscent = buf.getFloat32();
    final double? ascent =
        rawAscent > 0.0 && rawAscent < 2.5 ? rawAscent : null;
    final bool varWght = (buf.getUint8() & 1) != 0;
    final (:Uint8List slice, :int nextCursor) = _readTrailerSlice(
      buf,
      bytes,
      cursor,
      'VANIM compressedFontTrailer slice exceeds stream bounds.',
    );
    cursor = nextCursor;
    // Eagerly validate zlib header checksum without inflating so
    // corrupt font trailers fail deterministically during decode().
    _validateZlibHeader(slice, 'compressedFontTrailer');
    fonts.add(
      FontAssetData.compressed(
        nameId: nameId,
        compressedBytes: slice,
        ascentRatio: ascent,
        isVariableWght: varWght,
      ),
    );
  }
  return (fonts: fonts, trailerCursor: cursor);
}

const int _kAudioFlagHasBytes = 1 << 0;
const int _kAudioFlagCompressed = 1 << 1;

void _writeAudioAssetsSection(
  AnimationWriteBuffer out,
  List<AudioAssetData> audioAssets,
  BytesBuilder trailerBytes, {
  required bool useRawAudioTrailer,
}) {
  if (audioAssets.isEmpty) return;
  out
    ..putUint8(SectionTag.audioAssets)
    ..putVarUint(audioAssets.length);
  for (final AudioAssetData asset in audioAssets) {
    _writeAudioAsset(
      out,
      asset,
      trailerBytes,
      useRawAudioTrailer: useRawAudioTrailer,
    );
  }
}

void _writeAudioAsset(
  AnimationWriteBuffer out,
  AudioAssetData asset,
  BytesBuilder trailerBytes, {
  required bool useRawAudioTrailer,
}) {
  out
    ..putUint8(asset.format.index)
    ..putUint16(asset.nameId)
    ..putVarUint(asset.durationMs);
  if (asset.isExternal) {
    out.putUint8(0);
    return;
  }
  final bool shouldCompress = asset.isCompressed ||
      (useRawAudioTrailer && asset.format == CodecAudioFormat.wav);
  final Uint8List payload = asset.isCompressed
      ? asset.compressedBytes!
      : (shouldCompress ? zlibCompress(asset.bytes!) : asset.bytes!);
  final int assetFlags =
      _kAudioFlagHasBytes | (shouldCompress ? _kAudioFlagCompressed : 0);
  out.putUint8(assetFlags);
  if (useRawAudioTrailer) {
    out.putVarUint(payload.length);
    trailerBytes.add(payload);
  } else {
    out.putLengthPrefixedBytes(payload);
  }
}

({List<AudioAssetData> audioAssets, int trailerCursor}) _readAudioAssetsSection(
  AnimationReadBuffer buf,
  Uint8List bytes,
  int trailerCursor, {
  required bool useRawAudioTrailer,
}) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 5);
  int cursor = trailerCursor;
  final List<AudioAssetData> assets = <AudioAssetData>[];
  for (int i = 0; i < count; i++) {
    final (:AudioAssetData asset, :int nextCursor) = _readAudioAsset(
      buf,
      bytes,
      cursor,
      useRawAudioTrailer: useRawAudioTrailer,
    );
    assets.add(asset);
    cursor = nextCursor;
  }
  return (audioAssets: assets, trailerCursor: cursor);
}

({AudioAssetData asset, int nextCursor}) _readAudioAsset(
  AnimationReadBuffer buf,
  Uint8List bytes,
  int trailerCursor, {
  required bool useRawAudioTrailer,
}) {
  final CodecAudioFormat format =
      _readEnum(buf, CodecAudioFormat.values, 'CodecAudioFormat');
  final int nameId = buf.getUint16();
  final int durationMs = buf.getVarUint();
  final int assetFlags = buf.getUint8();
  if ((assetFlags & _kAudioFlagHasBytes) == 0) {
    return (
      asset: AudioAssetData.external(
        format: format,
        nameId: nameId,
        durationMs: durationMs,
      ),
      nextCursor: trailerCursor,
    );
  }
  final bool isCompressed = (assetFlags & _kAudioFlagCompressed) != 0;
  final Uint8List payload;
  int nextCursor = trailerCursor;
  if (useRawAudioTrailer) {
    final ({Uint8List slice, int nextCursor}) res = _readTrailerSlice(
      buf,
      bytes,
      trailerCursor,
      'VANIM rawAudioTrailer slice exceeds stream bounds.',
    );
    payload = res.slice;
    nextCursor = res.nextCursor;
  } else {
    payload = Uint8List.fromList(buf.getLengthPrefixedBytes());
  }
  if (isCompressed) {
    _validateZlibHeader(payload, 'rawAudioTrailer');
    return (
      asset: AudioAssetData.compressed(
        format: format,
        compressedBytes: payload,
        nameId: nameId,
        durationMs: durationMs,
      ),
      nextCursor: nextCursor,
    );
  }
  return (
    asset: AudioAssetData(
      format: format,
      bytes: payload,
      nameId: nameId,
      durationMs: durationMs,
    ),
    nextCursor: nextCursor,
  );
}

const int _kCueFlagLoop = 1 << 2;
const int _kCueFlagVolume = 1 << 3;
const int _kCueFlagClipOffset = 1 << 4;
const int _kCueFlagEventName = 1 << 5;
const int _kCueFlagAnimationIndex = 1 << 6;

void _writeAudioCuesSection(
  AnimationWriteBuffer out,
  List<AudioCueData> audioCues,
) {
  if (audioCues.isEmpty) return;
  out
    ..putUint8(SectionTag.audioCues)
    ..putVarUint(audioCues.length);
  for (final AudioCueData cue in audioCues) {
    _writeAudioCue(out, cue);
  }
}

void _writeAudioCue(AnimationWriteBuffer out, AudioCueData cue) {
  final bool hasVolume = (cue.volume - 1.0).abs() > 1e-5;
  final bool hasOffset = cue.clipOffsetMs > 0;
  final bool hasEvent = cue.eventNameId != kNoResourceId;
  final bool hasAnim = cue.animationIndex != kNoResourceId;
  final int kindFlags = (cue.kind.index & 0x03) |
      (cue.loop ? _kCueFlagLoop : 0) |
      (hasVolume ? _kCueFlagVolume : 0) |
      (hasOffset ? _kCueFlagClipOffset : 0) |
      (hasEvent ? _kCueFlagEventName : 0) |
      (hasAnim ? _kCueFlagAnimationIndex : 0);
  out
    ..putUint16(cue.assetId)
    ..putUint8(kindFlags)
    ..putVarUint(cue.compositionIndex);
  if (hasAnim) out.putUint16(cue.animationIndex);
  if (hasEvent) out.putUint16(cue.eventNameId);
  out.putFloat32(cue.startFrame);
  if (cue.kind == AudioCueKind.ranged) out.putFloat32(cue.endFrame);
  if (hasOffset) out.putVarUint(cue.clipOffsetMs);
  if (hasVolume) out.putFloat32(cue.volume);
}

List<AudioCueData> _readAudioCuesSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 8);
  return List<AudioCueData>.generate(count, (_) => _readAudioCue(buf));
}

AudioCueData _readAudioCue(AnimationReadBuffer buf) {
  final int assetId = buf.getUint16();
  final int kindFlags = buf.getUint8();
  final AudioCueKind kind =
      _enumAt(kindFlags & 0x03, AudioCueKind.values, 'AudioCueKind');
  final int compositionIndex = buf.getVarUint();
  final int animationIndex = (kindFlags & _kCueFlagAnimationIndex) != 0
      ? buf.getUint16()
      : kNoResourceId;
  final int eventNameId =
      (kindFlags & _kCueFlagEventName) != 0 ? buf.getUint16() : kNoResourceId;
  final double startFrame = buf.getFloat32();
  final double endFrame = kind == AudioCueKind.ranged ? buf.getFloat32() : 0.0;
  final int clipOffsetMs =
      (kindFlags & _kCueFlagClipOffset) != 0 ? buf.getVarUint() : 0;
  final double volume =
      (kindFlags & _kCueFlagVolume) != 0 ? buf.getFloat32() : 1.0;
  return AudioCueData(
    assetId: assetId,
    kind: kind,
    compositionIndex: compositionIndex,
    animationIndex: animationIndex,
    eventNameId: eventNameId,
    startFrame: startFrame,
    endFrame: endFrame,
    clipOffsetMs: clipOffsetMs,
    volume: volume,
    loop: (kindFlags & _kCueFlagLoop) != 0,
  );
}

void _writeEffectsSection(AnimationWriteBuffer out, List<EffectData> effects) {
  if (effects.isEmpty) return;
  out
    ..putUint8(SectionTag.effects)
    ..putVarUint(effects.length);
  for (final EffectData fx in effects) {
    out
      ..putUint8(fx.kind.index)
      ..putFloatList(fx.params);
    _writeUint32List(out, fx.intParams ?? Uint32List(0));
  }
}

List<EffectData> _readEffectsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 3);
  return List<EffectData>.generate(count, (_) {
    final EffectKind kind = _readEnum(buf, EffectKind.values, 'EffectKind');
    final Float32List params = buf.getFloatList();
    final Uint32List intParams = _readUint32List(buf);
    return EffectData(
      kind: kind,
      params: params,
      intParams: intParams.isEmpty ? null : intParams,
    );
  });
}

void _writeSkinsSection(
  AnimationWriteBuffer out,
  List<GeometrySkinData> skins, {
  required bool deltaPaths,
}) {
  if (skins.isEmpty) return;
  out
    ..putUint8(SectionTag.skins)
    ..putVarUint(skins.length);
  for (final GeometrySkinData skin in skins) {
    if (skin.packedBoneIndices.length != skin.packedWeights.length) {
      throw ArgumentError(
        'GeometrySkinData packedBoneIndices (${skin.packedBoneIndices.length}) '
        'and packedWeights (${skin.packedWeights.length}) must have equal length.',
      );
    }
    out
      ..putVarUint(skin.compositionIndex)
      ..putVarUint(skin.shapeNodeIndex)
      ..putVarUint(skin.geometryId);
    _writeUint16List(out, skin.tendonBoneNodeIndices);
    out
      ..putFloatList(skin.tendonInvBindMatrices)
      ..putFloatList(skin.baseCoords, deltaEncode: deltaPaths)
      ..putVarUint(skin.packedBoneIndices.length);
    for (int i = 0; i < skin.packedBoneIndices.length; i++) {
      out.putUint32(skin.packedBoneIndices[i]);
    }
    for (int i = 0; i < skin.packedWeights.length; i++) {
      out.putUint32(skin.packedWeights[i]);
    }
  }
}

List<GeometrySkinData> _readSkinsSection(
  AnimationReadBuffer buf, {
  required bool deltaPaths,
}) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 7);
  return List<GeometrySkinData>.generate(count, (_) {
    final int compIdx = buf.getVarUint();
    final int shapeNodeIdx = buf.getVarUint();
    final int geomId = buf.getVarUint();
    final Uint16List tendonBones = _readUint16List(buf);
    final Float32List invBinds = buf.getFloatList();
    final Float32List baseCoords = buf.getFloatList(deltaEncode: deltaPaths);
    final int pointCount = buf.getVarUint();
    buf.requireCount(pointCount, minBytesPerItem: 8);
    final Uint32List packedIdxs = Uint32List(pointCount);
    for (int i = 0; i < pointCount; i++) {
      packedIdxs[i] = buf.getUint32();
    }
    final Uint32List packedWeights = Uint32List(pointCount);
    for (int i = 0; i < pointCount; i++) {
      packedWeights[i] = buf.getUint32();
    }
    return GeometrySkinData(
      compositionIndex: compIdx,
      shapeNodeIndex: shapeNodeIdx,
      geometryId: geomId,
      tendonBoneNodeIndices: tendonBones,
      tendonInvBindMatrices: invBinds,
      baseCoords: baseCoords,
      packedBoneIndices: packedIdxs,
      packedWeights: packedWeights,
    );
  });
}

Map<String, int> _writeFloatListPoolSection(
  AnimationWriteBuffer out,
  VectorAnimationData data, {
  required bool fp16Keyframes,
  required bool deltaFloatLists,
}) {
  if (data.animations.isEmpty) return const <String, int>{};
  final double quantScale = fp16Keyframes ? 8.0 : 16.0;
  final Map<String, ({int count, Float32List vals, bool quant})> stats =
      <String, ({int count, Float32List vals, bool quant})>{};
  for (final AnimationClipData clip in data.animations) {
    for (final TrackData track in clip.tracks) {
      _collectTrackPoolCandidates(
        track,
        data.geometries,
        stats,
        (quantScale: quantScale, deltaFloatLists: deltaFloatLists),
      );
    }
  }
  final Map<String, int> poolIndexBySig = <String, int>{};
  final List<(Float32List, bool)> poolEntries = <(Float32List, bool)>[];
  for (final MapEntry<String, ({int count, Float32List vals, bool quant})> e
      in stats.entries) {
    if (e.value.count >= 2) {
      poolIndexBySig[e.key] = poolEntries.length;
      poolEntries.add((e.value.vals, e.value.quant));
    }
  }
  if (poolEntries.isEmpty) return poolIndexBySig;
  out
    ..putUint8(SectionTag.floatListPool)
    ..putVarUint(poolEntries.length);
  for (final (Float32List vals, bool q) in poolEntries) {
    if (q) {
      out
        ..putUint8(1)
        ..putVarUint(vals.length);
      _writeQuantized2DDelta(out, vals, quantScale);
    } else {
      out
        ..putUint8(0)
        ..putFloatList(vals, halfPrecision: fp16Keyframes);
    }
  }
  return poolIndexBySig;
}

void _collectTrackPoolCandidates(
  TrackData track,
  List<GeometryData> geometries,
  Map<String, ({int count, Float32List vals, bool quant})> stats,
  ({double quantScale, bool deltaFloatLists}) opts,
) {
  if (track.valueType != KeyframeValueType.floatList) return;
  final bool trackQuant = opts.deltaFloatLists &&
      track.property == AnimatedProperty.pathVertices &&
      _canQuantizeTrack(track);
  final Float32List? restCoords =
      (track.targetKind == TrackTargetKind.geometry &&
              track.property == AnimatedProperty.pathVertices &&
              track.targetId < geometries.length)
          ? geometries[track.targetId].coordinates
          : null;
  for (final KeyframeData kf in track.keyframes) {
    final Float32List? vals = kf.floatListValue;
    if (vals == null || vals.length < 4) continue;
    if (_coordsMatchRest(
      vals,
      restCoords,
      opts.quantScale,
      useQuant: trackQuant,
    )) {
      continue;
    }
    final String sig =
        _floatListSig(vals, opts.quantScale, useQuant: trackQuant);
    final ({int count, Float32List vals, bool quant})? prev = stats[sig];
    stats[sig] = prev == null
        ? (count: 1, vals: vals, quant: trackQuant)
        : (count: prev.count + 1, vals: prev.vals, quant: prev.quant);
  }
}

List<Float32List> _readFloatListPoolSection(
  AnimationReadBuffer buf, {
  required bool fp16Keyframes,
}) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 2);
  final double poolInvScale = 1.0 / (fp16Keyframes ? 8.0 : 16.0);
  return List<Float32List>.generate(count, (_) {
    final int mode = buf.getUint8();
    if (mode == 1) {
      final int len = buf.getVarUint();
      buf.requireCount(len, minBytesPerItem: 1);
      return _readQuantized2DDelta(buf, len, poolInvScale);
    }
    return buf.getFloatList(halfPrecision: fp16Keyframes);
  });
}
