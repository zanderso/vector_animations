// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Compiles all source vector animations in `assets/` into `.vgpu` binaries
/// for the Flutter GPU target.
void main() {
  final Directory assetsDir = Directory('assets');
  if (!assetsDir.existsSync()) {
    stderr.writeln('Run from vector_animations/examples/gallery directory.');
    exitCode = 1;
    return;
  }

  const Set<String> exts = <String>{
    '.json',
    '.riv',
    '.svga',
    '.svg',
    '.lottie',
    '.tgs',
  };
  final List<File> inputs = assetsDir
      .listSync()
      .whereType<File>()
      .where((File f) => exts.any((String e) => f.path.endsWith(e)))
      .toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));

  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  for (final File f in inputs) {
    final String name = f.uri.pathSegments.last;
    final String base = name.substring(0, name.lastIndexOf('.'));
    final Uint8List src = f.readAsBytesSync();
    void compileOne(String outPath, {String? artboardName}) {
      final FlutterGpuCompilationResult res = compiler.compileBytesToFlutterGpu(
        src,
        filenameHint: name,
        artboardName: artboardName,
        goal: OptimizationGoal.balanced,
        flutterGpuOptions: FlutterGpuOptions(
          enableStateMachine: name.endsWith('.riv'),
        ),
      );
      final File out = File(outPath);
      out.writeAsBytesSync(res.bytes);
      final VgpuData decoded = VgpuCodec.decode(res.bytes);
      int cStatic = 0, cDirect = 0, cStencil = 0, cStroke = 0, cOther = 0;
      for (int ci = 0; ci < decoded.commandCount; ci++) {
        switch (decoded.commands[ci * kVgpuCommandStride]) {
          case VgpuCmdOp.drawStaticBatch:
            cStatic++;
          case VgpuCmdOp.drawFillDirect:
            cDirect++;
          case VgpuCmdOp.drawFillStencilCover:
            cStencil++;
          case VgpuCmdOp.drawStroke:
            cStroke++;
          default:
            cOther++;
        }
      }
      final String label = artboardName == null ? base : '$base[$artboardName]';
      stdout.writeln(
        '${label.padRight(36)} '
        '${(src.length / 1024).toStringAsFixed(1).padLeft(7)} KB -> '
        '${(res.bytes.length / 1024).toStringAsFixed(1).padLeft(7)} KB  '
        'cmds=${res.gpu.drawCommandCount.toString().padLeft(4)} '
        '(sb=${cStatic.toString().padLeft(2)} dir=${cDirect.toString().padLeft(3)} '
        'stn=${cStencil.toString().padLeft(3)} str=${cStroke.toString().padLeft(3)} '
        'oth=${cOther.toString().padLeft(2)}) '
        'verts=${res.gpu.vertexCount.toString().padLeft(6)} '
        'tracks=${res.gpu.trackCount.toString().padLeft(4)}'
        '${res.gpu.warnings.isNotEmpty ? '  WARN(${res.gpu.warnings.length})' : ''}',
      );
    }

    compileOne('assets/$base.vgpu');

    // Task 4.5: Compile per-artboard `.vgpu` binaries for multi-artboard `.riv`
    // files (e.g. `rive_joystick_rewards.riv` 9 artboards) so switching
    // artboards in the example app updates the Flutter GPU panel too.
    if (name.endsWith('.riv')) {
      final IrDocument ir = const RiveFrontend().compile(src);
      final List<String> authoredNames = <String>[
        for (int ci = 0; ci < ir.compositions.length; ci++)
          if (ir.compositions[ci].name != null &&
              !ir.compositions[ci].name!.startsWith('__fit_'))
            ir.compositions[ci].name!,
      ];
      if (authoredNames.length > 1) {
        final String defaultName =
            ir.compositions[ir.defaultCompositionIndex].name ?? '';
        for (final String abName in authoredNames) {
          if (abName == defaultName) continue;
          final String safe = abName.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
          compileOne('assets/${base}_$safe.vgpu', artboardName: abName);
        }
      }
    }
  }
}
