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

const OptimizationConfig _dceOnlyConfig = OptimizationConfig(
  goal: OptimizationGoal.size,
  enableConstantFolding: false,
  enableKeyframeReduction: false,
  enableOpacityPeephole: false,
  enableStaticParametricBaking: false,
  enableTransformFlattening: false,
  enableGroupCollapsing: false,
  enablePathSimplification: false,
  enableDeadCodeElimination: true,
  enableResourceDeduplication: false,
  enableStaticSiblingCoalescing: false,
  enableStaticSubtreeAnalysis: false,
  enableTrackSorting: false,
);

IrDocument _baseDoc({
  List<IrNode>? nodes,
  List<IrTextConfig>? textConfigs,
  List<IrFontAsset>? fonts,
  List<IrAudioAsset>? audioAssets,
  List<IrAudioCue>? audioCues,
}) {
  return IrDocument(
    width: 200,
    height: 200,
    fps: 60,
    textConfigs: textConfigs ?? <IrTextConfig>[],
    fonts: fonts ?? <IrFontAsset>[],
    audioAssets: audioAssets ?? <IrAudioAsset>[],
    audioCues: audioCues ?? <IrAudioCue>[],
    compositions: <IrComposition>[
      IrComposition(
        name: 'main',
        width: 200,
        height: 200,
        nodes: nodes ?? <IrNode>[],
      ),
    ],
    animations: <IrAnimation>[
      IrAnimation(
        name: 'main',
        fps: 60,
        inPoint: 0,
        outPoint: 60,
      ),
    ],
  );
}

IrFontAsset _font(String name, int tag) => IrFontAsset(
      name: name,
      bytes: Uint8List.fromList(<int>[0, 1, 0, 0, tag, tag + 1, tag + 2, tag]),
    );

IrAudioAsset _audio(String name, int tag) => IrAudioAsset(
      format: CodecAudioFormat.mp3,
      name: name,
      bytes: Uint8List.fromList(<int>[0x49, 0x44, 0x33, tag]),
      durationMs: 1000,
    );

void main() {
  group('DCE: embedded fonts pruning', () {
    test('prunes unreferenced fonts and keeps config + run referenced fonts',
        () {
      final IrDocument doc = _baseDoc(
        nodes: <IrNode>[
          IrNode(id: 0, kind: NodeKind.text, textConfigId: 0),
        ],
        textConfigs: <IrTextConfig>[
          IrTextConfig(
            text: 'Hello World',
            fontFamily: 'BaseSans',
            runs: <IrTextRun>[
              IrTextRun(text: 'Hello ', fontFamily: null),
              IrTextRun(text: 'World', fontFamily: 'AccentSerif'),
            ],
          ),
        ],
        fonts: <IrFontAsset>[
          _font('UnusedDisplay', 1),
          _font('BaseSans', 2),
          _font('AccentSerif', 3),
          _font('BaseSans', 4), // Second weight sharing a live family name.
          _font('', 5),
        ],
      );

      const IrOptimizer(_dceOnlyConfig).optimize(doc);

      expect(
        doc.fonts.map((IrFontAsset f) => f.name).toList(),
        equals(<String>['BaseSans', 'AccentSerif', 'BaseSans']),
      );
      expect(doc.fonts[0].bytes[4], equals(2));
      expect(doc.fonts[1].bytes[4], equals(3));
      expect(doc.fonts[2].bytes[4], equals(4));
      expect(doc.validateReferences(), isEmpty);
    });

    test('prunes font when its owning invisible or zero-opacity text node dies',
        () {
      final IrDocument doc = _baseDoc(
        nodes: <IrNode>[
          IrNode(id: 0, kind: NodeKind.text, textConfigId: 0, visible: false),
          IrNode(id: 1, kind: NodeKind.text, textConfigId: 1, opacity: 0.0),
          IrNode(id: 2, kind: NodeKind.text, textConfigId: 2),
        ],
        textConfigs: <IrTextConfig>[
          IrTextConfig(text: 'Hidden', fontFamily: 'DeadInvisibleFont'),
          IrTextConfig(
            text: 'Transparent',
            runs: <IrTextRun>[
              IrTextRun(text: 'Transparent', fontFamily: 'DeadZeroOpacityFont'),
            ],
          ),
          IrTextConfig(text: 'Alive', fontFamily: 'LiveFont'),
        ],
        fonts: <IrFontAsset>[
          _font('DeadInvisibleFont', 1),
          _font('DeadZeroOpacityFont', 2),
          _font('LiveFont', 3),
        ],
      );

      const IrOptimizer(_dceOnlyConfig).optimize(doc);

      expect(doc.compositions.single.nodes, hasLength(1));
      expect(doc.textConfigs, hasLength(1));
      expect(
        doc.fonts.map((IrFontAsset f) => f.name).toList(),
        equals(<String>['LiveFont']),
      );
      expect(doc.validateReferences(), isEmpty);
    });
  });

  group('DCE: audio assets pruning & cue remapping', () {
    test('prunes unused audio assets and remaps surviving IrAudioCue.assetId',
        () {
      final IrDocument doc = _baseDoc(
        audioAssets: <IrAudioAsset>[
          _audio('unused_0', 10),
          _audio('used_1', 11),
          _audio('unused_2', 12),
          _audio('used_3', 13),
        ],
        audioCues: <IrAudioCue>[
          IrAudioCue(
            assetId: 3,
            kind: AudioCueKind.oneShot,
            eventName: 'Pop',
          ),
          IrAudioCue(
            assetId: 1,
            kind: AudioCueKind.ranged,
            startFrame: 0,
            endFrame: 30,
          ),
          IrAudioCue(
            assetId: 3,
            kind: AudioCueKind.ranged,
            startFrame: 30,
            endFrame: 60,
          ),
        ],
      );

      const IrOptimizer(_dceOnlyConfig).optimize(doc);

      expect(
        doc.audioAssets.map((IrAudioAsset a) => a.name).toList(),
        equals(<String>['used_1', 'used_3']),
      );
      expect(doc.audioCues, hasLength(3));
      expect(doc.audioCues[0].assetId, equals(1));
      expect(doc.audioCues[1].assetId, equals(0));
      expect(doc.audioCues[2].assetId, equals(1));
      expect(doc.validateReferences(), isEmpty);
    });

    test('prunes all audio assets when no audio cues exist', () {
      final IrDocument doc = _baseDoc(
        audioAssets: <IrAudioAsset>[
          _audio('orphan_0', 1),
          _audio('orphan_1', 2),
        ],
      );

      const IrOptimizer(_dceOnlyConfig).optimize(doc);

      expect(doc.audioAssets, isEmpty);
      expect(doc.audioCues, isEmpty);
      expect(doc.validateReferences(), isEmpty);
    });

    test('handles out-of-range IrAudioCue.assetId defensively without crashing',
        () {
      final IrDocument doc = _baseDoc(
        audioAssets: <IrAudioAsset>[
          _audio('unused_0', 1),
          _audio('live_1', 2),
        ],
        audioCues: <IrAudioCue>[
          IrAudioCue(assetId: -1, kind: AudioCueKind.oneShot, eventName: 'Neg'),
          IrAudioCue(assetId: 1, kind: AudioCueKind.oneShot, eventName: 'Live'),
          IrAudioCue(assetId: 99, kind: AudioCueKind.oneShot, eventName: 'Oob'),
        ],
      );

      const IrOptimizer(_dceOnlyConfig).optimize(doc);

      expect(
        doc.audioAssets.map((IrAudioAsset a) => a.name).toList(),
        equals(<String>['live_1']),
      );
      expect(doc.audioCues, hasLength(1));
      expect(doc.audioCues.single.eventName, equals('Live'));
      expect(doc.audioCues.single.assetId, equals(0));
      expect(doc.validateReferences(), isEmpty);
    });

    test('preserves all audio assets untouched when every asset is referenced',
        () {
      final IrDocument doc = _baseDoc(
        audioAssets: <IrAudioAsset>[
          _audio('a0', 1),
          _audio('a1', 2),
        ],
        audioCues: <IrAudioCue>[
          IrAudioCue(assetId: 0, kind: AudioCueKind.oneShot, eventName: 'E0'),
          IrAudioCue(assetId: 1, kind: AudioCueKind.oneShot, eventName: 'E1'),
        ],
      );

      const IrOptimizer(_dceOnlyConfig).optimize(doc);

      expect(
        doc.audioAssets.map((IrAudioAsset a) => a.name).toList(),
        equals(<String>['a0', 'a1']),
      );
      expect(doc.audioCues[0].assetId, equals(0));
      expect(doc.audioCues[1].assetId, equals(1));
    });
  });

  group('DCE: empty lists and OptimizationConfig.none()', () {
    test('handles empty fonts and audioAssets cleanly', () {
      final IrDocument doc = _baseDoc();

      const IrOptimizer(_dceOnlyConfig).optimize(doc);

      expect(doc.fonts, isEmpty);
      expect(doc.audioAssets, isEmpty);
      expect(doc.audioCues, isEmpty);
      expect(doc.validateReferences(), isEmpty);
    });

    test('OptimizationConfig.none() preserves unreferenced fonts and audio',
        () {
      final IrDocument doc = _baseDoc(
        fonts: <IrFontAsset>[_font('UnreferencedFont', 1)],
        audioAssets: <IrAudioAsset>[_audio('UnreferencedAudio', 2)],
      );

      IrOptimizer(OptimizationConfig.none()).optimize(doc);

      expect(doc.fonts, hasLength(1));
      expect(doc.fonts.single.name, equals('UnreferencedFont'));
      expect(doc.audioAssets, hasLength(1));
      expect(doc.audioAssets.single.name, equals('UnreferencedAudio'));
    });
  });

  group('DCE: real .riv fixtures preserve live audio and fonts', () {
    const VectorAnimationCompiler compiler = VectorAnimationCompiler();
    const VectorAnimationsCodec codec = VectorAnimationsCodec();

    test('rive_mp_vintage_bike.riv preserves live audio assets and cues', () {
      final File rivFile = File(
        _repoPath(
          'vector_animations/examples/gallery/assets/rive_mp_vintage_bike.riv',
        ),
      );
      if (!rivFile.existsSync()) return;

      final CompilationResult res = compiler.compileRive(
        rivFile.readAsBytesSync(),
        goal: OptimizationGoal.size,
      );
      final VectorAnimationData data = codec.decode(res.bytes);

      expect(data.audioAssets, hasLength(3));
      expect(data.audioCues.length, greaterThanOrEqualTo(3));
      for (final AudioCueData cue in data.audioCues) {
        expect(cue.assetId, inInclusiveRange(0, data.audioAssets.length - 1));
      }
    });

    test('rive_joystick_rewards.riv keeps live fonts and prunes unused Oxanium',
        () {
      final File rivFile = File(
        _repoPath(
          'vector_animations/examples/gallery/assets/rive_joystick_rewards.riv',
        ),
      );
      if (!rivFile.existsSync()) return;
      final Uint8List raw = rivFile.readAsBytesSync();

      final VectorAnimationData unopt = codec.decode(
        compiler.compileRive(raw, goal: OptimizationGoal.none).bytes,
      );
      final Set<String> unoptFonts = <String>{
        for (final FontAssetData fa in unopt.fonts)
          dataString(unopt, fa.nameId),
      };
      expect(
        unoptFonts,
        containsAll(<String>['Mochiy Pop One', 'Oxanium', 'Do Hyeon']),
      );

      final VectorAnimationData opt = codec.decode(
        compiler.compileRive(raw, goal: OptimizationGoal.size).bytes,
      );
      final Set<String> optFonts = <String>{
        for (final FontAssetData fa in opt.fonts) dataString(opt, fa.nameId),
      };
      expect(optFonts, containsAll(<String>['Mochiy Pop One', 'Do Hyeon']));
      expect(optFonts, isNot(contains('Oxanium')));
    });
  });
}

String dataString(VectorAnimationData data, int id) => data.stringAt(id) ?? '';
