// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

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
  cwebpExecutable: '__nonexistent_cwebp__',
  magickExecutable: '__nonexistent_magick__',
  ffmpegExecutable: '__nonexistent_ffmpeg__',
  hbSubsetExecutable: '__nonexistent_hb_subset__',
  pyftsubsetExecutable: '__nonexistent_pyftsubset__',
);

IrDocument _emptyDoc() => IrDocument(
      width: 100,
      height: 100,
      fps: 60,
      inPoint: 0,
      outPoint: 60,
      sourceFormat: 'test',
    );

/// Generates an opaque RGBA image with photographic-like textured gradients
/// so JPEG compresses significantly smaller than PNG.
img.Image _makeOpaqueGradientImage({int width = 96, int height = 96}) {
  final img.Image im = img.Image(width: width, height: height, numChannels: 4);
  final math.Random rng = math.Random(42);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int noise = rng.nextInt(19) - 9;
      final int r = (((math.sin(x * 0.13) * 0.5 + 0.5) * 235) + noise)
          .round()
          .clamp(0, 255);
      final int g = (((math.cos(y * 0.11) * 0.5 + 0.5) * 235) + noise)
          .round()
          .clamp(0, 255);
      final int b = (((math.sin((x + y) * 0.09) * 0.5 + 0.5) * 235) + noise)
          .round()
          .clamp(0, 255);
      im.setPixelRgba(x, y, r, g, b, 255);
    }
  }
  return im;
}

/// Generates an image with real transparency (alpha < 255).
img.Image _makeTranslucentImage({int width = 64, int height = 64}) {
  final img.Image im = img.Image(width: width, height: height, numChannels: 4);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int a = ((x + y) % 2 == 0) ? 120 : 255;
      im.setPixelRgba(x, y, (x * 4) & 0xFF, (y * 4) & 0xFF, 200, a);
    }
  }
  return im;
}

/// Generates a flat solid-color image that compresses far smaller as PNG than
/// as a high-quality JPEG.
img.Image _makeFlatColorImage({int width = 96, int height = 96}) {
  final img.Image im = img.Image(width: width, height: height, numChannels: 3);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final bool stripe = (y ~/ 16).isEven;
      im.setPixelRgb(x, y, stripe ? 240 : 20, stripe ? 40 : 200, 128);
    }
  }
  return im;
}

/// Builds a synthetic sine-wave PCM WAV buffer using `package:wav`.
Uint8List _makeSineWav({
  required int sampleRate,
  required int channels,
  double durationSec = 0.25,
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

void main() {
  group('MediaOptimizer image optimization', () {
    test('opaque RGBA PNG converts to JPEG when WebP CLI tools are missing',
        () {
      final img.Image source = _makeOpaqueGradientImage();
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(source));
      final IrDocument doc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: source.width,
            height: source.height,
            bytes: pngBytes,
            name: 'photo',
          ),
        );

      MediaOptimizer.optimizeImages(
        doc,
        format: EmbeddedImageFormat.auto,
        quality: 85,
        tools: _kMissingTools,
      );

      expect(doc.images.single.format, equals(CodecImageFormat.jpeg));
      expect(doc.images.single.bytes.length, lessThan(pngBytes.length));
      final img.Image? decoded = img.decodeImage(doc.images.single.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, equals(source.width));
      expect(decoded.height, equals(source.height));
    });

    test('translucent PNG preserves transparency and never converts to JPEG',
        () {
      final img.Image source = _makeTranslucentImage();
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(source));
      final IrDocument doc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: source.width,
            height: source.height,
            bytes: pngBytes,
          ),
        );

      // Explicit JPEG must leave translucent PNG untouched.
      MediaOptimizer.optimizeImages(
        doc,
        format: EmbeddedImageFormat.jpeg,
        quality: 85,
        tools: _kMissingTools,
      );
      expect(doc.images.single.format, equals(CodecImageFormat.png));

      // Auto mode must never pick JPEG (WebP or PNG only).
      MediaOptimizer.optimizeImages(
        doc,
        format: EmbeddedImageFormat.auto,
        quality: 85,
      );
      expect(doc.images.single.format, isNot(equals(CodecImageFormat.jpeg)));
      expect(
          doc.images.single.bytes.length, lessThanOrEqualTo(pngBytes.length));
    });

    test('flat-color JPEG converts to PNG in auto mode without WebP tools', () {
      final img.Image source = _makeFlatColorImage();
      final Uint8List jpgBytes =
          Uint8List.fromList(img.encodeJpg(source, quality: 95));
      final IrDocument doc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.jpeg,
            width: source.width,
            height: source.height,
            bytes: jpgBytes,
          ),
        );

      MediaOptimizer.optimizeImages(
        doc,
        format: EmbeddedImageFormat.auto,
        quality: 85,
        tools: _kMissingTools,
      );

      expect(doc.images.single.format, equals(CodecImageFormat.png));
      expect(doc.images.single.bytes.length, lessThan(jpgBytes.length));
    });

    test('raw rgba8888 images compress in png, jpeg, webp, and auto modes', () {
      final img.Image source = _makeOpaqueGradientImage(width: 48, height: 48);
      final Uint8List rawRgba = source.toUint8List();

      for (final EmbeddedImageFormat fmt in <EmbeddedImageFormat>[
        EmbeddedImageFormat.png,
        EmbeddedImageFormat.jpeg,
        EmbeddedImageFormat.auto,
      ]) {
        final IrDocument doc = _emptyDoc()
          ..images.add(
            IrImageAsset(
              format: CodecImageFormat.rgba8888,
              width: source.width,
              height: source.height,
              bytes: rawRgba,
            ),
          );
        MediaOptimizer.optimizeImages(
          doc,
          format: fmt,
          quality: 85,
          tools: _kMissingTools,
        );
        expect(doc.images.single.format, isNot(CodecImageFormat.rgba8888));
        expect(doc.images.single.bytes.length, lessThan(rawRgba.length));
      }

      // Explicit WebP lossless (quality=100) on raw RGBA8888.
      final IrDocument webpDoc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.rgba8888,
            width: source.width,
            height: source.height,
            bytes: rawRgba,
          ),
        );
      final List<String> warnings = <String>[];
      MediaOptimizer.optimizeImages(
        webpDoc,
        format: EmbeddedImageFormat.webp,
        quality: 100,
        warnings: warnings,
      );
      if (warnings.isEmpty) {
        expect(webpDoc.images.single.format, equals(CodecImageFormat.webp));
        expect(webpDoc.images.single.bytes.length, lessThan(rawRgba.length));
      }
    });

    test('explicit WebP warns when cwebp and magick are missing', () {
      final img.Image source = _makeOpaqueGradientImage(width: 32, height: 32);
      final Uint8List pngBytes = Uint8List.fromList(img.encodePng(source));
      final IrDocument doc = _emptyDoc()
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: source.width,
            height: source.height,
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
      expect(warnings.single, contains('WebP'));
      expect(doc.images.single.format, equals(CodecImageFormat.png));
    });

    test('original mode, tiny payloads, and corrupt bytes no-op safely', () {
      final Uint8List corrupt = Uint8List.fromList(List<int>.filled(128, 7));
      final IrDocument doc = _emptyDoc()
        ..images.addAll(<IrImageAsset>[
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 1,
            height: 1,
            bytes: Uint8List(16),
          ),
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 8,
            height: 8,
            bytes: corrupt,
          ),
          IrImageAsset(
            format: CodecImageFormat.webp,
            width: 8,
            height: 8,
            bytes: corrupt,
          ),
        ]);
      MediaOptimizer.optimizeImages(
        doc,
        format: EmbeddedImageFormat.original,
        quality: 85,
      );
      expect(doc.images[1].bytes, equals(corrupt));
      MediaOptimizer.optimizeImages(
        doc,
        format: EmbeddedImageFormat.auto,
        quality: 85,
      );
      expect(doc.images[0].bytes.length, equals(16));
      expect(doc.images[1].bytes, equals(corrupt));
      expect(doc.images[2].format, equals(CodecImageFormat.webp));
    });
  });

  group('MediaOptimizer audio optimization', () {
    test('pure-Dart WAV -> MP3 compresses mono and stereo without ffmpeg', () {
      final Uint8List monoWav = _makeSineWav(sampleRate: 44100, channels: 1);
      final Uint8List stereoWav = _makeSineWav(sampleRate: 48000, channels: 2);
      final IrDocument doc = _emptyDoc()
        ..audioAssets.addAll(<IrAudioAsset>[
          IrAudioAsset(
            format: CodecAudioFormat.wav,
            bytes: monoWav,
            name: 'mono',
          ),
          IrAudioAsset(
            format: CodecAudioFormat.wav,
            bytes: stereoWav,
            name: 'stereo',
          ),
          // External asset must remain untouched.
          IrAudioAsset(format: CodecAudioFormat.wav, name: 'external'),
          // Already-lossy MP3 must remain untouched in auto mode.
          IrAudioAsset(
            format: CodecAudioFormat.mp3,
            bytes: Uint8List.fromList(<int>[0xFF, 0xFB, 0x90, 0x00, 1, 2, 3]),
            name: 'existing_mp3',
          ),
        ]);

      MediaOptimizer.optimizeAudio(
        doc,
        format: EmbeddedAudioFormat.auto,
        bitrateKbps: 96,
        tools: _kMissingTools,
      );

      expect(doc.audioAssets[0].format, equals(CodecAudioFormat.mp3));
      expect(doc.audioAssets[0].bytes!.length, lessThan(monoWav.length ~/ 3));
      // Verify output is valid MP3 decodable by glint_audio_pure.
      final Mp3Pcm decodedMono = mp3Decode(doc.audioAssets[0].bytes!);
      expect(decodedMono.sampleRate, equals(44100));
      expect(decodedMono.samples, isNotEmpty);

      expect(doc.audioAssets[1].format, equals(CodecAudioFormat.mp3));
      expect(doc.audioAssets[1].bytes!.length, lessThan(stereoWav.length ~/ 4));
      final Mp3Pcm decodedStereo = mp3Decode(doc.audioAssets[1].bytes!);
      expect(decodedStereo.sampleRate, equals(48000));
      expect(decodedStereo.channels, equals(2));

      expect(doc.audioAssets[2].bytes, isNull);
      expect(doc.audioAssets[3].format, equals(CodecAudioFormat.mp3));
      expect(doc.audioAssets[3].bytes!.length, equals(7));
    });

    test(
        'non-MPEG-1 sample rate WAV and Ogg use ffmpeg fallback and warn if missing',
        () {
      final Uint8List wav22k = _makeSineWav(sampleRate: 22050, channels: 1);
      final IrDocument missingDoc = _emptyDoc()
        ..audioAssets.add(
          IrAudioAsset(format: CodecAudioFormat.wav, bytes: wav22k),
        );
      final List<String> warnings = <String>[];
      MediaOptimizer.optimizeAudio(
        missingDoc,
        format: EmbeddedAudioFormat.mp3,
        bitrateKbps: 128,
        warnings: warnings,
        tools: _kMissingTools,
      );
      expect(warnings, hasLength(1));
      expect(warnings.single, contains('ffmpeg'));
      expect(
          missingDoc.audioAssets.single.format, equals(CodecAudioFormat.wav));

      // When ffmpeg is installed on host, 22050Hz WAV -> MP3 and WAV -> Ogg succeed.
      final IrDocument mp3Doc = _emptyDoc()
        ..audioAssets.add(
          IrAudioAsset(format: CodecAudioFormat.wav, bytes: wav22k),
        );
      final List<String> mp3Warnings = <String>[];
      MediaOptimizer.optimizeAudio(
        mp3Doc,
        format: EmbeddedAudioFormat.mp3,
        bitrateKbps: 96,
        warnings: mp3Warnings,
      );
      if (mp3Warnings.isEmpty) {
        expect(mp3Doc.audioAssets.single.format, equals(CodecAudioFormat.mp3));
        expect(
          mp3Doc.audioAssets.single.bytes!.length,
          lessThan(wav22k.length),
        );
      }

      final Uint8List wav44k = _makeSineWav(sampleRate: 44100, channels: 1);
      final IrDocument oggDoc = _emptyDoc()
        ..audioAssets.add(
          IrAudioAsset(format: CodecAudioFormat.wav, bytes: wav44k),
        );
      final List<String> oggWarnings = <String>[];
      MediaOptimizer.optimizeAudio(
        oggDoc,
        format: EmbeddedAudioFormat.ogg,
        bitrateKbps: 96,
        warnings: oggWarnings,
      );
      if (oggWarnings.isEmpty) {
        expect(oggDoc.audioAssets.single.format, equals(CodecAudioFormat.ogg));
        expect(
          oggDoc.audioAssets.single.bytes!.length,
          lessThan(wav44k.length),
        );
      }
    });
  });

  group('MediaOptimizer font subsetting', () {
    Uint8List? loadSampleFont() {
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

    test('subsets embedded font to static + animated text glyphs via hb-subset',
        () {
      final Uint8List? fontBytes = loadSampleFont();
      if (fontBytes == null) return;

      final IrDocument doc = _emptyDoc()
        ..fonts.add(IrFontAsset(name: 'TestFont', bytes: fontBytes))
        ..textConfigs.add(
          IrTextConfig(
            text: 'Hello',
            fontFamily: 'TestFont',
            overflow: 3, // ellipsis -> includes U+2026
            runs: <IrTextRun>[
              IrTextRun(text: 'Hello', fontFamily: 'TestFont'),
            ],
          ),
        )
        ..animations.add(
          IrAnimation(
            name: 'main',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.textRun,
                targetId: 0,
                property: AnimatedProperty.textValue,
                valueType: KeyframeValueType.intVal,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.intVal,
                    stringValue: 'Hello',
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.intVal,
                    stringValue: 'World!',
                  ),
                ],
              ),
            ],
          ),
        );

      // Missing subsetter tools must preserve the font untouched.
      final IrDocument missingToolsDoc = _emptyDoc()
        ..fonts.add(
          IrFontAsset(
            name: 'TestFont',
            bytes: Uint8List.fromList(fontBytes),
          ),
        )
        ..textConfigs.add(IrTextConfig(text: 'Hello', fontFamily: 'TestFont'));
      MediaOptimizer.optimizeFonts(missingToolsDoc, tools: _kMissingTools);
      expect(
          missingToolsDoc.fonts.single.bytes.length, equals(fontBytes.length));

      // Real subsetter (hb-subset / pyftsubset) shrinks the font dramatically.
      MediaOptimizer.optimizeFonts(doc);
      expect(doc.fonts.single.bytes.length, lessThan(fontBytes.length ~/ 2));
    });

    test(
        'skips subsetting fonts targeted by dynamic ViewModel textRun bindings',
        () {
      final Uint8List? fontBytes = loadSampleFont();
      if (fontBytes == null) return;

      final IrDocument doc = _emptyDoc()
        ..fonts.add(
          IrFontAsset(
            name: 'DynamicFont',
            bytes: Uint8List.fromList(fontBytes),
          ),
        )
        ..textConfigs.add(
          IrTextConfig(
            text: '0',
            fontFamily: 'DynamicFont',
            runs: <IrTextRun>[
              IrTextRun(text: '0', fontFamily: 'DynamicFont'),
            ],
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
      expect(doc.fonts.single.bytes.length, equals(fontBytes.length));
    });
  });

  group('MediaOptimizer end-to-end compilation & presets', () {
    test(
        'OptimizationGoal.none preserves original media while size/balanced optimize',
        () {
      const VectorAnimationCompiler compiler = VectorAnimationCompiler();
      const VectorAnimationsCodec codec = VectorAnimationsCodec();
      final File rivFile = File(
        _repoPath(
          'vector_animations/examples/gallery/assets/'
          'rive_mp_maasai_inspired_event_hero_banner_concept.riv',
        ),
      );
      if (!rivFile.existsSync()) return;
      final Uint8List raw = rivFile.readAsBytesSync();

      final CompilationResult noneRes =
          compiler.compileRive(raw, goal: OptimizationGoal.none);
      final CompilationResult sizeRes =
          compiler.compileRive(raw, goal: OptimizationGoal.size);
      expect(sizeRes.bytes.length, lessThan(noneRes.bytes.length));

      final VectorAnimationData noneData = codec.decode(noneRes.bytes);
      final VectorAnimationData sizeData = codec.decode(sizeRes.bytes);
      expect(sizeData.fonts.length, equals(noneData.fonts.length));
      if (noneData.fonts.isNotEmpty) {
        final int noneFontBytes = noneData.fonts
            .fold<int>(0, (int s, FontAssetData f) => s + f.bytes.length);
        final int sizeFontBytes = sizeData.fonts
            .fold<int>(0, (int s, FontAssetData f) => s + f.bytes.length);
        expect(sizeFontBytes, lessThan(noneFontBytes));
      }
    });
  });
}
