// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

OptimizationConfig _dedupeOnlyConfig({bool enabled = true}) =>
    OptimizationConfig(
      goal: OptimizationGoal.balanced,
      enableDeadCodeElimination: false,
      enableConstantFolding: false,
      enableTransformFlattening: false,
      enableGroupCollapsing: false,
      enableOpacityPeephole: false,
      enableKeyframeReduction: false,
      enablePathSimplification: false,
      enableResourceDeduplication: enabled,
      enableStaticSubtreeAnalysis: false,
      enableStaticParametricBaking: false,
      enableStaticSiblingCoalescing: false,
      enableTrackSorting: false,
    );

IrGeometry _rectGeom() => IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[0, 0, 40, 40, 0, 0],
    );

IrShader _linearGrad({
  double startX = 0.0,
  double startY = 0.0,
  double endX = 100.0,
  double endY = 0.0,
  CodecTileMode tileMode = CodecTileMode.clamp,
  List<int>? colors,
  List<double>? stops,
  List<double>? transform,
  double? focalX,
  double? focalY,
  String? customShaderName,
  List<double>? customUniforms,
}) =>
    IrShader(
      kind: ShaderKind.linearGradient,
      tileMode: tileMode,
      startX: startX,
      startY: startY,
      endX: endX,
      endY: endY,
      focalX: focalX,
      focalY: focalY,
      colors: colors ?? <int>[0xFFFF0000, 0xFF0000FF],
      stops: stops ?? <double>[0.0, 1.0],
      transform: transform,
      customShaderName: customShaderName,
      customUniforms: customUniforms,
    );

IrDocument _makeDoc({
  List<IrNode>? nodes,
  List<IrGeometry>? geometries,
  List<IrPaint>? paints,
  List<IrShader>? shaders,
  List<IrEffect>? effects,
  List<IrImageAsset>? images,
  List<IrFontAsset>? fonts,
  List<IrTextConfig>? textConfigs,
  List<IrAudioAsset>? audioAssets,
  List<IrAudioCue>? audioCues,
  List<IrTrack>? tracks,
  List<IrDataBind>? dataBindings,
}) =>
    IrDocument(
      width: 200,
      height: 200,
      fps: 60,
      geometries: geometries,
      paints: paints,
      shaders: shaders,
      effects: effects,
      images: images,
      fonts: fonts,
      textConfigs: textConfigs,
      audioAssets: audioAssets,
      audioCues: audioCues,
      dataBindings: dataBindings,
      compositions: <IrComposition>[
        IrComposition(
          name: 'main',
          width: 200,
          height: 200,
          nodes: nodes,
        ),
      ],
      animations: <IrAnimation>[
        IrAnimation(
          name: 'main',
          fps: 60,
          inPoint: 0,
          outPoint: 60,
          tracks: tracks,
        ),
      ],
    );

void main() {
  group('Resource deduplication: shaders', () {
    test(
        'deduplicates static shaders, unlocks paint deduplication, and '
        'protects track-animated & data-bound shaders', () {
      final IrDocument doc = _makeDoc(
        geometries: <IrGeometry>[_rectGeom()],
        shaders: <IrShader>[
          _linearGrad(), // 0: static canonical
          _linearGrad(), // 1: duplicate of 0 -> folds to 0
          _linearGrad(), // 2: protected by TrackTargetKind.shader -> shifts to 1
          _linearGrad(), // 3: protected by DataBindTargetKind.shaderGradStartY -> shifts to 2
          _linearGrad(
              tileMode: CodecTileMode.mirror), // 4: distinct -> shifts to 3
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 1),
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 2),
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 3),
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 4),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[1],
          ),
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[2],
          ),
          IrNode(
            id: 3,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[3],
          ),
          IrNode(
            id: 4,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[4],
          ),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.shader,
            targetId: 2,
            property: AnimatedProperty.gradientStart,
            valueType: KeyframeValueType.vec2,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.vec2,
                vec2X: 0,
                vec2Y: 0,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.vec2,
                vec2X: 50,
                vec2Y: 50,
              ),
            ],
          ),
        ],
        dataBindings: <IrDataBind>[
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.shaderGradStartY,
            targetId: 3,
            sourcePath: <int>[0, 0],
          ),
        ],
      );

      IrOptimizer(_dedupeOnlyConfig()).optimize(doc);

      // Shader 1 folded into 0; shaders 2, 3, 4 shifted down by 1.
      expect(doc.shaders.length, equals(4));
      expect(doc.shaders[3].tileMode, equals(CodecTileMode.mirror));
      // Paint 0 & Paint 1 now both reference shader 0 -> collapsed into 1 paint!
      expect(doc.paints.length, equals(4));
      expect(doc.compositions.first.nodes[0].paintIds, equals(<int>[0]));
      expect(doc.compositions.first.nodes[1].paintIds, equals(<int>[0]));
      expect(doc.paints[0].shaderId, equals(0));
      expect(doc.paints[1].shaderId, equals(1));
      expect(doc.paints[2].shaderId, equals(2));
      expect(doc.paints[3].shaderId, equals(3));
      // Animated shader track and data binding remapped to shifted IDs.
      expect(doc.animations.first.tracks.single.targetId, equals(1));
      expect(doc.dataBindings.single.targetId, equals(2));
      expect(doc.validateReferences(), isEmpty);
    });

    test('distinguishes shaders differing in optional fields', () {
      final IrDocument doc = _makeDoc(
        shaders: <IrShader>[
          _linearGrad(focalX: null),
          _linearGrad(focalX: 0.0),
          _linearGrad(transform: <double>[1, 0, 0, 1, 0, 0]),
          _linearGrad(transform: <double>[1, 0, 0, 1, 5, 0]),
          _linearGrad(customShaderName: 'fx_a', customUniforms: <double>[1.0]),
          _linearGrad(customShaderName: 'fx_b', customUniforms: <double>[1.0]),
          _linearGrad(customShaderName: 'fx_a', customUniforms: <double>[2.0]),
          // Exact duplicate of index 4 (customShaderName + uniforms)
          _linearGrad(customShaderName: 'fx_a', customUniforms: <double>[1.0]),
        ],
      );

      IrOptimizer(_dedupeOnlyConfig()).optimize(doc);

      expect(doc.shaders.length, equals(7));
    });
  });

  group('Resource deduplication: effects', () {
    test(
        'deduplicates static effects, remaps node.effectIds, and protects '
        'track-animated & data-bound effects', () {
      final IrDocument doc = _makeDoc(
        geometries: <IrGeometry>[_rectGeom()],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF112233),
        ],
        effects: <IrEffect>[
          IrEffect(
            kind: EffectKind.gaussianBlur,
            params: <double>[4.0, 4.0],
          ), // 0: static canonical
          IrEffect(
            kind: EffectKind.gaussianBlur,
            params: <double>[4.0, 4.0],
          ), // 1: duplicate of 0 -> folds to 0
          IrEffect(
            kind: EffectKind.gaussianBlur,
            params: <double>[4.0, 4.0],
          ), // 2: protected by TrackTargetKind.effect -> shifts to 1
          IrEffect(
            kind: EffectKind.trimPath,
            params: <double>[0.0, 1.0, 0.0],
          ), // 3: protected by DataBindTargetKind.trimStart -> shifts to 2
          IrEffect(
            kind: EffectKind.dropShadow,
            params: <double>[2.0, 4.0, 3.0],
            intParams: <int>[0x80000000],
          ), // 4: distinct -> shifts to 3
          IrEffect(
            kind: EffectKind.dropShadow,
            params: <double>[2.0, 4.0, 3.0],
            intParams: <int>[0x80FF0000],
          ), // 5: distinct intParams -> shifts to 4
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0, 4],
          ),
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[1, 5],
          ),
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[2, 3],
          ),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.effect,
            targetId: 2,
            property: AnimatedProperty.blurSigmaX,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 4.0,
              ),
              IrKeyframe(
                frame: 60,
                valueType: KeyframeValueType.scalar,
                scalarValue: 12.0,
              ),
            ],
          ),
        ],
        dataBindings: <IrDataBind>[
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.trimStart,
            targetId: 3,
            sourcePath: <int>[0, 0],
          ),
        ],
      );

      IrOptimizer(_dedupeOnlyConfig()).optimize(doc);

      expect(doc.effects.length, equals(5));
      expect(doc.compositions.first.nodes[0].effectIds, equals(<int>[0, 3]));
      expect(doc.compositions.first.nodes[1].effectIds, equals(<int>[0, 4]));
      expect(doc.compositions.first.nodes[2].effectIds, equals(<int>[1, 2]));
      expect(doc.animations.first.tracks.single.targetId, equals(1));
      expect(doc.dataBindings.single.targetId, equals(2));
      expect(doc.validateReferences(), isEmpty);
    });
  });

  group('Resource deduplication: images', () {
    test(
        'deduplicates byte-identical images with same/null name and preserves '
        'distinct named setImage keys', () {
      final Uint8List bytesA = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6]);
      final Uint8List bytesACopy = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6]);
      final Uint8List bytesB = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 7]);

      final IrDocument doc = _makeDoc(
        images: <IrImageAsset>[
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: bytesA,
          ), // 0: anonymous canonical -> 0
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: bytesACopy,
            name: '',
          ), // 1: empty name matches null -> folds to 0
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: bytesACopy,
            name: 'avatar',
          ), // 2: named canonical -> 1
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: bytesA,
            name: 'avatar',
          ), // 3: same name & bytes -> folds to 1
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: bytesA,
            name: 'badge',
          ), // 4: distinct setImage key -> 2
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 32,
            height: 32,
            bytes: bytesB,
          ), // 5: distinct bytes -> 3
          IrImageAsset(
            format: CodecImageFormat.webp,
            width: 32,
            height: 32,
            bytes: bytesA,
          ), // 6: distinct format -> 4
        ],
        nodes: <IrNode>[
          for (int i = 0; i < 7; i++)
            IrNode(id: i, kind: NodeKind.image, imageId: i),
        ],
      );

      IrOptimizer(_dedupeOnlyConfig()).optimize(doc);

      expect(doc.images.length, equals(5));
      expect(
        doc.compositions.first.nodes.map((IrNode n) => n.imageId).toList(),
        equals(<int>[0, 0, 1, 1, 2, 3, 4]),
      );
      expect(doc.images[1].name, equals('avatar'));
      expect(doc.images[2].name, equals('badge'));
      expect(doc.validateReferences(), isEmpty);
    });
  });

  group('Resource deduplication: fonts', () {
    test('deduplicates byte-identical fonts and remaps textConfig/run families',
        () {
      final Uint8List fontA =
          Uint8List.fromList(<int>[0x00, 0x01, 0x00, 0x00, 10, 20]);
      final Uint8List fontACopy =
          Uint8List.fromList(<int>[0x00, 0x01, 0x00, 0x00, 10, 20]);
      final Uint8List fontB =
          Uint8List.fromList(<int>[0x4F, 0x54, 0x54, 0x4F, 30, 40]);

      final IrDocument doc = _makeDoc(
        fonts: <IrFontAsset>[
          IrFontAsset(name: 'Inter', bytes: fontA),
          IrFontAsset(name: 'InterAlias', bytes: fontACopy),
          IrFontAsset(name: 'Inter', bytes: fontACopy),
          IrFontAsset(name: 'Mono', bytes: fontB),
        ],
        textConfigs: <IrTextConfig>[
          IrTextConfig(
            text: 'Hello',
            fontFamily: 'InterAlias',
            runs: <IrTextRun>[
              IrTextRun(text: 'He', fontFamily: 'InterAlias'),
              IrTextRun(text: 'llo', fontFamily: 'Mono'),
            ],
          ),
        ],
        nodes: <IrNode>[
          IrNode(id: 0, kind: NodeKind.text, textConfigId: 0),
        ],
      );

      IrOptimizer(_dedupeOnlyConfig()).optimize(doc);

      expect(doc.fonts.length, equals(2));
      expect(doc.fonts.map((IrFontAsset f) => f.name),
          equals(<String>['Inter', 'Mono']));
      expect(doc.textConfigs.single.fontFamily, equals('Inter'));
      expect(doc.textConfigs.single.runs[0].fontFamily, equals('Inter'));
      expect(doc.textConfigs.single.runs[1].fontFamily, equals('Mono'));
      expect(doc.validateReferences(), isEmpty);
    });

    test(
        'preserves multi-face family name when bytes collide with another family',
        () {
      final Uint8List faceRegular = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final Uint8List faceBold = Uint8List.fromList(<int>[5, 6, 7, 8]);

      final IrDocument doc = _makeDoc(
        fonts: <IrFontAsset>[
          IrFontAsset(name: 'Inter', bytes: faceRegular),
          IrFontAsset(
              name: 'Roboto', bytes: Uint8List.fromList(<int>[1, 2, 3, 4])),
          IrFontAsset(name: 'Roboto', bytes: faceBold),
          // Exact duplicate of ('Roboto', faceRegular) still deduplicates.
          IrFontAsset(
              name: 'Roboto', bytes: Uint8List.fromList(<int>[1, 2, 3, 4])),
        ],
        textConfigs: <IrTextConfig>[
          IrTextConfig(text: 'Bold', fontFamily: 'Roboto'),
        ],
      );

      IrOptimizer(_dedupeOnlyConfig()).optimize(doc);

      expect(doc.fonts.length, equals(3));
      expect(
        doc.fonts.map((IrFontAsset f) => f.name),
        equals(<String>['Inter', 'Roboto', 'Roboto']),
      );
      expect(doc.textConfigs.single.fontFamily, equals('Roboto'));
    });
  });

  group('Resource deduplication: audioAssets', () {
    test(
        'deduplicates byte-identical embedded and external audioAssets and remaps audioCues',
        () {
      final Uint8List wavA =
          Uint8List.fromList(<int>[0x52, 0x49, 0x46, 0x46, 1, 2]);
      final Uint8List wavACopy =
          Uint8List.fromList(<int>[0x52, 0x49, 0x46, 0x46, 1, 2]);
      final Uint8List wavB =
          Uint8List.fromList(<int>[0x52, 0x49, 0x46, 0x46, 9, 9]);

      final IrDocument doc = _makeDoc(
        audioAssets: <IrAudioAsset>[
          IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: wavA,
              durationMs: 250), // 0 -> 0
          IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: wavACopy,
              name: '',
              durationMs: 250), // 1 -> 0
          IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: wavA,
              name: 'pop',
              durationMs: 250), // 2 -> 1
          IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: wavACopy,
              name: 'pop',
              durationMs: 250), // 3 -> 1
          IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: wavA,
              name: 'click',
              durationMs: 250), // 4 -> 2
          IrAudioAsset(
              format: CodecAudioFormat.mp3,
              name: 'bgm.mp3'), // 5 (external) -> 3
          IrAudioAsset(
              format: CodecAudioFormat.mp3,
              name: 'bgm.mp3'), // 6 (external dup) -> 3
          IrAudioAsset(
              format: CodecAudioFormat.mp3,
              name: 'sfx.mp3'), // 7 (external distinct) -> 4
          IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: wavB,
              durationMs: 250), // 8 (distinct bytes) -> 5
        ],
        audioCues: <IrAudioCue>[
          for (int i = 0; i < 9; i++)
            IrAudioCue(
                assetId: i,
                kind: AudioCueKind.oneShot,
                startFrame: i.toDouble()),
        ],
      );

      IrOptimizer(_dedupeOnlyConfig()).optimize(doc);

      expect(doc.audioAssets.length, equals(6));
      expect(
        doc.audioCues.map((IrAudioCue c) => c.assetId).toList(),
        equals(<int>[0, 0, 1, 1, 2, 3, 3, 4, 5]),
      );
      expect(doc.validateReferences(), isEmpty);
    });
  });

  group('Resource deduplication: config flag', () {
    test(
        'enableResourceDeduplication: false disables all resource deduplication',
        () {
      final Uint8List imgBytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final Uint8List fontBytes = Uint8List.fromList(<int>[5, 6, 7, 8]);
      final Uint8List audioBytes = Uint8List.fromList(<int>[9, 10, 11, 12]);

      final IrDocument doc = _makeDoc(
        geometries: <IrGeometry>[_rectGeom(), _rectGeom()],
        shaders: <IrShader>[_linearGrad(), _linearGrad()],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 1),
        ],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.gaussianBlur, params: <double>[2.0, 2.0]),
          IrEffect(kind: EffectKind.gaussianBlur, params: <double>[2.0, 2.0]),
        ],
        images: <IrImageAsset>[
          IrImageAsset(
              format: CodecImageFormat.png,
              width: 8,
              height: 8,
              bytes: imgBytes),
          IrImageAsset(
              format: CodecImageFormat.png,
              width: 8,
              height: 8,
              bytes: Uint8List.fromList(imgBytes)),
        ],
        fonts: <IrFontAsset>[
          IrFontAsset(name: 'F1', bytes: fontBytes),
          IrFontAsset(name: 'F2', bytes: Uint8List.fromList(fontBytes)),
        ],
        textConfigs: <IrTextConfig>[
          IrTextConfig(text: 'hi', fontFamily: 'F2'),
        ],
        audioAssets: <IrAudioAsset>[
          IrAudioAsset(format: CodecAudioFormat.wav, bytes: audioBytes),
          IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: Uint8List.fromList(audioBytes)),
        ],
        audioCues: <IrAudioCue>[
          IrAudioCue(assetId: 0, kind: AudioCueKind.oneShot),
          IrAudioCue(assetId: 1, kind: AudioCueKind.oneShot),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[1],
            paintIds: <int>[1],
            effectIds: <int>[1],
          ),
          IrNode(id: 2, kind: NodeKind.image, imageId: 0),
          IrNode(id: 3, kind: NodeKind.image, imageId: 1),
          IrNode(id: 4, kind: NodeKind.text, textConfigId: 0),
        ],
      );

      IrOptimizer(_dedupeOnlyConfig(enabled: false)).optimize(doc);

      expect(doc.geometries.length, equals(2));
      expect(doc.shaders.length, equals(2));
      expect(doc.paints.length, equals(2));
      expect(doc.effects.length, equals(2));
      expect(doc.images.length, equals(2));
      expect(doc.fonts.length, equals(2));
      expect(doc.textConfigs.single.fontFamily, equals('F2'));
      expect(doc.audioAssets.length, equals(2));
      expect(doc.audioCues[1].assetId, equals(1));
      expect(doc.validateReferences(), isEmpty);
    });
  });
}
