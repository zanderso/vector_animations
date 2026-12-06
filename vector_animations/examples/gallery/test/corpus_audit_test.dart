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
import 'package:flutter/rendering.dart';
import 'package:flutter_svga/flutter_svga.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_example/canonical_rive.dart';
import 'package:vector_animations_example/smil_svg_snapshot.dart';
import 'package:vector_graphics/vector_graphics.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

const int _kSize = 256;
const double _kVanimThresh = 0.017;
const double _kGpuThresh = 0.022;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SVGACache.shared.setEnabled(false);

  final Directory corpusRoot = Directory('../../../test_corpus').existsSync()
      ? Directory('../../../test_corpus')
      : Directory('test_corpus');
  final bool dumpFails = Platform.environment['DUMP_FAILS'] == '1';
  final Directory failDir = Directory('/tmp/corpus_fails');
  if (dumpFails) failDir.createSync(recursive: true);

  final String? onlyFormat = Platform.environment['CORPUS_FMT'];
  final String? onlyFilter = Platform.environment['CORPUS_FILTER'];

  List<File> listFiles(String sub, String ext, {int? maxCount}) {
    final Directory d = Directory('${corpusRoot.path}/$sub');
    if (!d.existsSync()) return const <File>[];
    final List<File> files = d
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith(ext))
        .toList()
      ..sort((File a, File b) => a.path.compareTo(b.path));
    if (onlyFilter != null && onlyFilter.isNotEmpty) {
      files.retainWhere((File f) => f.path.contains(onlyFilter));
    }
    if (maxCount != null && files.length > maxCount) {
      return files.sublist(0, maxCount);
    }
    return files;
  }

  testWidgets(
    'Audit external test corpus against Canonical renderers',
    skip: Platform.environment['RUN_CORPUS_AUDIT'] != '1',
    (WidgetTester tester) async {
    const VectorAnimationCompiler compiler = VectorAnimationCompiler();
    final FlutterGpuPipelineCache gpuCache =
        (await tester.runAsync(() => FlutterGpuPipelineCache.load()))!;

    int totalRun = 0;
    int vanimPass = 0;
    int gpuPass = 0;
    int canonSkip = 0;

    final List<String> lines = <String>[];

    void record(
      String fmt,
      String name,
      String status,
      double? vanimRms,
      double? gpuRms,
      String note,
    ) {
      final String vStr = vanimRms == null ? '-' : vanimRms.toStringAsFixed(4);
      final String gStr = gpuRms == null ? '-' : gpuRms.toStringAsFixed(4);
      final String line = 'CORPUS\t$fmt\t$name\t$status\t$vStr\t$gStr\t$note';
      lines.add(line);
      // ignore: avoid_print
      print(line);
    }

    // ---- 1. SVGA ----
    if (onlyFormat == null || onlyFormat == 'svga') {
      for (final File f in listFiles('svga', '.svga')) {
        final String name = f.uri.pathSegments.last;
        final Uint8List bytes = f.readAsBytesSync();
        MovieEntity? movie;
        try {
          movie = await tester.runAsync(
            () => SVGAParser.shared.decodeFromBuffer(bytes),
          );
        } catch (e) {
          canonSkip++;
          record('svga', name, 'CANON_ERR', null, null, '$e'.split('\n').first);
          continue;
        }
        if (movie == null || movie.params.frames <= 0) {
          canonSkip++;
          record('svga', name, 'CANON_EMPTY', null, null, 'frames=0');
          continue;
        }

        CompilationResult? vanimRes;
        FlutterGpuCompilationResult? gpuRes;
        try {
          vanimRes = compiler.compileBytes(
            bytes,
            format: InputAnimationFormat.svga,
            goal: OptimizationGoal.balanced,
          );
          gpuRes = compiler.compileBytesToFlutterGpu(
            bytes,
            format: InputAnimationFormat.svga,
            goal: OptimizationGoal.balanced,
          );
        } catch (e) {
          record('svga', name, 'COMPILE_ERR', null, null, '$e'.split('\n').first);
          movie.dispose();
          continue;
        }

        totalRun++;
        final CompiledAnimation anim = (await tester.runAsync(
          () => CompiledAnimation.fromBytes(vanimRes!.bytes),
        ))!;
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        final AnimationRenderer renderer =
            AnimationRenderer(animation: anim, evaluator: eval);
        final FlutterGpuAnimation gpuAnim = (await tester.runAsync(
          () => FlutterGpuAnimation.fromBytes(gpuRes!.bytes, pipelines: gpuCache),
        ))!;
        final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(gpuAnim);

        movie.audios.clear();
        final SVGAAnimationController svgaCtrl =
            SVGAAnimationController(vsync: tester)..videoItem = movie;
        final GlobalKey boundaryKey = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: _kSize.toDouble(),
                  height: _kSize.toDouble(),
                  child: SVGAImage(
                    svgaCtrl,
                    fit: BoxFit.contain,
                    allowDrawingOverflow: false,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),
            ),
          ),
        );

        final int totalFrames = movie.params.frames;
        double maxV = 0.0;
        double maxG = 0.0;
        for (final double frac in const <double>[0.0, 0.25, 0.5, 0.75]) {
          final int refF =
              (totalFrames * frac).floor().clamp(0, math.max(0, totalFrames - 1));
          svgaCtrl.value = ((refF + 0.001) / totalFrames).clamp(0.0, 0.9999);
          await tester.pump();
          final Uint8List refRgba = (await tester.runAsync(() async {
            final RenderRepaintBoundary boundary = boundaryKey.currentContext!
                .findRenderObject()! as RenderRepaintBoundary;
            final ui.Image img = await boundary.toImage(pixelRatio: 1.0);
            final ByteData? bd =
                await img.toByteData(format: ui.ImageByteFormat.rawRgba);
            img.dispose();
            return bd!.buffer.asUint8List();
          }))!;

          eval.evaluateClip(0, refF.toDouble());
          final Uint8List vRgba = (await tester.runAsync(
            () => _renderToRgba(_kSize, _kSize, (ui.Canvas c) {
              _fitViewBox(c, ui.Size(anim.data.width, anim.data.height), const ui.Size(256, 256));
              renderer.paint(c, currentFrame: refF.toDouble());
            }),
          ))!;
          final double vRms = _rms(refRgba, vRgba);
          if (vRms > maxV) maxV = vRms;

          final Uint8List gRgba = (await tester.runAsync(() async {
            final ui.Image? img = await gpuRenderer.renderFrameAsync(
              refF.toDouble(),
              _kSize,
              _kSize,
            );
            final ByteData? bd =
                await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
            return bd!.buffer.asUint8List();
          }))!;
          final double gRms = _rms(refRgba, gRgba);
          if (gRms > maxG) maxG = gRms;

          if (dumpFails && (vRms > _kVanimThresh || gRms > _kGpuThresh)) {
            await tester.runAsync(() async {
              if (vRms > _kVanimThresh) {
                await _saveDiffPng('${failDir.path}/svga_v_${name}_f$refF.png', refRgba, vRgba);
              }
              if (gRms > _kGpuThresh) {
                await _saveDiffPng('${failDir.path}/svga_g_${name}_f$refF.png', refRgba, gRgba);
              }
            });
          }
        }
        svgaCtrl.dispose();
        anim.dispose();
        final bool vp = maxV <= _kVanimThresh;
        final bool gp = maxG <= _kGpuThresh;
        if (vp) vanimPass++;
        if (gp) gpuPass++;
        record(
          'svga',
          name,
          (vp && gp) ? 'PASS' : (vp ? 'GPU_FAIL' : (gp ? 'VANIM_FAIL' : 'BOTH_FAIL')),
          maxV,
          maxG,
          'frames=$totalFrames',
        );
      }
    }

    // ---- 2. SVG (SMIL) ----
    if (onlyFormat == null || onlyFormat == 'svg') {
      for (final File f in listFiles('svg', '.svg')) {
        final String name = f.uri.pathSegments.last;
        final String src = f.readAsStringSync();
        CompilationResult? vanimRes;
        FlutterGpuCompilationResult? gpuRes;
        try {
          vanimRes = compiler.compileSvg(src, goal: OptimizationGoal.balanced);
          gpuRes = compiler.compileBytesToFlutterGpu(
            Uint8List.fromList(utf8.encode(src)),
            format: InputAnimationFormat.svg,
            goal: OptimizationGoal.balanced,
          );
        } catch (e) {
          record('svg', name, 'COMPILE_ERR', null, null, '$e'.split('\n').first);
          continue;
        }

        totalRun++;
        final CompiledAnimation anim = (await tester.runAsync(
          () => CompiledAnimation.fromBytes(vanimRes!.bytes),
        ))!;
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        final AnimationRenderer renderer =
            AnimationRenderer(animation: anim, evaluator: eval);
        final FlutterGpuAnimation gpuAnim = (await tester.runAsync(
          () => FlutterGpuAnimation.fromBytes(gpuRes!.bytes, pipelines: gpuCache),
        ))!;
        final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(gpuAnim);

        final AnimationClipData clip = anim.data.animations.first;
        final double totalSec = (clip.outPoint - clip.inPoint) / clip.fps;
        double maxV = 0.0;
        double maxG = 0.0;
        String? canonErr;
        for (final double frac in const <double>[0.0, 0.25, 0.5, 0.75]) {
          final double timeSec = totalSec * frac;
          final double frame = clip.inPoint + (clip.outPoint - clip.inPoint) * frac;
          Uint8List? refRgba;
          try {
            refRgba = await tester.runAsync(() async {
              final String staticSvg = evaluateSmilSvgSnapshot(src, timeSec);
              final Uint8List vecBytes = vgc.encodeSvg(
                xml: staticSvg,
                debugName: '${name}_$frac',
                enableClippingOptimizer: false,
                enableMaskingOptimizer: false,
                enableOverdrawOptimizer: false,
              );
              final PictureInfo picInfo =
                  await vg.loadPicture(_MemVgLoader(vecBytes), null);
              final Uint8List out = await _renderToRgba(_kSize, _kSize, (ui.Canvas c) {
                _fitViewBox(c, picInfo.size, const ui.Size(256, 256));
                c.drawPicture(picInfo.picture);
              });
              picInfo.picture.dispose();
              return out;
            });
          } catch (e) {
            canonErr = '$e'.split('\n').first;
            break;
          }
          eval.evaluateClip(0, frame);
          final Uint8List vRgba = (await tester.runAsync(
            () => _renderToRgba(_kSize, _kSize, (ui.Canvas c) {
              _fitViewBox(c, ui.Size(anim.data.width, anim.data.height), const ui.Size(256, 256));
              renderer.paint(c, currentFrame: frame);
            }),
          ))!;
          final double vRms = _rms(refRgba!, vRgba);
          if (vRms > maxV) maxV = vRms;

          final Uint8List gRgba = (await tester.runAsync(() async {
            final ui.Image? img = await gpuRenderer.renderFrameAsync(frame, _kSize, _kSize);
            final ByteData? bd =
                await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
            return bd!.buffer.asUint8List();
          }))!;
          final double gRms = _rms(refRgba, gRgba);
          if (gRms > maxG) maxG = gRms;

          if (dumpFails && (vRms > _kVanimThresh || gRms > _kGpuThresh)) {
            await tester.runAsync(() async {
              if (vRms > _kVanimThresh) {
                await _saveDiffPng('${failDir.path}/svg_v_${name}_t${(frac * 100).round()}.png', refRgba!, vRgba);
              }
              if (gRms > _kGpuThresh) {
                await _saveDiffPng('${failDir.path}/svg_g_${name}_t${(frac * 100).round()}.png', refRgba!, gRgba);
              }
            });
          }
        }
        anim.dispose();
        if (canonErr != null) {
          canonSkip++;
          totalRun--;
          record('svg', name, 'CANON_ERR', null, null, canonErr);
          continue;
        }
        final bool vp = maxV <= _kVanimThresh;
        final bool gp = maxG <= _kGpuThresh;
        if (vp) vanimPass++;
        if (gp) gpuPass++;
        record(
          'svg',
          name,
          (vp && gp) ? 'PASS' : (vp ? 'GPU_FAIL' : (gp ? 'VANIM_FAIL' : 'BOTH_FAIL')),
          maxV,
          maxG,
          'dur=${totalSec.toStringAsFixed(2)}s',
        );
      }
    }

    // ---- 3. Rive ----
    if (onlyFormat == null || onlyFormat == 'rive') {
      await tester.runAsync(() => initCanonicalRive());
      for (final File f in listFiles('rive', '.riv')) {
        final String name = f.uri.pathSegments.last;
        final Uint8List bytes = f.readAsBytesSync();
        rive.File? rFile;
        try {
          rFile = await tester.runAsync<rive.File?>(
            () => decodeCanonicalRiveFile(bytes, factory: rive.Factory.flutter),
          );
          if (rFile == null) {
            canonSkip++;
            record('rive', name, 'CANON_ERR', null, null, 'decode returned null');
            continue;
          }
        } catch (e) {
          canonSkip++;
          record('rive', name, 'CANON_ERR', null, null, '$e'.split('\n').first);
          continue;
        }
        final rive.Artboard? mainAb = rFile.defaultArtboard();
        if (mainAb == null || mainAb.width <= 0 || mainAb.height <= 0) {
          mainAb?.dispose();
          rFile.dispose();
          canonSkip++;
          record('rive', name, 'CANON_EMPTY', null, null, 'zero size');
          continue;
        }
        final int rAnimCount = mainAb.animationCount();
        final int rSmCount = mainAb.stateMachineCount();
        mainAb.dispose();

        CompilationResult? vanimRes;
        FlutterGpuCompilationResult? gpuRes;
        try {
          vanimRes = compiler.compileBytes(
            bytes,
            format: InputAnimationFormat.rive,
            goal: OptimizationGoal.balanced,
          );
          gpuRes = compiler.compileBytesToFlutterGpu(
            bytes,
            format: InputAnimationFormat.rive,
            goal: OptimizationGoal.balanced,
          );
        } catch (e) {
          rFile.dispose();
          record('rive', name, 'COMPILE_ERR', null, null, '$e'.split('\n').first);
          continue;
        }

        totalRun++;
        final CompiledAnimation anim = (await tester.runAsync(
          () => CompiledAnimation.fromBytes(vanimRes!.bytes),
        ))!;
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        final AnimationRenderer renderer =
            AnimationRenderer(animation: anim, evaluator: eval);
        final FlutterGpuAnimation gpuAnim = (await tester.runAsync(
          () => FlutterGpuAnimation.fromBytes(gpuRes!.bytes, pipelines: gpuCache),
        ))!;
        final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(gpuAnim);
        final AnimationClipData? clip =
            anim.data.animations.isNotEmpty ? anim.data.animations.first : null;
        final double inPt = clip?.inPoint ?? anim.data.inPoint;
        final double outPt = clip?.outPoint ?? anim.data.outPoint;

        double maxV = 0.0;
        double maxG = 0.0;
        String? runErr;
        try {
          for (final double frac in const <double>[0.0, 0.25, 0.5, 0.75]) {
            final (Uint8List?, String?) refResult = (await tester.runAsync(() async {
              try {
                final rive.Artboard ab = rFile!.defaultArtboard()!;
                final rive.ViewModelInstance? vmi =
                    bindDefaultViewModel(rFile, ab);
                final rive.Animation? rAnim =
                    ab.animationCount() > 0 ? ab.animationAt(0) : null;
                if (rAnim != null) {
                  rAnim.time = rAnim.duration * frac;
                  rAnim.apply(mix: 1.0);
                }
                advanceCanonicalArtboard(ab);
                final Uint8List out = await _renderToRgba(_kSize, _kSize, (ui.Canvas c) {
                  drawCanonicalArtboardToCanvas(c, ab, const ui.Size(256, 256));
                });
                rAnim?.dispose();
                vmi?.dispose();
                ab.dispose();
                return (out, null);
              } catch (e) {
                return (null, '$e'.split('\n').first);
              }
            }))!;
            if (refResult.$2 != null || refResult.$1 == null) {
              runErr = refResult.$2 ?? 'null canonical frame';
              break;
            }
            final Uint8List refRgba = refResult.$1!;

            final double frame = inPt + (outPt - inPt) * frac;
            if (clip != null) eval.evaluateClip(0, frame);
            final Uint8List vRgba = (await tester.runAsync(
              () => _renderToRgba(_kSize, _kSize, (ui.Canvas c) {
                _fitViewBox(c, ui.Size(anim.data.width, anim.data.height), const ui.Size(256, 256));
                renderer.paint(c, currentFrame: frame);
              }),
            ))!;
            final double vRms = _rms(refRgba, vRgba);
            if (vRms > maxV) maxV = vRms;

            final Uint8List gRgba = (await tester.runAsync(() async {
              final ui.Image? img = await gpuRenderer.renderFrameAsync(frame, _kSize, _kSize);
              final ByteData? bd =
                  await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
              return bd!.buffer.asUint8List();
            }))!;
            final double gRms = _rms(refRgba, gRgba);
            if (gRms > maxG) maxG = gRms;

            if (dumpFails && (vRms > _kVanimThresh || gRms > _kGpuThresh)) {
              await tester.runAsync(() async {
                if (vRms > _kVanimThresh) {
                  await _saveDiffPng('${failDir.path}/rive_v_${name}_t${(frac * 100).round()}.png', refRgba, vRgba);
                }
                if (gRms > _kGpuThresh) {
                  await _saveDiffPng('${failDir.path}/rive_g_${name}_t${(frac * 100).round()}.png', refRgba, gRgba);
                }
              });
            }
          }
        } catch (e) {
          runErr = '$e'.split('\n').first;
        }
        anim.dispose();
        rFile.dispose();
        if (runErr != null) {
          record('rive', name, 'RENDER_ERR', null, null, runErr);
          continue;
        }
        final bool vp = maxV <= _kVanimThresh;
        final bool gp = maxG <= _kGpuThresh;
        if (vp) vanimPass++;
        if (gp) gpuPass++;
        record(
          'rive',
          name,
          (vp && gp) ? 'PASS' : (vp ? 'GPU_FAIL' : (gp ? 'VANIM_FAIL' : 'BOTH_FAIL')),
          maxV,
          maxG,
          'anims=$rAnimCount sm=$rSmCount',
        );
      }
    }

    // ---- 4. Lottie ----
    if (onlyFormat == null || onlyFormat == 'lottie') {
      final List<File> allLottie = listFiles('lottie', '.json');
      // Include all dotdart, dotlottiers, la_test, lf_testdata, lf_ex top-level,
      // weather, Logo, plus a broad sample of lf_ex_Tests & lf_ex_lottiefiles
      final List<File> selected = <File>[];
      int testSubCount = 0;
      int lfSubCount = 0;
      for (final File f in allLottie) {
        final String name = f.uri.pathSegments.last;
        if (onlyFilter != null && onlyFilter.isNotEmpty) {
          selected.add(f);
        } else if (name.startsWith('lf_ex_Tests_')) {
          if (testSubCount < 40) {
            selected.add(f);
            testSubCount++;
          }
        } else if (name.startsWith('lf_ex_lottiefiles_')) {
          if (lfSubCount < 30) {
            selected.add(f);
            lfSubCount++;
          }
        } else {
          selected.add(f);
        }
      }

      for (final File f in selected) {
        final String name = f.uri.pathSegments.last;
        final Uint8List bytes = f.readAsBytesSync();
        LottieComposition? comp;
        String? compErr;
        final (LottieComposition?, String?) loadRes = (await tester.runAsync(() async {
          try {
            final LottieComposition c = await LottieComposition.fromBytes(bytes);
            // Decode embedded base64 data-URI images cleanly without throwing
            // async asset-bundle errors on missing external file paths.
            for (final LottieImageAsset img in c.images.values) {
              final String fname = img.fileName;
              if (fname.startsWith('data:') && fname.contains('base64,')) {
                try {
                  final Uint8List imgBytes =
                      base64Decode(fname.substring(fname.indexOf('base64,') + 7));
                  final ui.Codec codec = await ui.instantiateImageCodec(imgBytes);
                  final ui.FrameInfo fi = await codec.getNextFrame();
                  img.loadedImage = fi.image;
                  codec.dispose();
                } catch (_) {}
              }
            }
            return (c, null);
          } catch (e) {
            return (null, '$e'.split('\n').first);
          }
        }))!;
        comp = loadRes.$1;
        compErr = loadRes.$2;
        if (compErr != null) {
          canonSkip++;
          record('lottie', name, 'CANON_ERR', null, null, compErr);
          continue;
        }
        if (comp == null || comp.bounds.width <= 0 || comp.bounds.height <= 0) {
          canonSkip++;
          record('lottie', name, 'CANON_EMPTY', null, null, 'zero bounds');
          continue;
        }

        CompilationResult? vanimRes;
        FlutterGpuCompilationResult? gpuRes;
        try {
          vanimRes = compiler.compileBytes(
            bytes,
            format: InputAnimationFormat.lottieJson,
            goal: OptimizationGoal.balanced,
          );
          gpuRes = compiler.compileBytesToFlutterGpu(
            bytes,
            format: InputAnimationFormat.lottieJson,
            goal: OptimizationGoal.balanced,
          );
        } catch (e) {
          record('lottie', name, 'COMPILE_ERR', null, null, '$e'.split('\n').first);
          continue;
        }

        totalRun++;
        final CompiledAnimation anim = (await tester.runAsync(
          () => CompiledAnimation.fromBytes(vanimRes!.bytes),
        ))!;
        final AnimationEvaluator eval = AnimationEvaluator(anim);
        final AnimationRenderer renderer =
            AnimationRenderer(animation: anim, evaluator: eval);
        final FlutterGpuAnimation gpuAnim = (await tester.runAsync(
          () => FlutterGpuAnimation.fromBytes(gpuRes!.bytes, pipelines: gpuCache),
        ))!;
        final FlutterGpuRenderer gpuRenderer = FlutterGpuRenderer(gpuAnim);
        final AnimationClipData clip = anim.data.animations.first;
        final LottieDrawable drawable =
            LottieDrawable(comp, frameRate: FrameRate.max);

        double maxV = 0.0;
        double maxG = 0.0;
        String? runErr;
        try {
          for (final double frac in const <double>[0.0, 0.25, 0.5, 0.75]) {
            final Uint8List refRgba = (await tester.runAsync(() async {
              drawable.setProgress(frac);
              return _renderToRgba(_kSize, _kSize, (ui.Canvas c) {
                drawable.draw(c, const ui.Rect.fromLTWH(0, 0, 256, 256), fit: BoxFit.contain);
              });
            }))!;

            // Match package:lottie's exact progress->frame mapping (`endFrame = op - 0.01`)
            // so exact cut-boundary frames evaluate the same layer in both renderers.
            final double frame = comp.startFrame + comp.durationFrames * frac;
            eval.evaluateClip(0, frame);
            final Uint8List vRgba = (await tester.runAsync(
              () => _renderToRgba(_kSize, _kSize, (ui.Canvas c) {
                _fitViewBox(c, ui.Size(anim.data.width, anim.data.height), const ui.Size(256, 256));
                renderer.paint(c, currentFrame: frame, clipOutPoint: clip.outPoint);
              }),
            ))!;
            final double vRms = _rms(refRgba, vRgba);
            if (vRms > maxV) maxV = vRms;

            final Uint8List gRgba = (await tester.runAsync(() async {
              final ui.Image? img = await gpuRenderer.renderFrameAsync(frame, _kSize, _kSize);
              final ByteData? bd =
                  await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
              return bd!.buffer.asUint8List();
            }))!;
            final double gRms = _rms(refRgba, gRgba);
            if (gRms > maxG) maxG = gRms;

            if (dumpFails && (vRms > _kVanimThresh || gRms > _kGpuThresh)) {
              await tester.runAsync(() async {
                if (vRms > _kVanimThresh) {
                  await _saveDiffPng('${failDir.path}/lottie_v_${name}_t${(frac * 100).round()}.png', refRgba, vRgba);
                }
                if (gRms > _kGpuThresh) {
                  await _saveDiffPng('${failDir.path}/lottie_g_${name}_t${(frac * 100).round()}.png', refRgba, gRgba);
                }
              });
            }
          }
        } catch (e) {
          runErr = '$e'.split('\n').first;
        }
        anim.dispose();
        if (runErr != null) {
          record('lottie', name, 'RENDER_ERR', null, null, runErr);
          continue;
        }
        final bool vp = maxV <= _kVanimThresh;
        final bool gp = maxG <= _kGpuThresh;
        if (vp) vanimPass++;
        if (gp) gpuPass++;
        final String feats = <String>[
          if (comp.hasImages) 'images',
          if (comp.fonts.isNotEmpty) 'fonts',
          if (comp.characters.isNotEmpty) 'glyphs',
          if (comp.maskAndMatteCount > 0) 'mm=${comp.maskAndMatteCount}',
        ].join(',');
        record(
          'lottie',
          name,
          (vp && gp) ? 'PASS' : (vp ? 'GPU_FAIL' : (gp ? 'VANIM_FAIL' : 'BOTH_FAIL')),
          maxV,
          maxG,
          feats,
        );
      }
    }

    // ignore: avoid_print
    print('SUMMARY: run=$totalRun vanimPass=$vanimPass gpuPass=$gpuPass canonSkip=$canonSkip');
    File('/tmp/corpus_audit.tsv').writeAsStringSync('${lines.join('\n')}\n');

    final int compileErrors = lines
        .where((String l) => l.contains('\tCOMPILE_ERR\t'))
        .length;
    final int renderErrors = lines
        .where((String l) => l.contains('\tRENDER_ERR\t'))
        .length;
    expect(totalRun, greaterThan(0), reason: 'Corpus audit must evaluate at least 1 asset');
    expect(compileErrors, equals(0), reason: 'Unexpected corpus compile errors');
    expect(renderErrors, equals(0), reason: 'Unexpected corpus render errors');
    final double minVanimPassRate =
        double.tryParse(Platform.environment['CORPUS_MIN_VANIM_PASS_RATE'] ?? '') ?? 0.90;
    expect(
      vanimPass / totalRun,
      greaterThanOrEqualTo(minVanimPassRate),
      reason: 'VANIM corpus pass rate $vanimPass/$totalRun dropped below $minVanimPassRate',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}

void _fitViewBox(ui.Canvas canvas, ui.Size src, ui.Size dst) {
  if (src.width <= 0 || src.height <= 0) return;
  final FittedSizes fitted = applyBoxFit(BoxFit.contain, src, dst);
  final double sx = fitted.destination.width / fitted.source.width;
  final double sy = fitted.destination.height / fitted.source.height;
  final double dx = (dst.width - src.width * sx) / 2.0;
  final double dy = (dst.height - src.height * sy) / 2.0;
  canvas.translate(dx, dy);
  canvas.scale(sx, sy);
}

Future<Uint8List> _renderToRgba(
  int width,
  int height,
  void Function(ui.Canvas canvas) drawFn,
) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  canvas.clipRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
  drawFn(canvas);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  pic.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

double _rms(Uint8List a, Uint8List b) {
  final int len = math.min(a.length, b.length);
  double sumSq = 0.0;
  for (int i = 0; i < len; i++) {
    final int d = a[i] - b[i];
    sumSq += d * d;
  }
  return math.sqrt(sumSq / len) / 255.0;
}

Future<void> _saveDiffPng(String path, Uint8List ref, Uint8List impl) async {
  const int w = _kSize;
  const int h = _kSize;
  final int outW = w * 3;
  final Uint8List out = Uint8List(outW * h * 4);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int s = (y * w + x) * 4;
      final int d0 = (y * outW + x) * 4;
      final int d1 = (y * outW + w + x) * 4;
      final int d2 = (y * outW + w * 2 + x) * 4;
      for (int c = 0; c < 4; c++) {
        out[d0 + c] = ref[s + c];
        out[d1 + c] = impl[s + c];
      }
      final int dr = (ref[s] - impl[s]).abs();
      final int dg = (ref[s + 1] - impl[s + 1]).abs();
      final int db = (ref[s + 2] - impl[s + 2]).abs();
      final int da = (ref[s + 3] - impl[s + 3]).abs();
      out[d2] = (dr * 4).clamp(0, 255);
      out[d2 + 1] = (dg * 4).clamp(0, 255);
      out[d2 + 2] = (db * 4).clamp(0, 255);
      out[d2 + 3] = 255;
      if (dr == 0 && dg == 0 && db == 0 && da == 0) {
        out[d2] = 16;
        out[d2 + 1] = 20;
        out[d2 + 2] = 28;
      }
    }
  }
  final ui.ImmutableBuffer buf = await ui.ImmutableBuffer.fromUint8List(out);
  final ui.ImageDescriptor desc = ui.ImageDescriptor.raw(
    buf,
    width: outW,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final ui.Codec codec = await desc.instantiateCodec();
  final ui.FrameInfo frame = await codec.getNextFrame();
  final ByteData? png =
      await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  codec.dispose();
  desc.dispose();
  buf.dispose();
  File(path).writeAsBytesSync(png!.buffer.asUint8List());
}

final class _MemVgLoader extends BytesLoader {
  const _MemVgLoader(this._bytes);
  final Uint8List _bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) async =>
      ByteData.sublistView(_bytes);
}
