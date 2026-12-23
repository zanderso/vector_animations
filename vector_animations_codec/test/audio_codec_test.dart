// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

VectorAnimationData _baseAnimation({
  int flags = CodecFlags.compressed,
  List<String> strings = const <String>[],
  List<ImageAssetData> images = const <ImageAssetData>[],
  List<FontAssetData> fonts = const <FontAssetData>[],
  List<AudioAssetData> audioAssets = const <AudioAssetData>[],
  List<AudioCueData> audioCues = const <AudioCueData>[],
}) =>
    VectorAnimationData(
      width: 100.0,
      height: 100.0,
      fps: 30.0,
      inPoint: 0.0,
      outPoint: 60.0,
      flags: flags,
      strings: strings,
      images: images,
      geometries: const <GeometryData>[],
      shaders: const <ShaderData>[],
      paints: const <PaintData>[],
      textConfigs: const <TextConfigData>[],
      effects: const <EffectData>[],
      compositions: const <CompositionData>[],
      animations: const <AnimationClipData>[],
      stateMachines: const <StateMachineData>[],
      fonts: fonts,
      audioAssets: audioAssets,
      audioCues: audioCues,
    );

void main() {
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('AudioAssetData & AudioCueData codec', () {
    test('silent animation omits rawAudioTrailer and emits zero audio bytes',
        () {
      final VectorAnimationData silent = _baseAnimation();
      final Uint8List encoded = codec.encode(silent);
      final VectorAnimationData decoded = codec.decode(encoded);
      expect(decoded.flags & CodecFlags.rawAudioTrailer, 0);
      expect(decoded.audioAssets, isEmpty);
      expect(decoded.audioCues, isEmpty);
    });

    test('round-trips raw trailer pre-compressed, compressed WAV, and external',
        () {
      final Uint8List fakeMp3 = Uint8List.fromList(
        List<int>.generate(512, (int i) => (i * 37 + 13) & 0xFF),
      );
      final Uint8List fakeWav = Uint8List.fromList(
        List<int>.generate(1024, (int i) => i % 16),
      );
      final Uint8List fakeImage = Uint8List.fromList(
        List<int>.generate(300, (int i) => (i * 17) & 0xFF),
      );
      final Uint8List fakeFont = Uint8List.fromList(
        List<int>.generate(320, (int i) => (i * 5) & 0xFF),
      );

      final VectorAnimationData original = _baseAnimation(
        strings: const <String>[
          'bgm',
          'click_wav',
          'ext_sfx',
          'on_click',
          'img0',
          'font0',
        ],
        images: <ImageAssetData>[
          ImageAssetData(
            format: CodecImageFormat.png,
            width: 10,
            height: 10,
            bytes: fakeImage,
            nameId: 4,
          ),
        ],
        fonts: <FontAssetData>[
          FontAssetData(nameId: 5, bytes: fakeFont),
        ],
        audioAssets: <AudioAssetData>[
          AudioAssetData(
            format: CodecAudioFormat.mp3,
            bytes: fakeMp3,
            nameId: 0,
            durationMs: 1960,
          ),
          AudioAssetData(
            format: CodecAudioFormat.wav,
            bytes: fakeWav,
            nameId: 1,
            durationMs: 250,
          ),
          const AudioAssetData.external(
            format: CodecAudioFormat.ogg,
            nameId: 2,
            durationMs: 500,
          ),
        ],
        audioCues: const <AudioCueData>[
          AudioCueData(
            assetId: 0,
            kind: AudioCueKind.ranged,
            compositionIndex: 0,
            animationIndex: 0,
            startFrame: 12.0,
            endFrame: 58.0,
            clipOffsetMs: 400,
            volume: 0.75,
            loop: true,
          ),
          AudioCueData(
            assetId: 1,
            kind: AudioCueKind.oneShot,
            compositionIndex: 0,
            eventNameId: 3,
            startFrame: 0.0,
            volume: 1.0,
          ),
          AudioCueData(
            assetId: 2,
            kind: AudioCueKind.oneShot,
            compositionIndex: 0,
            animationIndex: 0,
            startFrame: 24.0,
            volume: 0.5,
          ),
          AudioCueData(
            assetId: 1,
            kind: AudioCueKind.stop,
            compositionIndex: 0,
            eventNameId: 3,
          ),
        ],
      );

      final Uint8List encoded = codec.encode(original);
      final VectorAnimationData decoded = codec.decode(encoded);

      expect(decoded.flags & CodecFlags.rawImageTrailer, isNonZero);
      expect(decoded.flags & CodecFlags.compressedFontTrailer, isNonZero);
      expect(decoded.flags & CodecFlags.rawAudioTrailer, isNonZero);

      expect(decoded.images.single.bytes, fakeImage);
      expect(decoded.fonts.single.bytes, fakeFont);

      expect(decoded.audioAssets, hasLength(3));
      // MP3 stored raw in trailer (not zlib-compressed).
      final AudioAssetData mp3 = decoded.audioAssets[0];
      expect(mp3.format, CodecAudioFormat.mp3);
      expect(mp3.nameId, 0);
      expect(mp3.durationMs, 1960);
      expect(mp3.isExternal, isFalse);
      expect(mp3.isCompressed, isFalse);
      expect(mp3.bytes, fakeMp3);

      // WAV stored individually zlib-compressed and lazily inflated.
      final AudioAssetData wav = decoded.audioAssets[1];
      expect(wav.format, CodecAudioFormat.wav);
      expect(wav.nameId, 1);
      expect(wav.durationMs, 250);
      expect(wav.isExternal, isFalse);
      expect(wav.isCompressed, isTrue);
      expect(wav.encodedByteLength, lessThan(fakeWav.length));
      expect(wav.bytes, fakeWav);

      // External audio asset preserves metadata with bytes == null.
      final AudioAssetData ext = decoded.audioAssets[2];
      expect(ext.format, CodecAudioFormat.ogg);
      expect(ext.nameId, 2);
      expect(ext.durationMs, 500);
      expect(ext.isExternal, isTrue);
      expect(ext.bytes, isNull);

      expect(decoded.audioCues, hasLength(4));
      expect(decoded.audioCues[0].kind, AudioCueKind.ranged);
      expect(decoded.audioCues[0].assetId, 0);
      expect(decoded.audioCues[0].animationIndex, 0);
      expect(decoded.audioCues[0].eventNameId, kNoResourceId);
      expect(decoded.audioCues[0].startFrame, 12.0);
      expect(decoded.audioCues[0].endFrame, 58.0);
      expect(decoded.audioCues[0].clipOffsetMs, 400);
      expect(decoded.audioCues[0].volume, closeTo(0.75, 1e-5));
      expect(decoded.audioCues[0].loop, isTrue);

      expect(decoded.audioCues[1].kind, AudioCueKind.oneShot);
      expect(decoded.audioCues[1].assetId, 1);
      expect(decoded.audioCues[1].animationIndex, kNoResourceId);
      expect(decoded.audioCues[1].eventNameId, 3);
      expect(decoded.audioCues[1].volume, 1.0);
      expect(decoded.audioCues[1].loop, isFalse);

      expect(decoded.audioCues[2].kind, AudioCueKind.oneShot);
      expect(decoded.audioCues[2].assetId, 2);
      expect(decoded.audioCues[2].animationIndex, 0);
      expect(decoded.audioCues[2].eventNameId, kNoResourceId);
      expect(decoded.audioCues[2].startFrame, 24.0);
      expect(decoded.audioCues[2].volume, closeTo(0.5, 1e-5));

      expect(decoded.audioCues[3].kind, AudioCueKind.stop);
      expect(decoded.audioCues[3].assetId, 1);
      expect(decoded.audioCues[3].eventNameId, 3);
    });

    test('round-trips inline audio when CodecFlags.compressed is not set', () {
      final Uint8List fakeFlac =
          Uint8List.fromList(<int>[0x66, 0x4C, 0x61, 0x43, 1, 2, 3, 4]);
      final VectorAnimationData original = _baseAnimation(
        flags: CodecFlags.none,
        strings: const <String>['sfx'],
        audioAssets: <AudioAssetData>[
          AudioAssetData(
            format: CodecAudioFormat.flac,
            bytes: fakeFlac,
            nameId: 0,
          ),
        ],
      );
      final Uint8List encoded = codec.encode(original);
      final VectorAnimationData decoded = codec.decode(encoded);
      expect(decoded.flags & CodecFlags.rawAudioTrailer, 0);
      expect(decoded.audioAssets.single.bytes, fakeFlac);
    });

    test('external-only audio assets do not set rawAudioTrailer', () {
      final VectorAnimationData original = _baseAnimation(
        strings: const <String>['remote_track'],
        audioAssets: const <AudioAssetData>[
          AudioAssetData.external(format: CodecAudioFormat.m4a, nameId: 0),
        ],
      );
      final Uint8List encoded = codec.encode(original);
      final VectorAnimationData decoded = codec.decode(encoded);
      expect(decoded.flags & CodecFlags.rawAudioTrailer, 0);
      expect(decoded.audioAssets.single.isExternal, isTrue);
      expect(decoded.audioAssets.single.format.extension, 'm4a');
      expect(decoded.audioAssets.single.format.mimeType, 'audio/mp4');
    });

    test('detects truncated rawAudioTrailer stream', () {
      final VectorAnimationData original = _baseAnimation(
        audioAssets: <AudioAssetData>[
          AudioAssetData(
            format: CodecAudioFormat.mp3,
            bytes: Uint8List(256),
          ),
        ],
      );
      final Uint8List encoded = codec.encode(original);
      final Uint8List truncated =
          Uint8List.sublistView(encoded, 0, encoded.length - 10);
      expect(() => codec.decode(truncated), throwsFormatException);
    });
  });
}
