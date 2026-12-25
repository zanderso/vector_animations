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

bool _hasExecutable(String name) {
  try {
    final ProcessResult r = Process.runSync(
      Platform.isWindows ? 'where' : 'which',
      <String>[name],
    );
    return r.exitCode == 0;
  } on Object {
    return false;
  }
}

File _writePosixStubScript(Directory dir, String name, String body) {
  final File script = File('${dir.path}/$name')
    ..writeAsStringSync('#!/bin/sh\nset -eu\n$body\n');
  final ProcessResult chmod =
      Process.runSync('chmod', <String>['+x', script.path]);
  expect(
    chmod.exitCode,
    equals(0),
    reason: 'chmod +x failed for ${script.path}: ${chmod.stderr}',
  );
  return script;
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
  final bool hasWebpTool = _hasExecutable('cwebp') || _hasExecutable('magick');
  final bool hasMagick = _hasExecutable('magick');
  final bool hasFfmpeg = _hasExecutable('ffmpeg');
  final bool hasFontSubsetter =
      _hasExecutable('hb-subset') || _hasExecutable('pyftsubset');

  setUp(MediaOptimizer.resetToolAvailabilityCache);
  tearDown(MediaOptimizer.resetToolAvailabilityCache);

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

    test('raw rgba8888 images compress in png, jpeg, and auto modes', () {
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
    });

    test(
      'raw rgba8888 image compresses to lossless WebP via host WebP tool',
      () {
        final img.Image source =
            _makeOpaqueGradientImage(width: 48, height: 48);
        final Uint8List rawRgba = source.toUint8List();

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
        expect(warnings, isEmpty);
        expect(webpDoc.images.single.format, equals(CodecImageFormat.webp));
        expect(webpDoc.images.single.bytes.length, lessThan(rawRgba.length));
      },
      skip: !hasWebpTool ? 'requires cwebp or magick on PATH' : null,
    );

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

    test('non-MPEG-1 sample rate WAV and Ogg warn when ffmpeg is missing', () {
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

      final Uint8List wav44k = _makeSineWav(sampleRate: 44100, channels: 1);
      final IrDocument missingOggDoc = _emptyDoc()
        ..audioAssets.add(
          IrAudioAsset(format: CodecAudioFormat.wav, bytes: wav44k),
        );
      final List<String> oggWarnings = <String>[];
      MediaOptimizer.optimizeAudio(
        missingOggDoc,
        format: EmbeddedAudioFormat.ogg,
        bitrateKbps: 96,
        warnings: oggWarnings,
        tools: _kMissingTools,
      );
      expect(oggWarnings, hasLength(1));
      expect(oggWarnings.single, contains('ffmpeg'));
      expect(
        missingOggDoc.audioAssets.single.format,
        equals(CodecAudioFormat.wav),
      );
    });

    test(
      'non-MPEG-1 sample rate WAV -> MP3 and WAV -> Ogg succeed via host ffmpeg',
      () {
        final Uint8List wav22k = _makeSineWav(sampleRate: 22050, channels: 1);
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
        expect(mp3Warnings, isEmpty);
        expect(mp3Doc.audioAssets.single.format, equals(CodecAudioFormat.mp3));
        expect(
          mp3Doc.audioAssets.single.bytes!.length,
          lessThan(wav22k.length),
        );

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
        expect(oggWarnings, isEmpty);
        expect(oggDoc.audioAssets.single.format, equals(CodecAudioFormat.ogg));
        expect(
          oggDoc.audioAssets.single.bytes!.length,
          lessThan(wav44k.length),
        );
      },
      skip: !hasFfmpeg ? 'requires ffmpeg on PATH' : null,
    );
  });

  group('MediaOptimizer font subsetting', () {
    Uint8List loadSampleFont() {
      final File rivFile = File(
        _repoPath(
          'vector_animations/examples/gallery/assets/'
          'rive_mp_maasai_inspired_event_hero_banner_concept.riv',
        ),
      );
      expect(
        rivFile.existsSync(),
        isTrue,
        reason: 'Expected sample Rive font fixture at ${rivFile.path}',
      );
      const VectorAnimationCompiler compiler = VectorAnimationCompiler();
      final CompilationResult raw = compiler.compileRive(
        rivFile.readAsBytesSync(),
        goal: OptimizationGoal.none,
      );
      expect(
        raw.ir.fonts,
        isNotEmpty,
        reason: 'Expected embedded font in ${rivFile.path}',
      );
      return Uint8List.fromList(raw.ir.fonts.first.bytes);
    }

    test('preserves embedded font untouched when subsetter tools are missing',
        () {
      final Uint8List fontBytes = loadSampleFont();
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
        missingToolsDoc.fonts.single.bytes.length,
        equals(fontBytes.length),
      );
    });

    test(
      'subsets embedded font to static + animated text glyphs via host subsetter',
      () {
        final Uint8List fontBytes = loadSampleFont();
        final IrDocument doc = _emptyDoc()
          ..fonts.add(
            IrFontAsset(
              name: 'TestFont',
              bytes: Uint8List.fromList(fontBytes),
            ),
          )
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

        final List<String> warnings = <String>[];
        MediaOptimizer.optimizeFonts(doc, warnings: warnings);
        expect(warnings, isEmpty);
        expect(doc.fonts.single.bytes.length, lessThan(fontBytes.length ~/ 2));
      },
      skip:
          !hasFontSubsetter ? 'requires hb-subset or pyftsubset on PATH' : null,
    );

    test(
        'skips subsetting fonts targeted by dynamic ViewModel textRun bindings',
        () {
      final Uint8List fontBytes = loadSampleFont();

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

  group('MediaOptimizer CLI fallbacks, corrupt inputs, and 0-byte outputs', () {
    late Directory stubDir;

    setUp(() {
      stubDir = Directory.systemTemp.createTempSync('vanim_media_opt_stubs_');
    });

    tearDown(() {
      if (stubDir.existsSync()) {
        stubDir.deleteSync(recursive: true);
      }
    });

    test(
      'cwebp-missing falls back to magick stub and replaces PNG with WebP',
      () {
        final img.Image source =
            _makeOpaqueGradientImage(width: 64, height: 64);
        final Uint8List pngBytes = Uint8List.fromList(img.encodePng(source));
        final File markerFile = File('${stubDir.path}/magick_invoked.txt');
        final File magickStub = _writePosixStubScript(
          stubDir,
          'magick_stub.sh',
          '''
out=""
for arg in "\$@"; do
  out="\$arg"
done
echo "invoked" > '${markerFile.path}'
printf 'RIFF\\020\\000\\000\\000WEBPVP8 \\004\\000\\000\\000TEST' > "\$out"
''',
        );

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
          tools: MediaOptimizerTools(
            cwebpExecutable: '__missing_cwebp__',
            magickExecutable: magickStub.path,
          ),
        );

        expect(warnings, isEmpty);
        expect(markerFile.existsSync(), isTrue);
        expect(doc.images.single.format, equals(CodecImageFormat.webp));
        expect(doc.images.single.bytes.length, lessThan(pngBytes.length));
        expect(
          doc.images.single.bytes.sublist(0, 4),
          equals(<int>[0x52, 0x49, 0x46, 0x46]), // RIFF
        );
        expect(
          doc.images.single.bytes.sublist(8, 12),
          equals(<int>[0x57, 0x45, 0x42, 0x50]), // WEBP
        );
      },
      skip: Platform.isWindows
          ? 'POSIX shell stub scripts are not supported on Windows'
          : null,
    );

    test(
      'cwebp-missing falls back to host magick and produces valid smaller WebP',
      () {
        final img.Image source =
            _makeOpaqueGradientImage(width: 64, height: 64);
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
          tools: const MediaOptimizerTools(
            cwebpExecutable: '__missing_cwebp__',
            magickExecutable: 'magick',
          ),
        );

        expect(warnings, isEmpty);
        expect(doc.images.single.format, equals(CodecImageFormat.webp));
        expect(doc.images.single.bytes.length, lessThan(pngBytes.length));
        expect(
          doc.images.single.bytes.sublist(0, 4),
          equals(<int>[0x52, 0x49, 0x46, 0x46]), // RIFF
        );
        expect(
          doc.images.single.bytes.sublist(8, 12),
          equals(<int>[0x57, 0x45, 0x42, 0x50]), // WEBP
        );
      },
      skip: !hasMagick ? 'requires magick on PATH' : null,
    );

    test(
      'hb-subset-missing falls back to pyftsubset stub and replaces font bytes',
      () {
        final Uint8List origFont = Uint8List(512);
        // TrueType sfnt magic (0x00010000) + deterministic filler.
        origFont[1] = 0x01;
        for (int i = 4; i < origFont.length; i++) {
          origFont[i] = i & 0xFF;
        }
        final File markerFile = File('${stubDir.path}/pyftsubset_invoked.txt');
        final File pyftStub = _writePosixStubScript(
          stubDir,
          'pyftsubset_stub.sh',
          '''
out=""
codes=""
for arg in "\$@"; do
  case "\$arg" in
    --output-file=*) out="\${arg#--output-file=}" ;;
    --unicodes-file=*) codes="\${arg#--unicodes-file=}" ;;
  esac
done
test -s "\$codes"
echo "invoked" > '${markerFile.path}'
printf '\\000\\001\\000\\000PYFTSUBSET_OK' > "\$out"
''',
        );

        final IrDocument doc = _emptyDoc()
          ..fonts.add(IrFontAsset(name: 'FallbackFont', bytes: origFont))
          ..textConfigs.add(
            IrTextConfig(text: 'Hello', fontFamily: 'FallbackFont'),
          );
        final List<String> warnings = <String>[];
        MediaOptimizer.optimizeFonts(
          doc,
          warnings: warnings,
          tools: MediaOptimizerTools(
            hbSubsetExecutable: '__missing_hb__',
            pyftsubsetExecutable: pyftStub.path,
          ),
        );

        expect(warnings, isEmpty);
        expect(markerFile.existsSync(), isTrue);
        expect(doc.fonts.single.bytes.length, lessThan(origFont.length));
        expect(
          doc.fonts.single.bytes.sublist(0, 4),
          equals(<int>[0x00, 0x01, 0x00, 0x00]),
        );
      },
      skip: Platform.isWindows
          ? 'POSIX shell stub scripts are not supported on Windows'
          : null,
    );

    test(
        'corrupt WAV and corrupt MP3 inputs do not throw and preserve original bytes',
        () {
      final Uint8List truncatedWav = Uint8List.fromList(<int>[
        0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, // RIFF + size
        0x57, 0x41, 0x56, 0x45, 0x66, 0x6D, 0x74, 0x20, // WAVEfmt (truncated)
      ]);
      final Uint8List garbageWav = Uint8List.fromList(
        List<int>.generate(256, (int i) => (i * 37) & 0xFF),
      );
      final Uint8List truncatedMp3 = Uint8List.fromList(<int>[
        0xFF,
        0xFB,
        0x90,
        0x00,
        0xDE,
        0xAD,
        0xBE,
        0xEF,
      ]);
      final Uint8List garbageMp3 = Uint8List.fromList(
        List<int>.generate(256, (int i) => (i * 53 + 11) & 0xFF),
      );

      for (final MediaOptimizerTools tools in <MediaOptimizerTools>[
        _kMissingTools,
        const MediaOptimizerTools(),
      ]) {
        for (final EmbeddedAudioFormat fmt in <EmbeddedAudioFormat>[
          EmbeddedAudioFormat.auto,
          EmbeddedAudioFormat.mp3,
          EmbeddedAudioFormat.ogg,
          EmbeddedAudioFormat.opus,
        ]) {
          final IrDocument doc = _emptyDoc()
            ..audioAssets.addAll(<IrAudioAsset>[
              IrAudioAsset(
                format: CodecAudioFormat.wav,
                bytes: Uint8List.fromList(truncatedWav),
                name: 'trunc_wav',
              ),
              IrAudioAsset(
                format: CodecAudioFormat.wav,
                bytes: Uint8List.fromList(garbageWav),
                name: 'garbage_wav',
              ),
              IrAudioAsset(
                format: CodecAudioFormat.mp3,
                bytes: Uint8List.fromList(truncatedMp3),
                name: 'trunc_mp3',
              ),
              IrAudioAsset(
                format: CodecAudioFormat.mp3,
                bytes: Uint8List.fromList(garbageMp3),
                name: 'garbage_mp3',
              ),
            ]);

          expect(
            () => MediaOptimizer.optimizeAudio(
              doc,
              format: fmt,
              bitrateKbps: 96,
              tools: tools,
            ),
            returnsNormally,
          );
          expect(doc.audioAssets[0].format, equals(CodecAudioFormat.wav));
          expect(doc.audioAssets[0].bytes, equals(truncatedWav));
          expect(doc.audioAssets[1].format, equals(CodecAudioFormat.wav));
          expect(doc.audioAssets[1].bytes, equals(garbageWav));
          expect(doc.audioAssets[2].format, equals(CodecAudioFormat.mp3));
          expect(doc.audioAssets[2].bytes, equals(truncatedMp3));
          expect(doc.audioAssets[3].format, equals(CodecAudioFormat.mp3));
          expect(doc.audioAssets[3].bytes, equals(garbageMp3));
        }
      }
    });

    test(
      '0-byte outputs from cwebp, hb-subset, and ffmpeg are rejected and preserve original assets',
      () {
        // 1) cwebp stub writes 0 bytes and exits 0 -> PNG preserved.
        final File zeroCwebp = _writePosixStubScript(
          stubDir,
          'zero_cwebp.sh',
          '''
out=""
prev=""
for arg in "\$@"; do
  if [ "\$prev" = "-o" ]; then out="\$arg"; fi
  prev="\$arg"
done
: > "\$out"
exit 0
''',
        );
        final img.Image source =
            _makeOpaqueGradientImage(width: 48, height: 48);
        final Uint8List pngBytes = Uint8List.fromList(img.encodePng(source));
        final IrDocument imgDoc = _emptyDoc()
          ..images.add(
            IrImageAsset(
              format: CodecImageFormat.png,
              width: source.width,
              height: source.height,
              bytes: Uint8List.fromList(pngBytes),
            ),
          );
        MediaOptimizer.optimizeImages(
          imgDoc,
          format: EmbeddedImageFormat.webp,
          quality: 80,
          tools: MediaOptimizerTools(
            cwebpExecutable: zeroCwebp.path,
            magickExecutable: '__missing_magick__',
          ),
        );
        expect(imgDoc.images.single.format, equals(CodecImageFormat.png));
        expect(imgDoc.images.single.bytes, equals(pngBytes));

        // 2) hb-subset stub writes 0 bytes and exits 0 -> font preserved.
        final File zeroHb = _writePosixStubScript(
          stubDir,
          'zero_hb.sh',
          '''
out=""
for arg in "\$@"; do
  case "\$arg" in
    --output-file=*) out="\${arg#--output-file=}" ;;
  esac
done
: > "\$out"
exit 0
''',
        );
        final Uint8List origFont = Uint8List(512)..[1] = 0x01;
        final IrDocument fontDoc = _emptyDoc()
          ..fonts.add(
            IrFontAsset(
              name: 'ZeroOutFont',
              bytes: Uint8List.fromList(origFont),
            ),
          )
          ..textConfigs.add(
            IrTextConfig(text: 'Hello', fontFamily: 'ZeroOutFont'),
          );
        MediaOptimizer.optimizeFonts(
          fontDoc,
          tools: MediaOptimizerTools(
            hbSubsetExecutable: zeroHb.path,
            pyftsubsetExecutable: '__missing_pyftsubset__',
          ),
        );
        expect(fontDoc.fonts.single.bytes, equals(origFont));

        // 3) ffmpeg stub writes 0 bytes and exits 0 -> audio preserved.
        final File zeroFfmpeg = _writePosixStubScript(
          stubDir,
          'zero_ffmpeg.sh',
          '''
out=""
for arg in "\$@"; do
  out="\$arg"
done
: > "\$out"
exit 0
''',
        );
        final Uint8List wav22k = _makeSineWav(sampleRate: 22050, channels: 1);
        final IrDocument mp3Doc = _emptyDoc()
          ..audioAssets.add(
            IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: Uint8List.fromList(wav22k),
            ),
          );
        MediaOptimizer.optimizeAudio(
          mp3Doc,
          format: EmbeddedAudioFormat.mp3,
          bitrateKbps: 96,
          tools: MediaOptimizerTools(ffmpegExecutable: zeroFfmpeg.path),
        );
        expect(mp3Doc.audioAssets.single.format, equals(CodecAudioFormat.wav));
        expect(mp3Doc.audioAssets.single.bytes, equals(wav22k));

        final Uint8List wav44k = _makeSineWav(sampleRate: 44100, channels: 1);
        final IrDocument oggDoc = _emptyDoc()
          ..audioAssets.add(
            IrAudioAsset(
              format: CodecAudioFormat.wav,
              bytes: Uint8List.fromList(wav44k),
            ),
          );
        MediaOptimizer.optimizeAudio(
          oggDoc,
          format: EmbeddedAudioFormat.ogg,
          bitrateKbps: 96,
          tools: MediaOptimizerTools(ffmpegExecutable: zeroFfmpeg.path),
        );
        expect(oggDoc.audioAssets.single.format, equals(CodecAudioFormat.wav));
        expect(oggDoc.audioAssets.single.bytes, equals(wav44k));
      },
      skip: Platform.isWindows
          ? 'POSIX shell stub scripts are not supported on Windows'
          : null,
    );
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
      expect(
        rivFile.existsSync(),
        isTrue,
        reason: 'Expected fixture at ${rivFile.path}',
      );
      final Uint8List raw = rivFile.readAsBytesSync();

      final CompilationResult noneRes =
          compiler.compileRive(raw, goal: OptimizationGoal.none);
      final CompilationResult sizeRes =
          compiler.compileRive(raw, goal: OptimizationGoal.size);
      expect(sizeRes.bytes.length, lessThan(noneRes.bytes.length));

      final VectorAnimationData noneData = codec.decode(noneRes.bytes);
      final VectorAnimationData sizeData = codec.decode(sizeRes.bytes);
      expect(noneData.fonts, isNotEmpty);
      expect(sizeData.fonts.length, equals(noneData.fonts.length));
      if (hasFontSubsetter) {
        final int noneFontBytes = noneData.fonts
            .fold<int>(0, (int s, FontAssetData f) => s + f.bytes.length);
        final int sizeFontBytes = sizeData.fonts
            .fold<int>(0, (int s, FontAssetData f) => s + f.bytes.length);
        expect(sizeFontBytes, lessThan(noneFontBytes));
      }
    });
  });
}
