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

part 'codec_assets.dart';
part 'codec_helpers.dart';
part 'codec_runtime_sections.dart';
part 'codec_scene.dart';
part 'codec_state_machine.dart';
part 'codec_tracks.dart';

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

  /// Encodes [data] into a VANIM binary byte buffer.
  ///
  /// Optional encoding modes such as [CodecFlags.compressed],
  /// [CodecFlags.fp16Paths], [CodecFlags.fp16Keyframes], and
  /// [CodecFlags.deltaPaths] are controlled via `data.flags` or overridden via
  /// [flagsOverride].
  Uint8List encode(VectorAnimationData data, {int? flagsOverride}) {
    final int flags = _resolveEncodeFlags(data, flagsOverride);
    final bool compress = (flags & CodecFlags.compressed) != 0;
    final bool deltaPaths = (flags & CodecFlags.deltaPaths) != 0;
    final bool deltaFloatLists = (flags & CodecFlags.deltaFloatLists) != 0;
    final bool fp16Paths = (flags & CodecFlags.fp16Paths) != 0;
    final bool fp16Keyframes = (flags & CodecFlags.fp16Keyframes) != 0;
    final (
      :bool useRawImage,
      :bool useCompressedFont,
      :bool useRawAudio,
      :bool useTrailer,
    ) = _resolveTrailerFlags(flags);
    final BytesBuilder trailerBuilder = BytesBuilder(copy: false);
    final AnimationWriteBuffer payload = AnimationWriteBuffer();

    // Global metadata inside payload.
    payload
      ..putFloat32(data.width)
      ..putFloat32(data.height)
      ..putFloat32(data.fps)
      ..putFloat32(data.inPoint)
      ..putFloat32(data.outPoint)
      ..putVarUint(data.defaultCompositionIndex)
      ..putVarUint(data.defaultAnimationIndex);

    _writeStringsSection(payload, data.strings);
    _writeImagesSection(
      payload,
      data.images,
      trailerBuilder,
      useRawImageTrailer: useRawImage,
    );
    _writeGeometriesSection(
      payload,
      data.geometries,
      fp16Paths: fp16Paths,
      deltaPaths: deltaPaths,
    );
    _writeShadersSection(payload, data.shaders);
    _writePaintsSection(payload, data.paints);
    _writeTextConfigsSection(payload, data.textConfigs);
    _writeFontsSection(
      payload,
      data.fonts,
      trailerBuilder,
      useCompressedFontTrailer: useCompressedFont,
    );
    _writeAudioAssetsSection(
      payload,
      data.audioAssets,
      trailerBuilder,
      useRawAudioTrailer: useRawAudio,
    );
    _writeEffectsSection(payload, data.effects);
    _writeCompositionsSection(payload, data.compositions);
    final Map<String, int> poolIndexBySig = _writeFloatListPoolSection(
      payload,
      data,
      fp16Keyframes: fp16Keyframes,
      deltaFloatLists: deltaFloatLists,
    );
    _writeSkinsSection(payload, data.skins, deltaPaths: deltaPaths);
    _writeAnimationsSection(
      payload,
      data.animations,
      _TrackEncodeContext(
        fp16Keyframes: fp16Keyframes,
        deltaFloatLists: deltaFloatLists,
        geometries: data.geometries,
        poolIndexBySig: poolIndexBySig,
      ),
    );
    _writeStateMachinesSection(payload, data.stateMachines);
    _writeViewModelsSection(payload, data);
    _writeNestedStateMachinesSection(payload, data.nestedStateMachines);
    _writeFollowPathsSection(payload, data.followPaths);
    _writeLiveConstraintsSection(payload, data.liveConstraints);
    _writeLiveFlexLayoutsSection(payload, data.liveFlexNodes);
    _writeAudioCuesSection(payload, data.audioCues);
    payload.putUint8(SectionTag.endOfStream);

    final Uint8List rawPayload = payload.takeBytes();
    final Uint8List finalPayload =
        compress ? zlibCompress(rawPayload) : rawPayload;
    final Uint8List trailerBytes =
        useTrailer ? trailerBuilder.takeBytes() : Uint8List(0);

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

  /// Decodes a VANIM binary byte buffer back into a [VectorAnimationData].
  ///
  /// Throws a [FormatException] if the magic header, version, or stream
  /// framing is invalid.
  VectorAnimationData decode(Uint8List bytes) {
    final (:int flags, :AnimationReadBuffer buf, :int trailerCursor) =
        _decodeVanimHeader(bytes);
    final bool fp16Paths = (flags & CodecFlags.fp16Paths) != 0;
    final bool fp16Keyframes = (flags & CodecFlags.fp16Keyframes) != 0;
    final bool deltaPaths = (flags & CodecFlags.deltaPaths) != 0;
    final bool deltaFloatLists = (flags & CodecFlags.deltaFloatLists) != 0;
    final (
      :bool useRawImage,
      :bool useCompressedFont,
      :bool useRawAudio,
      :bool useTrailer,
    ) = _resolveTrailerFlags(flags);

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
    List<AudioAssetData> audioAssets = const <AudioAssetData>[];
    List<AudioCueData> audioCues = const <AudioCueData>[];
    List<Float32List> floatListPool = const <Float32List>[];
    List<AnimationClipData> animations = const <AnimationClipData>[];
    List<StateMachineData> stateMachines = const <StateMachineData>[];

    int cursor = trailerCursor;
    final Set<int> seenSections = <int>{};
    while (buf.hasRemaining) {
      final int tag = buf.getUint8();
      if (tag == SectionTag.endOfStream) {
        break;
      }
      seenSections.add(tag);
      _validateSectionOrder(tag, seenSections, useTrailer: useTrailer);
      switch (tag) {
        case SectionTag.strings:
          strings = _readStringsSection(buf);
        case SectionTag.images:
          final ({List<ImageAssetData> images, int trailerCursor}) res =
              _readImagesSection(
            buf,
            bytes,
            cursor,
            useRawImageTrailer: useRawImage,
          );
          images = res.images;
          cursor = res.trailerCursor;
        case SectionTag.geometries:
          geometries = _readGeometriesSection(
            buf,
            fp16Paths: fp16Paths,
            deltaPaths: deltaPaths,
          );
        case SectionTag.shaders:
          shaders = _readShadersSection(buf);
        case SectionTag.paints:
          paints = _readPaintsSection(buf);
        case SectionTag.textConfigs:
          textConfigs = _readTextConfigsSection(buf);
        case SectionTag.textRuns:
          textConfigs = _readTextRunsSection(buf, textConfigs);
        case SectionTag.fonts:
          final ({List<FontAssetData> fonts, int trailerCursor}) res =
              _readFontsSection(
            buf,
            bytes,
            cursor,
            useCompressedFontTrailer: useCompressedFont,
          );
          fonts = res.fonts;
          cursor = res.trailerCursor;
        case SectionTag.effects:
          effects = _readEffectsSection(buf);
        case SectionTag.compositions:
          compositions = _readCompositionsSection(buf);
        case SectionTag.compositionFlags:
          compositions = _readCompositionFlagsSection(buf, compositions);
        case SectionTag.skins:
          skins = _readSkinsSection(buf, deltaPaths: deltaPaths);
        case SectionTag.floatListPool:
          floatListPool =
              _readFloatListPoolSection(buf, fp16Keyframes: fp16Keyframes);
        case SectionTag.animations:
          animations = _readAnimationsSection(
            buf,
            _TrackDecodeContext(
              fp16Keyframes: fp16Keyframes,
              deltaFloatLists: deltaFloatLists,
              geometries: geometries,
              floatListPool: floatListPool,
            ),
          );
        case SectionTag.stateMachines:
          stateMachines = _readStateMachinesSection(buf);
        case SectionTag.viewModels:
          final vm = _readViewModelsSection(buf);
          viewModelEnums = vm.viewModelEnums;
          viewModels = vm.viewModels;
          viewModelInstances = vm.viewModelInstances;
          compositionViewModelIds = vm.compositionViewModelIds;
          dataBindings = vm.dataBindings;
          artboardLists = vm.artboardLists;
          vmTransitionConditions = vm.vmTransitionConditions;
          vmListenerActions = vm.vmListenerActions;
        case SectionTag.nestedStateMachines:
          nestedStateMachines = _readNestedStateMachinesSection(buf);
        case SectionTag.followPaths:
          followPaths = _readFollowPathsSection(buf);
        case SectionTag.liveConstraints:
          liveConstraints = _readLiveConstraintsSection(buf);
        case SectionTag.liveFlexLayouts:
          liveFlexNodes = _readLiveFlexLayoutsSection(buf);
        case SectionTag.audioAssets:
          final ({List<AudioAssetData> audioAssets, int trailerCursor}) res =
              _readAudioAssetsSection(
            buf,
            bytes,
            cursor,
            useRawAudioTrailer: useRawAudio,
          );
          audioAssets = res.audioAssets;
          cursor = res.trailerCursor;
        case SectionTag.audioCues:
          audioCues = _readAudioCuesSection(buf);
        default:
          throw FormatException(
            'Unknown VANIM section tag: 0x${tag.toRadixString(16)}',
          );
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
      audioAssets: audioAssets,
      audioCues: audioCues,
      defaultCompositionIndex: defaultCompIndex,
      defaultAnimationIndex: defaultAnimIndex,
    );
  }
}

int _resolveEncodeFlags(VectorAnimationData data, int? flagsOverride) {
  int flags = flagsOverride ?? data.flags;
  if (data.stateMachines.isNotEmpty) {
    flags |= CodecFlags.hasStateMachines;
  }
  final bool compress = (flags & CodecFlags.compressed) != 0;
  final bool hasPrecompressedImages = compress &&
      data.images.any(
        (ImageAssetData img) =>
            _isPrecompressedImageFormat(img.format) && img.bytes.length >= 256,
      );
  flags = hasPrecompressedImages
      ? (flags | CodecFlags.rawImageTrailer)
      : (flags & ~CodecFlags.rawImageTrailer);
  final bool hasTrailerFonts = compress &&
      data.fonts.any(
        (FontAssetData f) => f.isCompressed || f.encodedByteLength >= 256,
      );
  flags = hasTrailerFonts
      ? (flags | CodecFlags.compressedFontTrailer)
      : (flags & ~CodecFlags.compressedFontTrailer);
  final bool hasTrailerAudio =
      compress && data.audioAssets.any((AudioAssetData a) => !a.isExternal);
  flags = hasTrailerAudio
      ? (flags | CodecFlags.rawAudioTrailer)
      : (flags & ~CodecFlags.rawAudioTrailer);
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
  return flags;
}

({int flags, AnimationReadBuffer buf, int trailerCursor}) _decodeVanimHeader(
  Uint8List bytes,
) {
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
  if (expectedUncompressedSize >
      VectorAnimationsCodec.kMaxDecodedPayloadBytes) {
    throw FormatException(
      'VANIM declared payload size $expectedUncompressedSize exceeds '
      'maximum allowed ${VectorAnimationsCodec.kMaxDecodedPayloadBytes} bytes.',
    );
  }

  final bool compressed = (flags & CodecFlags.compressed) != 0;
  final bool useTrailer = _resolveTrailerFlags(flags).useTrailer;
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
  return (
    flags: flags,
    buf: AnimationReadBuffer(payloadBytes),
    trailerCursor: trailerCursor,
  );
}

void _validateSectionOrder(
  int tag,
  Set<int> seenSections, {
  required bool useTrailer,
}) {
  switch (tag) {
    case SectionTag.images:
      if (useTrailer &&
          (seenSections.contains(SectionTag.fonts) ||
              seenSections.contains(SectionTag.audioAssets))) {
        throw const FormatException(
          'SectionTag.images must precede SectionTag.fonts and '
          'SectionTag.audioAssets when trailer is used.',
        );
      }
    case SectionTag.fonts:
      if (useTrailer && seenSections.contains(SectionTag.audioAssets)) {
        throw const FormatException(
          'SectionTag.fonts must precede SectionTag.audioAssets when trailer '
          'is used.',
        );
      }
    case SectionTag.textRuns:
      if (!seenSections.contains(SectionTag.textConfigs)) {
        throw const FormatException(
          'SectionTag.textRuns must follow SectionTag.textConfigs.',
        );
      }
    case SectionTag.compositionFlags:
      if (!seenSections.contains(SectionTag.compositions)) {
        throw const FormatException(
          'SectionTag.compositionFlags must follow SectionTag.compositions.',
        );
      }
    case SectionTag.floatListPool:
      if (seenSections.contains(SectionTag.animations)) {
        throw const FormatException(
          'SectionTag.floatListPool must precede SectionTag.animations.',
        );
      }
  }
}
