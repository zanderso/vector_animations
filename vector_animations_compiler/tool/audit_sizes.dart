// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Repeatable corpus payload size & section breakdown audit tool.
///
/// Usage:
///   dart run vector_animations_compiler/tool/audit_sizes.dart \
///     [--assets-dir=vector_animations/examples/gallery/assets] \
///     [--save-baseline=/tmp/baseline.json] \
///     [--baseline=/tmp/baseline.json] \
///     [--include-vgpu] \
///     [--all-formats]
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

void main(List<String> arguments) {
  final ArgParser parser = ArgParser()
    ..addOption(
      'assets-dir',
      defaultsTo: 'vector_animations/examples/gallery/assets',
      help: 'Directory containing source animation assets.',
    )
    ..addOption(
      'save-baseline',
      help: 'Path to write JSON audit output for future before/after diffs.',
    )
    ..addOption(
      'baseline',
      help: 'Path to previous JSON audit output to compute exact deltas.',
    )
    ..addFlag(
      'include-vgpu',
      negatable: false,
      help: 'Also compile and report .vgpu sizes for each asset.',
    )
    ..addFlag(
      'all-formats',
      negatable: false,
      help: 'Audit all .riv, .json, .lottie, .svga, and .svg assets (default: .riv only).',
    )
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage.');

  final ArgResults args = parser.parse(arguments);
  if (args.flag('help')) {
    stdout.writeln(parser.usage);
    return;
  }

  final Directory assetsDir = Directory(args.option('assets-dir')!);
  if (!assetsDir.existsSync()) {
    stderr.writeln('Assets directory not found: ${assetsDir.path}');
    exitCode = 66;
    return;
  }

  final bool allFormats = args.flag('all-formats');
  final bool includeVgpu = args.flag('include-vgpu');
  final List<File> sourceFiles = assetsDir
      .listSync()
      .whereType<File>()
      .where((File f) {
        final String p = f.path;
        if (p.endsWith('.riv')) return true;
        if (!allFormats) return false;
        return p.endsWith('.json') ||
            p.endsWith('.lottie') ||
            p.endsWith('.svga') ||
            p.endsWith('.svg');
      })
      .toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));

  Map<String, dynamic>? baseline;
  final String? baselinePath = args.option('baseline');
  if (baselinePath != null) {
    final File bf = File(baselinePath);
    if (!bf.existsSync()) {
      stderr.writeln('Baseline file not found: $baselinePath');
      exitCode = 66;
      return;
    }
    baseline = jsonDecode(bf.readAsStringSync()) as Map<String, dynamic>;
  }

  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  final Map<String, dynamic> report = <String, dynamic>{};
  int totalSrc = 0;
  int totalBal = 0;
  int totalSize = 0;
  int totalSpeed = 0;
  int totalVgpu = 0;
  int largerCount = 0;

  final StringBuffer header = StringBuffer()
    ..write('Asset'.padRight(34))
    ..write('Source'.padLeft(10))
    ..write('Bal'.padLeft(10))
    ..write('Bal/Src'.padLeft(8))
    ..write('Size'.padLeft(10))
    ..write('Speed'.padLeft(10));
  if (includeVgpu) {
    header.write('VGPU'.padLeft(10));
  }
  if (baseline != null) {
    header.write('Δ Bal'.padLeft(11));
  }
  header.write(' | Breakdown (balanced)');
  stdout.writeln(header.toString());
  stdout.writeln('-' * 130);

  for (final File file in sourceFiles) {
    final String name = file.path.split(Platform.pathSeparator).last;
    final Uint8List srcBytes = file.readAsBytesSync();
    final CompilationResult bal = compiler.compileBytes(
      srcBytes,
      filenameHint: file.path,
      goal: OptimizationGoal.balanced,
    );
    final CompilationResult size = compiler.compileBytes(
      srcBytes,
      filenameHint: file.path,
      goal: OptimizationGoal.size,
    );
    final CompilationResult speed = compiler.compileBytes(
      srcBytes,
      filenameHint: file.path,
      goal: OptimizationGoal.speed,
    );

    int? vgpuBytes;
    if (includeVgpu) {
      final FlutterGpuCompilationResult vgpu = compiler.compileBytesToFlutterGpu(
        srcBytes,
        filenameHint: file.path,
        goal: OptimizationGoal.balanced,
      );
      vgpuBytes = vgpu.bytes.length;
      totalVgpu += vgpuBytes;
    }

    final VectorAnimationData decoded = codec.decode(bal.bytes);
    final Uint8List rawPayload = _extractRawPayload(bal.bytes);
    final Map<String, int> sections = _measureSections(rawPayload);

    int totalTracks = 0;
    int morphTracks = 0;
    int morphKfs = 0;
    int morphFloats = 0;
    int scalarKfs = 0;
    int skinnedNodes = decoded.skins.length;
    for (final CompositionData c in decoded.compositions) {
      for (final NodeData n in c.nodes) {
        if (n.skinBinding != null) skinnedNodes++;
      }
    }
    for (final AnimationClipData a in decoded.animations) {
      totalTracks += a.tracks.length;
      for (final TrackData t in a.tracks) {
        if (t.valueType == KeyframeValueType.floatList) {
          morphTracks++;
          morphKfs += t.keyframes.length;
          for (final KeyframeData k in t.keyframes) {
            morphFloats += k.floatListValue?.length ?? 0;
          }
        } else {
          scalarKfs += t.keyframes.length;
        }
      }
    }
    final int imgBytes = decoded.images.fold<int>(
      0,
      (int s, ImageAssetData i) => s + i.bytes.length,
    );

    totalSrc += srcBytes.length;
    totalBal += bal.bytes.length;
    totalSize += size.bytes.length;
    totalSpeed += speed.bytes.length;
    if (bal.bytes.length > srcBytes.length) largerCount++;

    final Map<String, dynamic> entry = <String, dynamic>{
      'source': srcBytes.length,
      'balanced': bal.bytes.length,
      'size': size.bytes.length,
      'speed': speed.bytes.length,
      if (vgpuBytes != null) 'vgpu': vgpuBytes,
      'rawUncompressed': rawPayload.length,
      'sections': sections,
      'compositions': decoded.compositions.length,
      'nodes': decoded.compositions.fold<int>(
        0,
        (int s, CompositionData c) => s + c.nodes.length,
      ),
      'skinnedNodes': skinnedNodes,
      'geometries': decoded.geometries.length,
      'animations': decoded.animations.length,
      'tracks': totalTracks,
      'morphTracks': morphTracks,
      'morphKfs': morphKfs,
      'morphFloats': morphFloats,
      'scalarKfs': scalarKfs,
      'images': decoded.images.length,
      'imageBytes': imgBytes,
    };
    report[name] = entry;

    final double ratio = bal.bytes.length / srcBytes.length;
    final StringBuffer line = StringBuffer()
      ..write(name.padRight(34))
      ..write(srcBytes.length.toString().padLeft(10))
      ..write(bal.bytes.length.toString().padLeft(10))
      ..write('${ratio.toStringAsFixed(2)}x'.padLeft(8))
      ..write(size.bytes.length.toString().padLeft(10))
      ..write(speed.bytes.length.toString().padLeft(10));
    if (includeVgpu) {
      line.write((vgpuBytes ?? 0).toString().padLeft(10));
    }
    if (baseline != null) {
      final Map<String, dynamic>? prev = baseline[name] as Map<String, dynamic>?;
      if (prev != null) {
        final int prevBal = prev['balanced'] as int;
        final int delta = bal.bytes.length - prevBal;
        final String sign = delta > 0 ? '+' : '';
        line.write('$sign$delta'.padLeft(11));
      } else {
        line.write('new'.padLeft(11));
      }
    }
    line.write(
      ' | raw=${rawPayload.length}B morph=${morphTracks}t/${morphKfs}kf/${morphFloats}f '
      'skin=$skinnedNodes imgs=${decoded.images.length}(${imgBytes}B)',
    );
    stdout.writeln(line.toString());
  }

  stdout.writeln('-' * 130);
  final StringBuffer totals = StringBuffer()
    ..write('TOTAL (${sourceFiles.length} files, $largerCount > src)'.padRight(34))
    ..write(totalSrc.toString().padLeft(10))
    ..write(totalBal.toString().padLeft(10))
    ..write('${(totalBal / totalSrc).toStringAsFixed(2)}x'.padLeft(8))
    ..write(totalSize.toString().padLeft(10))
    ..write(totalSpeed.toString().padLeft(10));
  if (includeVgpu) {
    totals.write(totalVgpu.toString().padLeft(10));
  }
  if (baseline != null) {
    int prevTotal = 0;
    for (final String k in report.keys) {
      final Map<String, dynamic>? prev = baseline[k] as Map<String, dynamic>?;
      if (prev != null) prevTotal += prev['balanced'] as int;
    }
    final int delta = totalBal - prevTotal;
    final String sign = delta > 0 ? '+' : '';
    totals.write('$sign$delta'.padLeft(11));
  }
  stdout.writeln(totals.toString());

  final String? savePath = args.option('save-baseline');
  if (savePath != null) {
    File(savePath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
    stdout.writeln('Saved baseline JSON to $savePath');
  }
}

Uint8List _extractRawPayload(Uint8List vanimBytes) {
  final ByteData bd = ByteData.sublistView(vanimBytes);
  final int flags = bd.getUint16(5, Endian.little);
  final bool hasTrailer =
      (flags & (CodecFlags.rawImageTrailer | CodecFlags.compressedFontTrailer)) !=
          0;
  final Uint8List body = hasTrailer
      ? Uint8List.sublistView(
          vanimBytes,
          16,
          16 + bd.getUint32(12, Endian.little),
        )
      : Uint8List.sublistView(vanimBytes, 12);
  if ((flags & CodecFlags.compressed) != 0) {
    return Uint8List.fromList(ZLibCodec().decode(body));
  }
  return body;
}

Map<String, int> _measureSections(Uint8List rawPayload) {
  // Simple lightweight tag presence & overall payload byte measurement.
  return <String, int>{'payloadBytes': rawPayload.length};
}
