// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Binary encoder and decoder for the VANIM animated vector graphics format.
library;

import 'dart:typed_data';

import 'buffer.dart';
import 'constants.dart';
import 'fp16.dart';
import 'model.dart';
import 'view_model_model.dart';
import 'zlib_platform.dart';

/// Stateless encoder and decoder for the VANIM binary format.
///
/// Use [encode] to serialize a [VectorAnimationData] model into a compact
/// `Uint8List`, and [decode] to reconstruct it at runtime.
final class VectorAnimationsCodec {
  /// Creates a stateless [VectorAnimationsCodec].
  const VectorAnimationsCodec();

  /// Upper bound on uncompressed payload size accepted by [decode] (256 MiB)
  /// to defend against malformed decompression bombs.
  static const int kMaxDecodedPayloadBytes = 256 * 1024 * 1024;

  static bool _pathsFitInFp16(
    VectorAnimationData data, {
    required bool deltaPaths,
  }) {
    for (final GeometryData geom in data.geometries) {
      switch (geom.kind) {
        case GeometryKind.staticPath:
          final Float32List? coords = geom.coordinates;
          if (coords == null) continue;
          if (!deltaPaths) {
            for (int i = 0; i < coords.length; i++) {
              if (!fitsInFp16Range(coords[i])) return false;
            }
          } else {
            double prevX = 0.0;
            double prevY = 0.0;
            for (int i = 0; i < coords.length; i++) {
              final double v = coords[i];
              if (!fitsInFp16Range(v)) return false;
              final double d = i.isEven ? v - prevX : v - prevY;
              if (!fitsInFp16Range(d)) return false;
              if (i.isEven) {
                prevX += halfToFloat(floatToHalf(d));
              } else {
                prevY += halfToFloat(floatToHalf(d));
              }
            }
          }
        case GeometryKind.rect:
        case GeometryKind.ellipse:
        case GeometryKind.polystar:
          final Float32List? params = geom.params;
          if (params == null) continue;
          for (int i = 0; i < params.length; i++) {
            if (!fitsInFp16Range(params[i])) return false;
          }
        case GeometryKind.morphPath:
        case GeometryKind.uvMesh:
          break;
      }
    }
    return true;
  }

  static bool _canQuantizeTrack(TrackData track) {
    for (final KeyframeData kf in track.keyframes) {
      final Float32List? vals = kf.floatListValue;
      if (vals == null) continue;
      for (int i = 0; i < vals.length; i++) {
        final double v = vals[i];
        if (!v.isFinite || v.abs() > 5e5) return false;
      }
    }
    return true;
  }

  static bool _keyframesFitInFp16(
    VectorAnimationData data, {
    required bool deltaFloatLists,
  }) {
    for (final AnimationClipData clip in data.animations) {
      for (final TrackData track in clip.tracks) {
        final bool quantPath = deltaFloatLists &&
            track.valueType == KeyframeValueType.floatList &&
            track.property == AnimatedProperty.pathVertices &&
            _canQuantizeTrack(track);
        for (final KeyframeData kf in track.keyframes) {
          if (kf.interpolation == InterpolationMode.cubicBezier) {
            if (!fitsInFp16Range(kf.easingX1) ||
                !fitsInFp16Range(kf.easingY1) ||
                !fitsInFp16Range(kf.easingX2) ||
                !fitsInFp16Range(kf.easingY2)) {
              return false;
            }
          }
          if (kf.hasSpatialTangents) {
            if (!fitsInFp16Range(kf.spatialOutX) ||
                !fitsInFp16Range(kf.spatialOutY) ||
                !fitsInFp16Range(kf.spatialInX) ||
                !fitsInFp16Range(kf.spatialInY)) {
              return false;
            }
          }
          switch (track.valueType) {
            case KeyframeValueType.scalar:
              if (!fitsInFp16Range(kf.scalarValue)) return false;
            case KeyframeValueType.vec2:
              if (!fitsInFp16Range(kf.vec2X) || !fitsInFp16Range(kf.vec2Y)) {
                return false;
              }
            case KeyframeValueType.floatList:
              if (!quantPath) {
                final Float32List? vals = kf.floatListValue;
                if (vals != null) {
                  for (int i = 0; i < vals.length; i++) {
                    if (!fitsInFp16Range(vals[i])) return false;
                  }
                }
              }
            case KeyframeValueType.color:
            case KeyframeValueType.boolVal:
            case KeyframeValueType.intVal:
              break;
          }
        }
      }
    }
    return true;
  }

  /// Encodes [data] into a VANIM binary byte buffer.
  ///
  /// Optional encoding modes such as [CodecFlags.compressed],
  /// [CodecFlags.fp16Paths], [CodecFlags.fp16Keyframes], and
  /// [CodecFlags.deltaPaths] are controlled via `data.flags` or overridden via
  /// [flagsOverride].
  Uint8List encode(VectorAnimationData data, {int? flagsOverride}) {
    int flags = flagsOverride ?? data.flags;
    if (data.stateMachines.isNotEmpty) {
      flags |= CodecFlags.hasStateMachines;
    }

    final bool compress = (flags & CodecFlags.compressed) != 0;
    final bool hasPrecompressedImages = compress &&
        data.images.any(
          (ImageAssetData img) =>
              (img.format == CodecImageFormat.png ||
                  img.format == CodecImageFormat.jpeg ||
                  img.format == CodecImageFormat.webp) &&
              img.bytes.length >= 256,
        );
    if (hasPrecompressedImages) {
      flags |= CodecFlags.rawImageTrailer;
    } else {
      flags &= ~CodecFlags.rawImageTrailer;
    }
    final bool hasTrailerFonts = compress &&
        data.fonts.any(
          (FontAssetData f) => f.isCompressed || f.encodedByteLength >= 256,
        );
    if (hasTrailerFonts) {
      flags |= CodecFlags.compressedFontTrailer;
    } else {
      flags &= ~CodecFlags.compressedFontTrailer;
    }
    final bool deltaPaths = (flags & CodecFlags.deltaPaths) != 0;
    final bool deltaFloatLists = (flags & CodecFlags.deltaFloatLists) != 0;
    if ((flags & CodecFlags.fp16Paths) != 0 &&
        !_pathsFitInFp16(data, deltaPaths: deltaPaths)) {
      flags &= ~CodecFlags.fp16Paths;
    }
    if ((flags & CodecFlags.fp16Keyframes) != 0 &&
        !_keyframesFitInFp16(data, deltaFloatLists: deltaFloatLists)) {
      flags &= ~CodecFlags.fp16Keyframes;
    }
    final bool fp16Paths = (flags & CodecFlags.fp16Paths) != 0;
    final bool fp16Keyframes = (flags & CodecFlags.fp16Keyframes) != 0;
    final bool useRawImageTrailer = (flags & CodecFlags.rawImageTrailer) != 0;
    final bool useCompressedFontTrailer =
        (flags & CodecFlags.compressedFontTrailer) != 0;
    final bool useTrailer = useRawImageTrailer || useCompressedFontTrailer;
    final BytesBuilder rawImageTrailerBytes = BytesBuilder(copy: false);

    final AnimationWriteBuffer payload = AnimationWriteBuffer();

    // Global metadata inside payload
    payload
      ..putFloat32(data.width)
      ..putFloat32(data.height)
      ..putFloat32(data.fps)
      ..putFloat32(data.inPoint)
      ..putFloat32(data.outPoint)
      ..putVarUint(data.defaultCompositionIndex)
      ..putVarUint(data.defaultAnimationIndex);

    // Section 1: String Table
    if (data.strings.isNotEmpty) {
      payload
        ..putUint8(SectionTag.strings)
        ..putVarUint(data.strings.length);
      for (final String s in data.strings) {
        payload.putString(s);
      }
    }

    // Section 2: Images
    if (data.images.isNotEmpty) {
      payload
        ..putUint8(SectionTag.images)
        ..putVarUint(data.images.length);
      for (final ImageAssetData img in data.images) {
        payload
          ..putUint8(img.format.index)
          ..putVarUint(img.width)
          ..putVarUint(img.height)
          ..putUint16(img.nameId);
        final bool storeInTrailer = useRawImageTrailer &&
            (img.format == CodecImageFormat.png ||
                img.format == CodecImageFormat.jpeg ||
                img.format == CodecImageFormat.webp);
        if (storeInTrailer) {
          payload.putVarUint(img.bytes.length);
          rawImageTrailerBytes.add(img.bytes);
        } else {
          payload.putLengthPrefixedBytes(img.bytes);
        }
      }
    }

    // Section 3: Geometries
    if (data.geometries.isNotEmpty) {
      payload
        ..putUint8(SectionTag.geometries)
        ..putVarUint(data.geometries.length);
      for (final GeometryData geom in data.geometries) {
        payload
          ..putUint8(geom.kind.index)
          ..putUint8(geom.fillRule.index);
        switch (geom.kind) {
          case GeometryKind.staticPath:
          case GeometryKind.morphPath:
            final Uint8List verbs = geom.verbs ?? Uint8List(0);
            final Float32List coords = geom.coordinates ?? Float32List(0);
            payload
              ..putLengthPrefixedBytes(verbs)
              ..putFloatList(
                coords,
                halfPrecision:
                    fp16Paths && geom.kind == GeometryKind.staticPath,
                deltaEncode: deltaPaths && geom.kind == GeometryKind.staticPath,
              );
          case GeometryKind.rect:
          case GeometryKind.ellipse:
          case GeometryKind.polystar:
            final Float32List params = geom.params ?? Float32List(0);
            payload.putFloatList(params, halfPrecision: fp16Paths);
          case GeometryKind.uvMesh:
            final Float32List coords = geom.coordinates ?? Float32List(0);
            final Float32List uvs = geom.params ?? Float32List(0);
            final Uint16List idx = geom.indices ?? Uint16List(0);
            payload
              ..putFloatList(coords, halfPrecision: false)
              ..putFloatList(uvs, halfPrecision: false)
              ..putVarUint(idx.length);
            for (int ii = 0; ii < idx.length; ii++) {
              payload.putVarUint(idx[ii]);
            }
        }
      }
    }

    // Section 4: Shaders
    if (data.shaders.isNotEmpty) {
      payload
        ..putUint8(SectionTag.shaders)
        ..putVarUint(data.shaders.length);
      for (final ShaderData shader in data.shaders) {
        payload
          ..putUint8(shader.kind.index)
          ..putUint8(shader.tileMode.index);
        switch (shader.kind) {
          case ShaderKind.linearGradient:
          case ShaderKind.radialGradient:
          case ShaderKind.sweepGradient:
            payload
              ..putFloat32(shader.startX)
              ..putFloat32(shader.startY)
              ..putFloat32(shader.endX)
              ..putFloat32(shader.endY);
            if (shader.kind == ShaderKind.radialGradient) {
              payload.putFloat32(shader.radius);
              final bool hasFocal =
                  shader.focalX != null && shader.focalY != null;
              payload.putBool(hasFocal);
              if (hasFocal) {
                payload
                  ..putFloat32(shader.focalX!)
                  ..putFloat32(shader.focalY!)
                  ..putFloat32(shader.focalRadius);
              }
            }
            final Uint32List colors = shader.colors ?? Uint32List(0);
            payload.putVarUint(colors.length);
            for (int i = 0; i < colors.length; i++) {
              payload.putUint32(colors[i]);
            }
            payload.putFloatList(shader.stops ?? Float32List(0));
            final bool hasTransform =
                shader.transform != null && shader.transform!.length == 6;
            payload.putBool(hasTransform);
            if (hasTransform) {
              for (int i = 0; i < 6; i++) {
                payload.putFloat32(shader.transform![i]);
              }
            }
          case ShaderKind.customGlsl:
            payload
              ..putUint16(shader.customShaderNameId)
              ..putFloatList(shader.customUniforms ?? Float32List(0));
        }
      }
    }

    // Section 5: Paints
    if (data.paints.isNotEmpty) {
      payload
        ..putUint8(SectionTag.paints)
        ..putVarUint(data.paints.length);
      for (final PaintData paint in data.paints) {
        payload
          ..putUint8(paint.style.index)
          ..putUint32(paint.color)
          ..putFloat32(paint.opacity)
          ..putUint8(paint.blendMode.index)
          ..putUint16(paint.shaderId);
        if (paint.style == CodecPaintStyle.stroke) {
          payload
            ..putFloat32(paint.strokeWidth)
            ..putUint8(paint.strokeCap.index)
            ..putUint8(paint.strokeJoin.index)
            ..putFloat32(paint.miterLimit)
            ..putFloatList(paint.dashArray ?? Float32List(0))
            ..putFloat32(paint.dashOffset);
        }
      }
    }

    // Section 6: Text Configs
    if (data.textConfigs.isNotEmpty) {
      payload
        ..putUint8(SectionTag.textConfigs)
        ..putVarUint(data.textConfigs.length);
      for (final TextConfigData tc in data.textConfigs) {
        payload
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
      final bool hasTextRunExtras = data.textConfigs.any(
        (TextConfigData tc) =>
            tc.baselineMode != 0 ||
            tc.boxHeight > 0.0 ||
            tc.verticalAlign != 0 ||
            tc.overflow != 0 ||
            tc.strokeFirst ||
            tc.runs.isNotEmpty,
      );
      if (hasTextRunExtras) {
        payload
          ..putUint8(SectionTag.textRuns)
          ..putVarUint(data.textConfigs.length);
        for (final TextConfigData tc in data.textConfigs) {
          final bool hasBoxH = tc.boxHeight > 0.0;
          final int bmByte = (tc.baselineMode & 0x03) |
              ((tc.verticalAlign & 0x03) << 2) |
              (hasBoxH ? 0x10 : 0) |
              ((tc.overflow & 0x03) << 5) |
              (tc.strokeFirst ? 0x80 : 0);
          payload.putUint8(bmByte);
          if (hasBoxH) {
            payload.putFloat32(tc.boxHeight);
          }
          payload.putVarUint(tc.runs.length);
          for (final TextRunData r in tc.runs) {
            final bool hasExtraFills = r.extraFillPaintIds.isNotEmpty;
            final int runFlags = (r.italic ? 0x01 : 0) |
                (hasExtraFills ? 0x02 : 0) |
                (r.strokeFirst ? 0x04 : 0);
            payload
              ..putUint16(r.textId)
              ..putUint16(r.fontFamilyId)
              ..putFloat32(r.fontSize)
              ..putUint16(r.fontWeight)
              ..putUint8(runFlags)
              ..putFloat32(r.letterSpacing)
              ..putUint16(r.fillPaintId)
              ..putUint16(r.strokePaintId)
              ..putFloat32(r.blurSigma);
            if (hasExtraFills) {
              payload.putVarUint(r.extraFillPaintIds.length);
              for (int ei = 0; ei < r.extraFillPaintIds.length; ei++) {
                payload
                  ..putUint16(r.extraFillPaintIds[ei])
                  ..putFloat32(
                    ei < r.extraFillBlurSigmas.length
                        ? r.extraFillBlurSigmas[ei]
                        : 0.0,
                  );
              }
            }
          }
        }
      }
    }

    // Section 6b: Optional embedded font assets
    if (data.fonts.isNotEmpty) {
      payload
        ..putUint8(SectionTag.fonts)
        ..putVarUint(data.fonts.length);
      for (final FontAssetData font in data.fonts) {
        payload.putUint16(font.nameId);
        if (useCompressedFontTrailer) {
          final double ascent =
              font.ascentRatio ?? _parseTtfAscentRatio(font.bytes) ?? 0.0;
          final bool varWght =
              font.isVariableWght ?? _hasTtfVariableWght(font.bytes);
          final Uint8List compressedFont = font.isCompressed
              ? font.compressedBytes!
              : zlibCompress(font.bytes);
          payload
            ..putFloat32(ascent)
            ..putUint8(varWght ? 1 : 0)
            ..putVarUint(compressedFont.length);
          rawImageTrailerBytes.add(compressedFont);
        } else {
          payload.putLengthPrefixedBytes(font.bytes);
        }
      }
    }

    // Section 7: Effects
    if (data.effects.isNotEmpty) {
      payload
        ..putUint8(SectionTag.effects)
        ..putVarUint(data.effects.length);
      for (final EffectData fx in data.effects) {
        payload
          ..putUint8(fx.kind.index)
          ..putFloatList(fx.params);
        final Uint32List intParams = fx.intParams ?? Uint32List(0);
        payload.putVarUint(intParams.length);
        for (int i = 0; i < intParams.length; i++) {
          payload.putUint32(intParams[i]);
        }
      }
    }

    // Section 8: Compositions
    if (data.compositions.isNotEmpty) {
      payload
        ..putUint8(SectionTag.compositions)
        ..putVarUint(data.compositions.length);
      for (final CompositionData comp in data.compositions) {
        payload
          ..putUint16(comp.nameId)
          ..putFloat32(comp.width)
          ..putFloat32(comp.height)
          ..putVarUint(comp.nodes.length);
        for (final NodeData node in comp.nodes) {
          _writeNode(payload, node);
        }
      }
      if (data.compositions.any((CompositionData c) => !c.clipToBounds)) {
        payload
          ..putUint8(SectionTag.compositionFlags)
          ..putVarUint(data.compositions.length);
        for (final CompositionData comp in data.compositions) {
          payload.putUint8(comp.clipToBounds ? 1 : 0);
        }
      }
    }

    // Section 8b: Deduplicated cross-animation floatList blob pool (only
    // emitted when at least one floatList blob appears >= 2 times).
    final double poolQuantScale = fp16Keyframes ? 8.0 : 16.0;
    final Map<String, int> poolIndexBySig = <String, int>{};
    final List<(Float32List vals, bool quantDelta)> poolEntries =
        <(Float32List, bool)>[];
    String floatListSig(Float32List vals, {required bool useQuant}) {
      if (useQuant) {
        final StringBuffer sb = StringBuffer('q:');
        for (int i = 0; i < vals.length; i++) {
          if (i > 0) sb.write(',');
          sb.write((vals[i] * poolQuantScale).round());
        }
        return sb.toString();
      }
      final Uint32List bits = vals.buffer.asUint32List(
        vals.offsetInBytes,
        vals.length,
      );
      final StringBuffer sb = StringBuffer('r:');
      for (int i = 0; i < bits.length; i++) {
        if (i > 0) sb.write(',');
        sb.write(bits[i]);
      }
      return sb.toString();
    }

    bool matchesRestGeometry(
      TrackData track,
      Float32List vals, {
      required bool useQuant,
    }) {
      if (track.targetKind != TrackTargetKind.geometry ||
          track.property != AnimatedProperty.pathVertices ||
          track.targetId >= data.geometries.length) {
        return false;
      }
      final Float32List? rest = data.geometries[track.targetId].coordinates;
      if (rest == null || rest.length != vals.length) return false;
      if (useQuant) {
        for (int i = 0; i < vals.length; i++) {
          if ((vals[i] * poolQuantScale).round() !=
              (rest[i] * poolQuantScale).round()) {
            return false;
          }
        }
        return true;
      }
      for (int i = 0; i < vals.length; i++) {
        if (vals[i] != rest[i]) return false;
      }
      return true;
    }

    if (data.animations.isNotEmpty) {
      final Map<String, int> sigCounts = <String, int>{};
      final Map<String, (Float32List, bool)> sigSample =
          <String, (Float32List, bool)>{};
      for (final AnimationClipData clip in data.animations) {
        for (final TrackData track in clip.tracks) {
          if (track.valueType != KeyframeValueType.floatList) continue;
          final bool trackQuant = deltaFloatLists &&
              track.property == AnimatedProperty.pathVertices &&
              _canQuantizeTrack(track);
          for (final KeyframeData kf in track.keyframes) {
            final Float32List? vals = kf.floatListValue;
            if (vals == null || vals.length < 4) continue;
            if (matchesRestGeometry(track, vals, useQuant: trackQuant)) {
              continue;
            }
            final String sig = floatListSig(vals, useQuant: trackQuant);
            sigCounts[sig] = (sigCounts[sig] ?? 0) + 1;
            sigSample.putIfAbsent(sig, () => (vals, trackQuant));
          }
        }
      }
      for (final MapEntry<String, int> e in sigCounts.entries) {
        if (e.value >= 2) {
          poolIndexBySig[e.key] = poolEntries.length;
          poolEntries.add(sigSample[e.key]!);
        }
      }
      if (poolEntries.isNotEmpty) {
        payload
          ..putUint8(SectionTag.floatListPool)
          ..putVarUint(poolEntries.length);
        for (final (Float32List vals, bool q) in poolEntries) {
          if (q) {
            payload
              ..putUint8(1)
              ..putVarUint(vals.length);
            int prevX = 0;
            int prevY = 0;
            for (int i = 0; i < vals.length; i++) {
              final int qi = (vals[i] * poolQuantScale).round();
              if (i.isEven) {
                payload.putVarInt(qi - prevX);
                prevX = qi;
              } else {
                payload.putVarInt(qi - prevY);
                prevY = qi;
              }
            }
          } else {
            payload
              ..putUint8(0)
              ..putFloatList(vals, halfPrecision: fp16Keyframes);
          }
        }
      }
    }

    // Section 8c: Runtime 2D Skeletal Skins
    if (data.skins.isNotEmpty) {
      payload
        ..putUint8(SectionTag.skins)
        ..putVarUint(data.skins.length);
      for (final GeometrySkinData skin in data.skins) {
        if (skin.packedBoneIndices.length != skin.packedWeights.length) {
          throw ArgumentError(
            'GeometrySkinData packedBoneIndices (${skin.packedBoneIndices.length}) '
            'and packedWeights (${skin.packedWeights.length}) must have equal length.',
          );
        }
        payload
          ..putVarUint(skin.compositionIndex)
          ..putVarUint(skin.shapeNodeIndex)
          ..putVarUint(skin.geometryId)
          ..putVarUint(skin.tendonBoneNodeIndices.length);
        for (int i = 0; i < skin.tendonBoneNodeIndices.length; i++) {
          payload.putUint16(skin.tendonBoneNodeIndices[i]);
        }
        payload
          ..putFloatList(skin.tendonInvBindMatrices, halfPrecision: false)
          ..putFloatList(
            skin.baseCoords,
            halfPrecision: false,
            deltaEncode: deltaPaths,
          )
          ..putVarUint(skin.packedBoneIndices.length);
        for (int i = 0; i < skin.packedBoneIndices.length; i++) {
          payload.putUint32(skin.packedBoneIndices[i]);
        }
        for (int i = 0; i < skin.packedWeights.length; i++) {
          payload.putUint32(skin.packedWeights[i]);
        }
      }
    }

    // Section 9: Animations
    if (data.animations.isNotEmpty) {
      payload
        ..putUint8(SectionTag.animations)
        ..putVarUint(data.animations.length);
      for (final AnimationClipData clip in data.animations) {
        final int loopByte =
            clip.loopMode.index | (clip.events.isNotEmpty ? 0x80 : 0);
        payload
          ..putUint16(clip.nameId)
          ..putVarUint(clip.compositionIndex)
          ..putFloat32(clip.fps)
          ..putFloat32(clip.inPoint)
          ..putFloat32(clip.outPoint)
          ..putUint8(loopByte)
          ..putFloat32(clip.speed)
          ..putVarUint(clip.tracks.length);
        for (final TrackData track in clip.tracks) {
          _writeTrack(
            payload,
            track,
            fp16Keyframes: fp16Keyframes,
            deltaFloatLists: deltaFloatLists,
            geometries: data.geometries,
            poolIndexBySig: poolIndexBySig,
            floatListSig: floatListSig,
          );
        }
        if (clip.events.isNotEmpty) {
          payload.putVarUint(clip.events.length);
          for (final AnimationEventData ev in clip.events) {
            payload
              ..putFloat32(ev.frame)
              ..putUint16(ev.nameId);
          }
        }
      }
    }

    // Section 10: State Machines
    if (data.stateMachines.isNotEmpty) {
      payload
        ..putUint8(SectionTag.stateMachines)
        ..putVarUint(data.stateMachines.length);
      for (final StateMachineData sm in data.stateMachines) {
        _writeStateMachine(payload, sm);
      }
    }

    // Section 11: Optional ViewModels, DataBindings, ArtboardLists, VM
    // transition conditions & VM actions (zero bytes when absent).
    final bool hasViewModelData = data.viewModels.isNotEmpty ||
        data.viewModelEnums.isNotEmpty ||
        data.viewModelInstances.isNotEmpty ||
        data.dataBindings.isNotEmpty ||
        data.artboardLists.isNotEmpty ||
        data.vmTransitionConditions.isNotEmpty ||
        data.vmListenerActions.isNotEmpty;
    if (hasViewModelData) {
      payload.putUint8(SectionTag.viewModels);
      // Enums
      payload.putVarUint(data.viewModelEnums.length);
      for (final ViewModelEnumData en in data.viewModelEnums) {
        payload
          ..putUint16(en.nameId)
          ..putVarUint(en.valueNameIds.length);
        for (final int vid in en.valueNameIds) {
          payload.putUint16(vid);
        }
      }
      // ViewModel definitions
      payload.putVarUint(data.viewModels.length);
      for (final ViewModelDefData vm in data.viewModels) {
        final bool hasDefInst = vm.defaultInstanceId > 0;
        payload
          ..putUint16(vm.nameId)
          ..putVarUint(
            vm.properties.length | (hasDefInst ? 0x40000000 : 0),
          );
        if (hasDefInst) {
          payload.putVarUint(vm.defaultInstanceId);
        }
        for (final ViewModelPropertyData prop in vm.properties) {
          payload
            ..putUint16(prop.nameId)
            ..putUint8(prop.kind.index)
            ..putUint16(prop.refIndex);
        }
      }
      // ViewModel instances
      payload.putVarUint(data.viewModelInstances.length);
      for (final ViewModelInstanceData inst in data.viewModelInstances) {
        payload
          ..putUint16(inst.nameId)
          ..putVarUint(inst.viewModelIndex)
          ..putVarUint(inst.values.length);
        for (final ViewModelInstanceValueData v in inst.values) {
          final bool hasList = v.listItemInstanceIndices.isNotEmpty;
          payload
            ..putVarUint(v.propertyIndex | (hasList ? 0x40000000 : 0))
            ..putFloat32(v.numberValue)
            ..putUint32(v.intValue)
            ..putUint16(v.stringValueId);
          if (hasList) {
            payload.putVarUint(v.listItemInstanceIndices.length);
            for (final int itemInstIdx in v.listItemInstanceIndices) {
              payload.putVarUint(itemInstIdx);
            }
          }
        }
      }
      // Per-composition ViewModel IDs
      payload.putVarUint(data.compositionViewModelIds.length);
      for (final int vmId in data.compositionViewModelIds) {
        payload.putUint16(vmId);
      }
      // DataBindings
      payload.putVarUint(data.dataBindings.length);
      for (final DataBindData db in data.dataBindings) {
        final bool hasChain = db.converterChain.isNotEmpty;
        payload
          ..putVarUint(db.compositionIndex)
          ..putUint8(db.targetKind.index)
          ..putVarUint(db.targetId)
          ..putUint16(db.targetSubId)
          ..putVarUint(db.sourcePath.length);
        for (int i = 0; i < db.sourcePath.length; i++) {
          payload.putUint16(db.sourcePath[i]);
        }
        payload
          ..putUint8(db.converterKind.index | (hasChain ? 0x80 : 0))
          ..putFloat32(db.converterParam);
        if (hasChain) {
          payload.putVarUint(db.converterChain.length);
          for (final DataConverterStepData step in db.converterChain) {
            payload
              ..putUint8(step.kind.index)
              ..putVarUint(step.flags)
              ..putFloat32(step.p0)
              ..putFloat32(step.p1)
              ..putFloat32(step.p2)
              ..putFloat32(step.p3)
              ..putFloat32(step.p4);
          }
        }
      }
      // ArtboardLists
      payload.putVarUint(data.artboardLists.length);
      for (final ArtboardListData al in data.artboardLists) {
        payload
          ..putVarUint(al.compositionIndex)
          ..putVarUint(al.hostNodeIndex)
          ..putVarUint(al.itemCompositionIndex)
          ..putVarUint(al.maxItems)
          ..putVarUint(al.sourcePath.length);
        for (int i = 0; i < al.sourcePath.length; i++) {
          payload.putUint16(al.sourcePath[i]);
        }
      }
      // VM Transition Conditions
      payload.putVarUint(data.vmTransitionConditions.length);
      for (final VmTransitionConditionData vc in data.vmTransitionConditions) {
        final Uint16List? rhsPath = vc.rhsSourcePath;
        final bool hasRhsPath = rhsPath != null && rhsPath.isNotEmpty;
        final bool hasCmpStr = vc.compareStringId != kNoResourceId;
        final int condFlags = (vc.compareToListIndex ? 0x01 : 0) |
            (hasRhsPath ? 0x02 : 0) |
            (hasCmpStr ? 0x04 : 0);
        payload
          ..putVarUint(vc.stateMachineIndex)
          ..putVarUint(vc.layerIndex)
          ..putVarUint(vc.transitionIndex)
          ..putUint8(vc.kind.index)
          ..putUint8(vc.op.index)
          ..putFloat32(vc.compareValue)
          ..putUint32(vc.compareInt)
          ..putUint8(condFlags)
          ..putVarUint(vc.sourcePath.length);
        for (int i = 0; i < vc.sourcePath.length; i++) {
          payload.putUint16(vc.sourcePath[i]);
        }
        if (hasRhsPath) {
          payload.putVarUint(rhsPath.length);
          for (int i = 0; i < rhsPath.length; i++) {
            payload.putUint16(rhsPath[i]);
          }
        }
        if (hasCmpStr) {
          payload.putUint16(vc.compareStringId);
        }
      }
      // VM Listener / Event Actions
      payload.putVarUint(data.vmListenerActions.length);
      for (final VmListenerActionData va in data.vmListenerActions) {
        payload
          ..putUint8(va.triggerKind.index)
          ..putUint8(va.op.index)
          ..putVarUint(va.stateMachineIndex)
          ..putUint16(va.targetNodeIndex)
          ..putUint8(va.pointerEvent.index)
          ..putUint16(va.animationIndex)
          ..putFloat32(va.eventFrame)
          ..putUint16(va.stringValueId)
          ..putFloat32(va.numberValue)
          ..putUint32(va.intValue)
          ..putVarUint(va.targetPath.length);
        for (int i = 0; i < va.targetPath.length; i++) {
          payload.putUint16(va.targetPath[i]);
        }
        final Uint16List? vp = va.valuePath;
        payload.putVarUint(vp?.length ?? 0);
        if (vp != null) {
          for (int i = 0; i < vp.length; i++) {
            payload.putUint16(vp[i]);
          }
        }
      }
    }

    // Section 12: Optional Live Nested State Machines (zero bytes when absent)
    if (data.nestedStateMachines.isNotEmpty) {
      payload
        ..putUint8(SectionTag.nestedStateMachines)
        ..putVarUint(data.nestedStateMachines.length);
      for (final NestedStateMachineData nsm in data.nestedStateMachines) {
        payload
          ..putVarUint(nsm.compositionIndex)
          ..putVarUint(nsm.precompNodeIndex)
          ..putVarUint(nsm.targetStateMachineIndex);
        final Uint16List? bp = nsm.boundVmPath;
        final int bpLen = bp?.length ?? 0;
        final bool hasSpeed = (nsm.speed - 1.0).abs() > 1e-5;
        if (bpLen < 64) {
          payload.putVarUint(bpLen | (hasSpeed ? 0x40 : 0));
        } else {
          payload
            ..putVarUint(0x80 | (hasSpeed ? 0x40 : 0))
            ..putVarUint(bpLen);
        }
        if (bp != null) {
          for (int i = 0; i < bp.length; i++) {
            payload.putUint16(bp[i]);
          }
        }
        if (hasSpeed) {
          payload.putFloat32(nsm.speed);
        }
        payload.putVarUint(nsm.initialInputs.length);
        for (final NestedInputInitData init in nsm.initialInputs) {
          payload
            ..putVarUint(init.inputIndex)
            ..putFloat32(init.numberValue)
            ..putBool(init.boolValue);
        }
      }
    }

    // Section 13: Optional Live Runtime FollowPathConstraints (zero bytes when absent)
    if (data.followPaths.isNotEmpty) {
      payload
        ..putUint8(SectionTag.followPaths)
        ..putVarUint(data.followPaths.length);
      for (final FollowPathConstraintData fp in data.followPaths) {
        final int flagsByte = (fp.orient ? 1 : 0) | (fp.offset ? 2 : 0);
        payload
          ..putVarUint(fp.compositionIndex)
          ..putVarUint(fp.ownerNodeIndex)
          ..putVarUint(fp.pathGeometryId)
          ..putVarUint(fp.pathShapeNodeIndex)
          ..putFloat32(fp.defaultDistance)
          ..putFloat32(fp.strength)
          ..putUint8(flagsByte);
      }
    }

    // Section 14: Optional Live Runtime IK / Distance / JoystickHandle Constraints
    if (data.liveConstraints.isNotEmpty) {
      payload
        ..putUint8(SectionTag.liveConstraints)
        ..putVarUint(data.liveConstraints.length);
      for (final LiveConstraintData lc in data.liveConstraints) {
        final bool hasClamp = lc.clampFlags != 0;
        final int wireFlags = (lc.flags & 0x7F) | (hasClamp ? 0x80 : 0);
        payload
          ..putUint8(lc.kind.index)
          ..putVarUint(lc.compositionIndex)
          ..putVarUint(lc.ownerNodeIndex)
          ..putVarUint(lc.targetNodeIndex)
          ..putUint16(lc.secondaryNodeIndex)
          ..putUint8(wireFlags)
          ..putFloat32(lc.param0)
          ..putFloat32(lc.param1)
          ..putFloat32(lc.param2)
          ..putFloat32(lc.param3);
        if (hasClamp) {
          payload.putUint8(lc.clampFlags);
          if ((lc.clampFlags & 1) != 0) payload.putFloat32(lc.minX);
          if ((lc.clampFlags & 2) != 0) payload.putFloat32(lc.maxX);
          if ((lc.clampFlags & 4) != 0) payload.putFloat32(lc.minY);
          if ((lc.clampFlags & 8) != 0) payload.putFloat32(lc.maxY);
        }
      }
    }

    // Section 15: Optional Live Runtime Flexbox Layout Tree
    if (data.liveFlexNodes.isNotEmpty) {
      payload
        ..putUint8(SectionTag.liveFlexLayouts)
        ..putVarUint(data.liveFlexNodes.length);
      for (final LiveFlexNodeData lf in data.liveFlexNodes) {
        final int packed0 = (lf.direction & 0x3) |
            ((lf.wrap & 0x3) << 2) |
            ((lf.hAlign & 0x3) << 4) |
            ((lf.vAlign & 0x3) << 6) |
            ((lf.justifyMode & 0x3) << 8) |
            ((lf.widthScaleType & 0x3) << 10) |
            ((lf.heightScaleType & 0x3) << 12) |
            (lf.isAbsolute ? (1 << 14) : 0) |
            (lf.clipToBounds ? (1 << 15) : 0);
        final bool hasExtras = lf.textNodeIndex >= 0 ||
            lf.posEdgeUnits != 0 ||
            lf.posLeft != 0.0 ||
            lf.posRight != 0.0 ||
            lf.posTop != 0.0 ||
            lf.posBottom != 0.0;
        final int packed1 = (lf.widthUnit & 0x3) |
            ((lf.heightUnit & 0x3) << 2) |
            ((lf.alignSelf & 0x7) << 4) |
            (hasExtras ? 0x80 : 0);
        int mask = 0;
        if (lf.baseWidth != 0.0) mask |= 1 << 0;
        if (lf.baseHeight != 0.0) mask |= 1 << 1;
        if (lf.maxWidth != 0.0) mask |= 1 << 2;
        if (lf.maxHeight != 0.0) mask |= 1 << 3;
        if (lf.padLeft != 0.0) mask |= 1 << 4;
        if (lf.padRight != 0.0) mask |= 1 << 5;
        if (lf.padTop != 0.0) mask |= 1 << 6;
        if (lf.padBottom != 0.0) mask |= 1 << 7;
        if (lf.marginLeft != 0.0) mask |= 1 << 8;
        if (lf.marginRight != 0.0) mask |= 1 << 9;
        if (lf.marginTop != 0.0) mask |= 1 << 10;
        if (lf.marginBottom != 0.0) mask |= 1 << 11;
        if (lf.gapH != 0.0) mask |= 1 << 12;
        if (lf.gapV != 0.0) mask |= 1 << 13;
        if (lf.flexGrow != 0.0) mask |= 1 << 14;
        if (lf.flexShrink != 0.0) mask |= 1 << 15;
        payload
          ..putVarUint(lf.compositionIndex)
          ..putVarUint(lf.nodeIndex)
          ..putVarUint(lf.parentFlexIndex < 0 ? 0 : lf.parentFlexIndex + 1)
          ..putVarUint(
            lf.rectGeometryIndex == kNoResourceId
                ? 0
                : lf.rectGeometryIndex + 1,
          )
          ..putUint16(packed0)
          ..putUint8(packed1)
          ..putUint16(mask);
        if ((mask & (1 << 0)) != 0) payload.putFloat32(lf.baseWidth);
        if ((mask & (1 << 1)) != 0) payload.putFloat32(lf.baseHeight);
        if ((mask & (1 << 2)) != 0) payload.putFloat32(lf.maxWidth);
        if ((mask & (1 << 3)) != 0) payload.putFloat32(lf.maxHeight);
        if ((mask & (1 << 4)) != 0) payload.putFloat32(lf.padLeft);
        if ((mask & (1 << 5)) != 0) payload.putFloat32(lf.padRight);
        if ((mask & (1 << 6)) != 0) payload.putFloat32(lf.padTop);
        if ((mask & (1 << 7)) != 0) payload.putFloat32(lf.padBottom);
        if ((mask & (1 << 8)) != 0) payload.putFloat32(lf.marginLeft);
        if ((mask & (1 << 9)) != 0) payload.putFloat32(lf.marginRight);
        if ((mask & (1 << 10)) != 0) payload.putFloat32(lf.marginTop);
        if ((mask & (1 << 11)) != 0) payload.putFloat32(lf.marginBottom);
        if ((mask & (1 << 12)) != 0) payload.putFloat32(lf.gapH);
        if ((mask & (1 << 13)) != 0) payload.putFloat32(lf.gapV);
        if ((mask & (1 << 14)) != 0) payload.putFloat32(lf.flexGrow);
        if ((mask & (1 << 15)) != 0) payload.putFloat32(lf.flexShrink);
        if (hasExtras) {
          int extMask = 0;
          if (lf.textNodeIndex >= 0) extMask |= 1 << 0;
          if (lf.posEdgeUnits != 0) extMask |= 1 << 1;
          if (lf.posLeft != 0.0) extMask |= 1 << 2;
          if (lf.posRight != 0.0) extMask |= 1 << 3;
          if (lf.posTop != 0.0) extMask |= 1 << 4;
          if (lf.posBottom != 0.0) extMask |= 1 << 5;
          payload.putUint8(extMask);
          if ((extMask & (1 << 0)) != 0) payload.putVarUint(lf.textNodeIndex);
          if ((extMask & (1 << 1)) != 0) payload.putUint8(lf.posEdgeUnits);
          if ((extMask & (1 << 2)) != 0) payload.putFloat32(lf.posLeft);
          if ((extMask & (1 << 3)) != 0) payload.putFloat32(lf.posRight);
          if ((extMask & (1 << 4)) != 0) payload.putFloat32(lf.posTop);
          if ((extMask & (1 << 5)) != 0) payload.putFloat32(lf.posBottom);
        }
      }
    }

    payload.putUint8(SectionTag.endOfStream);

    final Uint8List rawPayload = payload.takeBytes();
    final Uint8List finalPayload =
        compress ? zlibCompress(rawPayload) : rawPayload;
    final Uint8List trailerBytes =
        useTrailer ? rawImageTrailerBytes.takeBytes() : Uint8List(0);

    // 12-byte outer header: magic(4) + version(1) + flags(2) + reserved(1) +
    // uncompressedPayloadSize(4), followed by optional 4-byte compressed
    // payload length when `CodecFlags.rawImageTrailer` or
    // `CodecFlags.compressedFontTrailer` is set.
    final AnimationWriteBuffer out = AnimationWriteBuffer(
      initialCapacity:
          12 + (useTrailer ? 4 : 0) + finalPayload.length + trailerBytes.length,
    )
      ..putUint32(kVanimMagicNumber)
      ..putUint8(kVanimVersion)
      ..putUint16(flags)
      ..putUint8(0)
      ..putUint32(rawPayload.length);
    if (useTrailer) {
      out
        ..putUint32(finalPayload.length)
        ..putBytes(finalPayload)
        ..putBytes(trailerBytes);
    } else {
      out.putBytes(finalPayload);
    }

    return out.takeBytes();
  }

  static double? _parseTtfAscentRatio(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final ByteData bd = ByteData.sublistView(bytes);
    final int numTables = bd.getUint16(4);
    if (12 + numTables * 16 > bytes.length) return null;
    int headOff = -1;
    int hheaOff = -1;
    int os2Off = -1;
    for (int i = 0; i < numTables; i++) {
      final int rec = 12 + i * 16;
      final int tag = bd.getUint32(rec);
      final int off = bd.getUint32(rec + 8);
      if (tag == 0x68656164) {
        headOff = off;
      } else if (tag == 0x68686561) {
        hheaOff = off;
      } else if (tag == 0x4F532F32) {
        os2Off = off;
      }
    }
    if (headOff < 0 || headOff + 20 > bytes.length) return null;
    final int upem = bd.getUint16(headOff + 18);
    if (upem <= 0) return null;
    if (os2Off >= 0 && os2Off + 72 <= bytes.length) {
      final int fsSelection = bd.getUint16(os2Off + 62);
      if ((fsSelection & 0x80) != 0) {
        final int typoAsc = bd.getInt16(os2Off + 68);
        if (typoAsc > 0) return typoAsc / upem;
      }
    }
    if (hheaOff >= 0 && hheaOff + 6 <= bytes.length) {
      final int hheaAsc = bd.getInt16(hheaOff + 4);
      if (hheaAsc > 0) return hheaAsc / upem;
    }
    return null;
  }

  static bool _hasTtfVariableWght(Uint8List bytes) {
    if (bytes.length < 12) return false;
    final ByteData bd = ByteData.sublistView(bytes);
    final int numTables = bd.getUint16(4);
    if (12 + numTables * 16 > bytes.length) return false;
    int fvarOff = -1;
    for (int i = 0; i < numTables; i++) {
      final int rec = 12 + i * 16;
      if (bd.getUint32(rec) == 0x66766172) {
        // 'fvar'
        fvarOff = bd.getUint32(rec + 8);
        break;
      }
    }
    if (fvarOff < 0 || fvarOff + 16 > bytes.length) return false;
    final int axesOffset = bd.getUint16(fvarOff + 4);
    final int axisCount = bd.getUint16(fvarOff + 8);
    final int axisSize = bd.getUint16(fvarOff + 10);
    if (axisSize < 20) return false;
    final int start = fvarOff + axesOffset;
    for (int i = 0; i < axisCount; i++) {
      final int pos = start + i * axisSize;
      if (pos + 4 > bytes.length) break;
      if (bd.getUint32(pos) == 0x77676874) {
        // 'wght'
        return true;
      }
    }
    return false;
  }

  /// Decodes a VANIM binary byte buffer back into a [VectorAnimationData].
  ///
  /// Throws a [FormatException] if the magic header, version, or stream
  /// framing is invalid.
  VectorAnimationData decode(Uint8List bytes) {
    if (bytes.length < 12) {
      throw const FormatException(
        'Buffer too short to contain a valid VANIM header.',
      );
    }

    final AnimationReadBuffer header = AnimationReadBuffer(bytes);
    final int magic = header.getUint32();
    if (magic != kVanimMagicNumber) {
      throw FormatException(
        'Invalid VANIM magic number: 0x${magic.toRadixString(16)}.',
      );
    }
    final int version = header.getUint8();
    if (version != kVanimVersion) {
      throw FormatException(
        'Unsupported VANIM version: $version (expected $kVanimVersion).',
      );
    }
    final int flags = header.getUint16();
    header.getUint8(); // reserved
    final int expectedUncompressedSize = header.getUint32();

    final bool compressed = (flags & CodecFlags.compressed) != 0;
    final bool fp16Paths = (flags & CodecFlags.fp16Paths) != 0;
    final bool fp16Keyframes = (flags & CodecFlags.fp16Keyframes) != 0;
    final bool deltaPaths = (flags & CodecFlags.deltaPaths) != 0;
    final bool deltaFloatLists = (flags & CodecFlags.deltaFloatLists) != 0;
    final bool useRawImageTrailer = (flags & CodecFlags.rawImageTrailer) != 0;
    final bool useCompressedFontTrailer =
        (flags & CodecFlags.compressedFontTrailer) != 0;
    final bool useTrailer = useRawImageTrailer || useCompressedFontTrailer;

    if (expectedUncompressedSize > kMaxDecodedPayloadBytes) {
      throw FormatException(
        'VANIM declared payload size $expectedUncompressedSize exceeds '
        'maximum allowed $kMaxDecodedPayloadBytes bytes.',
      );
    }

    final Uint8List payloadSlice;
    int trailerCursor = bytes.length;
    if (useTrailer) {
      final int compressedLen = header.getUint32();
      final int payloadStart = header.offset;
      if (compressedLen > bytes.length - payloadStart) {
        throw const FormatException(
          'VANIM trailer payload length exceeds stream bounds.',
        );
      }
      final int payloadEnd = payloadStart + compressedLen;
      payloadSlice = Uint8List.sublistView(bytes, payloadStart, payloadEnd);
      trailerCursor = payloadEnd;
    } else {
      payloadSlice = Uint8List.sublistView(bytes, header.offset, bytes.length);
    }

    final Uint8List payloadBytes;
    if (compressed) {
      try {
        payloadBytes = zlibDecompress(payloadSlice);
      } on Object catch (e) {
        throw FormatException('Corrupt zlib VANIM payload: $e');
      }
    } else {
      payloadBytes = payloadSlice;
    }
    if (expectedUncompressedSize != payloadBytes.length) {
      throw FormatException(
        'VANIM payload size mismatch: header declared '
        '$expectedUncompressedSize bytes, got ${payloadBytes.length}.',
      );
    }

    final AnimationReadBuffer buf = AnimationReadBuffer(payloadBytes);

    final double width = buf.getFloat32();
    final double height = buf.getFloat32();
    final double fps = buf.getFloat32();
    final double inPoint = buf.getFloat32();
    final double outPoint = buf.getFloat32();
    final int defaultCompIndex = buf.getVarUint();
    final int defaultAnimIndex = buf.getVarUint();

    List<String> strings = const <String>[];
    List<ImageAssetData> images = const <ImageAssetData>[];
    List<GeometryData> geometries = const <GeometryData>[];
    List<ShaderData> shaders = const <ShaderData>[];
    List<PaintData> paints = const <PaintData>[];
    List<TextConfigData> textConfigs = const <TextConfigData>[];
    List<EffectData> effects = const <EffectData>[];
    List<CompositionData> compositions = const <CompositionData>[];
    List<GeometrySkinData> skins = const <GeometrySkinData>[];
    List<FontAssetData> fonts = const <FontAssetData>[];
    List<ViewModelEnumData> viewModelEnums = const <ViewModelEnumData>[];
    List<ViewModelDefData> viewModels = const <ViewModelDefData>[];
    List<ViewModelInstanceData> viewModelInstances =
        const <ViewModelInstanceData>[];
    List<int> compositionViewModelIds = const <int>[];
    List<DataBindData> dataBindings = const <DataBindData>[];
    List<ArtboardListData> artboardLists = const <ArtboardListData>[];
    List<VmTransitionConditionData> vmTransitionConditions =
        const <VmTransitionConditionData>[];
    List<VmListenerActionData> vmListenerActions =
        const <VmListenerActionData>[];
    List<NestedStateMachineData> nestedStateMachines =
        const <NestedStateMachineData>[];
    List<FollowPathConstraintData> followPaths =
        const <FollowPathConstraintData>[];
    List<LiveConstraintData> liveConstraints = const <LiveConstraintData>[];
    List<LiveFlexNodeData> liveFlexNodes = const <LiveFlexNodeData>[];
    List<Float32List> floatListPool = const <Float32List>[];
    List<AnimationClipData> animations = const <AnimationClipData>[];
    List<StateMachineData> stateMachines = const <StateMachineData>[];

    final Set<int> seenSections = <int>{};
    while (buf.hasRemaining) {
      final int tag = buf.getUint8();
      if (tag == SectionTag.endOfStream) {
        break;
      }
      seenSections.add(tag);
      switch (tag) {
        case SectionTag.strings:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 1);
          strings = List<String>.generate(count, (_) => buf.getString());
        case SectionTag.images:
          if (useTrailer && seenSections.contains(SectionTag.fonts)) {
            throw const FormatException(
              'SectionTag.images must precede SectionTag.fonts when trailer is used.',
            );
          }
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 6);
          images = List<ImageAssetData>.generate(count, (_) {
            final CodecImageFormat fmt =
                _readEnum(buf, CodecImageFormat.values, 'CodecImageFormat');
            final int w = buf.getVarUint();
            final int h = buf.getVarUint();
            final int nameId = buf.getUint16();
            final bool fromTrailer = useRawImageTrailer &&
                (fmt == CodecImageFormat.png ||
                    fmt == CodecImageFormat.jpeg ||
                    fmt == CodecImageFormat.webp);
            final Uint8List data;
            if (fromTrailer) {
              final int byteLen = buf.getVarUint();
              if (byteLen < 0 || byteLen > bytes.length - trailerCursor) {
                throw const FormatException(
                  'VANIM rawImageTrailer image slice exceeds stream bounds.',
                );
              }
              data = Uint8List.sublistView(
                bytes,
                trailerCursor,
                trailerCursor + byteLen,
              );
              trailerCursor += byteLen;
            } else {
              data = Uint8List.fromList(buf.getLengthPrefixedBytes());
            }
            return ImageAssetData(
              format: fmt,
              width: w,
              height: h,
              nameId: nameId,
              bytes: data,
            );
          });
        case SectionTag.geometries:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 3);
          geometries = List<GeometryData>.generate(count, (_) {
            final GeometryKind kind =
                _readEnum(buf, GeometryKind.values, 'GeometryKind');
            final PathFillRule fillRule =
                _readEnum(buf, PathFillRule.values, 'PathFillRule');
            switch (kind) {
              case GeometryKind.staticPath:
              case GeometryKind.morphPath:
                final Uint8List verbs =
                    Uint8List.fromList(buf.getLengthPrefixedBytes());
                final Float32List coords = buf.getFloatList(
                  halfPrecision: fp16Paths && kind == GeometryKind.staticPath,
                  deltaEncode: deltaPaths && kind == GeometryKind.staticPath,
                );
                return GeometryData(
                  kind: kind,
                  fillRule: fillRule,
                  verbs: verbs,
                  coordinates: coords,
                );
              case GeometryKind.rect:
              case GeometryKind.ellipse:
              case GeometryKind.polystar:
                final Float32List params =
                    buf.getFloatList(halfPrecision: fp16Paths);
                return GeometryData(
                  kind: kind,
                  fillRule: fillRule,
                  params: params,
                );
              case GeometryKind.uvMesh:
                final Float32List coords =
                    buf.getFloatList(halfPrecision: false);
                final Float32List uvs = buf.getFloatList(halfPrecision: false);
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
          });
        case SectionTag.shaders:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 5);
          shaders = List<ShaderData>.generate(count, (_) {
            final ShaderKind kind =
                _readEnum(buf, ShaderKind.values, 'ShaderKind');
            final CodecTileMode tileMode =
                _readEnum(buf, CodecTileMode.values, 'CodecTileMode');
            switch (kind) {
              case ShaderKind.linearGradient:
              case ShaderKind.radialGradient:
              case ShaderKind.sweepGradient:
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
                final int colorCount = buf.getVarUint();
                buf.requireCount(colorCount, minBytesPerItem: 4);
                final Uint32List colors = Uint32List(colorCount);
                for (int i = 0; i < colorCount; i++) {
                  colors[i] = buf.getUint32();
                }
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
              case ShaderKind.customGlsl:
                final int nameId = buf.getUint16();
                final Float32List uniforms = buf.getFloatList();
                return ShaderData(
                  kind: kind,
                  tileMode: tileMode,
                  customShaderNameId: nameId,
                  customUniforms: uniforms,
                );
            }
          });
        case SectionTag.paints:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 12);
          paints = List<PaintData>.generate(count, (_) {
            final CodecPaintStyle style =
                _readEnum(buf, CodecPaintStyle.values, 'CodecPaintStyle');
            final int color = buf.getUint32();
            final double opacity = buf.getFloat32();
            final CodecBlendMode blendMode =
                _readEnum(buf, CodecBlendMode.values, 'CodecBlendMode');
            final int shaderId = buf.getUint16();
            if (style == CodecPaintStyle.stroke) {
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
            }
            return PaintData(
              style: style,
              color: color,
              opacity: opacity,
              blendMode: blendMode,
              shaderId: shaderId,
            );
          });
        case SectionTag.textConfigs:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 28);
          textConfigs = List<TextConfigData>.generate(count, (_) {
            return TextConfigData(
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
            );
          });
        case SectionTag.textRuns:
          if (!seenSections.contains(SectionTag.textConfigs)) {
            throw const FormatException(
              'SectionTag.textRuns must follow SectionTag.textConfigs.',
            );
          }
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 2);
          final List<(int, int, int, double, bool, List<TextRunData>)> extras =
              List<(int, int, int, double, bool, List<TextRunData>)>.generate(
                  count, (_) {
            final int bmByte = buf.getUint8();
            final int baselineMode = bmByte & 0x03;
            final int verticalAlign = (bmByte >> 2) & 0x03;
            final int overflow = (bmByte >> 5) & 0x03;
            final bool strokeFirst = (bmByte & 0x80) != 0;
            final double boxHeight =
                (bmByte & 0x10) != 0 ? buf.getFloat32() : 0.0;
            final int runCount = buf.getVarUint();
            buf.requireCount(runCount, minBytesPerItem: 23);
            final List<TextRunData> runs = List<TextRunData>.generate(
              runCount,
              (_) {
                final int rTextId = buf.getUint16();
                final int rFontFamId = buf.getUint16();
                final double rFontSize = buf.getFloat32();
                final int rFontWeight = buf.getUint16();
                final int runFlags = buf.getUint8();
                final bool rItalic = (runFlags & 0x01) != 0;
                final bool hasExtraFills = (runFlags & 0x02) != 0;
                final bool rStrokeFirst = (runFlags & 0x04) != 0;
                final double rLetterSpacing = buf.getFloat32();
                final int rFillPaintId = buf.getUint16();
                final int rStrokePaintId = buf.getUint16();
                final double rBlurSigma = buf.getFloat32();
                List<int> extraFillPids = const <int>[];
                List<double> extraFillBlurs = const <double>[];
                if (hasExtraFills) {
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
                  italic: rItalic,
                  letterSpacing: rLetterSpacing,
                  fillPaintId: rFillPaintId,
                  strokePaintId: rStrokePaintId,
                  blurSigma: rBlurSigma,
                  strokeFirst: rStrokeFirst,
                  extraFillPaintIds: extraFillPids,
                  extraFillBlurSigmas: extraFillBlurs,
                );
              },
            );
            return (
              baselineMode,
              verticalAlign,
              overflow,
              boxHeight,
              strokeFirst,
              runs,
            );
          });
          if (textConfigs.isNotEmpty) {
            textConfigs = List<TextConfigData>.generate(textConfigs.length, (
              int i,
            ) {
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
        case SectionTag.fonts:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 3);
          fonts = List<FontAssetData>.generate(count, (_) {
            final int nameId = buf.getUint16();
            if (useCompressedFontTrailer) {
              final double rawAscent = buf.getFloat32();
              final double? ascent =
                  rawAscent > 0.0 && rawAscent < 2.5 ? rawAscent : null;
              final int fontFlags = buf.getUint8();
              final bool varWght = (fontFlags & 1) != 0;
              final int byteLen = buf.getVarUint();
              if (byteLen < 0 || byteLen > bytes.length - trailerCursor) {
                throw const FormatException(
                  'VANIM compressedFontTrailer slice exceeds stream bounds.',
                );
              }
              final Uint8List compSlice = Uint8List.sublistView(
                bytes,
                trailerCursor,
                trailerCursor + byteLen,
              );
              trailerCursor += byteLen;
              // Eagerly validate zlib header checksum without inflating so
              // corrupt font trailers fail deterministically during decode().
              if (compSlice.length < 2 ||
                  (compSlice[0] & 0x0F) != 8 ||
                  ((compSlice[0] * 256 + compSlice[1]) % 31) != 0) {
                throw const FormatException(
                  'VANIM compressedFontTrailer contains invalid zlib header.',
                );
              }
              return FontAssetData.compressed(
                nameId: nameId,
                compressedBytes: compSlice,
                ascentRatio: ascent,
                isVariableWght: varWght,
              );
            }
            final Uint8List fontBytes = buf.getLengthPrefixedBytes();
            return FontAssetData(nameId: nameId, bytes: fontBytes);
          });
        case SectionTag.effects:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 3);
          effects = List<EffectData>.generate(count, (_) {
            final EffectKind kind =
                _readEnum(buf, EffectKind.values, 'EffectKind');
            final Float32List params = buf.getFloatList();
            final int intCount = buf.getVarUint();
            buf.requireCount(intCount, minBytesPerItem: 4);
            Uint32List? intParams;
            if (intCount > 0) {
              intParams = Uint32List(intCount);
              for (int i = 0; i < intCount; i++) {
                intParams[i] = buf.getUint32();
              }
            }
            return EffectData(kind: kind, params: params, intParams: intParams);
          });
        case SectionTag.compositions:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 11);
          compositions = List<CompositionData>.generate(count, (_) {
            final int nameId = buf.getUint16();
            final double cw = buf.getFloat32();
            final double ch = buf.getFloat32();
            final int nodeCount = buf.getVarUint();
            buf.requireCount(nodeCount, minBytesPerItem: 4);
            final List<NodeData> nodes = List<NodeData>.generate(
              nodeCount,
              (int idx) => _readNode(buf, idx),
            );
            return CompositionData(
              nameId: nameId,
              width: cw,
              height: ch,
              nodes: nodes,
            );
          });
        case SectionTag.compositionFlags:
          if (!seenSections.contains(SectionTag.compositions)) {
            throw const FormatException(
              'SectionTag.compositionFlags must follow SectionTag.compositions.',
            );
          }
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 1);
          final List<bool> clipFlags = List<bool>.generate(
            count,
            (_) => (buf.getUint8() & 1) != 0,
          );
          if (compositions.isNotEmpty) {
            compositions = List<CompositionData>.generate(compositions.length, (
              int i,
            ) {
              final CompositionData c = compositions[i];
              final bool clip = i < clipFlags.length ? clipFlags[i] : true;
              return CompositionData(
                nameId: c.nameId,
                width: c.width,
                height: c.height,
                clipToBounds: clip,
                nodes: c.nodes,
              );
            });
          }
        case SectionTag.skins:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 7);
          skins = List<GeometrySkinData>.generate(count, (_) {
            final int compIdx = buf.getVarUint();
            final int shapeNodeIdx = buf.getVarUint();
            final int geomId = buf.getVarUint();
            final int tendonCount = buf.getVarUint();
            buf.requireCount(tendonCount, minBytesPerItem: 2);
            final Uint16List tendonBones = Uint16List(tendonCount);
            for (int i = 0; i < tendonCount; i++) {
              tendonBones[i] = buf.getUint16();
            }
            final Float32List invBinds = buf.getFloatList(halfPrecision: false);
            final Float32List baseCoords = buf.getFloatList(
              halfPrecision: false,
              deltaEncode: deltaPaths,
            );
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
        case SectionTag.floatListPool:
          if (seenSections.contains(SectionTag.animations)) {
            throw const FormatException(
              'SectionTag.floatListPool must precede SectionTag.animations.',
            );
          }
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 2);
          final double poolInvScale = 1.0 / (fp16Keyframes ? 8.0 : 16.0);
          floatListPool = List<Float32List>.generate(count, (_) {
            final int mode = buf.getUint8();
            if (mode == 1) {
              final int len = buf.getVarUint();
              buf.requireCount(len, minBytesPerItem: 1);
              final Float32List out = Float32List(len);
              int prevX = 0;
              int prevY = 0;
              for (int i = 0; i < len; i++) {
                final int d = buf.getVarInt();
                final int q;
                if (i.isEven) {
                  prevX += d;
                  q = prevX;
                } else {
                  prevY += d;
                  q = prevY;
                }
                out[i] = q * poolInvScale;
              }
              return out;
            }
            return buf.getFloatList(halfPrecision: fp16Keyframes);
          });
        case SectionTag.animations:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 21);
          animations = List<AnimationClipData>.generate(count, (_) {
            final int nameId = buf.getUint16();
            final int compIndex = buf.getVarUint();
            final double clipFps = buf.getFloat32();
            final double clipIn = buf.getFloat32();
            final double clipOut = buf.getFloat32();
            final int loopByte = buf.getUint8();
            final AnimationLoopMode loopMode = _enumAt(
              loopByte & 0x7F,
              AnimationLoopMode.values,
              'AnimationLoopMode',
            );
            final bool hasEvents = (loopByte & 0x80) != 0;
            final double speed = buf.getFloat32();
            final int trackCount = buf.getVarUint();
            buf.requireCount(trackCount, minBytesPerItem: 6);
            final List<TrackData> tracks = List<TrackData>.generate(
              trackCount,
              (_) => _readTrack(
                buf,
                fp16Keyframes: fp16Keyframes,
                deltaFloatLists: deltaFloatLists,
                geometries: geometries,
                floatListPool: floatListPool,
              ),
            );
            List<AnimationEventData> events = const <AnimationEventData>[];
            if (hasEvents) {
              final int evCount = buf.getVarUint();
              buf.requireCount(evCount, minBytesPerItem: 6);
              events = List<AnimationEventData>.generate(
                evCount,
                (_) => AnimationEventData(
                  frame: buf.getFloat32(),
                  nameId: buf.getUint16(),
                ),
              );
            }
            return AnimationClipData(
              nameId: nameId,
              compositionIndex: compIndex,
              fps: clipFps,
              inPoint: clipIn,
              outPoint: clipOut,
              loopMode: loopMode,
              speed: speed,
              tracks: tracks,
              events: events,
            );
          });
        case SectionTag.stateMachines:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 6);
          stateMachines = List<StateMachineData>.generate(
            count,
            (_) => _readStateMachine(buf),
          );
        case SectionTag.viewModels:
          final int enumCount = buf.getVarUint();
          buf.requireCount(enumCount, minBytesPerItem: 3);
          viewModelEnums = List<ViewModelEnumData>.generate(enumCount, (_) {
            final int nameId = buf.getUint16();
            final int valCount = buf.getVarUint();
            buf.requireCount(valCount, minBytesPerItem: 2);
            final List<int> valIds =
                List<int>.generate(valCount, (_) => buf.getUint16());
            return ViewModelEnumData(nameId: nameId, valueNameIds: valIds);
          });
          final int vmCount = buf.getVarUint();
          buf.requireCount(vmCount, minBytesPerItem: 3);
          viewModels = List<ViewModelDefData>.generate(vmCount, (_) {
            final int nameId = buf.getUint16();
            final int rawPropCount = buf.getVarUint();
            final bool hasDefInst = (rawPropCount & 0x40000000) != 0;
            final int propCount = rawPropCount & ~0x40000000;
            final int defInstId = hasDefInst ? buf.getVarUint() : 0;
            buf.requireCount(propCount, minBytesPerItem: 5);
            final List<ViewModelPropertyData> props =
                List<ViewModelPropertyData>.generate(propCount, (_) {
              final int pNameId = buf.getUint16();
              final ViewModelPropertyKind kind = _readEnum(
                buf,
                ViewModelPropertyKind.values,
                'ViewModelPropertyKind',
              );
              final int refIndex = buf.getUint16();
              return ViewModelPropertyData(
                nameId: pNameId,
                kind: kind,
                refIndex: refIndex,
              );
            });
            return ViewModelDefData(
              nameId: nameId,
              properties: props,
              defaultInstanceId: defInstId,
            );
          });
          final int instCount = buf.getVarUint();
          buf.requireCount(instCount, minBytesPerItem: 4);
          viewModelInstances =
              List<ViewModelInstanceData>.generate(instCount, (_) {
            final int nameId = buf.getUint16();
            final int vmIndex = buf.getVarUint();
            final int valCount = buf.getVarUint();
            buf.requireCount(valCount, minBytesPerItem: 11);
            final List<ViewModelInstanceValueData> vals =
                List<ViewModelInstanceValueData>.generate(valCount, (_) {
              final int rawPropIdx = buf.getVarUint();
              final bool hasList = (rawPropIdx & 0x40000000) != 0;
              final int propIdx = rawPropIdx & ~0x40000000;
              final double numVal = buf.getFloat32();
              final int intVal = buf.getUint32();
              final int strId = buf.getUint16();
              List<int> listItems = const <int>[];
              if (hasList) {
                final int listCount = buf.getVarUint();
                buf.requireCount(listCount, minBytesPerItem: 1);
                listItems = List<int>.generate(
                  listCount,
                  (_) => buf.getVarUint(),
                );
              }
              return ViewModelInstanceValueData(
                propertyIndex: propIdx,
                numberValue: numVal,
                intValue: intVal,
                stringValueId: strId,
                listItemInstanceIndices: listItems,
              );
            });
            return ViewModelInstanceData(
              nameId: nameId,
              viewModelIndex: vmIndex,
              values: vals,
            );
          });
          final int compVmCount = buf.getVarUint();
          buf.requireCount(compVmCount, minBytesPerItem: 2);
          compositionViewModelIds =
              List<int>.generate(compVmCount, (_) => buf.getUint16());
          final int dbCount = buf.getVarUint();
          buf.requireCount(dbCount, minBytesPerItem: 11);
          dataBindings = List<DataBindData>.generate(dbCount, (_) {
            final int compIdx = buf.getVarUint();
            final DataBindTargetKind tKind = _readEnum(
              buf,
              DataBindTargetKind.values,
              'DataBindTargetKind',
            );
            final int tId = buf.getVarUint();
            final int tSubId = buf.getUint16();
            final int pathLen = buf.getVarUint();
            buf.requireCount(pathLen, minBytesPerItem: 2);
            final Uint16List path = Uint16List(pathLen);
            for (int i = 0; i < pathLen; i++) {
              path[i] = buf.getUint16();
            }
            final int rawCKind = buf.getUint8();
            final bool hasChain = (rawCKind & 0x80) != 0;
            final int cKindIdx = rawCKind & 0x7F;
            if (cKindIdx >= DataBindConverterKind.values.length) {
              throw FormatException(
                'Invalid DataBindConverterKind index: $cKindIdx',
              );
            }
            final DataBindConverterKind cKind =
                DataBindConverterKind.values[cKindIdx];
            final double cParam = buf.getFloat32();
            List<DataConverterStepData> chain = const <DataConverterStepData>[];
            if (hasChain) {
              final int stepCount = buf.getVarUint();
              buf.requireCount(stepCount, minBytesPerItem: 22);
              chain = List<DataConverterStepData>.generate(stepCount, (_) {
                final DataConverterStepKind sk = _readEnum(
                  buf,
                  DataConverterStepKind.values,
                  'DataConverterStepKind',
                );
                final int sFlags = buf.getVarUint();
                final double p0 = buf.getFloat32();
                final double p1 = buf.getFloat32();
                final double p2 = buf.getFloat32();
                final double p3 = buf.getFloat32();
                final double p4 = buf.getFloat32();
                return DataConverterStepData(
                  kind: sk,
                  flags: sFlags,
                  p0: p0,
                  p1: p1,
                  p2: p2,
                  p3: p3,
                  p4: p4,
                );
              });
            }
            return DataBindData(
              compositionIndex: compIdx,
              targetKind: tKind,
              targetId: tId,
              targetSubId: tSubId,
              sourcePath: path,
              converterKind: cKind,
              converterParam: cParam,
              converterChain: chain,
            );
          });
          final int alCount = buf.getVarUint();
          buf.requireCount(alCount, minBytesPerItem: 5);
          artboardLists = List<ArtboardListData>.generate(alCount, (_) {
            final int compIdx = buf.getVarUint();
            final int hostNid = buf.getVarUint();
            final int itemComp = buf.getVarUint();
            final int maxItems = buf.getVarUint();
            final int pathLen = buf.getVarUint();
            buf.requireCount(pathLen, minBytesPerItem: 2);
            final Uint16List path = Uint16List(pathLen);
            for (int i = 0; i < pathLen; i++) {
              path[i] = buf.getUint16();
            }
            return ArtboardListData(
              compositionIndex: compIdx,
              hostNodeIndex: hostNid,
              itemCompositionIndex: itemComp,
              maxItems: maxItems,
              sourcePath: path,
            );
          });
          final int vcCount = buf.getVarUint();
          buf.requireCount(vcCount, minBytesPerItem: 15);
          vmTransitionConditions =
              List<VmTransitionConditionData>.generate(vcCount, (_) {
            final int smIdx = buf.getVarUint();
            final int layerIdx = buf.getVarUint();
            final int trIdx = buf.getVarUint();
            final VmConditionKind kind = _readEnum(
              buf,
              VmConditionKind.values,
              'VmConditionKind',
            );
            final ConditionOp op = _readEnum(
              buf,
              ConditionOp.values,
              'ConditionOp',
            );
            final double cmpVal = buf.getFloat32();
            final int cmpInt = buf.getUint32();
            final int condFlags = buf.getUint8();
            final bool cmpListIdx = (condFlags & 0x01) != 0;
            final bool hasRhsPath = (condFlags & 0x02) != 0;
            final bool hasCmpStr = (condFlags & 0x04) != 0;
            final int pathLen = buf.getVarUint();
            buf.requireCount(pathLen, minBytesPerItem: 2);
            final Uint16List path = Uint16List(pathLen);
            for (int i = 0; i < pathLen; i++) {
              path[i] = buf.getUint16();
            }
            Uint16List? rhsPath;
            if (hasRhsPath) {
              final int rhsLen = buf.getVarUint();
              buf.requireCount(rhsLen, minBytesPerItem: 2);
              rhsPath = Uint16List(rhsLen);
              for (int i = 0; i < rhsLen; i++) {
                rhsPath[i] = buf.getUint16();
              }
            }
            final int cmpStrId = hasCmpStr ? buf.getUint16() : kNoResourceId;
            return VmTransitionConditionData(
              stateMachineIndex: smIdx,
              layerIndex: layerIdx,
              transitionIndex: trIdx,
              kind: kind,
              op: op,
              compareValue: cmpVal,
              compareInt: cmpInt,
              compareToListIndex: cmpListIdx,
              sourcePath: path,
              rhsSourcePath: rhsPath,
              compareStringId: cmpStrId,
            );
          });
          final int vaCount = buf.getVarUint();
          buf.requireCount(vaCount, minBytesPerItem: 24);
          vmListenerActions = List<VmListenerActionData>.generate(vaCount, (_) {
            final VmActionTriggerKind trigKind = _readEnum(
              buf,
              VmActionTriggerKind.values,
              'VmActionTriggerKind',
            );
            final VmActionOp op = _readEnum(
              buf,
              VmActionOp.values,
              'VmActionOp',
            );
            final int smIdx = buf.getVarUint();
            final int targetNid = buf.getUint16();
            final PointerListenerEvent ptrEv = _readEnum(
              buf,
              PointerListenerEvent.values,
              'PointerListenerEvent',
            );
            final int animIdx = buf.getUint16();
            final double evFrame = buf.getFloat32();
            final int strValId = buf.getUint16();
            final double numVal = buf.getFloat32();
            final int intVal = buf.getUint32();
            final int tPathLen = buf.getVarUint();
            buf.requireCount(tPathLen, minBytesPerItem: 2);
            final Uint16List tPath = Uint16List(tPathLen);
            for (int i = 0; i < tPathLen; i++) {
              tPath[i] = buf.getUint16();
            }
            final int vPathLen = buf.getVarUint();
            buf.requireCount(vPathLen, minBytesPerItem: 2);
            Uint16List? vPath;
            if (vPathLen > 0) {
              vPath = Uint16List(vPathLen);
              for (int i = 0; i < vPathLen; i++) {
                vPath[i] = buf.getUint16();
              }
            }
            return VmListenerActionData(
              triggerKind: trigKind,
              op: op,
              stateMachineIndex: smIdx,
              targetNodeIndex: targetNid,
              pointerEvent: ptrEv,
              animationIndex: animIdx,
              eventFrame: evFrame,
              stringValueId: strValId,
              numberValue: numVal,
              intValue: intVal,
              targetPath: tPath,
              valuePath: vPath,
            );
          });
        case SectionTag.nestedStateMachines:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 5);
          nestedStateMachines =
              List<NestedStateMachineData>.generate(count, (_) {
            final int compIdx = buf.getVarUint();
            final int precompNid = buf.getVarUint();
            final int targetSm = buf.getVarUint();
            final int bpHeader = buf.getVarUint();
            final bool hasSpeed = (bpHeader & 0x40) != 0;
            final int bpLen =
                (bpHeader & 0x80) != 0 ? buf.getVarUint() : (bpHeader & 0x3F);
            buf.requireCount(bpLen, minBytesPerItem: 2);
            Uint16List? bp;
            if (bpLen > 0) {
              bp = Uint16List(bpLen);
              for (int i = 0; i < bpLen; i++) {
                bp[i] = buf.getUint16();
              }
            }
            final double speed = hasSpeed ? buf.getFloat32() : 1.0;
            final int initCount = buf.getVarUint();
            buf.requireCount(initCount, minBytesPerItem: 6);
            final List<NestedInputInitData> inits =
                List<NestedInputInitData>.generate(initCount, (_) {
              final int inpIdx = buf.getVarUint();
              final double numVal = buf.getFloat32();
              final bool boolVal = buf.getBool();
              return NestedInputInitData(
                inputIndex: inpIdx,
                numberValue: numVal,
                boolValue: boolVal,
              );
            });
            return NestedStateMachineData(
              compositionIndex: compIdx,
              precompNodeIndex: precompNid,
              targetStateMachineIndex: targetSm,
              boundVmPath: bp,
              initialInputs: inits,
              speed: speed,
            );
          });
        case SectionTag.followPaths:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 13);
          followPaths = List<FollowPathConstraintData>.generate(count, (_) {
            final int compIdx = buf.getVarUint();
            final int ownerNid = buf.getVarUint();
            final int pathGid = buf.getVarUint();
            final int pathShapeNid = buf.getVarUint();
            final double defaultDist = buf.getFloat32();
            final double strength = buf.getFloat32();
            final int flagsByte = buf.getUint8();
            return FollowPathConstraintData(
              compositionIndex: compIdx,
              ownerNodeIndex: ownerNid,
              pathGeometryId: pathGid,
              pathShapeNodeIndex: pathShapeNid,
              defaultDistance: defaultDist,
              strength: strength,
              orient: (flagsByte & 1) != 0,
              offset: (flagsByte & 2) != 0,
            );
          });
        case SectionTag.liveConstraints:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 23);
          liveConstraints = List<LiveConstraintData>.generate(count, (_) {
            final LiveConstraintKind kind = _readEnum(
              buf,
              LiveConstraintKind.values,
              'LiveConstraintKind',
            );
            final int compIdx = buf.getVarUint();
            final int ownerNid = buf.getVarUint();
            final int targetNid = buf.getVarUint();
            final int secNid = buf.getUint16();
            final int rawFlags = buf.getUint8();
            final bool hasClamp = (rawFlags & 0x80) != 0;
            final int flags = rawFlags & 0x7F;
            final double p0 = buf.getFloat32();
            final double p1 = buf.getFloat32();
            final double p2 = buf.getFloat32();
            final double p3 = buf.getFloat32();
            int clampFlags = 0;
            double minX = 0.0;
            double maxX = 0.0;
            double minY = 0.0;
            double maxY = 0.0;
            if (hasClamp) {
              clampFlags = buf.getUint8();
              if ((clampFlags & 1) != 0) minX = buf.getFloat32();
              if ((clampFlags & 2) != 0) maxX = buf.getFloat32();
              if ((clampFlags & 4) != 0) minY = buf.getFloat32();
              if ((clampFlags & 8) != 0) maxY = buf.getFloat32();
            }
            return LiveConstraintData(
              kind: kind,
              compositionIndex: compIdx,
              ownerNodeIndex: ownerNid,
              targetNodeIndex: targetNid,
              secondaryNodeIndex: secNid,
              flags: flags,
              param0: p0,
              param1: p1,
              param2: p2,
              param3: p3,
              clampFlags: clampFlags,
              minX: minX,
              maxX: maxX,
              minY: minY,
              maxY: maxY,
            );
          });
        case SectionTag.liveFlexLayouts:
          final int count = buf.getVarUint();
          buf.requireCount(count, minBytesPerItem: 9);
          liveFlexNodes = List<LiveFlexNodeData>.generate(count, (_) {
            final int compIdx = buf.getVarUint();
            final int nodeIdx = buf.getVarUint();
            final int rawParent = buf.getVarUint();
            final int rawRectGeom = buf.getVarUint();
            final int packed0 = buf.getUint16();
            final int packed1 = buf.getUint8();
            final int mask = buf.getUint16();
            final double baseWidth =
                (mask & (1 << 0)) != 0 ? buf.getFloat32() : 0.0;
            final double baseHeight =
                (mask & (1 << 1)) != 0 ? buf.getFloat32() : 0.0;
            final double maxWidth =
                (mask & (1 << 2)) != 0 ? buf.getFloat32() : 0.0;
            final double maxHeight =
                (mask & (1 << 3)) != 0 ? buf.getFloat32() : 0.0;
            final double padLeft =
                (mask & (1 << 4)) != 0 ? buf.getFloat32() : 0.0;
            final double padRight =
                (mask & (1 << 5)) != 0 ? buf.getFloat32() : 0.0;
            final double padTop =
                (mask & (1 << 6)) != 0 ? buf.getFloat32() : 0.0;
            final double padBottom =
                (mask & (1 << 7)) != 0 ? buf.getFloat32() : 0.0;
            final double marginLeft =
                (mask & (1 << 8)) != 0 ? buf.getFloat32() : 0.0;
            final double marginRight =
                (mask & (1 << 9)) != 0 ? buf.getFloat32() : 0.0;
            final double marginTop =
                (mask & (1 << 10)) != 0 ? buf.getFloat32() : 0.0;
            final double marginBottom =
                (mask & (1 << 11)) != 0 ? buf.getFloat32() : 0.0;
            final double gapH =
                (mask & (1 << 12)) != 0 ? buf.getFloat32() : 0.0;
            final double gapV =
                (mask & (1 << 13)) != 0 ? buf.getFloat32() : 0.0;
            final double flexGrow =
                (mask & (1 << 14)) != 0 ? buf.getFloat32() : 0.0;
            final double flexShrink =
                (mask & (1 << 15)) != 0 ? buf.getFloat32() : 0.0;
            int textNodeIndex = -1;
            int posEdgeUnits = 0;
            double posLeft = 0.0;
            double posRight = 0.0;
            double posTop = 0.0;
            double posBottom = 0.0;
            if ((packed1 & 0x80) != 0) {
              final int extMask = buf.getUint8();
              if ((extMask & (1 << 0)) != 0) textNodeIndex = buf.getVarUint();
              if ((extMask & (1 << 1)) != 0) posEdgeUnits = buf.getUint8();
              if ((extMask & (1 << 2)) != 0) posLeft = buf.getFloat32();
              if ((extMask & (1 << 3)) != 0) posRight = buf.getFloat32();
              if ((extMask & (1 << 4)) != 0) posTop = buf.getFloat32();
              if ((extMask & (1 << 5)) != 0) posBottom = buf.getFloat32();
            }
            return LiveFlexNodeData(
              compositionIndex: compIdx,
              nodeIndex: nodeIdx,
              parentFlexIndex: rawParent == 0 ? -1 : rawParent - 1,
              rectGeometryIndex:
                  rawRectGeom == 0 ? kNoResourceId : rawRectGeom - 1,
              direction: packed0 & 0x3,
              wrap: (packed0 >>> 2) & 0x3,
              hAlign: (packed0 >>> 4) & 0x3,
              vAlign: (packed0 >>> 6) & 0x3,
              justifyMode: (packed0 >>> 8) & 0x3,
              widthScaleType: (packed0 >>> 10) & 0x3,
              heightScaleType: (packed0 >>> 12) & 0x3,
              isAbsolute: (packed0 & (1 << 14)) != 0,
              clipToBounds: (packed0 & (1 << 15)) != 0,
              widthUnit: packed1 & 0x3,
              heightUnit: (packed1 >>> 2) & 0x3,
              alignSelf: (packed1 >>> 4) & 0x7,
              baseWidth: baseWidth,
              baseHeight: baseHeight,
              maxWidth: maxWidth,
              maxHeight: maxHeight,
              padLeft: padLeft,
              padRight: padRight,
              padTop: padTop,
              padBottom: padBottom,
              marginLeft: marginLeft,
              marginRight: marginRight,
              marginTop: marginTop,
              marginBottom: marginBottom,
              gapH: gapH,
              gapV: gapV,
              flexGrow: flexGrow,
              flexShrink: flexShrink,
              textNodeIndex: textNodeIndex,
              posEdgeUnits: posEdgeUnits,
              posLeft: posLeft,
              posRight: posRight,
              posTop: posTop,
              posBottom: posBottom,
            );
          });
        default:
          throw FormatException(
              'Unknown VANIM section tag: 0x${tag.toRadixString(16)}');
      }
    }

    return VectorAnimationData(
      width: width,
      height: height,
      fps: fps,
      inPoint: inPoint,
      outPoint: outPoint,
      flags: flags,
      strings: strings,
      images: images,
      geometries: geometries,
      shaders: shaders,
      paints: paints,
      textConfigs: textConfigs,
      effects: effects,
      compositions: compositions,
      animations: animations,
      stateMachines: stateMachines,
      skins: skins,
      fonts: fonts,
      viewModelEnums: viewModelEnums,
      viewModels: viewModels,
      viewModelInstances: viewModelInstances,
      compositionViewModelIds: compositionViewModelIds,
      dataBindings: dataBindings,
      artboardLists: artboardLists,
      vmTransitionConditions: vmTransitionConditions,
      vmListenerActions: vmListenerActions,
      nestedStateMachines: nestedStateMachines,
      followPaths: followPaths,
      liveConstraints: liveConstraints,
      liveFlexNodes: liveFlexNodes,
      defaultCompositionIndex: defaultCompIndex,
      defaultAnimationIndex: defaultAnimIndex,
    );
  }

  static T _readEnum<T>(AnimationReadBuffer buf, List<T> values, String name) =>
      _enumAt(buf.getUint8(), values, name);

  static T _enumAt<T>(int idx, List<T> values, String name) {
    if (idx < 0 || idx >= values.length) {
      throw FormatException('Invalid $name enum index: $idx.');
    }
    return values[idx];
  }

  void _writeNode(AnimationWriteBuffer out, NodeData node) {
    // Bitmask packing optional fields to keep common nodes ultra-compact.
    int mask = 0;
    if (node.nameId != kNoResourceId) mask |= 1 << 0;
    if (node.inFrame != 0.0 || !node.outFrame.isInfinite) mask |= 1 << 1;
    if (!node.visible) mask |= 1 << 2;
    if (node.opacity != 1.0) mask |= 1 << 3;
    if (node.blendMode != CodecBlendMode.srcOver) mask |= 1 << 4;
    if (!node.transform.isIdentity) mask |= 1 << 5;
    if (node.matteMode != MatteMode.none || node.isMatteSource) mask |= 1 << 6;
    if (node.masks.isNotEmpty) mask |= 1 << 7;
    if (node.effectIds.isNotEmpty) mask |= 1 << 8;
    if (node.isStaticSubtree) mask |= 1 << 9;
    if (node.motionPathGeometryId != kNoResourceId) mask |= 1 << 10;
    if (node.skinBinding != null) mask |= 1 << 11;
    if (node.kind == NodeKind.image && node.geometryIds.isNotEmpty) {
      mask |= 1 << 12;
    }
    if (node.kind == NodeKind.precomp &&
        node.precompAnimationIndex != kNoResourceId) {
      mask |= 1 << 13;
    }

    out
      ..putUint8(node.kind.index)
      ..putVarInt(node.parentIndex)
      ..putUint16(mask);

    if ((mask & (1 << 0)) != 0) out.putUint16(node.nameId);
    if ((mask & (1 << 1)) != 0) {
      out
        ..putFloat32(node.inFrame)
        ..putFloat32(node.outFrame);
    }
    if ((mask & (1 << 3)) != 0) out.putFloat32(node.opacity);
    if ((mask & (1 << 4)) != 0) out.putUint8(node.blendMode.index);
    if ((mask & (1 << 5)) != 0) _writeTransform(out, node.transform);
    if ((mask & (1 << 6)) != 0) {
      out
        ..putUint8(node.matteMode.index)
        ..putVarInt(node.matteSourceNodeIndex)
        ..putBool(node.isMatteSource);
    }
    if ((mask & (1 << 7)) != 0) {
      out.putVarUint(node.masks.length);
      for (final MaskData m in node.masks) {
        out
          ..putUint16(m.geometryId)
          ..putUint8(m.mode.index)
          ..putBool(m.inverted)
          ..putFloat32(m.opacity);
      }
    }
    if ((mask & (1 << 8)) != 0) {
      out.putVarUint(node.effectIds.length);
      for (final int fxId in node.effectIds) {
        out.putUint16(fxId);
      }
    }
    if ((mask & (1 << 10)) != 0) {
      out
        ..putUint16(node.motionPathGeometryId)
        ..putBool(node.motionAutoOrient);
    }
    if ((mask & (1 << 11)) != 0) {
      final SkinBindingData skin = node.skinBinding!;
      out.putVarUint(skin.boneNodeIndices.length);
      for (int i = 0; i < skin.boneNodeIndices.length; i++) {
        out.putUint16(skin.boneNodeIndices[i]);
      }
      out
        ..putFloatList(skin.weights)
        ..putFloatList(skin.bindMatrices);
    }

    switch (node.kind) {
      case NodeKind.shape:
        out.putVarUint(node.geometryIds.length);
        for (final int g in node.geometryIds) {
          out.putUint16(g);
        }
        out.putVarUint(node.paintIds.length);
        for (final int p in node.paintIds) {
          out.putUint16(p);
        }
      case NodeKind.image:
        out
          ..putUint16(node.imageId)
          ..putFloat32(node.imageWidth)
          ..putFloat32(node.imageHeight);
        if ((mask & (1 << 12)) != 0) {
          out.putVarUint(node.geometryIds.length);
          for (final int g in node.geometryIds) {
            out.putUint16(g);
          }
        }
      case NodeKind.text:
        out.putUint16(node.textConfigId);
      case NodeKind.precomp:
        out
          ..putUint16(node.precompIndex)
          ..putFloat32(node.precompStartTime);
        if ((mask & (1 << 13)) != 0) {
          out.putUint16(node.precompAnimationIndex);
        }
      case NodeKind.bone:
        out.putFloat32(node.boneLength);
      case NodeKind.solo:
        out.putVarUint(node.soloActiveChild);
      case NodeKind.group:
      case NodeKind.nullNode:
        break;
    }
  }

  NodeData _readNode(AnimationReadBuffer buf, int id) {
    final NodeKind kind = _readEnum(buf, NodeKind.values, 'NodeKind');
    final int parentIndex = buf.getVarInt();
    final int mask = buf.getUint16();

    final int nameId = (mask & (1 << 0)) != 0 ? buf.getUint16() : kNoResourceId;
    final double inFrame = (mask & (1 << 1)) != 0 ? buf.getFloat32() : 0.0;
    final double outFrame =
        (mask & (1 << 1)) != 0 ? buf.getFloat32() : double.infinity;
    final bool visible = (mask & (1 << 2)) == 0;
    final double opacity = (mask & (1 << 3)) != 0 ? buf.getFloat32() : 1.0;
    final CodecBlendMode blendMode = (mask & (1 << 4)) != 0
        ? _readEnum(buf, CodecBlendMode.values, 'CodecBlendMode')
        : CodecBlendMode.srcOver;
    final TransformData transform =
        (mask & (1 << 5)) != 0 ? _readTransform(buf) : TransformData.identity;

    MatteMode matteMode = MatteMode.none;
    int matteSource = -1;
    bool isMatteSource = false;
    if ((mask & (1 << 6)) != 0) {
      matteMode = _readEnum(buf, MatteMode.values, 'MatteMode');
      matteSource = buf.getVarInt();
      isMatteSource = buf.getBool();
    }

    List<MaskData> masks = const <MaskData>[];
    if ((mask & (1 << 7)) != 0) {
      final int mc = buf.getVarUint();
      buf.requireCount(mc, minBytesPerItem: 8);
      masks = List<MaskData>.generate(
        mc,
        (_) => MaskData(
          geometryId: buf.getUint16(),
          mode: _readEnum(buf, MaskMode.values, 'MaskMode'),
          inverted: buf.getBool(),
          opacity: buf.getFloat32(),
        ),
      );
    }

    List<int> effectIds = const <int>[];
    if ((mask & (1 << 8)) != 0) {
      final int ec = buf.getVarUint();
      buf.requireCount(ec, minBytesPerItem: 2);
      effectIds = List<int>.generate(ec, (_) => buf.getUint16());
    }

    final bool isStaticSubtree = (mask & (1 << 9)) != 0;

    int motionPathGeom = kNoResourceId;
    bool motionAutoOrient = false;
    if ((mask & (1 << 10)) != 0) {
      motionPathGeom = buf.getUint16();
      motionAutoOrient = buf.getBool();
    }

    SkinBindingData? skin;
    if ((mask & (1 << 11)) != 0) {
      final int boneCount = buf.getVarUint();
      buf.requireCount(boneCount, minBytesPerItem: 2);
      final Uint16List boneIndices = Uint16List(boneCount);
      for (int i = 0; i < boneCount; i++) {
        boneIndices[i] = buf.getUint16();
      }
      final Float32List weights = buf.getFloatList();
      final Float32List bindMatrices = buf.getFloatList();
      skin = SkinBindingData(
        boneNodeIndices: boneIndices,
        weights: weights,
        bindMatrices: bindMatrices,
      );
    }

    List<int> geometryIds = const <int>[];
    List<int> paintIds = const <int>[];
    int imageId = kNoResourceId;
    double imageWidth = 0.0;
    double imageHeight = 0.0;
    int textConfigId = kNoResourceId;
    int precompIndex = kNoResourceId;
    double precompStartTime = 0.0;
    int precompAnimationIndex = kNoResourceId;
    double boneLength = 0.0;
    int soloActiveChild = 0;

    switch (kind) {
      case NodeKind.shape:
        final int gc = buf.getVarUint();
        buf.requireCount(gc, minBytesPerItem: 2);
        geometryIds = List<int>.generate(gc, (_) => buf.getUint16());
        final int pc = buf.getVarUint();
        buf.requireCount(pc, minBytesPerItem: 2);
        paintIds = List<int>.generate(pc, (_) => buf.getUint16());
      case NodeKind.image:
        imageId = buf.getUint16();
        imageWidth = buf.getFloat32();
        imageHeight = buf.getFloat32();
        if ((mask & (1 << 12)) != 0) {
          final int gc = buf.getVarUint();
          buf.requireCount(gc, minBytesPerItem: 2);
          geometryIds = List<int>.generate(gc, (_) => buf.getUint16());
        }
      case NodeKind.text:
        textConfigId = buf.getUint16();
      case NodeKind.precomp:
        precompIndex = buf.getUint16();
        precompStartTime = buf.getFloat32();
        if ((mask & (1 << 13)) != 0) {
          precompAnimationIndex = buf.getUint16();
        }
      case NodeKind.bone:
        boneLength = buf.getFloat32();
      case NodeKind.solo:
        soloActiveChild = buf.getVarUint();
      case NodeKind.group:
      case NodeKind.nullNode:
        break;
    }

    return NodeData(
      id: id,
      kind: kind,
      parentIndex: parentIndex,
      nameId: nameId,
      inFrame: inFrame,
      outFrame: outFrame,
      visible: visible,
      opacity: opacity,
      blendMode: blendMode,
      transform: transform,
      matteMode: matteMode,
      matteSourceNodeIndex: matteSource,
      isMatteSource: isMatteSource,
      masks: masks,
      effectIds: effectIds,
      isStaticSubtree: isStaticSubtree,
      geometryIds: geometryIds,
      paintIds: paintIds,
      imageId: imageId,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      textConfigId: textConfigId,
      precompIndex: precompIndex,
      precompStartTime: precompStartTime,
      precompAnimationIndex: precompAnimationIndex,
      boneLength: boneLength,
      motionPathGeometryId: motionPathGeom,
      motionAutoOrient: motionAutoOrient,
      soloActiveChild: soloActiveChild,
      skinBinding: skin,
    );
  }

  void _writeTransform(AnimationWriteBuffer out, TransformData t) {
    if (t.affineMatrix != null && t.affineMatrix!.length == 6) {
      out.putUint8(0x80); // Affine matrix bit
      for (int i = 0; i < 6; i++) {
        out.putFloat32(t.affineMatrix![i]);
      }
      return;
    }
    int mask = 0;
    if (t.anchorX != 0.0 || t.anchorY != 0.0) mask |= 1 << 0;
    if (t.posX != 0.0 || t.posY != 0.0) mask |= 1 << 1;
    if (t.scaleX != 1.0 || t.scaleY != 1.0) mask |= 1 << 2;
    if (t.rotation != 0.0) mask |= 1 << 3;
    if (t.skew != 0.0 || t.skewAxis != 0.0) mask |= 1 << 4;
    out.putUint8(mask);
    if ((mask & (1 << 0)) != 0) {
      out
        ..putFloat32(t.anchorX)
        ..putFloat32(t.anchorY);
    }
    if ((mask & (1 << 1)) != 0) {
      out
        ..putFloat32(t.posX)
        ..putFloat32(t.posY);
    }
    if ((mask & (1 << 2)) != 0) {
      out
        ..putFloat32(t.scaleX)
        ..putFloat32(t.scaleY);
    }
    if ((mask & (1 << 3)) != 0) {
      out.putFloat32(t.rotation);
    }
    if ((mask & (1 << 4)) != 0) {
      out
        ..putFloat32(t.skew)
        ..putFloat32(t.skewAxis);
    }
  }

  TransformData _readTransform(AnimationReadBuffer buf) {
    final int mask = buf.getUint8();
    if ((mask & 0x80) != 0) {
      final Float32List m = Float32List(6);
      for (int i = 0; i < 6; i++) {
        m[i] = buf.getFloat32();
      }
      return TransformData(affineMatrix: m);
    }
    double ax = 0.0, ay = 0.0;
    double px = 0.0, py = 0.0;
    double sx = 1.0, sy = 1.0;
    double rot = 0.0;
    double skew = 0.0, skewAxis = 0.0;
    if ((mask & (1 << 0)) != 0) {
      ax = buf.getFloat32();
      ay = buf.getFloat32();
    }
    if ((mask & (1 << 1)) != 0) {
      px = buf.getFloat32();
      py = buf.getFloat32();
    }
    if ((mask & (1 << 2)) != 0) {
      sx = buf.getFloat32();
      sy = buf.getFloat32();
    }
    if ((mask & (1 << 3)) != 0) {
      rot = buf.getFloat32();
    }
    if ((mask & (1 << 4)) != 0) {
      skew = buf.getFloat32();
      skewAxis = buf.getFloat32();
    }
    return TransformData(
      anchorX: ax,
      anchorY: ay,
      posX: px,
      posY: py,
      scaleX: sx,
      scaleY: sy,
      rotation: rot,
      skew: skew,
      skewAxis: skewAxis,
    );
  }

  void _writeTrack(
    AnimationWriteBuffer out,
    TrackData track, {
    required bool fp16Keyframes,
    bool deltaFloatLists = false,
    List<GeometryData> geometries = const <GeometryData>[],
    Map<String, int> poolIndexBySig = const <String, int>{},
    String Function(Float32List vals, {required bool useQuant})? floatListSig,
  }) {
    out
      ..putUint8(track.targetKind.index)
      ..putVarUint(track.compositionIndex)
      ..putVarUint(track.targetId)
      ..putUint8(track.property.index)
      ..putUint8(track.valueType.index)
      ..putVarUint(track.keyframes.length);

    final bool canDeltaPath = deltaFloatLists &&
        track.valueType == KeyframeValueType.floatList &&
        track.property == AnimatedProperty.pathVertices;
    bool useQuantDelta = false;
    final double quantScale = fp16Keyframes ? 8.0 : 16.0;
    Int32List? prevQ;
    if (canDeltaPath) {
      useQuantDelta = true;
      for (final KeyframeData kf in track.keyframes) {
        final Float32List? vals = kf.floatListValue;
        if (vals == null) continue;
        for (int i = 0; i < vals.length; i++) {
          final double v = vals[i];
          if (!v.isFinite || v.abs() > 5e5) {
            useQuantDelta = false;
            break;
          }
        }
        if (!useQuantDelta) break;
      }
      out.putUint8(useQuantDelta ? 1 : 0);
      if (useQuantDelta &&
          track.targetKind == TrackTargetKind.geometry &&
          track.targetId < geometries.length) {
        final Float32List? rest = geometries[track.targetId].coordinates;
        if (rest != null && rest.isNotEmpty) {
          bool restOk = true;
          for (int i = 0; i < rest.length; i++) {
            if (!rest[i].isFinite || rest[i].abs() > 5e5) {
              restOk = false;
              break;
            }
          }
          if (restOk) {
            prevQ = Int32List(rest.length);
            for (int i = 0; i < rest.length; i++) {
              prevQ[i] = (rest[i] * quantScale).round();
            }
          }
        }
      }
    }

    final Float32List? restGeomCoords =
        (track.targetKind == TrackTargetKind.geometry &&
                track.property == AnimatedProperty.pathVertices &&
                track.targetId < geometries.length)
            ? geometries[track.targetId].coordinates
            : null;

    for (final KeyframeData kf in track.keyframes) {
      bool isRestReuse = false;
      int? pooledIdx;
      if (track.valueType == KeyframeValueType.floatList) {
        final Float32List? vals = kf.floatListValue;
        if (vals != null &&
            vals.length >= 4 &&
            restGeomCoords != null &&
            restGeomCoords.length == vals.length) {
          isRestReuse = true;
          if (useQuantDelta) {
            for (int i = 0; i < vals.length; i++) {
              if ((vals[i] * quantScale).round() !=
                  (restGeomCoords[i] * quantScale).round()) {
                isRestReuse = false;
                break;
              }
            }
          } else {
            for (int i = 0; i < vals.length; i++) {
              if (vals[i] != restGeomCoords[i]) {
                isRestReuse = false;
                break;
              }
            }
          }
        }
        if (!isRestReuse &&
            poolIndexBySig.isNotEmpty &&
            floatListSig != null &&
            vals != null &&
            vals.length >= 4) {
          pooledIdx =
              poolIndexBySig[floatListSig(vals, useQuant: useQuantDelta)];
        }
      }
      final int kfFlags = kf.interpolation.index |
          (kf.hasSpatialTangents ? 0x08 : 0) |
          (pooledIdx != null ? 0x10 : 0) |
          (isRestReuse ? 0x20 : 0);
      out
        ..putFloat32(kf.frame)
        ..putUint8(kfFlags);

      if (kf.interpolation == InterpolationMode.cubicBezier) {
        out
          ..putFloat(kf.easingX1, halfPrecision: fp16Keyframes)
          ..putFloat(kf.easingY1, halfPrecision: fp16Keyframes)
          ..putFloat(kf.easingX2, halfPrecision: fp16Keyframes)
          ..putFloat(kf.easingY2, halfPrecision: fp16Keyframes);
      }

      if (kf.hasSpatialTangents) {
        out
          ..putFloat(kf.spatialOutX, halfPrecision: fp16Keyframes)
          ..putFloat(kf.spatialOutY, halfPrecision: fp16Keyframes)
          ..putFloat(kf.spatialInX, halfPrecision: fp16Keyframes)
          ..putFloat(kf.spatialInY, halfPrecision: fp16Keyframes);
      }

      switch (track.valueType) {
        case KeyframeValueType.scalar:
          out.putFloat(kf.scalarValue, halfPrecision: fp16Keyframes);
        case KeyframeValueType.vec2:
          out
            ..putFloat(kf.vec2X, halfPrecision: fp16Keyframes)
            ..putFloat(kf.vec2Y, halfPrecision: fp16Keyframes);
        case KeyframeValueType.color:
          out.putUint32(kf.colorValue);
        case KeyframeValueType.boolVal:
          out.putBool(kf.boolValue);
        case KeyframeValueType.intVal:
          out.putVarInt(kf.intValue);
        case KeyframeValueType.floatList:
          final Float32List vals = kf.floatListValue ?? Float32List(0);
          if (isRestReuse) {
            if (useQuantDelta && restGeomCoords != null) {
              prevQ = Int32List(restGeomCoords.length);
              for (int i = 0; i < restGeomCoords.length; i++) {
                prevQ[i] = (restGeomCoords[i] * quantScale).round();
              }
            }
          } else if (pooledIdx != null) {
            out.putVarUint(pooledIdx);
            if (useQuantDelta) {
              prevQ = Int32List(vals.length);
              for (int i = 0; i < vals.length; i++) {
                prevQ[i] = (vals[i] * quantScale).round();
              }
            }
          } else if (useQuantDelta) {
            out.putVarUint(vals.length);
            if (vals.isNotEmpty) {
              if (prevQ != null && prevQ.length == vals.length) {
                for (int i = 0; i < vals.length; i++) {
                  final int q = (vals[i] * quantScale).round();
                  out.putVarInt(q - prevQ[i]);
                  prevQ[i] = q;
                }
              } else {
                prevQ = Int32List(vals.length);
                int prevX = 0;
                int prevY = 0;
                for (int i = 0; i < vals.length; i++) {
                  final int q = (vals[i] * quantScale).round();
                  if (i.isEven) {
                    out.putVarInt(q - prevX);
                    prevX = q;
                  } else {
                    out.putVarInt(q - prevY);
                    prevY = q;
                  }
                  prevQ[i] = q;
                }
              }
            }
          } else {
            out.putFloatList(
              vals,
              halfPrecision: fp16Keyframes,
            );
          }
      }
    }
  }

  TrackData _readTrack(
    AnimationReadBuffer buf, {
    required bool fp16Keyframes,
    bool deltaFloatLists = false,
    List<GeometryData> geometries = const <GeometryData>[],
    List<Float32List> floatListPool = const <Float32List>[],
  }) {
    final TrackTargetKind targetKind =
        _readEnum(buf, TrackTargetKind.values, 'TrackTargetKind');
    final int compIndex = buf.getVarUint();
    final int targetId = buf.getVarUint();
    final AnimatedProperty property =
        _readEnum(buf, AnimatedProperty.values, 'AnimatedProperty');
    final KeyframeValueType valueType =
        _readEnum(buf, KeyframeValueType.values, 'KeyframeValueType');
    final int kfCount = buf.getVarUint();
    buf.requireCount(kfCount, minBytesPerItem: 5);

    final bool canDeltaPath = deltaFloatLists &&
        valueType == KeyframeValueType.floatList &&
        property == AnimatedProperty.pathVertices;
    final bool useQuantDelta = canDeltaPath && buf.getUint8() != 0;
    final double quantScale = fp16Keyframes ? 8.0 : 16.0;
    final double invQuantScale = 1.0 / quantScale;
    Int32List? prevQ;
    if (useQuantDelta &&
        targetKind == TrackTargetKind.geometry &&
        targetId < geometries.length) {
      final Float32List? rest = geometries[targetId].coordinates;
      if (rest != null && rest.isNotEmpty) {
        bool restOk = true;
        for (int i = 0; i < rest.length; i++) {
          if (!rest[i].isFinite || rest[i].abs() > 5e5) {
            restOk = false;
            break;
          }
        }
        if (restOk) {
          prevQ = Int32List(rest.length);
          for (int i = 0; i < rest.length; i++) {
            prevQ[i] = (rest[i] * quantScale).round();
          }
        }
      }
    }

    final List<KeyframeData> keyframes = List<KeyframeData>.generate(
      kfCount,
      (_) {
        final double frame = buf.getFloat32();
        final int kfFlags = buf.getUint8();
        final InterpolationMode interp = _enumAt(
            kfFlags & 0x07, InterpolationMode.values, 'InterpolationMode');
        final bool hasSpatial = (kfFlags & 0x08) != 0;
        final bool isPooledFloatList = (kfFlags & 0x10) != 0;
        final bool isRestFloatList = (kfFlags & 0x20) != 0;

        double ex1 = 0.0, ey1 = 0.0, ex2 = 1.0, ey2 = 1.0;
        if (interp == InterpolationMode.cubicBezier) {
          ex1 = buf.getFloat(halfPrecision: fp16Keyframes);
          ey1 = buf.getFloat(halfPrecision: fp16Keyframes);
          ex2 = buf.getFloat(halfPrecision: fp16Keyframes);
          ey2 = buf.getFloat(halfPrecision: fp16Keyframes);
        }

        double sox = 0.0, soy = 0.0, six = 0.0, siy = 0.0;
        if (hasSpatial) {
          sox = buf.getFloat(halfPrecision: fp16Keyframes);
          soy = buf.getFloat(halfPrecision: fp16Keyframes);
          six = buf.getFloat(halfPrecision: fp16Keyframes);
          siy = buf.getFloat(halfPrecision: fp16Keyframes);
        }

        double scalar = 0.0;
        double vx = 0.0, vy = 0.0;
        int color = 0;
        bool boolVal = false;
        int intVal = 0;
        Float32List? floatList;

        switch (valueType) {
          case KeyframeValueType.scalar:
            scalar = buf.getFloat(halfPrecision: fp16Keyframes);
          case KeyframeValueType.vec2:
            vx = buf.getFloat(halfPrecision: fp16Keyframes);
            vy = buf.getFloat(halfPrecision: fp16Keyframes);
          case KeyframeValueType.color:
            color = buf.getUint32();
          case KeyframeValueType.boolVal:
            boolVal = buf.getBool();
          case KeyframeValueType.intVal:
            intVal = buf.getVarInt();
          case KeyframeValueType.floatList:
            if (isRestFloatList) {
              if (targetKind != TrackTargetKind.geometry ||
                  targetId >= geometries.length ||
                  geometries[targetId].coordinates == null) {
                throw FormatException(
                  'Rest floatList reuse references missing geometry $targetId.',
                );
              }
              final Float32List rest = geometries[targetId].coordinates!;
              floatList = rest;
              if (useQuantDelta) {
                final Int32List nextPrev = Int32List(rest.length);
                for (int i = 0; i < rest.length; i++) {
                  final double v = rest[i];
                  if (!v.isFinite || v.abs() > 5e5) {
                    throw const FormatException(
                      'Non-finite or out-of-range rest coordinate in quantized track.',
                    );
                  }
                  nextPrev[i] = (v * quantScale).round();
                }
                prevQ = nextPrev;
              }
            } else if (isPooledFloatList) {
              final int poolIdx = buf.getVarUint();
              if (poolIdx >= floatListPool.length) {
                throw FormatException(
                  'FloatList pool index $poolIdx out of bounds '
                  '(pool size ${floatListPool.length}).',
                );
              }
              final Float32List pooled = floatListPool[poolIdx];
              floatList = pooled;
              if (useQuantDelta) {
                final Int32List nextPrev = Int32List(pooled.length);
                for (int i = 0; i < pooled.length; i++) {
                  final double v = pooled[i];
                  if (!v.isFinite || v.abs() > 5e5) {
                    throw const FormatException(
                      'Non-finite or out-of-range pooled coordinate in quantized track.',
                    );
                  }
                  nextPrev[i] = (v * quantScale).round();
                }
                prevQ = nextPrev;
              }
            } else if (useQuantDelta) {
              final int count = buf.getVarUint();
              buf.requireCount(count, minBytesPerItem: 1);
              final Float32List out = Float32List(count);
              if (count > 0) {
                final Int32List? prev = prevQ;
                if (prev != null && prev.length == count) {
                  for (int i = 0; i < count; i++) {
                    final int q = prev[i] + buf.getVarInt();
                    prev[i] = q;
                    out[i] = q * invQuantScale;
                  }
                } else {
                  final Int32List nextPrev = Int32List(count);
                  int prevX = 0;
                  int prevY = 0;
                  for (int i = 0; i < count; i++) {
                    final int d = buf.getVarInt();
                    final int q;
                    if (i.isEven) {
                      prevX += d;
                      q = prevX;
                    } else {
                      prevY += d;
                      q = prevY;
                    }
                    nextPrev[i] = q;
                    out[i] = q * invQuantScale;
                  }
                  prevQ = nextPrev;
                }
              }
              floatList = out;
            } else {
              floatList = buf.getFloatList(halfPrecision: fp16Keyframes);
            }
        }

        return KeyframeData(
          frame: frame,
          valueType: valueType,
          interpolation: interp,
          easingX1: ex1,
          easingY1: ey1,
          easingX2: ex2,
          easingY2: ey2,
          scalarValue: scalar,
          vec2X: vx,
          vec2Y: vy,
          colorValue: color,
          boolValue: boolVal,
          intValue: intVal,
          floatListValue: floatList,
          spatialOutX: sox,
          spatialOutY: soy,
          spatialInX: six,
          spatialInY: siy,
          hasSpatialTangents: hasSpatial,
        );
      },
    );

    return TrackData(
      targetKind: targetKind,
      compositionIndex: compIndex,
      targetId: targetId,
      property: property,
      valueType: valueType,
      keyframes: keyframes,
    );
  }

  void _writeStateMachine(AnimationWriteBuffer out, StateMachineData sm) {
    out
      ..putUint16(sm.nameId)
      ..putVarUint(sm.compositionIndex)
      ..putVarUint(sm.inputs.length);

    for (final StateMachineInputData input in sm.inputs) {
      out
        ..putUint16(input.nameId)
        ..putUint8(input.kind.index);
      switch (input.kind) {
        case StateMachineInputKind.boolean:
          out.putBool(input.defaultBool);
        case StateMachineInputKind.number:
          out.putFloat32(input.defaultNumber);
        case StateMachineInputKind.trigger:
          break;
      }
    }

    out.putVarUint(sm.layers.length);
    for (final StateMachineLayerData layer in sm.layers) {
      out
        ..putUint16(layer.nameId)
        ..putVarUint(layer.states.length);
      for (final StateData st in layer.states) {
        final bool hasSpeed =
            st.kind == StateKind.animation && (st.speed - 1.0).abs() > 1e-5;
        final bool hasBlendVmPath =
            st.blendVmPath != null && st.blendVmPath!.isNotEmpty;
        final bool hasChildVmPaths = st.blendChildren.any(
          (Blend1DChildData c) =>
              c.mixVmPath != null && c.mixVmPath!.isNotEmpty,
        );
        final int stateExtFlags = (st.blendAdditive ? 1 : 0) |
            (st.enterEventNameIds.isNotEmpty ? 2 : 0) |
            (st.exitEventNameIds.isNotEmpty ? 4 : 0) |
            (hasChildVmPaths ? 8 : 0);
        final bool hasStateExt = stateExtFlags != 0;
        final int kindByte = st.kind.index |
            (hasSpeed ? 0x20 : 0) |
            (hasBlendVmPath ? 0x40 : 0) |
            (hasStateExt ? 0x80 : 0);
        out
          ..putUint8(kindByte)
          ..putUint16(st.nameId);
        switch (st.kind) {
          case StateKind.animation:
            out.putUint16(st.animationIndex);
            if (hasSpeed) {
              out.putFloat32(st.speed);
            }
          case StateKind.blend1D:
          case StateKind.blendDirect:
            out
              ..putUint16(st.blendInputIndex)
              ..putVarUint(st.blendChildren.length);
            for (final Blend1DChildData child in st.blendChildren) {
              out
                ..putUint16(child.animationIndex)
                ..putFloat32(child.value);
            }
            if (hasBlendVmPath) {
              out.putVarUint(st.blendVmPath!.length);
              for (final int seg in st.blendVmPath!) {
                out.putUint16(seg);
              }
            }
          case StateKind.entry:
          case StateKind.exit:
          case StateKind.any:
            break;
        }
        if (hasStateExt) {
          out.putUint8(stateExtFlags);
          if ((stateExtFlags & 2) != 0) {
            out.putVarUint(st.enterEventNameIds.length);
            for (final int id in st.enterEventNameIds) {
              out.putUint16(id);
            }
          }
          if ((stateExtFlags & 4) != 0) {
            out.putVarUint(st.exitEventNameIds.length);
            for (final int id in st.exitEventNameIds) {
              out.putUint16(id);
            }
          }
          if ((stateExtFlags & 8) != 0) {
            for (final Blend1DChildData child in st.blendChildren) {
              final Uint16List? p = child.mixVmPath;
              out.putVarUint(p?.length ?? 0);
              if (p != null) {
                for (int pi = 0; pi < p.length; pi++) {
                  out.putUint16(p[pi]);
                }
              }
            }
          }
        }
      }

      out.putVarUint(layer.transitions.length);
      for (final StateTransitionData tr in layer.transitions) {
        final int trFlags = (tr.hasExitTime ? 1 : 0) |
            (tr.hasCubicEasing ? 2 : 0) |
            (tr.enableEarlyExit ? 4 : 0) |
            (tr.hasElasticEasing ? 8 : 0) |
            (tr.startEventNameIds.isNotEmpty ? 16 : 0) |
            (tr.endEventNameIds.isNotEmpty ? 32 : 0);
        out
          ..putVarUint(tr.fromStateIndex)
          ..putVarUint(tr.toStateIndex)
          ..putFloat32(tr.durationSeconds)
          ..putUint8(trFlags)
          ..putFloat32(tr.exitTimeNormalized);
        if (tr.hasCubicEasing || tr.hasElasticEasing) {
          out
            ..putFloat32(tr.easingX1)
            ..putFloat32(tr.easingY1)
            ..putFloat32(tr.easingX2)
            ..putFloat32(tr.easingY2);
        }
        out.putVarUint(tr.conditions.length);
        for (final TransitionConditionData cond in tr.conditions) {
          out
            ..putVarUint(cond.inputIndex)
            ..putUint8(cond.op.index)
            ..putBool(cond.boolValue)
            ..putFloat32(cond.numberValue);
        }
        if (tr.startEventNameIds.isNotEmpty) {
          out.putVarUint(tr.startEventNameIds.length);
          for (final int id in tr.startEventNameIds) {
            out.putUint16(id);
          }
        }
        if (tr.endEventNameIds.isNotEmpty) {
          out.putVarUint(tr.endEventNameIds.length);
          for (final int id in tr.endEventNameIds) {
            out.putUint16(id);
          }
        }
      }
    }

    out.putVarUint(sm.listeners.length);
    for (final StateMachineListenerData listener in sm.listeners) {
      int extFlags = 0;
      if (listener.nestedPrecompNodeIndex != kNoResourceId) extFlags |= 1 << 0;
      if (listener.fireEventNameId != kNoResourceId) extFlags |= 1 << 1;
      if (listener.listenEventNameId != kNoResourceId) extFlags |= 1 << 2;
      if (listener.alignTargetNodeIndex != kNoResourceId) extFlags |= 1 << 3;
      final int evByte = listener.event.index |
          (listener.toggleBool ? 0x10 : 0) |
          (extFlags != 0 ? 0x20 : 0);
      out
        ..putVarUint(listener.targetNodeIndex)
        ..putUint8(evByte)
        ..putVarUint(listener.inputIndex)
        ..putBool(listener.boolValue)
        ..putFloat32(listener.numberValue);
      if (extFlags != 0) {
        out.putUint8(extFlags);
        if ((extFlags & (1 << 0)) != 0) {
          out.putVarUint(listener.nestedPrecompNodeIndex);
        }
        if ((extFlags & (1 << 1)) != 0) {
          out.putUint16(listener.fireEventNameId);
        }
        if ((extFlags & (1 << 2)) != 0) {
          out.putUint16(listener.listenEventNameId);
        }
        if ((extFlags & (1 << 3)) != 0) {
          out.putVarUint(listener.alignTargetNodeIndex);
        }
      }
    }
  }

  StateMachineData _readStateMachine(AnimationReadBuffer buf) {
    final int nameId = buf.getUint16();
    final int compIndex = buf.getVarUint();
    final int inputCount = buf.getVarUint();
    buf.requireCount(inputCount, minBytesPerItem: 3);
    final List<StateMachineInputData> inputs =
        List<StateMachineInputData>.generate(inputCount, (_) {
      final int inNameId = buf.getUint16();
      final StateMachineInputKind kind =
          _readEnum(buf, StateMachineInputKind.values, 'StateMachineInputKind');
      bool defaultBool = false;
      double defaultNumber = 0.0;
      switch (kind) {
        case StateMachineInputKind.boolean:
          defaultBool = buf.getBool();
        case StateMachineInputKind.number:
          defaultNumber = buf.getFloat32();
        case StateMachineInputKind.trigger:
          break;
      }
      return StateMachineInputData(
        nameId: inNameId,
        kind: kind,
        defaultBool: defaultBool,
        defaultNumber: defaultNumber,
      );
    });

    final int layerCount = buf.getVarUint();
    buf.requireCount(layerCount, minBytesPerItem: 4);
    final List<StateMachineLayerData> layers =
        List<StateMachineLayerData>.generate(layerCount, (_) {
      final int layerNameId = buf.getUint16();
      final int stateCount = buf.getVarUint();
      buf.requireCount(stateCount, minBytesPerItem: 3);
      final List<StateData> states = List<StateData>.generate(stateCount, (_) {
        final int kindByte = buf.getUint8();
        final StateKind kind =
            _enumAt(kindByte & 0x1F, StateKind.values, 'StateKind');
        final bool hasSpeed = (kindByte & 0x20) != 0;
        final bool hasBlendVmPath = (kindByte & 0x40) != 0;
        final bool hasStateExt = (kindByte & 0x80) != 0;
        final int stateNameId = buf.getUint16();
        int animIdx = kNoResourceId;
        double stateSpeed = 1.0;
        int blendInputIdx = kNoResourceId;
        List<Blend1DChildData> blendChildren = const <Blend1DChildData>[];
        Uint16List? blendVmPath;
        bool blendAdditive = false;
        List<int> enterEventIds = const <int>[];
        List<int> exitEventIds = const <int>[];
        switch (kind) {
          case StateKind.animation:
            animIdx = buf.getUint16();
            if (hasSpeed) {
              stateSpeed = buf.getFloat32();
            }
          case StateKind.blend1D:
          case StateKind.blendDirect:
            blendInputIdx = buf.getUint16();
            final int bc = buf.getVarUint();
            buf.requireCount(bc, minBytesPerItem: 6);
            blendChildren = List<Blend1DChildData>.generate(
              bc,
              (_) => Blend1DChildData(
                animationIndex: buf.getUint16(),
                value: buf.getFloat32(),
              ),
            );
            if (hasBlendVmPath) {
              final int pLen = buf.getVarUint();
              buf.requireCount(pLen, minBytesPerItem: 2);
              final Uint16List p = Uint16List(pLen);
              for (int pi = 0; pi < pLen; pi++) {
                p[pi] = buf.getUint16();
              }
              blendVmPath = p;
            }
          case StateKind.entry:
          case StateKind.exit:
          case StateKind.any:
            break;
        }
        if (hasStateExt) {
          final int extFlags = buf.getUint8();
          blendAdditive = (extFlags & 1) != 0;
          if ((extFlags & 2) != 0) {
            final int ec = buf.getVarUint();
            buf.requireCount(ec, minBytesPerItem: 2);
            enterEventIds = List<int>.generate(ec, (_) => buf.getUint16());
          }
          if ((extFlags & 4) != 0) {
            final int ec = buf.getVarUint();
            buf.requireCount(ec, minBytesPerItem: 2);
            exitEventIds = List<int>.generate(ec, (_) => buf.getUint16());
          }
          if ((extFlags & 8) != 0 && blendChildren.isNotEmpty) {
            blendChildren = List<Blend1DChildData>.generate(
              blendChildren.length,
              (int ci) {
                final Blend1DChildData base = blendChildren[ci];
                final int pLen = buf.getVarUint();
                buf.requireCount(pLen, minBytesPerItem: 2);
                Uint16List? vmPath;
                if (pLen > 0) {
                  vmPath = Uint16List(pLen);
                  for (int pi = 0; pi < pLen; pi++) {
                    vmPath[pi] = buf.getUint16();
                  }
                }
                return Blend1DChildData(
                  animationIndex: base.animationIndex,
                  value: base.value,
                  mixVmPath: vmPath,
                );
              },
            );
          }
        }
        return StateData(
          kind: kind,
          nameId: stateNameId,
          animationIndex: animIdx,
          speed: stateSpeed,
          blendInputIndex: blendInputIdx,
          blendChildren: blendChildren,
          blendVmPath: blendVmPath,
          blendAdditive: blendAdditive,
          enterEventNameIds: enterEventIds,
          exitEventNameIds: exitEventIds,
        );
      });

      final int trCount = buf.getVarUint();
      buf.requireCount(trCount, minBytesPerItem: 12);
      final List<StateTransitionData> transitions =
          List<StateTransitionData>.generate(trCount, (_) {
        final int fromIdx = buf.getVarUint();
        final int toIdx = buf.getVarUint();
        final double dur = buf.getFloat32();
        final int trFlags = buf.getUint8();
        final bool hasExit = (trFlags & 1) != 0;
        final bool hasCubic = (trFlags & 2) != 0;
        final bool earlyExit = (trFlags & 4) != 0;
        final bool hasElastic = (trFlags & 8) != 0;
        final bool hasStartEvents = (trFlags & 16) != 0;
        final bool hasEndEvents = (trFlags & 32) != 0;
        final double exitTime = buf.getFloat32();
        double ex1 = 0.0, ey1 = 0.0, ex2 = 1.0, ey2 = 1.0;
        if (hasCubic || hasElastic) {
          ex1 = buf.getFloat32();
          ey1 = buf.getFloat32();
          ex2 = buf.getFloat32();
          ey2 = buf.getFloat32();
        }
        final int condCount = buf.getVarUint();
        buf.requireCount(condCount, minBytesPerItem: 7);
        final List<TransitionConditionData> conds =
            List<TransitionConditionData>.generate(
          condCount,
          (_) => TransitionConditionData(
            inputIndex: buf.getVarUint(),
            op: _readEnum(buf, ConditionOp.values, 'ConditionOp'),
            boolValue: buf.getBool(),
            numberValue: buf.getFloat32(),
          ),
        );
        List<int> startEventIds = const <int>[];
        if (hasStartEvents) {
          final int ec = buf.getVarUint();
          buf.requireCount(ec, minBytesPerItem: 2);
          startEventIds = List<int>.generate(ec, (_) => buf.getUint16());
        }
        List<int> endEventIds = const <int>[];
        if (hasEndEvents) {
          final int ec = buf.getVarUint();
          buf.requireCount(ec, minBytesPerItem: 2);
          endEventIds = List<int>.generate(ec, (_) => buf.getUint16());
        }
        return StateTransitionData(
          fromStateIndex: fromIdx,
          toStateIndex: toIdx,
          durationSeconds: dur,
          hasExitTime: hasExit,
          exitTimeNormalized: exitTime,
          hasCubicEasing: hasCubic,
          hasElasticEasing: hasElastic,
          enableEarlyExit: earlyExit,
          easingX1: ex1,
          easingY1: ey1,
          easingX2: ex2,
          easingY2: ey2,
          conditions: conds,
          startEventNameIds: startEventIds,
          endEventNameIds: endEventIds,
        );
      });

      return StateMachineLayerData(
        nameId: layerNameId,
        states: states,
        transitions: transitions,
      );
    });

    final int listenerCount = buf.getVarUint();
    buf.requireCount(listenerCount, minBytesPerItem: 8);
    final List<StateMachineListenerData> listeners =
        List<StateMachineListenerData>.generate(
      listenerCount,
      (_) {
        final int targetNode = buf.getVarUint();
        final int evByte = buf.getUint8();
        final int inputIndex = buf.getVarUint();
        final bool boolVal = buf.getBool();
        final double numVal = buf.getFloat32();
        int nestedPrecomp = kNoResourceId;
        int fireEvent = kNoResourceId;
        int listenEvent = kNoResourceId;
        int alignTarget = kNoResourceId;
        if ((evByte & 0x20) != 0) {
          final int extFlags = buf.getUint8();
          if ((extFlags & (1 << 0)) != 0) nestedPrecomp = buf.getVarUint();
          if ((extFlags & (1 << 1)) != 0) fireEvent = buf.getUint16();
          if ((extFlags & (1 << 2)) != 0) listenEvent = buf.getUint16();
          if ((extFlags & (1 << 3)) != 0) alignTarget = buf.getVarUint();
        }
        return StateMachineListenerData(
          targetNodeIndex: targetNode,
          event: _enumAt(
            evByte & 0x0F,
            PointerListenerEvent.values,
            'PointerListenerEvent',
          ),
          inputIndex: inputIndex,
          boolValue: boolVal,
          toggleBool: (evByte & 0x10) != 0,
          numberValue: numVal,
          nestedPrecompNodeIndex: nestedPrecomp,
          fireEventNameId: fireEvent,
          listenEventNameId: listenEvent,
          alignTargetNodeIndex: alignTarget,
        );
      },
    );

    return StateMachineData(
      nameId: nameId,
      compositionIndex: compIndex,
      inputs: inputs,
      layers: layers,
      listeners: listeners,
    );
  }
}
