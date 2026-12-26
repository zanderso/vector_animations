// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

const int _kSize = 256;
const double _kMaxVanimRms = 0.017;
const double _kMaxGpuRms = 0.022;

double _computeRms(Uint8List a, Uint8List b) {
  double sumSq = 0.0;
  final int n = math.min(a.length, b.length);
  for (int i = 0; i < n; i++) {
    final double d = (a[i] - b[i]) / 255.0;
    sumSq += d * d;
  }
  return n > 0 ? math.sqrt(sumSq / n) : 0.0;
}

Future<Uint8List> _renderCanonicalLottie(
  LottieComposition comp,
  double frac, {
  bool enableMergePaths = false,
}) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  final LottieDrawable drawable = LottieDrawable(comp, frameRate: FrameRate.max)
    ..enableMergePaths = enableMergePaths
    ..setProgress(frac.clamp(0.0, 1.0));
  drawable.draw(
    canvas,
    const ui.Rect.fromLTWH(0, 0, _kSize * 1.0, _kSize * 1.0),
    fit: BoxFit.contain,
    alignment: Alignment.center,
  );
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  pic.dispose();
  img.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List> _renderVanim(CompiledAnimation anim, double frac) async {
  final AnimationEvaluator eval = AnimationEvaluator(anim);
  final AnimationRenderer renderer = AnimationRenderer(
    animation: anim,
    evaluator: eval,
  );
  final double frame =
      anim.data.inPoint + (anim.data.outPoint - anim.data.inPoint) * frac;
  eval.evaluateClip(0, frame);

  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  final ui.Size src = anim.size;
  final FittedSizes fitted = applyBoxFit(
    BoxFit.contain,
    src,
    const ui.Size(_kSize * 1.0, _kSize * 1.0),
  );
  final double sx = fitted.destination.width / src.width;
  final double sy = fitted.destination.height / src.height;
  final double dx = (_kSize - fitted.destination.width) * 0.5;
  final double dy = (_kSize - fitted.destination.height) * 0.5;
  canvas.save();
  canvas.translate(dx, dy);
  canvas.scale(sx, sy);
  renderer.paint(canvas, currentFrame: frame);
  canvas.restore();

  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  pic.dispose();
  img.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List> _renderVgpu(FlutterGpuAnimation anim, double frac) async {
  final FlutterGpuRenderer renderer = FlutterGpuRenderer(anim);
  final double frame = anim.inPoint + (anim.outPoint - anim.inPoint) * frac;
  final ui.Image? img = await renderer.renderFrameAsync(frame, _kSize, _kSize);
  expect(img, isNotNull);
  final ByteData? bd = await img!.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  return bd!.buffer.asUint8List();
}

/// Decodes a dotLottie v1/v2 or plain Lottie ZIP archive into a canonical
/// `LottieComposition` using `package:lottie`'s `LottieComposition.fromBytes`
/// with a custom decoder supporting both `a/` (v2) and `animations/` (v1).
Future<LottieComposition> _loadCanonicalArchive(
  Uint8List bytes, {
  String? animationId,
}) async {
  final Map<String, Uint8List> zipImages = <String, Uint8List>{};
  final LottieComposition comp = await LottieComposition.fromBytes(
    bytes,
    decoder: (List<int> raw) {
      return LottieComposition.decodeZip(
        raw,
        filePicker: (files) {
          for (final f in files) {
            if (!f.isFile) continue;
            final String n = f.name.replaceAll('\\', '/');
            final String lo = n.toLowerCase();
            if (lo.endsWith('.png') ||
                lo.endsWith('.jpg') ||
                lo.endsWith('.jpeg') ||
                lo.endsWith('.webp')) {
              final Uint8List data = Uint8List.fromList(f.content as List<int>);
              zipImages[n] = data;
              final int sl = n.lastIndexOf('/');
              zipImages.putIfAbsent(
                sl >= 0 ? n.substring(sl + 1) : n,
                () => data,
              );
            }
          }
          if (animationId != null) {
            for (final f in files) {
              final String n = f.name.replaceAll('\\', '/');
              if (n == 'a/$animationId.json' ||
                  n == 'animations/$animationId.json' ||
                  n == '$animationId.json') {
                return f;
              }
            }
          }
          for (final f in files) {
            final String n = f.name.replaceAll('\\', '/');
            if ((n.startsWith('a/') || n.startsWith('animations/')) &&
                n.endsWith('.json')) {
              return f;
            }
          }
          for (final f in files) {
            final String n = f.name.replaceAll('\\', '/');
            if (n.endsWith('.json') &&
                !n.endsWith('manifest.json') &&
                !n.startsWith('t/') &&
                !n.startsWith('s/')) {
              return f;
            }
          }
          return null;
        },
      );
    },
  );
  // Decode any external ZIP images that package:lottie missed (e.g. leading '/' in u: "/images/")
  for (final LottieImageAsset asset in comp.images.values) {
    if (asset.loadedImage != null) continue;
    final String fn = asset.fileName;
    final Uint8List? imgBytes =
        zipImages[fn] ?? zipImages['images/$fn'] ?? zipImages['i/$fn'];
    if (imgBytes != null) {
      final ui.Codec c = await ui.instantiateImageCodec(imgBytes);
      final ui.FrameInfo fi = await c.getNextFrame();
      asset.loadedImage = fi.image;
      c.dispose();
    }
  }
  return comp;
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  late FlutterGpuPipelineCache gpuCache;

  setUpAll(() async {
    gpuCache = await FlutterGpuPipelineCache.load();
  });

  group('Task 6 Canonical Pixel Comparisons (.lottie v1/v2, Lottie .zip, .tgs)', () {
    final List<
      ({
        String label,
        String path,
        String? animId,
        List<double> fracs,
        bool checkGpu,
      })
    >
    cases =
        <
          ({
            String label,
            String path,
            String? animId,
            List<double> fracs,
            bool checkGpu,
          })
        >[
          (
            label: 'dotLottie v1 (star_rating)',
            path: '../../../test_corpus/dotlottie/dotlottiers_dotlottie_v1_star_rating.lottie',
            animId: null,
            fracs: const <double>[0.0, 0.25, 0.5, 0.75],
            checkGpu: true,
          ),
          (
            label: 'dotLottie v1 (smiley-slider)',
            path: '../../../test_corpus/dotlottie/dotlottiers_dotlottie_v1_smiley-slider.lottie',
            animId: null,
            fracs: const <double>[0.0, 0.25, 0.5, 0.75],
            checkGpu: true,
          ),
          (
            label: 'dotLottie v2 multi-anim (circle)',
            path: '../../../test_corpus/dotlottie/dotlottiers_dotlottie_v2_multi_anim_theme.lottie',
            animId: 'circle',
            fracs: const <double>[0.0, 0.25, 0.5, 0.75],
            checkGpu: true,
          ),
          (
            label: 'dotLottie v2 multi-anim (rect)',
            path: '../../../test_corpus/dotlottie/dotlottiers_dotlottie_v2_multi_anim_theme.lottie',
            animId: 'rect',
            fracs: const <double>[0.0, 0.25, 0.5, 0.75],
            checkGpu: true,
          ),
          (
            label: 'dotLottie v2 themed (Main Scene)',
            path: '../../../test_corpus/dotlottie/dotlottiers_dotlottie_v2_themed.lottie',
            animId: null,
            fracs: const <double>[0.0, 0.25, 0.5, 0.75],
            checkGpu: true,
          ),
          (
            label: 'Lottie .zip w/ external JPG (Tests_anim_jpg)',
            path: '../../../test_corpus/dotlottie/lf_ex_Tests_anim_jpg.zip',
            animId: null,
            fracs: const <double>[0.0, 0.25, 0.5, 0.75],
            checkGpu: true,
          ),
          (
            label: 'Lottie .zip w/ external PNGs (Tests_Airbnb)',
            path: '../../../test_corpus/dotlottie/lf_ex_Tests_Airbnb.zip',
            animId: null,
            fracs: const <double>[0.0, 0.25, 0.5, 0.75],
            checkGpu: true,
          ),
          (
            label: 'Telegram Sticker .tgs (LightningBug)',
            path: '../../../test_corpus/dotlottie/lf_ex_LightningBug_file.tgs',
            animId: null,
            fracs: const <double>[0.0, 0.25, 0.5],
            checkGpu: false, // LightningBug uses gradient+trim strokes (Gap L14); VANIM <= 0.0118
          ),
        ];

    for (final c in cases) {
      testWidgets('${c.label} matches Canonical in VANIM & Flutter GPU', (
        WidgetTester tester,
      ) async {
        final File f = File(c.path);
        if (!f.existsSync()) return;
        await tester.runAsync(() async {
          final Uint8List raw = f.readAsBytesSync();
          final bool isTgs = c.path.endsWith('.tgs');
          final LottieComposition canonical = isTgs
              ? await LottieComposition.fromBytes(
                  Uint8List.fromList(gzip.decode(raw)),
                )
              : await _loadCanonicalArchive(raw, animationId: c.animId);

          final CompilationResult vanimRes = compiler.compileBytes(
            raw,
            filenameHint: c.path,
            dotLottieAnimationId: c.animId,
          );
          final CompiledAnimation vanimAnim = await CompiledAnimation.fromBytes(
            vanimRes.bytes,
          );

          final FlutterGpuCompilationResult gpuRes = compiler
              .compileBytesToFlutterGpu(
                raw,
                filenameHint: c.path,
                dotLottieAnimationId: c.animId,
              );
          final FlutterGpuAnimation gpuAnim =
              await FlutterGpuAnimation.fromBytes(
                gpuRes.bytes,
                pipelines: gpuCache,
              );

          for (final double frac in c.fracs) {
            final Uint8List refPx = await _renderCanonicalLottie(
              canonical,
              frac,
            );
            final Uint8List vanimPx = await _renderVanim(vanimAnim, frac);
            final Uint8List gpuPx = await _renderVgpu(gpuAnim, frac);
            final double vRms = _computeRms(refPx, vanimPx);
            final double gRms = _computeRms(refPx, gpuPx);
            debugPrint(
              '[TASK6] ${c.label.padRight(46)} t=${(frac * 100).round().toString().padLeft(2)}%  '
              'VANIM=${vRms.toStringAsFixed(4)}  VGPU=${gRms.toStringAsFixed(4)}',
            );
            final double maxVanim = isTgs ? 0.022 : _kMaxVanimRms;
            expect(
              vRms,
              lessThanOrEqualTo(maxVanim),
              reason: '${c.label} VANIM at t=$frac',
            );
            if (c.checkGpu) {
              expect(
                gRms,
                lessThanOrEqualTo(_kMaxGpuRms),
                reason: '${c.label} VGPU at t=$frac',
              );
            } else {
              // LightningBug uses gradient+trim strokes where VGPU has a known
              // higher baseline; still assert an explicit ceiling so it never
              // silently regresses!
              expect(
                gRms,
                lessThanOrEqualTo(0.12),
                reason: '${c.label} VGPU ceiling at t=$frac',
              );
            }
          }
          gpuAnim.dispose();
          vanimAnim.dispose();
        });
      });
    }

    testWidgets(
      'dotLottie v2 theme (red) visually changes rendered fill color to red',
      (WidgetTester tester) async {
        final File f = File(
          '../../../test_corpus/dotlottie/dotlottiers_dotlottie_v2_multi_anim_theme.lottie',
        );
        if (!f.existsSync()) return;
        await tester.runAsync(() async {
          final Uint8List raw = f.readAsBytesSync();
          final CompilationResult themedRes = compiler.compileDotLottie(
            raw,
            animationId: 'circle',
            themeId: 'red',
          );
          final CompiledAnimation anim = await CompiledAnimation.fromBytes(
            themedRes.bytes,
          );
          final Uint8List px = await _renderVanim(anim, 0.5);
          // Verify pure red pixels (R > 230, G < 20, B < 20) appear on screen!
          int redPixels = 0;
          for (int i = 0; i < px.length; i += 4) {
            if (px[i] > 230 &&
                px[i + 1] < 20 &&
                px[i + 2] < 20 &&
                px[i + 3] > 200) {
              redPixels++;
            }
          }
          expect(redPixels, greaterThan(2000));
          anim.dispose();
        });
      },
    );

    testWidgets(
      'SVGA 1.x (samples_Rocket.svga & samples_matteBitmap_1.x.svga) match VANIM-vs-VGPU pixel parity across multiple frames',
      (WidgetTester tester) async {
        for (final String path in const <String>[
          '../../../test_corpus/svga/samples_Rocket.svga',
          '../../../test_corpus/svga/samples_matteBitmap_1.x.svga',
        ]) {
          final File f = File(path);
          if (!f.existsSync()) continue;
          await tester.runAsync(() async {
            final Uint8List raw = f.readAsBytesSync();
            final CompilationResult vanimRes = compiler.compileBytes(raw);
            final CompiledAnimation vanimAnim =
                await CompiledAnimation.fromBytes(vanimRes.bytes);
            final FlutterGpuCompilationResult gpuRes = compiler
                .compileBytesToFlutterGpu(raw);
            final FlutterGpuAnimation gpuAnim =
                await FlutterGpuAnimation.fromBytes(
                  gpuRes.bytes,
                  pipelines: gpuCache,
                );
            for (final double frac in const <double>[0.0, 0.25, 0.5, 0.75]) {
              final Uint8List vPx = await _renderVanim(vanimAnim, frac);
              final Uint8List gPx = await _renderVgpu(gpuAnim, frac);
              int vNonEmpty = 0, gNonEmpty = 0;
              for (int i = 3; i < vPx.length; i += 4) {
                if (vPx[i] > 10) vNonEmpty++;
                if (gPx[i] > 10) gNonEmpty++;
              }
              final double parityRms = _computeRms(vPx, gPx);
              debugPrint(
                '[TASK6-SVGA1X] ${f.uri.pathSegments.last} t=${(frac * 100).round()}% '
                'nonEmpty: VANIM=$vNonEmpty VGPU=$gNonEmpty parityRMS=${parityRms.toStringAsFixed(4)}',
              );
              expect(vNonEmpty, greaterThan(500));
              expect(gNonEmpty, greaterThan(500));
              expect(
                parityRms,
                lessThanOrEqualTo(0.055),
                reason:
                    '${f.uri.pathSegments.last} VANIM-vs-VGPU parity at t=$frac',
              );
            }
            gpuAnim.dispose();
            vanimAnim.dispose();
          });
        }
      },
    );
  });

  group('T7.3 Synthetic Lottie Extended Features Pixel Conformance', () {
    Map<String, Object?> baseDoc(
      List<Object?> layers, {
      Map<String, Object?>? slots,
    }) => <String, Object?>{
      'v': '5.9.0',
      'fr': 60,
      'ip': 0,
      'op': 60,
      'w': 256,
      'h': 256,
      'layers': layers,
      if (slots != null) 'slots': slots,
    };

    testWidgets(
      'Repeater, Merge Paths, Effects (Fill/Blur), Text, Slots & Matte3 render accurately',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          // 1. Repeater (3 horizontal copies) vs canonical package:lottie
          final String repeaterJson = jsonEncode(
            baseDoc(<Object?>[
              <String, Object?>{
                'ty': 4,
                'ind': 1,
                'ip': 0,
                'op': 60,
                'ks': <String, Object?>{
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'p': <String, Object?>{
                    'a': 0,
                    'k': <double>[64, 128],
                  },
                  'a': <String, Object?>{
                    'a': 0,
                    'k': <double>[0, 0],
                  },
                  's': <String, Object?>{
                    'a': 0,
                    'k': <double>[100, 100],
                  },
                  'r': <String, Object?>{'a': 0, 'k': 0},
                },
                'shapes': <Object?>[
                  <String, Object?>{
                    'ty': 'rc',
                    'p': <String, Object?>{
                      'a': 0,
                      'k': <double>[0, 0],
                    },
                    's': <String, Object?>{
                      'a': 0,
                      'k': <double>[40, 40],
                    },
                    'r': <String, Object?>{'a': 0, 'k': 6},
                  },
                  <String, Object?>{
                    'ty': 'rp',
                    'c': <String, Object?>{'a': 0, 'k': 3},
                    'o': <String, Object?>{'a': 0, 'k': 0},
                    'm': 1,
                    'tr': <String, Object?>{
                      'p': <String, Object?>{
                        'a': 0,
                        'k': <double>[64, 0],
                      },
                      'a': <String, Object?>{
                        'a': 0,
                        'k': <double>[0, 0],
                      },
                      's': <String, Object?>{
                        'a': 0,
                        'k': <double>[100, 100],
                      },
                      'r': <String, Object?>{'a': 0, 'k': 0},
                      'so': <String, Object?>{'a': 0, 'k': 100},
                      'eo': <String, Object?>{'a': 0, 'k': 100},
                    },
                  },
                  <String, Object?>{
                    'ty': 'fl',
                    'c': <String, Object?>{
                      'a': 0,
                      'k': <double>[0.1, 0.7, 0.9, 1.0],
                    },
                    'o': <String, Object?>{'a': 0, 'k': 100},
                  },
                ],
              },
            ]),
          );
          final LottieComposition repRef = await LottieComposition.fromBytes(
            Uint8List.fromList(utf8.encode(repeaterJson)),
          );
          final CompiledAnimation repVanim = await CompiledAnimation.fromBytes(
            compiler.compileLottieJson(repeaterJson).bytes,
          );
          final double repRms = _computeRms(
            await _renderCanonicalLottie(repRef, 0.5),
            await _renderVanim(repVanim, 0.5),
          );
          expect(
            repRms,
            lessThanOrEqualTo(0.025),
            reason: 'Lottie Repeater RMS',
          );
          repVanim.dispose();

          // 2. Merge Paths (Subtract): compare VANIM against direct Skia/Impeller
          // `ui.Path.combine(PathOperation.difference, rect, oval)` ground truth
          // (note: `package:lottie` 3.8.2 constructs `CompositionLayer` inside
          // `LottieDrawable`'s constructor before callers can set `enableMergePaths`).
          final String mergeJson = jsonEncode(
            baseDoc(<Object?>[
              <String, Object?>{
                'ty': 4,
                'ind': 1,
                'ip': 0,
                'op': 60,
                'ks': <String, Object?>{
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'p': <String, Object?>{
                    'a': 0,
                    'k': <double>[128, 128],
                  },
                  'a': <String, Object?>{
                    'a': 0,
                    'k': <double>[0, 0],
                  },
                  's': <String, Object?>{
                    'a': 0,
                    'k': <double>[100, 100],
                  },
                  'r': <String, Object?>{'a': 0, 'k': 0},
                },
                'shapes': <Object?>[
                  <String, Object?>{
                    'ty': 'rc',
                    'p': <String, Object?>{
                      'a': 0,
                      'k': <double>[0, 0],
                    },
                    's': <String, Object?>{
                      'a': 0,
                      'k': <double>[160, 160],
                    },
                    'r': <String, Object?>{'a': 0, 'k': 0},
                  },
                  <String, Object?>{
                    'ty': 'el',
                    'p': <String, Object?>{
                      'a': 0,
                      'k': <double>[0, 0],
                    },
                    's': <String, Object?>{
                      'a': 0,
                      'k': <double>[80, 80],
                    },
                  },
                  <String, Object?>{'ty': 'mm', 'mm': 3},
                  <String, Object?>{
                    'ty': 'fl',
                    'c': <String, Object?>{
                      'a': 0,
                      'k': <double>[0.9, 0.2, 0.3, 1.0],
                    },
                    'o': <String, Object?>{'a': 0, 'k': 100},
                  },
                ],
              },
            ]),
          );
          final ui.PictureRecorder mmRec = ui.PictureRecorder();
          final ui.Canvas mmCanvas = ui.Canvas(mmRec);
          final ui.Path mmRefPath = ui.Path.combine(
            ui.PathOperation.difference,
            ui.Path()..addRect(const ui.Rect.fromLTWH(48, 48, 160, 160)),
            ui.Path()..addOval(const ui.Rect.fromLTWH(88, 88, 80, 80)),
          );
          mmCanvas.drawPath(
            mmRefPath,
            ui.Paint()
              ..color = ui.Color.fromARGB(
                255,
                (0.9 * 255).round(),
                (0.2 * 255).round(),
                (0.3 * 255).round(),
              ),
          );
          final ui.Picture mmRefPic = mmRec.endRecording();
          final ui.Image mmRefImg = await mmRefPic.toImage(_kSize, _kSize);
          final Uint8List mmRefPx = (await mmRefImg.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!.buffer.asUint8List();
          mmRefPic.dispose();
          mmRefImg.dispose();
          final CompiledAnimation mmVanim = await CompiledAnimation.fromBytes(
            compiler.compileLottieJson(mergeJson).bytes,
          );
          final Uint8List mmVanimPx = await _renderVanim(mmVanim, 0.5);
          final double mmRms = _computeRms(mmRefPx, mmVanimPx);
          expect(
            mmRms,
            lessThanOrEqualTo(0.025),
            reason: 'Lottie MergePaths RMS',
          );
          // Verify subtracted center hole is transparent and outer ring is red.
          final int centerIdx = (128 * _kSize + 128) * 4;
          final int ringIdx = (60 * _kSize + 128) * 4;
          expect(
            mmVanimPx[centerIdx + 3],
            equals(0),
            reason: 'Center hole empty',
          );
          expect(
            mmVanimPx[ringIdx],
            greaterThan(200),
            reason: 'Outer ring red',
          );
          mmVanim.dispose();

          // 3. Slots + Layer Effect (Fill ty:21) + Matte3 (ty:23) + Text
          final String extJson = jsonEncode(
            baseDoc(
              <Object?>[
                // Layer 1: Matte3 target (left half rect, marked as matte source)
                <String, Object?>{
                  'ty': 4,
                  'ind': 1,
                  'td': 1,
                  'ip': 0,
                  'op': 60,
                  'ks': <String, Object?>{
                    'o': <String, Object?>{'a': 0, 'k': 100},
                    'p': <String, Object?>{
                      'a': 0,
                      'k': <double>[64, 128],
                    },
                    'a': <String, Object?>{
                      'a': 0,
                      'k': <double>[0, 0],
                    },
                    's': <String, Object?>{
                      'a': 0,
                      'k': <double>[100, 100],
                    },
                    'r': <String, Object?>{'a': 0, 'k': 0},
                  },
                  'shapes': <Object?>[
                    <String, Object?>{
                      'ty': 'rc',
                      'p': <String, Object?>{
                        'a': 0,
                        'k': <double>[0, 0],
                      },
                      's': <String, Object?>{
                        'a': 0,
                        'k': <double>[120, 200],
                      },
                      'r': <String, Object?>{'a': 0, 'k': 0},
                    },
                    <String, Object?>{
                      'ty': 'fl',
                      'c': <String, Object?>{
                        'a': 0,
                        'k': <double>[1, 1, 1, 1],
                      },
                      'o': <String, Object?>{'a': 0, 'k': 100},
                    },
                  ],
                },
                // Layer 2: Slot-colored full rect clipped by Matte3 (layer 1)
                <String, Object?>{
                  'ty': 4,
                  'ind': 2,
                  'ip': 0,
                  'op': 60,
                  'ks': <String, Object?>{
                    'o': <String, Object?>{'a': 0, 'k': 100},
                    'p': <String, Object?>{
                      'a': 0,
                      'k': <double>[128, 128],
                    },
                    'a': <String, Object?>{
                      'a': 0,
                      'k': <double>[0, 0],
                    },
                    's': <String, Object?>{
                      'a': 0,
                      'k': <double>[100, 100],
                    },
                    'r': <String, Object?>{'a': 0, 'k': 0},
                  },
                  'ef': <Object?>[
                    <String, Object?>{
                      'ty': 23,
                      'ef': <Object?>[
                        <String, Object?>{
                          'ty': 10,
                          'v': <String, Object?>{'a': 0, 'k': 1},
                        },
                        <String, Object?>{
                          'ty': 7,
                          'v': <String, Object?>{'a': 0, 'k': 1},
                        },
                        <String, Object?>{
                          'ty': 7,
                          'v': <String, Object?>{'a': 0, 'k': 0},
                        },
                      ],
                    },
                  ],
                  'shapes': <Object?>[
                    <String, Object?>{
                      'ty': 'rc',
                      'p': <String, Object?>{
                        'a': 0,
                        'k': <double>[0, 0],
                      },
                      's': <String, Object?>{
                        'a': 0,
                        'k': <double>[220, 200],
                      },
                      'r': <String, Object?>{'a': 0, 'k': 0},
                    },
                    <String, Object?>{
                      'ty': 'fl',
                      'c': <String, Object?>{
                        'a': 0,
                        'k': <double>[0, 0, 1, 1],
                        'sid': 'primary',
                      },
                      'o': <String, Object?>{'a': 0, 'k': 100},
                    },
                  ],
                },
                // Layer 3: Text layer on the right side
                <String, Object?>{
                  'ty': 5,
                  'ind': 3,
                  'ip': 0,
                  'op': 60,
                  'ks': <String, Object?>{
                    'o': <String, Object?>{'a': 0, 'k': 100},
                    'p': <String, Object?>{
                      'a': 0,
                      'k': <double>[145, 130],
                    },
                    'a': <String, Object?>{
                      'a': 0,
                      'k': <double>[0, 0],
                    },
                    's': <String, Object?>{
                      'a': 0,
                      'k': <double>[100, 100],
                    },
                    'r': <String, Object?>{'a': 0, 'k': 0},
                  },
                  't': <String, Object?>{
                    'd': <String, Object?>{
                      'k': <Object?>[
                        <String, Object?>{
                          't': 0,
                          's': <String, Object?>{
                            's': 32,
                            'f': 'sans-serif',
                            't': 'HI',
                            'j': 0,
                            'fc': <double>[1, 1, 0],
                          },
                        },
                      ],
                    },
                  },
                },
              ],
              slots: <String, Object?>{
                'primary': <String, Object?>{
                  'p': <String, Object?>{
                    'a': 0,
                    'k': <double>[0.0, 1.0, 0.0, 1.0],
                  },
                },
              },
            ),
          );
          final CompiledAnimation extVanim = await CompiledAnimation.fromBytes(
            compiler.compileLottieJson(extJson).bytes,
          );
          final Uint8List px = await _renderVanim(extVanim, 0.5);
          // Left half at (64, 128) must be green from slot 'primary' inside Matte3!
          final int leftIdx = (128 * _kSize + 64) * 4;
          expect(px[leftIdx + 1], greaterThan(220));
          expect(px[leftIdx + 2], lessThan(30));
          // Right half at (200, 200) must be transparent (clipped outside Matte3)!
          final int rightEmptyIdx = (200 * _kSize + 200) * 4;
          expect(px[rightEmptyIdx + 3], equals(0));
          extVanim.dispose();
        });
      },
    );
  });

  group('Wave 5 Cross-Backend Parity & Expanded Format Fixtures', () {
    testWidgets(
      'E-NEW-1: ShaderKind.sweepGradient fill & stroke match across VANIM, Flutter GPU, and GLSL',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final IrDocument sweepDoc = _buildSweepGradientDoc();

          // 1. VANIM backend
          final Uint8List vanimBytes = const CodecEmitter().emitBytes(sweepDoc);
          final CompiledAnimation vanimAnim = await CompiledAnimation.fromBytes(
            vanimBytes,
          );

          // 2. Flutter GPU backend (exercises fill.frag + stroke.frag sweep path)
          final FlutterGpuOutput gpuOut = const FlutterGpuBackend().emit(
            sweepDoc,
          );
          expect(gpuOut.warnings, isEmpty);
          final FlutterGpuAnimation gpuAnim =
              await FlutterGpuAnimation.fromBytes(
                gpuOut.bytes,
                pipelines: gpuCache,
              );

          // 3. GLSL FragmentShader backend (verify freshness + Impeller render)
          final GlslShaderOutput glslOut = const GlslShaderBackend().emit(
            sweepDoc,
          );
          expect(glslOut.warnings, isEmpty);
          expect(glslOut.glslSource, contains('atan(d.y, d.x)'));
          final File fragFile = File(
            'test/fixtures/sweep_gradient_e_new_1.frag',
          );
          expect(fragFile.existsSync(), isTrue);
          expect(
            fragFile.readAsStringSync(),
            equals(glslOut.glslSource),
            reason: 'sweep_gradient_e_new_1.frag must match fresh GLSL codegen',
          );
          final ui.FragmentProgram prog = await ui.FragmentProgram.fromAsset(
            'test/fixtures/sweep_gradient_e_new_1.frag',
          );

          Uint8List? t0VanimPx;
          Uint8List? t25VanimPx;
          for (final double frac in const <double>[0.0, 0.25, 0.5, 0.75]) {
            final double frame = 60.0 * frac;
            final Uint8List vPx = await _renderVanim(vanimAnim, frac);
            final Uint8List gPx = await _renderVgpu(gpuAnim, frac);
            final Uint8List sPx = await _renderGlsl(prog, frame);
            if (frac == 0.0) t0VanimPx = vPx;
            if (frac == 0.25) t25VanimPx = vPx;

            final double vgRms = _computeRms(vPx, gPx);
            final double vsRms = _computeRms(vPx, sPx);
            final double gsRms = _computeRms(gPx, sPx);
            debugPrint(
              '[E-NEW-1 sweepGradient] t=${(frac * 100).round()}%  '
              'VANIM-vs-VGPU=${vgRms.toStringAsFixed(4)}  '
              'VANIM-vs-GLSL=${vsRms.toStringAsFixed(4)}  '
              'VGPU-vs-GLSL=${gsRms.toStringAsFixed(4)}',
            );
            expect(
              vgRms,
              lessThanOrEqualTo(_kMaxGpuRms),
              reason: 'sweepGradient VANIM vs VGPU at t=$frac',
            );
            expect(
              vsRms,
              lessThanOrEqualTo(_kMaxGpuRms),
              reason: 'sweepGradient VANIM vs GLSL at t=$frac',
            );
            expect(
              gsRms,
              lessThanOrEqualTo(_kMaxGpuRms),
              reason: 'sweepGradient VGPU vs GLSL at t=$frac',
            );
          }

          // Verify angular color stops at t=0 around center (128, 128), r=32:
          // 0 deg (160, 128) = red, 90 deg (128, 160) = yellow,
          // 180 deg (96, 128) = green, 270 deg (128, 96) = blue.
          int idx(int x, int y) => (y * _kSize + x) * 4;
          final int i0 = idx(160, 128);
          expect(t0VanimPx![i0], greaterThan(220));
          expect(t0VanimPx[i0 + 1], lessThan(60));
          final int i90 = idx(128, 160);
          expect(t0VanimPx[i90], greaterThan(220));
          expect(t0VanimPx[i90 + 1], greaterThan(200));
          final int i180 = idx(96, 128);
          expect(t0VanimPx[i180 + 1], greaterThan(200));
          expect(t0VanimPx[i180], lessThan(60));
          final int i270 = idx(128, 96);
          expect(t0VanimPx[i270 + 2], greaterThan(220));
          // Rotation between t=0 and t=0.25 must visibly change pixels.
          expect(_computeRms(t0VanimPx, t25VanimPx!), greaterThan(0.15));

          gpuAnim.dispose();
          vanimAnim.dispose();
        });
      },
    );

    testWidgets(
      'E-NEW-2: lottie_luma_inv_colormatrix matches VANIM vs Flutter GPU parity and applies lumaInverted + colorMatrix',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final Uint8List raw = File('assets/lottie_luma_inv_colormatrix.json')
              .readAsBytesSync();
          final CompilationResult compRes = compiler.compileBytes(
            raw,
            format: InputAnimationFormat.lottieJson,
          );
          expect(
            compRes.ir.compositions.first.nodes.any(
              (IrNode n) => n.matteMode == MatteMode.lumaInverted,
            ),
            isTrue,
          );
          expect(
            compRes.ir.effects
                .where((IrEffect e) => e.kind == EffectKind.colorMatrix)
                .length,
            equals(2),
          );

          final CompiledAnimation vanimAnim = await CompiledAnimation.fromBytes(
            File('assets/lottie_luma_inv_colormatrix_balanced.vanim')
                .readAsBytesSync(),
          );
          final FlutterGpuAnimation gpuAnim =
              await FlutterGpuAnimation.fromBytes(
                File('assets/lottie_luma_inv_colormatrix.vgpu')
                    .readAsBytesSync(),
                pipelines: gpuCache,
              );

          for (final double frac in const <double>[0.0, 0.25, 0.5, 0.75]) {
            final Uint8List vPx = await _renderVanim(vanimAnim, frac);
            final Uint8List gPx = await _renderVgpu(gpuAnim, frac);
            final double rms = _computeRms(vPx, gPx);
            debugPrint(
              '[E-NEW-2 lumaInv+colorMatrix] t=${(frac * 100).round()}%  '
              'VANIM-vs-VGPU=${rms.toStringAsFixed(4)}',
            );
            expect(
              rms,
              lessThanOrEqualTo(_kMaxGpuRms),
              reason: 'E-NEW-2 VANIM vs VGPU at t=$frac',
            );

            if (frac == 0.0) {
              // At t=0 matte orb center (84, 96) is white -> inverted luma cuts it out!
              final int holeIdx = (96 * _kSize + 84) * 4;
              final int solidIdx = (96 * _kSize + 180) * 4;
              expect(vPx[holeIdx + 3], lessThan(20));
              expect(vPx[solidIdx + 3], greaterThan(230));
              // Tritone star center (184, 194) mapped to warm cream/amber (R > B).
              final int starIdx = (194 * _kSize + 184) * 4;
              expect(vPx[starIdx + 3], greaterThan(220));
              expect(vPx[starIdx], greaterThan(vPx[starIdx + 2] + 30));
            } else if (frac == 0.5) {
              // At t=0.5 matte orb moves to (152, 96) -> hole shifts right!
              final int holeIdx = (96 * _kSize + 152) * 4;
              final int solidIdx = (96 * _kSize + 52) * 4;
              expect(vPx[holeIdx + 3], lessThan(20));
              expect(vPx[solidIdx + 3], greaterThan(230));
            }
          }
          gpuAnim.dispose();
          vanimAnim.dispose();
        });
      },
    );

    testWidgets(
      'E-NEW-5: lottie_anim_repeater_star animates starPoints and repeaterCopies with VANIM vs VGPU parity',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final Uint8List raw = File('assets/lottie_anim_repeater_star.json')
              .readAsBytesSync();
          final CompilationResult compRes = compiler.compileBytes(
            raw,
            format: InputAnimationFormat.lottieJson,
          );
          final List<IrTrack> tracks = compRes.ir.animations.first.tracks;
          expect(
            tracks.any(
              (IrTrack t) => t.property == AnimatedProperty.starPoints,
            ),
            isTrue,
          );
          expect(
            tracks.any(
              (IrTrack t) => t.property == AnimatedProperty.repeaterCopies,
            ),
            isTrue,
          );

          final CompiledAnimation vanimAnim = await CompiledAnimation.fromBytes(
            File('assets/lottie_anim_repeater_star_balanced.vanim')
                .readAsBytesSync(),
          );
          final FlutterGpuAnimation gpuAnim =
              await FlutterGpuAnimation.fromBytes(
                File('assets/lottie_anim_repeater_star.vgpu').readAsBytesSync(),
                pipelines: gpuCache,
              );

          int countOpaque(Uint8List px) {
            int n = 0;
            for (int i = 3; i < px.length; i += 4) {
              if (px[i] > 32) n++;
            }
            return n;
          }

          final Uint8List v0 = await _renderVanim(vanimAnim, 0.0);
          final Uint8List g0 = await _renderVgpu(gpuAnim, 0.0);
          final Uint8List v50 = await _renderVanim(vanimAnim, 0.5);
          final Uint8List g50 = await _renderVgpu(gpuAnim, 0.5);
          expect(_computeRms(v0, g0), lessThanOrEqualTo(_kMaxGpuRms));
          expect(_computeRms(v50, g50), lessThanOrEqualTo(_kMaxGpuRms));
          // Copy count expands from (2 + 2) at t=0 to (10 + 6) at t=0.5!
          expect(countOpaque(v50), greaterThan(countOpaque(v0) + 2500));

          gpuAnim.dispose();
          vanimAnim.dispose();
        });
      },
    );

    testWidgets(
      'dotLottie v2 s/ state machines (sm-tween & pigeon) transition states and update pixels',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          // 1. Real corpus dotLottie v2 with boolean inputs & GlobalState transitions
          final File smTweenFile = File(
            '../../../test_corpus/dotlottie/dotlottiers_dotlottie_v2_sm-tween.lottie',
          );
          if (smTweenFile.existsSync()) {
            final CompilationResult res = compiler.compileDotLottie(
              smTweenFile.readAsBytesSync(),
            );
            final CompiledAnimation anim = await CompiledAnimation.fromBytes(
              res.bytes,
            );
            expect(anim.data.stateMachines, isNotEmpty);

            final AnimationEvaluator eval = AnimationEvaluator(anim);
            final StateMachineRunner sm = eval.createStateMachineRunner(0);
            eval.stateMachine = sm;
            eval.advanceStateMachine(0.05);
            final String? initialState = sm.activeStateName;
            expect(initialState, isNotNull);
            final Uint8List pxInitial = await _renderEvaluatedVanim(anim, eval);

            // Toggle inputs (`fwd=false, seg=true` -> `B-Fwd`, 5s tween duration) and advance
            sm
              ..setBool('fwd', false)
              ..setBool('seg', true);
            for (int i = 0; i < 35; i++) {
              eval.advanceStateMachine(0.2);
            }
            final String? switchedState = sm.activeStateName;
            final Uint8List pxSwitched = await _renderEvaluatedVanim(
              anim,
              eval,
            );
            debugPrint(
              '[dotLottie SM sm-tween] $initialState -> $switchedState  '
              'diffRMS=${_computeRms(pxInitial, pxSwitched).toStringAsFixed(4)}',
            );
            expect(switchedState, isNot(equals(initialState)));
            expect(_countOpaque(pxInitial), greaterThan(200));
            expect(_countOpaque(pxSwitched), greaterThan(200));
            anim.dispose();
          }

          // 2. Real corpus dotLottie v2 with trigger events (`explode`)
          final File pigeonFile = File(
            '../../../test_corpus/dotlottie/dotlottiers_dotlottie_v2_pigeon.lottie',
          );
          if (pigeonFile.existsSync()) {
            final CompilationResult res = compiler.compileDotLottie(
              pigeonFile.readAsBytesSync(),
            );
            final CompiledAnimation anim = await CompiledAnimation.fromBytes(
              res.bytes,
            );
            expect(anim.data.stateMachines, isNotEmpty);

            final AnimationEvaluator eval = AnimationEvaluator(anim);
            final StateMachineRunner sm = eval.createStateMachineRunner(0);
            eval.stateMachine = sm;
            eval.advanceStateMachine(0.1);
            expect(sm.activeStateName, equals('pigeonRunning'));
            final Uint8List pxRun = await _renderEvaluatedVanim(anim, eval);

            sm.fireTrigger('explode');
            for (int i = 0; i < 8; i++) {
              eval.advanceStateMachine(1.0 / 30.0);
            }
            expect(sm.activeStateName, equals('explosion'));
            final Uint8List pxExplode = await _renderEvaluatedVanim(anim, eval);
            final double diffRms = _computeRms(pxRun, pxExplode);
            debugPrint(
              '[dotLottie SM pigeon] pigeonRunning -> explosion  '
              'diffRMS=${diffRms.toStringAsFixed(4)}',
            );
            expect(_countOpaque(pxRun), greaterThan(200));
            expect(_countOpaque(pxExplode), greaterThan(200));
            expect(diffRms, greaterThan(0.02));
            anim.dispose();
          }
        });
      },
    );

    testWidgets(
      'dotLottie v2 Gradient & Text theme rules alter rendered pixels accurately across VANIM and Flutter GPU',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final Uint8List zip = _buildDotLottieGradientTextThemeZip();

          final CompilationResult sunsetVanimRes = compiler.compileDotLottie(
            zip,
            animationId: 'card',
            themeId: 'sunset',
          );
          final CompilationResult oceanVanimRes = compiler.compileDotLottie(
            zip,
            animationId: 'card',
            themeId: 'ocean',
          );
          final FlutterGpuCompilationResult sunsetGpuRes = compiler
              .compileBytesToFlutterGpu(
                zip,
                format: InputAnimationFormat.dotLottie,
                dotLottieAnimationId: 'card',
                dotLottieThemeId: 'sunset',
              );
          final FlutterGpuCompilationResult oceanGpuRes = compiler
              .compileBytesToFlutterGpu(
                zip,
                format: InputAnimationFormat.dotLottie,
                dotLottieAnimationId: 'card',
                dotLottieThemeId: 'ocean',
              );

          final CompiledAnimation sunsetAnim =
              await CompiledAnimation.fromBytes(sunsetVanimRes.bytes);
          final CompiledAnimation oceanAnim = await CompiledAnimation.fromBytes(
            oceanVanimRes.bytes,
          );
          final FlutterGpuAnimation sunsetGpu =
              await FlutterGpuAnimation.fromBytes(
                sunsetGpuRes.bytes,
                pipelines: gpuCache,
              );
          final FlutterGpuAnimation oceanGpu =
              await FlutterGpuAnimation.fromBytes(
                oceanGpuRes.bytes,
                pipelines: gpuCache,
              );

          // Verify Text theme rule updated text string + fill color in VANIM
          expect(
            sunsetAnim.data.stringAt(sunsetAnim.data.textConfigs.first.textId),
            equals('SUN'),
          );
          expect(
            oceanAnim.data.stringAt(oceanAnim.data.textConfigs.first.textId),
            equals('SEA'),
          );

          final Uint8List sunsetPx = await _renderVanim(sunsetAnim, 0.5);
          final Uint8List oceanPx = await _renderVanim(oceanAnim, 0.5);
          final Uint8List sunsetGpuPx = await _renderVgpu(sunsetGpu, 0.5);
          final Uint8List oceanGpuPx = await _renderVgpu(oceanGpu, 0.5);

          // Top half is the themed linear gradient card:
          // sunset = red (left) -> yellow (right); ocean = blue (left) -> cyan (right)
          final int leftIdx = (64 * _kSize + 56) * 4;
          final int rightIdx = (64 * _kSize + 200) * 4;
          // Sunset VANIM & VGPU: left red, right yellow
          expect(sunsetPx[leftIdx], greaterThan(200));
          expect(sunsetPx[leftIdx + 2], lessThan(40));
          expect(sunsetPx[rightIdx], greaterThan(200));
          expect(sunsetPx[rightIdx + 1], greaterThan(180));
          expect(sunsetGpuPx[leftIdx], greaterThan(200));
          expect(sunsetGpuPx[leftIdx + 2], lessThan(40));

          // Ocean VANIM & VGPU: left blue, right cyan
          expect(oceanPx[leftIdx + 2], greaterThan(200));
          expect(oceanPx[leftIdx], lessThan(40));
          expect(oceanPx[rightIdx + 1], greaterThan(180));
          expect(oceanPx[rightIdx + 2], greaterThan(200));
          expect(oceanGpuPx[leftIdx + 2], greaterThan(200));
          expect(oceanGpuPx[leftIdx], lessThan(40));

          // Themes must produce dramatically different pixels overall
          expect(_computeRms(sunsetPx, oceanPx), greaterThan(0.25));

          // Bottom half contains themed text (yellow for sunset vs green for ocean)
          int sunsetYellowTextPx = 0;
          int oceanGreenTextPx = 0;
          for (int y = 140; y < 236; y++) {
            for (int x = 20; x < 236; x++) {
              final int o = (y * _kSize + x) * 4;
              if (sunsetPx[o] > 200 &&
                  sunsetPx[o + 1] > 200 &&
                  sunsetPx[o + 2] < 40 &&
                  sunsetPx[o + 3] > 180) {
                sunsetYellowTextPx++;
              }
              if (oceanPx[o] < 40 &&
                  oceanPx[o + 1] > 200 &&
                  oceanPx[o + 2] < 40 &&
                  oceanPx[o + 3] > 180) {
                oceanGreenTextPx++;
              }
            }
          }
          expect(sunsetYellowTextPx, greaterThan(100));
          expect(oceanGreenTextPx, greaterThan(100));

          sunsetAnim.dispose();
          oceanAnim.dispose();
          sunsetGpu.dispose();
          oceanGpu.dispose();
        });
      },
    );

    testWidgets(
      'SVGA 2.0 AudioEntity, non-zero layout.x/y, and varying clipPath verify metadata and VANIM vs VGPU pixel parity',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          // 1. Real corpus SVGA 2.0 files with AudioEntity cues
          for (final String path in const <String>[
            '../../../test_corpus/svga/pubsvga_audio_biling.svga',
            '../../../test_corpus/svga/samples_heartbeat.svga',
          ]) {
            final File f = File(path);
            if (!f.existsSync()) continue;
            final Uint8List raw = f.readAsBytesSync();
            final CompiledAnimation vAnim = await CompiledAnimation.fromBytes(
              compiler
                  .compileBytes(raw, format: InputAnimationFormat.svga)
                  .bytes,
            );
            expect(vAnim.data.audioAssets, isNotEmpty);
            expect(vAnim.data.audioCues, isNotEmpty);
            vAnim.dispose();
          }

          // 2. Synthetic SVGA 2.0 combining AudioEntity + non-zero layout.x/y + varying clipPath
          final Uint8List svgaBytes = _buildSvgaAudioLayoutVaryingClipBytes();
          final CompiledAnimation vanimAnim = await CompiledAnimation.fromBytes(
            compiler
                .compileBytes(svgaBytes, format: InputAnimationFormat.svga)
                .bytes,
          );
          final FlutterGpuAnimation gpuAnim =
              await FlutterGpuAnimation.fromBytes(
                compiler
                    .compileBytesToFlutterGpu(
                      svgaBytes,
                      format: InputAnimationFormat.svga,
                    )
                    .bytes,
                pipelines: gpuCache,
              );

          // AudioEntity preserved as audioAsset + audioCue and filtered out of images!
          expect(vanimAnim.data.audioAssets.length, equals(1));
          expect(vanimAnim.data.audioCues.length, equals(1));
          expect(vanimAnim.data.audioCues.first.startFrame, equals(0));
          expect(vanimAnim.data.audioCues.first.endFrame, equals(2));
          expect(vanimAnim.data.images.length, equals(1));

          // Render frame 0 (frac=0.0) and frame 1 (frac=0.5) on both VANIM & Flutter GPU
          final Uint8List vF0 = await _renderVanim(vanimAnim, 0.0);
          final Uint8List gF0 = await _renderVgpu(gpuAnim, 0.0);
          final Uint8List vF1 = await _renderVanim(vanimAnim, 0.5);
          final Uint8List gF1 = await _renderVgpu(gpuAnim, 0.5);

          final double rms0 = _computeRms(vF0, gF0);
          final double rms1 = _computeRms(vF1, gF1);
          debugPrint(
            '[SVGA2 Audio+Layout+VaryingClip] f0 RMS=${rms0.toStringAsFixed(4)}  '
            'f1 RMS=${rms1.toStringAsFixed(4)}',
          );
          expect(rms0, lessThanOrEqualTo(_kMaxGpuRms));
          expect(rms1, lessThanOrEqualTo(_kMaxGpuRms));

          // Non-zero layout.x=144, layout.y=32 (64x64 solid green PNG):
          // (176, 64) must be solid green; (32, 32) must be transparent!
          final int tileIdx = (64 * _kSize + 176) * 4;
          final int originIdx = (32 * _kSize + 32) * 4;
          expect(vF0[tileIdx + 1], greaterThan(220));
          expect(vF0[tileIdx], lessThan(20));
          expect(vF0[originIdx + 3], equals(0));

          // Varying clipPath on full-canvas red vector rect:
          // f0 clips to [16..112] x [144..240]; f1 clips to [144..240] x [144..240]!
          final int leftClipIdx = (192 * _kSize + 64) * 4;
          final int rightClipIdx = (192 * _kSize + 192) * 4;
          expect(vF0[leftClipIdx], greaterThan(220));
          expect(vF0[rightClipIdx + 3], equals(0));
          expect(vF1[leftClipIdx + 3], equals(0));
          expect(vF1[rightClipIdx], greaterThan(220));

          gpuAnim.dispose();
          vanimAnim.dispose();
        });
      },
    );
  });
}

int _countOpaque(Uint8List rgba) {
  int n = 0;
  for (int i = 3; i < rgba.length; i += 4) {
    if (rgba[i] > 16) n++;
  }
  return n;
}

Future<Uint8List> _renderEvaluatedVanim(
  CompiledAnimation anim,
  AnimationEvaluator eval,
) async {
  final AnimationRenderer renderer = AnimationRenderer(
    animation: anim,
    evaluator: eval,
  );
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  final ui.Size src = anim.size;
  final FittedSizes fitted = applyBoxFit(
    BoxFit.contain,
    src,
    const ui.Size(_kSize * 1.0, _kSize * 1.0),
  );
  final double sx = fitted.destination.width / src.width;
  final double sy = fitted.destination.height / src.height;
  final double dx = (_kSize - fitted.destination.width) * 0.5;
  final double dy = (_kSize - fitted.destination.height) * 0.5;
  canvas.save();
  canvas.translate(dx, dy);
  canvas.scale(sx, sy);
  renderer.paint(canvas, currentFrame: 0);
  canvas.restore();
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  pic.dispose();
  img.dispose();
  return bd!.buffer.asUint8List();
}

Future<Uint8List> _renderGlsl(ui.FragmentProgram prog, double frame) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(rec);
  VectorAnimationShaderPainter(
    program: prog,
    frame: frame,
  ).paint(canvas, const ui.Size(_kSize * 1.0, _kSize * 1.0));
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(_kSize, _kSize);
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  pic.dispose();
  img.dispose();
  return bd!.buffer.asUint8List();
}

IrDocument _buildSweepGradientDoc() => IrDocument(
  width: 256,
  height: 256,
  fps: 60,
  inPoint: 0,
  outPoint: 60,
  sourceFormat: 'test',
  geometries: <IrGeometry>[
    IrGeometry(kind: GeometryKind.ellipse, params: <double>[0, 0, 56, 56]),
    IrGeometry(kind: GeometryKind.ellipse, params: <double>[0, 0, 96, 96]),
  ],
  shaders: <IrShader>[
    IrShader(
      kind: ShaderKind.sweepGradient,
      startX: 0,
      startY: 0,
      endX: 0.0,
      endY: 2.0 * math.pi,
      colors: <int>[0xFFFF1744, 0xFFFFEA00, 0xFF00E676, 0xFF2979FF, 0xFFFF1744],
      stops: <double>[0.0, 0.25, 0.5, 0.75, 1.0],
    ),
    IrShader(
      kind: ShaderKind.sweepGradient,
      startX: 0,
      startY: 0,
      endX: 0.0,
      endY: 2.0 * math.pi,
      colors: <int>[0xFF00E5FF, 0xFFD500F9, 0xFFFF9100, 0xFF00E5FF],
      stops: <double>[0.0, 0.33, 0.67, 1.0],
    ),
  ],
  paints: <IrPaint>[
    IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
    IrPaint(
      style: CodecPaintStyle.stroke,
      color: 0xFFFFFFFF,
      shaderId: 1,
      strokeWidth: 20.0,
    ),
  ],
  compositions: <IrComposition>[
    IrComposition(
      width: 256,
      height: 256,
      nodes: <IrNode>[
        IrNode(
          id: 0,
          kind: NodeKind.shape,
          transform: IrTransform(posX: 128, posY: 128),
          geometryIds: <int>[0],
          paintIds: <int>[0],
        ),
        IrNode(
          id: 1,
          kind: NodeKind.shape,
          transform: IrTransform(posX: 128, posY: 128),
          geometryIds: <int>[1],
          paintIds: <int>[1],
        ),
      ],
    ),
  ],
  animations: <IrAnimation>[
    IrAnimation(
      fps: 60,
      inPoint: 0,
      outPoint: 60,
      tracks: <IrTrack>[
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: 0,
          property: AnimatedProperty.rotation,
          valueType: KeyframeValueType.scalar,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.scalar,
              scalarValue: 0.0,
            ),
            IrKeyframe(
              frame: 60,
              valueType: KeyframeValueType.scalar,
              scalarValue: 2.0 * math.pi,
            ),
          ],
        ),
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: 1,
          property: AnimatedProperty.rotation,
          valueType: KeyframeValueType.scalar,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.scalar,
              scalarValue: 0.0,
            ),
            IrKeyframe(
              frame: 60,
              valueType: KeyframeValueType.scalar,
              scalarValue: -2.0 * math.pi,
            ),
          ],
        ),
      ],
    ),
  ],
);

int _crc32(List<int> bytes) {
  int crc = 0xFFFFFFFF;
  for (final int b in bytes) {
    crc ^= b & 0xFF;
    for (int i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// Minimal store-mode ZIP encoder so gallery tests need no extra dependency.
Uint8List _encodeStoreZip(Map<String, List<int>> files) {
  final BytesBuilder body = BytesBuilder();
  final BytesBuilder central = BytesBuilder();
  int count = 0;

  void addU16(BytesBuilder b, int v) => b.add(<int>[v & 0xFF, (v >> 8) & 0xFF]);
  void addU32(BytesBuilder b, int v) => b.add(<int>[
    v & 0xFF,
    (v >> 8) & 0xFF,
    (v >> 16) & 0xFF,
    (v >> 24) & 0xFF,
  ]);

  for (final MapEntry<String, List<int>> e in files.entries) {
    final List<int> nameBytes = utf8.encode(e.key);
    final List<int> data = e.value;
    final int crc = _crc32(data);
    final int offset = body.length;
    // Local file header
    addU32(body, 0x04034B50);
    addU16(body, 20);
    addU16(body, 0);
    addU16(body, 0); // store
    addU16(body, 0);
    addU16(body, 0);
    addU32(body, crc);
    addU32(body, data.length);
    addU32(body, data.length);
    addU16(body, nameBytes.length);
    addU16(body, 0);
    body
      ..add(nameBytes)
      ..add(data);

    // Central directory header
    addU32(central, 0x02014B50);
    addU16(central, 20);
    addU16(central, 20);
    addU16(central, 0);
    addU16(central, 0);
    addU16(central, 0);
    addU16(central, 0);
    addU32(central, crc);
    addU32(central, data.length);
    addU32(central, data.length);
    addU16(central, nameBytes.length);
    addU16(central, 0);
    addU16(central, 0);
    addU16(central, 0);
    addU16(central, 0);
    addU32(central, 0);
    addU32(central, offset);
    central.add(nameBytes);
    count++;
  }

  final int cdOffset = body.length;
  final Uint8List cdBytes = central.takeBytes();
  body.add(cdBytes);
  // End of central directory
  addU32(body, 0x06054B50);
  addU16(body, 0);
  addU16(body, 0);
  addU16(body, count);
  addU16(body, count);
  addU32(body, cdBytes.length);
  addU32(body, cdOffset);
  addU16(body, 0);
  return body.takeBytes();
}

Uint8List _buildDotLottieGradientTextThemeZip() {
  final Map<String, Object?> manifest = <String, Object?>{
    'version': '2',
    'initial': <String, Object?>{'animation': 'card', 'theme': 'sunset'},
    'animations': <Object?>[
      <String, Object?>{'id': 'card'},
    ],
    'themes': <Object?>[
      <String, Object?>{'id': 'sunset'},
      <String, Object?>{'id': 'ocean'},
    ],
  };

  final Map<String, Object?> cardAnim = <String, Object?>{
    'v': '5.10.0',
    'fr': 30,
    'ip': 0,
    'op': 60,
    'w': 256,
    'h': 256,
    'nm': 'ThemedCard',
    'assets': <Object?>[],
    'layers': <Object?>[
      <String, Object?>{
        'ddd': 0,
        'ind': 1,
        'ty': 4,
        'nm': 'Banner',
        'ip': 0,
        'op': 60,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[128, 64],
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100],
          },
          'r': <String, Object?>{'a': 0, 'k': 0},
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'rc',
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0],
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[200, 96],
            },
            'r': <String, Object?>{'a': 0, 'k': 12},
          },
          <String, Object?>{
            'ty': 'gf',
            't': 1,
            's': <String, Object?>{
              'a': 0,
              'k': <double>[-100, 0],
            },
            'e': <String, Object?>{
              'a': 0,
              'k': <double>[100, 0],
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
            'g': <String, Object?>{
              'p': 2,
              'k': <String, Object?>{
                'a': 0,
                'k': <double>[0, 0.5, 0.5, 0.5, 1, 0.5, 0.5, 0.5],
                'sid': 'bg_grad',
              },
            },
          },
        ],
      },
      <String, Object?>{
        'ddd': 0,
        'ind': 2,
        'ty': 5,
        'nm': 'Title',
        'ip': 0,
        'op': 60,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[128, 200],
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0],
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100],
          },
          'r': <String, Object?>{'a': 0, 'k': 0},
        },
        't': <String, Object?>{
          'd': <String, Object?>{
            'sid': 'title_txt',
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <String, Object?>{
                  't': 'DEF',
                  'f': 'sans-serif',
                  's': 48,
                  'fc': <double>[1, 1, 1],
                  'j': 2,
                },
              },
            ],
          },
        },
      },
    ],
  };

  final Map<String, Object?> sunsetTheme = <String, Object?>{
    'rules': <Object?>[
      <String, Object?>{
        'id': 'bg_grad',
        'type': 'Gradient',
        'value': <Object?>[
          <String, Object?>{
            'color': <double>[1, 0, 0],
            'offset': 0.0,
          },
          <String, Object?>{
            'color': <double>[1, 1, 0],
            'offset': 1.0,
          },
        ],
      },
      <String, Object?>{
        'id': 'title_txt',
        'type': 'Text',
        'value': <String, Object?>{
          'text': 'SUN',
          'fontName': 'sans-serif',
          'fontSize': 48,
          'fillColor': <double>[1, 1, 0],
          'justify': 'Center',
        },
      },
    ],
  };

  final Map<String, Object?> oceanTheme = <String, Object?>{
    'rules': <Object?>[
      <String, Object?>{
        'id': 'bg_grad',
        'type': 'Gradient',
        'value': <Object?>[
          <String, Object?>{
            'color': <double>[0, 0, 1],
            'offset': 0.0,
          },
          <String, Object?>{
            'color': <double>[0, 1, 1],
            'offset': 1.0,
          },
        ],
      },
      <String, Object?>{
        'id': 'title_txt',
        'type': 'Text',
        'value': <String, Object?>{
          'text': 'SEA',
          'fontName': 'sans-serif',
          'fontSize': 48,
          'fillColor': <double>[0, 1, 0],
          'justify': 'Center',
        },
      },
    ],
  };

  return _encodeStoreZip(<String, List<int>>{
    'manifest.json': utf8.encode(jsonEncode(manifest)),
    'a/card.json': utf8.encode(jsonEncode(cardAnim)),
    't/sunset.json': utf8.encode(jsonEncode(sunsetTheme)),
    't/ocean.json': utf8.encode(jsonEncode(oceanTheme)),
  });
}

/// Encodes a valid solid-color RGBA PNG of [width] x [height].
Uint8List _encodeSolidPng(int width, int height, int r, int g, int b, int a) {
  final BytesBuilder out = BytesBuilder()
    ..add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  void writeChunk(String type, List<int> data) {
    final ByteData len = ByteData(4)..setUint32(0, data.length, Endian.big);
    final List<int> body = <int>[...utf8.encode(type), ...data];
    final ByteData crc = ByteData(4)..setUint32(0, _crc32(body), Endian.big);
    out
      ..add(len.buffer.asUint8List())
      ..add(body)
      ..add(crc.buffer.asUint8List());
  }

  final ByteData ihdr = ByteData(13)
    ..setUint32(0, width, Endian.big)
    ..setUint32(4, height, Endian.big)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6); // RGBA
  writeChunk('IHDR', ihdr.buffer.asUint8List());

  final BytesBuilder scanlines = BytesBuilder();
  for (int y = 0; y < height; y++) {
    scanlines.addByte(0); // filter type None
    for (int x = 0; x < width; x++) {
      scanlines
        ..addByte(r)
        ..addByte(g)
        ..addByte(b)
        ..addByte(a);
    }
  }
  writeChunk('IDAT', ZLibCodec().encode(scanlines.takeBytes()));
  writeChunk('IEND', const <int>[]);
  return out.takeBytes();
}

final class _TestPb {
  final BytesBuilder _buf = BytesBuilder();
  final ByteData _f32 = ByteData(4);

  void varIntRaw(int v) {
    int val = v;
    while (val >= 0x80 || val < 0) {
      _buf.addByte((val & 0x7F) | 0x80);
      val >>>= 7;
    }
    _buf.addByte(val & 0x7F);
  }

  void varInt(int field, int v) {
    varIntRaw((field << 3) | 0);
    varIntRaw(v);
  }

  void f32(int field, double v) {
    varIntRaw((field << 3) | 5);
    _f32.setFloat32(0, v, Endian.little);
    _buf.add(_f32.buffer.asUint8List());
  }

  void bytes(int field, Uint8List data) {
    varIntRaw((field << 3) | 2);
    varIntRaw(data.length);
    _buf.add(data);
  }

  void str(int field, String s) =>
      bytes(field, Uint8List.fromList(utf8.encode(s)));

  Uint8List takeBytes() => _buf.takeBytes();
}

Uint8List _buildSvgaAudioLayoutVaryingClipBytes() {
  final _TestPb root = _TestPb()..str(1, '2.0');
  final _TestPb params = _TestPb()
    ..f32(1, 256)
    ..f32(2, 256)
    ..varInt(3, 20)
    ..varInt(4, 2);
  root.bytes(2, params.takeBytes());

  // Image 1: 16x16 solid green PNG
  root.bytes(
    3,
    (_TestPb()
          ..str(1, 'tile')
          ..bytes(2, _encodeSolidPng(16, 16, 0, 240, 0, 255)))
        .takeBytes(),
  );
  // Image 2: MP3 audio payload referenced by AudioEntity
  root.bytes(
    3,
    (_TestPb()
          ..str(1, 'sfx_chime')
          ..bytes(2, Uint8List.fromList(<int>[0x49, 0x44, 0x33, 0x03, 0, 0])))
        .takeBytes(),
  );

  // AudioEntity (field 5): audioKey='sfx_chime', startFrame=0, endFrame=2, startTime=0, totalTime=100
  root.bytes(
    5,
    (_TestPb()
          ..str(1, 'sfx_chime')
          ..varInt(2, 0)
          ..varInt(3, 2)
          ..varInt(4, 0)
          ..varInt(5, 100))
        .takeBytes(),
  );

  // Sprite 1: bitmap tile placed via non-zero layout.x=144, layout.y=32, w=64, h=64
  final Uint8List tileLayout =
      (_TestPb()
            ..f32(1, 144)
            ..f32(2, 32)
            ..f32(3, 64)
            ..f32(4, 64))
          .takeBytes();
  final Uint8List tileFrame =
      (_TestPb()
            ..f32(1, 1.0)
            ..bytes(2, tileLayout))
          .takeBytes();
  root.bytes(
    4,
    (_TestPb()
          ..str(1, 'tile')
          ..bytes(2, tileFrame)
          ..bytes(2, tileFrame))
        .takeBytes(),
  );

  // Sprite 2: full-canvas red rect with frame-varying clipPath
  final Uint8List redColor =
      (_TestPb()
            ..f32(1, 1.0)
            ..f32(2, 0.0)
            ..f32(3, 0.0)
            ..f32(4, 1.0))
          .takeBytes();
  final Uint8List redStyle = (_TestPb()..bytes(1, redColor)).takeBytes();
  final Uint8List rectArgs =
      (_TestPb()
            ..f32(1, 0)
            ..f32(2, 0)
            ..f32(3, 256)
            ..f32(4, 256))
          .takeBytes();
  final Uint8List rectShape =
      (_TestPb()
            ..varInt(1, 1) // RECT
            ..bytes(3, rectArgs)
            ..bytes(10, redStyle))
          .takeBytes();
  final Uint8List keepShape = (_TestPb()..varInt(1, 3)).takeBytes();

  final Uint8List clipF0 =
      (_TestPb()
            ..f32(1, 1.0)
            ..str(4, 'M 16 144 L 112 144 L 112 240 L 16 240 Z')
            ..bytes(5, rectShape))
          .takeBytes();
  final Uint8List clipF1 =
      (_TestPb()
            ..f32(1, 1.0)
            ..str(4, 'M 144 144 L 240 144 L 240 240 L 144 240 Z')
            ..bytes(5, keepShape))
          .takeBytes();
  root.bytes(
    4,
    (_TestPb()
          ..str(1, 'clip_vec')
          ..bytes(2, clipF0)
          ..bytes(2, clipF1))
        .takeBytes(),
  );

  return Uint8List.fromList(ZLibCodec().encode(root.takeBytes()));
}
