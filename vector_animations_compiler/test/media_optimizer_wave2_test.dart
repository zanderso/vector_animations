// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:glint_audio_pure/glint_audio_pure.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:wav/wav.dart';

String _repoPath(String relative) {
  final String candidate = '../$relative';
  if (File(candidate).existsSync()) return candidate;
  return relative;
}

const MediaOptimizerTools _kMissingTools = MediaOptimizerTools(
  cwebpExecutable: '__nonexistent_wave2_cwebp__',
  magickExecutable: '__nonexistent_wave2_magick__',
  ffmpegExecutable: '__nonexistent_wave2_ffmpeg__',
  hbSubsetExecutable: '__nonexistent_wave2_hb_subset__',
  pyftsubsetExecutable: '__nonexistent_wave2_pyftsubset__',
);

bool _hasExecutable(String name) {
  try {
    final ProcessResult r = Process.runSync('which', <String>[name]);
    return r.exitCode == 0;
  } on Object {
    return false;
  }
}

IrDocument _emptyDoc({double width = 200, double height = 200}) => IrDocument(
      width: width,
      height: height,
      fps: 60,
      inPoint: 0,
      outPoint: 60,
      sourceFormat: 'test',
    );

img.Image _makeGradientImage({int width = 256, int height = 256}) {
  final img.Image im = img.Image(width: width, height: height, numChannels: 4);
  final math.Random rng = math.Random(12345);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int noise = rng.nextInt(25) - 12;
      final int r =
          (((math.sin(x * 0.08) * 0.5 + 0.5) * 230) + noise).round().clamp(
                0,
                255,
              );
      final int g =
          (((math.cos(y * 0.07) * 0.5 + 0.5) * 230) + noise).round().clamp(
                0,
                255,
              );
      final int b = (((math.sin((x + y) * 0.05) * 0.5 + 0.5) * 230) + noise)
          .round()
          .clamp(0, 255);
      im.setPixelRgba(x, y, r, g, b, 255);
    }
  }
  return im;
}

Uint8List _makeSineWav({
  int sampleRate = 44100,
  int channels = 1,
  double durationSec = 0.5,
}) {
  final int frames = (sampleRate * durationSec).round();
  final List<Float64List> chData =
      List<Float64List>.generate(channels, (int c) {
    final Float64List buf = Float64List(frames);
    final double freq = c == 0 ? 440.0 : 660.0;
    for (int i = 0; i < frames; i++) {
      buf[i] = 0.5 * math.sin(2.0 * math.pi * freq * i / sampleRate);
    }
    return buf;
  });
  return Wav(chData, sampleRate, WavFormat.pcm16bit).write();
}

Uint8List? _loadSampleFont() {
  final File rivFile = File(
    _repoPath(
      'vector_animations/examples/gallery/assets/'
      'rive_mp_maasai_inspired_event_hero_banner_concept.riv',
    ),
  );
  if (!rivFile.existsSync()) return null;
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  final CompilationResult raw = compiler.compileRive(
    rivFile.readAsBytesSync(),
    goal: OptimizationGoal.none,
  );
  if (raw.ir.fonts.isEmpty) return null;
  return Uint8List.fromList(raw.ir.fonts.first.bytes);
}

void main() {
  final bool hasWebpTool = _hasExecutable('cwebp') || _hasExecutable('magick');
  final bool hasFfmpeg = _hasExecutable('ffmpeg');
  final bool hasFontSubsetter =
      _hasExecutable('hb-subset') || _hasExecutable('pyftsubset');

  group('Dynamic font charset inference & --font-subset-charset', () {
    test('numeric ViewModel textRun binding infers numeric charset and subsets',
        () {
      final Uint8List? fontBytes = _loadSampleFont();
      if (fontBytes == null || !hasFontSubsetter) return;

      final IrDocument doc = _emptyDoc()
        ..fonts.add(
          IrFontAsset(name: 'MetricFont', bytes: Uint8List.fromList(fontBytes)),
        )
        ..viewModels.add(
          IrViewModelDef(
            name: 'Stats',
            properties: <IrViewModelProperty>[
              IrViewModelProperty(
                name: 'percent',
                kind: ViewModelPropertyKind.number,
              ),
            ],
          ),
        )
        ..textConfigs.add(
          IrTextConfig(
            text: '0%',
            fontFamily: 'MetricFont',
            runs: <IrTextRun>[
              IrTextRun(text: '0', fontFamily: 'MetricFont'),
              IrTextRun(text: '%', fontFamily: 'MetricFont'),
            ],
          ),
        )
        ..dataBindings.add(
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.textRun,
            targetId: 0,
            targetSubId: 0,
            sourcePath: <int>[0, 0],
            converterKind: DataBindConverterKind.toStringInt,
          ),
        );

      MediaOptimizer.optimizeFonts(doc);
      expect(doc.fonts.single.bytes.length, lessThan(fontBytes.length ~/ 2));
    });

    test('numeric binding with hex toStringFmt, boolean, color, nested VM', () {
      final Uint8List? fontBytes = _loadSampleFont();
      if (fontBytes == null || !hasFontSubsetter) return;

      final IrDocument doc = _emptyDoc()
        ..fonts.add(
          IrFontAsset(name: 'RichFont', bytes: Uint8List.fromList(fontBytes)),
        )
        ..viewModels.addAll(<IrViewModelDef>[
          IrViewModelDef(
            name: 'Root',
            properties: <IrViewModelProperty>[
              IrViewModelProperty(
                name: 'child',
                kind: ViewModelPropertyKind.viewModel,
                refIndex: 1,
              ),
              IrViewModelProperty(
                name: 'active',
                kind: ViewModelPropertyKind.boolean,
              ),
              IrViewModelProperty(
                name: 'accent',
                kind: ViewModelPropertyKind.color,
              ),
            ],
          ),
          IrViewModelDef(
            name: 'Child',
            properties: <IrViewModelProperty>[
              IrViewModelProperty(
                name: 'hexVal',
                kind: ViewModelPropertyKind.number,
              ),
            ],
          ),
        ])
        ..textConfigs.add(
          IrTextConfig(
            text: '0',
            fontFamily: 'RichFont',
            runs: <IrTextRun>[
              IrTextRun(text: '0', fontFamily: 'RichFont'),
              IrTextRun(text: 'false', fontFamily: 'RichFont'),
              IrTextRun(text: '#FFF', fontFamily: 'RichFont'),
            ],
          ),
        )
        ..dataBindings.addAll(<IrDataBind>[
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.textRun,
            targetId: 0,
            targetSubId: 0,
            sourcePath: <int>[0, 0, 0],
            converterChain: <DataConverterStepData>[
              const DataConverterStepData(
                kind: DataConverterStepKind.toStringFmt,
                flags: 0x80,
              ),
            ],
          ),
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.textRun,
            targetId: 0,
            targetSubId: 1,
            sourcePath: <int>[0, 1],
          ),
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.textRun,
            targetId: 0,
            targetSubId: 2,
            sourcePath: <int>[0, 2],
          ),
        ]);

      MediaOptimizer.optimizeFonts(doc);
      expect(doc.fonts.single.bytes.length, lessThan(fontBytes.length ~/ 2));
    });

    test('enum ViewModel textRun binding infers enum literals and subsets', () {
      final Uint8List? fontBytes = _loadSampleFont();
      if (fontBytes == null || !hasFontSubsetter) return;

      final IrDocument doc = _emptyDoc()
        ..fonts.add(
          IrFontAsset(name: 'EnumFont', bytes: Uint8List.fromList(fontBytes)),
        )
        ..viewModelEnums.add(
          IrViewModelEnum(
            name: 'Mode',
            values: <String>['Eco', 'Normal', 'Turbo'],
          ),
        )
        ..viewModels.add(
          IrViewModelDef(
            name: 'Controls',
            properties: <IrViewModelProperty>[
              IrViewModelProperty(
                name: 'mode',
                kind: ViewModelPropertyKind.enumVal,
                refIndex: 0,
              ),
            ],
          ),
        )
        ..textConfigs.add(
          IrTextConfig(
            text: 'Eco',
            fontFamily: 'EnumFont',
            runs: <IrTextRun>[IrTextRun(text: 'Eco', fontFamily: 'EnumFont')],
          ),
        )
        ..dataBindings.add(
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.textRun,
            targetId: 0,
            sourcePath: <int>[0, 0],
          ),
        );

      MediaOptimizer.optimizeFonts(doc);
      expect(doc.fonts.single.bytes.length, lessThan(fontBytes.length ~/ 2));
    });

    test(
        'unbounded string binding skips by default, subsets with fontSubsetCharset',
        () {
      final Uint8List? fontBytes = _loadSampleFont();
      if (fontBytes == null || !hasFontSubsetter) return;

      IrDocument buildStringBoundDoc() => _emptyDoc()
        ..fonts.add(
          IrFontAsset(name: 'DynStrFont', bytes: Uint8List.fromList(fontBytes)),
        )
        ..viewModels.add(
          IrViewModelDef(
            name: 'User',
            properties: <IrViewModelProperty>[
              IrViewModelProperty(
                name: 'label',
                kind: ViewModelPropertyKind.string,
              ),
            ],
          ),
        )
        ..textConfigs.add(
          IrTextConfig(
            text: 'Hi',
            fontFamily: 'DynStrFont',
            runs: <IrTextRun>[IrTextRun(text: 'Hi', fontFamily: 'DynStrFont')],
          ),
        )
        ..dataBindings.add(
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.textRun,
            targetId: 0,
            sourcePath: <int>[0, 0],
          ),
        );

      final IrDocument defaultDoc = buildStringBoundDoc();
      MediaOptimizer.optimizeFonts(defaultDoc);
      expect(defaultDoc.fonts.single.bytes.length, equals(fontBytes.length));

      final IrDocument asciiDoc = buildStringBoundDoc();
      MediaOptimizer.optimizeDocument(
        asciiDoc,
        OptimizationConfig.size().copyWith(fontSubsetCharset: 'ascii'),
      );
      expect(asciiDoc.fonts.single.bytes.length, lessThan(fontBytes.length));

      final IrDocument latin1Doc = buildStringBoundDoc();
      MediaOptimizer.optimizeFonts(latin1Doc, fontSubsetCharset: 'latin1');
      expect(latin1Doc.fonts.single.bytes.length, lessThan(fontBytes.length));
      expect(
        latin1Doc.fonts.single.bytes.length,
        greaterThanOrEqualTo(asciiDoc.fonts.single.bytes.length),
      );

      final IrDocument customDoc = buildStringBoundDoc();
      MediaOptimizer.optimizeFonts(customDoc, fontSubsetCharset: 'ABC123');
      expect(
        customDoc.fonts.single.bytes.length,
        lessThan(asciiDoc.fonts.single.bytes.length),
      );
    });
  });

  group('Image downscaling & already-WebP re-encoding', () {
    test(
        'maxEmbeddedImageDimension downscales 256x256 -> 64x64 and preserves node layout',
        () {
      final img.Image src = _makeGradientImage(width: 256, height: 256);
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(src));
      final IrNode imgNode = IrNode(
        id: 0,
        kind: NodeKind.image,
        imageId: 0,
        imageWidth: 0.0,
        imageHeight: 0.0,
      );
      final IrDocument doc = _emptyDoc(width: 256, height: 256)
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 256,
            height: 256,
            bytes: pngBytes,
            name: 'hero',
          ),
        )
        ..compositions.add(
          IrComposition(width: 256, height: 256, nodes: <IrNode>[imgNode]),
        );

      MediaOptimizer.optimizeDocument(
        doc,
        OptimizationConfig.size().copyWith(maxEmbeddedImageDimension: 64),
        tools: _kMissingTools,
      );

      expect(doc.images.single.width, equals(64));
      expect(doc.images.single.height, equals(64));
      expect(doc.images.single.bytes.length, lessThan(pngBytes.length ~/ 2));
      // Critical layout preservation: previously 0 -> locked to original 256x256.
      expect(imgNode.imageWidth, equals(256.0));
      expect(imgNode.imageHeight, equals(256.0));

      final img.Image? decoded = img.decodeImage(doc.images.single.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, equals(64));
      expect(decoded.height, equals(64));
    });

    test('maxEmbeddedImageScale downscales 256x256 drawn at 32x32 to 32x32',
        () {
      final img.Image src = _makeGradientImage(width: 256, height: 256);
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(src));
      final IrNode group = IrNode(
        id: 0,
        kind: NodeKind.group,
        transform: IrTransform(scaleX: 0.5, scaleY: 0.5),
      );
      final IrNode imgNode = IrNode(
        id: 1,
        kind: NodeKind.image,
        parentId: 0,
        imageId: 0,
        imageWidth: 64.0,
        imageHeight: 64.0,
      );
      final IrDocument doc = _emptyDoc(width: 256, height: 256)
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 256,
            height: 256,
            bytes: pngBytes,
          ),
        )
        ..compositions.add(
          IrComposition(
            width: 256,
            height: 256,
            nodes: <IrNode>[group, imgNode],
          ),
        );

      MediaOptimizer.optimizeDocument(
        doc,
        OptimizationConfig.balanced().copyWith(maxEmbeddedImageScale: 1.0),
        tools: _kMissingTools,
      );

      expect(doc.images.single.width, equals(32));
      expect(doc.images.single.height, equals(32));
      expect(imgNode.imageWidth, equals(64.0));
      expect(imgNode.imageHeight, equals(64.0));
    });

    test('original image format with maxDimension downscales preserving format',
        () {
      final img.Image src = _makeGradientImage(width: 128, height: 64);
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(src));
      final IrDocument doc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 128,
            height: 64,
            bytes: pngBytes,
          ),
        );

      MediaOptimizer.optimizeDocument(
        doc,
        OptimizationConfig.none().copyWith(maxEmbeddedImageDimension: 64),
        tools: _kMissingTools,
      );

      expect(doc.images.single.format, equals(CodecImageFormat.png));
      expect(doc.images.single.width, equals(64));
      expect(doc.images.single.height, equals(32));
    });

    test('animated scale falls back to composition dimensions for maxScale',
        () {
      final img.Image src = _makeGradientImage(width: 256, height: 256);
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(src));
      final IrNode imgNode = IrNode(
        id: 0,
        kind: NodeKind.image,
        imageId: 0,
        imageWidth: 32.0,
        imageHeight: 32.0,
      );
      final IrDocument doc = _emptyDoc(width: 128, height: 128)
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 256,
            height: 256,
            bytes: pngBytes,
          ),
        )
        ..compositions.add(
          IrComposition(width: 128, height: 128, nodes: <IrNode>[imgNode]),
        )
        ..animations.add(
          IrAnimation(
            fps: 60,
            inPoint: 0,
            outPoint: 30,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.scale,
                valueType: KeyframeValueType.vec2,
              ),
            ],
          ),
        );

      MediaOptimizer.optimizeImages(
        doc,
        format: EmbeddedImageFormat.png,
        quality: 85,
        maxScale: 1.0,
        tools: _kMissingTools,
      );
      // Animated scale falls back to comp bounds (128x128) instead of 32x32.
      expect(doc.images.single.width, equals(128));
      expect(doc.images.single.height, equals(128));
    });

    test('already-WebP image re-encodes at lower quality and downscales', () {
      if (!hasWebpTool) return;

      final img.Image src = _makeGradientImage(width: 128, height: 128);
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(src));
      // Produce a high-size lossless WebP first.
      final IrDocument seedDoc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 128,
            height: 128,
            bytes: pngBytes,
          ),
        );
      MediaOptimizer.optimizeImages(
        seedDoc,
        format: EmbeddedImageFormat.webp,
        quality: 100,
      );
      expect(seedDoc.images.single.format, equals(CodecImageFormat.webp));
      final Uint8List losslessWebp = Uint8List.fromList(
        seedDoc.images.single.bytes,
      );

      // Auto mode without resizing preserves already-WebP bytes untouched so
      // authored lossless/pixel-art WebP sprites do not degrade unexpectedly.
      final IrDocument autoDoc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.webp,
            width: 128,
            height: 128,
            bytes: losslessWebp,
          ),
        );
      MediaOptimizer.optimizeImages(
        autoDoc,
        format: EmbeddedImageFormat.auto,
        quality: 50,
      );
      expect(autoDoc.images.single.format, equals(CodecImageFormat.webp));
      expect(autoDoc.images.single.bytes, equals(losslessWebp));

      // Explicit WebP mode at quality=50 re-encodes already-WebP to strictly
      // smaller WebP.
      final IrDocument explicitWebpDoc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.webp,
            width: 128,
            height: 128,
            bytes: losslessWebp,
          ),
        );
      MediaOptimizer.optimizeImages(
        explicitWebpDoc,
        format: EmbeddedImageFormat.webp,
        quality: 50,
      );
      expect(
        explicitWebpDoc.images.single.format,
        equals(CodecImageFormat.webp),
      );
      expect(
        explicitWebpDoc.images.single.bytes.length,
        lessThan(losslessWebp.length),
      );

      // Explicit WebP with maxDimension=64 downscales already-WebP directly.
      final IrNode node = IrNode(id: 0, kind: NodeKind.image, imageId: 0);
      final IrDocument webpDownDoc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.webp,
            width: 128,
            height: 128,
            bytes: losslessWebp,
          ),
        )
        ..compositions.add(
          IrComposition(width: 128, height: 128, nodes: <IrNode>[node]),
        );
      MediaOptimizer.optimizeImages(
        webpDownDoc,
        format: EmbeddedImageFormat.webp,
        quality: 75,
        maxDimension: 64,
      );
      expect(webpDownDoc.images.single.format, equals(CodecImageFormat.webp));
      expect(webpDownDoc.images.single.width, equals(64));
      expect(webpDownDoc.images.single.height, equals(64));
      expect(node.imageWidth, equals(128.0));
      expect(node.imageHeight, equals(128.0));
    });
  });

  group('Audio bitrate-capped re-encoding & Opus', () {
    test('explicit mp3 re-encodes high-bitrate MP3 while auto leaves it intact',
        () {
      final Uint8List wav = _makeSineWav(durationSec: 0.6);
      final Wav parsed = Wav.read(wav);
      final Uint8List mp3High = mp3EncodeMono(
        parsed.channels[0],
        sampleRate: parsed.samplesPerSecond,
        bitrate: 320,
        shortBlocks: true,
      );

      // Auto mode keeps existing lossy MP3 untouched.
      final IrDocument autoDoc = _emptyDoc()
        ..audioAssets.add(
          IrAudioAsset(format: CodecAudioFormat.mp3, bytes: mp3High),
        );
      MediaOptimizer.optimizeAudio(
        autoDoc,
        format: EmbeddedAudioFormat.auto,
        bitrateKbps: 64,
      );
      expect(autoDoc.audioAssets.single.bytes!.length, equals(mp3High.length));

      if (!hasFfmpeg) return;

      // Explicit mp3 at 64kbps re-encodes existing 320kbps MP3 smaller.
      final IrDocument mp3Doc = _emptyDoc()
        ..audioAssets.add(
          IrAudioAsset(format: CodecAudioFormat.mp3, bytes: mp3High),
        );
      MediaOptimizer.optimizeAudio(
        mp3Doc,
        format: EmbeddedAudioFormat.mp3,
        bitrateKbps: 64,
      );
      expect(mp3Doc.audioAssets.single.format, equals(CodecAudioFormat.mp3));
      expect(mp3Doc.audioAssets.single.bytes!.length, lessThan(mp3High.length));
    });

    test(
        'EmbeddedAudioFormat.opus encodes Ogg Opus and warns if ffmpeg missing',
        () {
      final Uint8List wav = _makeSineWav(durationSec: 0.5);

      // Missing ffmpeg warns cleanly and preserves audio.
      final IrDocument missingDoc = _emptyDoc()
        ..audioAssets.add(
          IrAudioAsset(format: CodecAudioFormat.wav, bytes: wav),
        );
      final List<String> warnings = <String>[];
      MediaOptimizer.optimizeAudio(
        missingDoc,
        format: EmbeddedAudioFormat.opus,
        bitrateKbps: 48,
        warnings: warnings,
        tools: _kMissingTools,
      );
      expect(warnings, hasLength(1));
      expect(warnings.single, contains('--audio-format=opus'));
      expect(
        missingDoc.audioAssets.single.format,
        equals(CodecAudioFormat.wav),
      );

      if (!hasFfmpeg) return;

      final IrDocument opusDoc = _emptyDoc()
        ..audioAssets.add(
          IrAudioAsset(format: CodecAudioFormat.wav, bytes: wav),
        );
      final List<String> opusWarnings = <String>[];
      MediaOptimizer.optimizeAudio(
        opusDoc,
        format: EmbeddedAudioFormat.opus,
        bitrateKbps: 48,
        warnings: opusWarnings,
      );
      expect(opusWarnings, isEmpty);
      expect(opusDoc.audioAssets.single.format, equals(CodecAudioFormat.ogg));
      final Uint8List out = opusDoc.audioAssets.single.bytes!;
      expect(out.length, lessThan(wav.length ~/ 4));
      // Valid OggS capture pattern.
      expect(out.sublist(0, 4), equals(<int>[0x4F, 0x67, 0x67, 0x53]));
    });
  });

  group('Tool availability caching', () {
    test('caches missing executables across repeated calls without crashing',
        () {
      MediaOptimizer.resetToolAvailabilityCache();
      final img.Image src = _makeGradientImage(width: 48, height: 48);
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(src));
      for (int run = 0; run < 2; run++) {
        final IrDocument doc = _emptyDoc()
          ..images.add(
            IrImageAsset(
              format: CodecImageFormat.png,
              width: 48,
              height: 48,
              bytes: pngBytes,
            ),
          );
        final List<String> warnings = <String>[];
        MediaOptimizer.optimizeImages(
          doc,
          format: EmbeddedImageFormat.webp,
          quality: 80,
          warnings: warnings,
          tools: _kMissingTools,
        );
        expect(warnings, hasLength(1));
        expect(doc.images.single.format, equals(CodecImageFormat.png));
      }
      MediaOptimizer.resetToolAvailabilityCache();
    });
  });

  group('Goal-aware FlutterGpuOptions.flattenTolerance', () {
    const String curvedSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="400" height="400">
  <path d="M 40,200 C 40,60 160,20 200,200 C 240,380 360,340 360,200 C 360,60 240,20 200,200 C 160,380 40,340 40,200 Z"
        fill="#3a86ff" stroke="#111111" stroke-width="4"/>
  <circle cx="200" cy="200" r="140" fill="none" stroke="#ff006e" stroke-width="6"/>
  <ellipse cx="200" cy="200" rx="170" ry="85" fill="none" stroke="#8338ec" stroke-width="5"/>
</svg>
''';

    test('OptimizationGoal.size uses coarser flattenTolerance than balanced',
        () {
      const VectorAnimationCompiler compiler = VectorAnimationCompiler();
      final Uint8List svgBytes = Uint8List.fromList(utf8.encode(curvedSvg));

      final FlutterGpuCompilationResult balanced =
          compiler.compileBytesToFlutterGpu(
        svgBytes,
        goal: OptimizationGoal.balanced,
      );
      final FlutterGpuCompilationResult size =
          compiler.compileBytesToFlutterGpu(
        svgBytes,
        goal: OptimizationGoal.size,
      );
      final FlutterGpuCompilationResult speed =
          compiler.compileBytesToFlutterGpu(
        svgBytes,
        goal: OptimizationGoal.speed,
      );

      expect(size.gpu.vertexCount, lessThan(balanced.gpu.vertexCount));
      expect(size.bytes.length, lessThan(balanced.bytes.length));
      // Speed disables VGPU zlib compression (header flags bit 0 == 0).
      final int speedFlags = speed.bytes[6] | (speed.bytes[7] << 8);
      final int sizeFlags = size.bytes[6] | (size.bytes[7] << 8);
      expect(speedFlags & 1, equals(0));
      expect(sizeFlags & 1, equals(1));

      // Also verify compileBytes(outputFormat: OutputFormat.flutterGpu).
      final CompilationResult directSize = compiler.compileBytes(
        svgBytes,
        goal: OptimizationGoal.size,
        outputFormat: OutputFormat.flutterGpu,
      );
      expect(directSize.bytes.length, equals(size.bytes.length));

      // Explicit FlutterGpuOptions overrides goal default.
      final FlutterGpuCompilationResult explicitFine =
          compiler.compileBytesToFlutterGpu(
        svgBytes,
        goal: OptimizationGoal.size,
        flutterGpuOptions: const FlutterGpuOptions(flattenTolerance: 0.05),
      );
      expect(explicitFine.gpu.vertexCount, greaterThan(size.gpu.vertexCount));
    });
  });
}
