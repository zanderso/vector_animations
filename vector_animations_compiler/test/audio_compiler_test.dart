// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

String _repoPath(String relative) {
  final String candidate = '../$relative';
  if (File(candidate).existsSync()) return candidate;
  return relative;
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('Audio compilation across formats', () {
    test('SVGA audio assets and ranged cues round-trip through VANIM', () {
      final File bilingFile = File(
        _repoPath(
            'vector_animations/examples/gallery/assets/svga_audio_biling.svga'),
      );
      if (!bilingFile.existsSync()) return;

      final Uint8List raw = bilingFile.readAsBytesSync();
      final CompilationResult res = compiler.compileSvga(raw);
      final VectorAnimationData data = codec.decode(res.bytes);

      expect(data.flags & CodecFlags.rawAudioTrailer, isNonZero);
      expect(data.audioAssets, hasLength(1));
      expect(data.audioAssets.first.format, CodecAudioFormat.mp3);
      expect(data.stringAt(data.audioAssets.first.nameId), 'flowering');
      expect(data.audioAssets.first.durationMs, 1960);
      expect(data.audioAssets.first.bytes?.length, 19652);

      expect(data.audioCues, hasLength(1));
      expect(data.audioCues.first.kind, AudioCueKind.ranged);
      expect(data.audioCues.first.assetId, 0);
      expect(data.audioCues.first.startFrame, 0.0);
      expect(data.audioCues.first.endFrame, 59.0);
      expect(data.audioCues.first.clipOffsetMs, 0);

      // includeAudio: false strips all audio cleanly.
      final CompilationResult stripped =
          compiler.compileSvga(raw, includeAudio: false);
      final VectorAnimationData strippedData = codec.decode(stripped.bytes);
      expect(strippedData.audioAssets, isEmpty);
      expect(strippedData.audioCues, isEmpty);
      expect(strippedData.flags & CodecFlags.rawAudioTrailer, 0);
    });

    test('SVGA deduplicates shared audio blob across multiple ranged cues', () {
      final File heartbeatFile = File(
        _repoPath(
            'vector_animations/examples/gallery/assets/svga_heartbeat.svga'),
      );
      if (!heartbeatFile.existsSync()) return;

      final CompilationResult res =
          compiler.compileSvga(heartbeatFile.readAsBytesSync());
      final VectorAnimationData data = codec.decode(res.bytes);

      expect(data.audioAssets, hasLength(1));
      expect(data.audioAssets.first.format, CodecAudioFormat.mp3);
      expect(data.audioAssets.first.bytes?.length, 314196);
      expect(data.audioCues, hasLength(2));
      expect(data.audioCues[0].assetId, 0);
      expect(data.audioCues[1].assetId, 0);
      expect(data.audioCues[0].startFrame, 104.0);
      expect(data.audioCues[0].endFrame, 207.0);
      expect(data.audioCues[0].clipOffsetMs, 2156);
      expect(data.audioCues[1].startFrame, 0.0);
      expect(data.audioCues[1].endFrame, 223.0);
      expect(data.audioCues[1].clipOffsetMs, 0);
    });

    test('Rive embedded FLAC audio assets and event-bound cues compile', () {
      final File bikeFile = File(
        _repoPath(
            'vector_animations/examples/gallery/assets/rive_mp_vintage_bike.riv'),
      );
      if (!bikeFile.existsSync()) return;

      final CompilationResult res =
          compiler.compileRive(bikeFile.readAsBytesSync());
      final VectorAnimationData data = codec.decode(res.bytes);

      expect(data.audioAssets, hasLength(3));
      for (final AudioAssetData asset in data.audioAssets) {
        expect(asset.format, CodecAudioFormat.flac);
        expect(asset.isExternal, isFalse);
        expect(asset.bytes, isNotNull);
        expect(asset.bytes!.isNotEmpty, isTrue);
      }
      expect(data.audioCues.length, greaterThanOrEqualTo(3));
      final Set<String?> cueEventNames = <String?>{
        for (final AudioCueData c in data.audioCues)
          data.stringAt(c.eventNameId),
      };
      expect(cueEventNames, containsAll(<String>['Switchok', 'Click', 'Over']));
      // Light switch drag listener (ListenerType.drag = 12) must compile so
      // pulling the switch triggers Switch_drag and fires Switchok.
      final bool hasDragVmAction = data.vmListenerActions.any(
        (VmListenerActionData a) =>
            a.stateMachineIndex == 6 &&
            a.pointerEvent == PointerListenerEvent.drag &&
            a.op == VmActionOp.setBool &&
            a.intValue == 1,
      );
      expect(hasDragVmAction, isTrue);
      final bool hasDragAlignListener = data.stateMachines[6].listeners.any(
        (StateMachineListenerData l) =>
            l.event == PointerListenerEvent.drag &&
            l.alignTargetNodeIndex != kNoResourceId,
      );
      expect(hasDragAlignListener, isTrue);
    });

    test(
        'Rive scripted audio toggle (Jazz Manouche) lowers play/stop cues and SM layer',
        () {
      final File jazzFile = File(
        _repoPath(
          'vector_animations/examples/gallery/assets/rive_mp_jazz_manouche_character.riv',
        ),
      );
      if (!jazzFile.existsSync()) return;

      final CompilationResult res =
          compiler.compileRive(jazzFile.readAsBytesSync());
      final VectorAnimationData data = codec.decode(res.bytes);

      expect(data.audioAssets, hasLength(1));
      expect(data.audioAssets.single.format, CodecAudioFormat.mp3);
      final List<AudioCueData> playCues = data.audioCues
          .where((AudioCueData c) => c.kind == AudioCueKind.oneShot)
          .toList();
      final List<AudioCueData> stopCues = data.audioCues
          .where((AudioCueData c) => c.kind == AudioCueKind.stop)
          .toList();
      expect(playCues, hasLength(1));
      expect(
        data.stringAt(playCues.single.eventNameId),
        'The BaldyBrothers - Gypsy Serenade',
      );
      expect(stopCues, hasLength(1));
      expect(stopCues.single.assetId, 0);

      final StateMachineData sm = data.stateMachines.first;
      final bool hasPlayStartEvent = sm.layers.any(
        (StateMachineLayerData l) => l.transitions.any(
          (StateTransitionData t) => t.startEventNameIds.any(
            (int id) =>
                data.stringAt(id) == 'The BaldyBrothers - Gypsy Serenade',
          ),
        ),
      );
      final bool hasStopStartEvent = sm.layers.any(
        (StateMachineLayerData l) => l.transitions.any(
          (StateTransitionData t) => t.startEventNameIds.any(
            (int id) => id == stopCues.single.eventNameId,
          ),
        ),
      );
      expect(hasPlayStartEvent, isTrue);
      expect(hasStopStartEvent, isTrue);
    });

    test('Rive mixed embedded WAV + external audio assets and volume compile',
        () {
      final File pingPongFile = File(
        _repoPath('test_corpus/rive/rf_ping_pong_audio_demo.riv'),
      );
      if (!pingPongFile.existsSync()) return;

      final CompilationResult res =
          compiler.compileRive(pingPongFile.readAsBytesSync());
      final VectorAnimationData data = codec.decode(res.bytes);

      expect(data.audioAssets, hasLength(3));
      final AudioAssetData embeddedWav =
          data.audioAssets.firstWhere((AudioAssetData a) => !a.isExternal);
      expect(embeddedWav.format, CodecAudioFormat.wav);
      expect(embeddedWav.isCompressed, isTrue);
      expect(embeddedWav.bytes, isNotNull);
      expect(embeddedWav.bytes!.sublist(0, 4), <int>[0x52, 0x49, 0x46, 0x46]);

      final List<AudioAssetData> externals =
          data.audioAssets.where((AudioAssetData a) => a.isExternal).toList();
      expect(externals, hasLength(2));
      expect(data.audioCues, isNotEmpty);
      expect(
        data.audioCues.any((AudioCueData c) => (c.volume - 0.75).abs() < 1e-3),
        isTrue,
      );
    });

    test('dotLottie v2 u/* multi-format audio assets and ty:6 layers compile',
        () {
      final File dotLottieFile = File(
        _repoPath(
            'test_corpus/dotlottie/dotlottiers_dotlottie_v2_audio_formats.lottie'),
      );
      if (!dotLottieFile.existsSync()) return;

      final CompilationResult res =
          compiler.compileDotLottie(dotLottieFile.readAsBytesSync());
      final VectorAnimationData data = codec.decode(res.bytes);

      expect(data.audioAssets, hasLength(5));
      final Set<CodecAudioFormat> formats = <CodecAudioFormat>{
        for (final AudioAssetData a in data.audioAssets) a.format,
      };
      expect(
        formats,
        containsAll(<CodecAudioFormat>[
          CodecAudioFormat.mp3,
          CodecAudioFormat.wav,
          CodecAudioFormat.flac,
          CodecAudioFormat.ogg,
          CodecAudioFormat.m4a,
        ]),
      );
      expect(data.audioCues, hasLength(5));
      for (final AudioCueData cue in data.audioCues) {
        expect(cue.kind, AudioCueKind.ranged);
        expect(cue.endFrame, greaterThan(cue.startFrame));
      }
    });

    test(
        'Lottie JSON inline data:audio base64 and precomp audio layers compile',
        () {
      final File lottieFile = File(
        _repoPath(
            'test_corpus/lottie/dotlottiers_lottie_happy_birthday_audio.json'),
      );
      if (!lottieFile.existsSync()) return;

      final CompilationResult res =
          compiler.compileLottieJson(lottieFile.readAsStringSync());
      final VectorAnimationData data = codec.decode(res.bytes);

      expect(data.audioAssets, hasLength(3));
      for (final AudioAssetData a in data.audioAssets) {
        expect(a.format, CodecAudioFormat.mp3);
        expect(a.bytes, isNotNull);
        expect(a.bytes!.isNotEmpty, isTrue);
      }
      expect(data.audioCues.length, greaterThanOrEqualTo(1));
      // Audio assets must not be misregistered as raster images.
      expect(data.images, isEmpty);
    });

    test('Flutter GPU and GLSL backends omit audio assets from IR', () {
      final File bilingFile = File(
        _repoPath(
            'vector_animations/examples/gallery/assets/svga_audio_biling.svga'),
      );
      if (!bilingFile.existsSync()) return;

      final Uint8List raw = bilingFile.readAsBytesSync();
      final FlutterGpuCompilationResult gpuRes =
          compiler.compileBytesToFlutterGpu(raw);
      expect(gpuRes.ir.audioAssets, isEmpty);
      expect(gpuRes.ir.audioCues, isEmpty);

      final GlslCompilationResult glslRes = compiler.compileBytesToGlsl(raw);
      expect(glslRes.ir.audioAssets, isEmpty);
      expect(glslRes.ir.audioCues, isEmpty);
    });
  });
}
