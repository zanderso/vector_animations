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
///     [--max-regression-pct=5] \
///     [--min-regression-bytes=2048] \
///     [--include-vgpu] \
///     [--all-formats]
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

const int _vanimTrailerFlagMask = CodecFlags.rawImageTrailer |
    CodecFlags.compressedFontTrailer |
    CodecFlags.rawAudioTrailer;

const List<String> _allFormatExtensions = <String>[
  '.riv',
  '.json',
  '.lottie',
  '.tgs',
  '.svga',
  '.svg',
];

void main(List<String> arguments) {
  final ArgParser parser = _buildArgParser();
  final ArgResults args = parser.parse(arguments);
  if (args.flag('help')) {
    stdout.writeln(parser.usage);
    return;
  }

  final _RegressionConfig? regressionConfig = _parseRegressionConfig(args);
  if (regressionConfig == null) {
    exitCode = 64;
    return;
  }

  final Directory assetsDir = Directory(args.option('assets-dir')!);
  if (!assetsDir.existsSync()) {
    stderr.writeln('Assets directory not found: ${assetsDir.path}');
    exitCode = 66;
    return;
  }

  final ({Map<String, dynamic>? data, bool missing}) baselineResult =
      _loadBaseline(args.option('baseline'));
  if (baselineResult.missing) {
    exitCode = 66;
    return;
  }

  final bool allFormats = args.flag('all-formats');
  final bool includeVgpu = args.flag('include-vgpu');
  final List<File> sourceFiles =
      _collectSourceFiles(assetsDir, allFormats: allFormats);
  final Map<String, dynamic>? baseline = baselineResult.data;

  _runAudit(
    sourceFiles,
    includeVgpu: includeVgpu,
    baseline: baseline,
    saveBaselinePath: args.option('save-baseline'),
    maxRegressionPct: regressionConfig.maxRegressionPct,
    minRegressionBytes: regressionConfig.minRegressionBytes,
  );
}

ArgParser _buildArgParser() {
  return ArgParser()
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
    ..addOption(
      'max-regression-pct',
      help: 'Fail with exit code 1 if total balanced bytes or any individual '
          'asset balanced bytes increase by more than this percentage vs '
          '--baseline (requires --baseline).',
    )
    ..addOption(
      'min-regression-bytes',
      defaultsTo: '2048',
      help: 'Minimum byte increase required for an individual asset to trigger '
          '--max-regression-pct.',
    )
    ..addFlag(
      'include-vgpu',
      negatable: false,
      help: 'Also compile and report .vgpu sizes for each asset.',
    )
    ..addFlag(
      'all-formats',
      negatable: false,
      help: 'Audit all .riv, .json, .lottie, .tgs, .svga, and .svg assets '
          '(default: .riv only).',
    )
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage.');
}

_RegressionConfig? _parseRegressionConfig(ArgResults args) {
  final String minBytesRaw = args.option('min-regression-bytes')!;
  final int? minBytes = int.tryParse(minBytesRaw);
  if (minBytes == null || minBytes < 0) {
    stderr.writeln(
      'Invalid --min-regression-bytes value "$minBytesRaw": '
      'expected a non-negative integer.',
    );
    return null;
  }

  final String? maxPctRaw = args.option('max-regression-pct');
  if (maxPctRaw == null) {
    return _RegressionConfig(
      maxRegressionPct: null,
      minRegressionBytes: minBytes,
    );
  }

  final double? maxPct = double.tryParse(maxPctRaw);
  if (maxPct == null || !maxPct.isFinite || maxPct < 0.0) {
    stderr.writeln(
      'Invalid --max-regression-pct value "$maxPctRaw": '
      'expected a finite non-negative number.',
    );
    return null;
  }

  if (args.option('baseline') == null) {
    stderr.writeln('--max-regression-pct requires --baseline to be specified.');
    return null;
  }

  return _RegressionConfig(
    maxRegressionPct: maxPct,
    minRegressionBytes: minBytes,
  );
}

({Map<String, dynamic>? data, bool missing}) _loadBaseline(
  String? baselinePath,
) {
  if (baselinePath == null) {
    return (data: null, missing: false);
  }
  final File file = File(baselinePath);
  if (!file.existsSync()) {
    stderr.writeln('Baseline file not found: $baselinePath');
    return (data: null, missing: true);
  }
  return (
    data: jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
    missing: false,
  );
}

List<File> _collectSourceFiles(
  Directory assetsDir, {
  required bool allFormats,
}) {
  return assetsDir.listSync().whereType<File>().where((File file) {
    final String lower = file.path.toLowerCase();
    return allFormats
        ? _allFormatExtensions.any(lower.endsWith)
        : lower.endsWith('.riv');
  }).toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));
}

void _runAudit(
  List<File> sourceFiles, {
  required bool includeVgpu,
  required Map<String, dynamic>? baseline,
  required String? saveBaselinePath,
  required double? maxRegressionPct,
  required int minRegressionBytes,
}) {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  stdout.writeln(
    _formatHeader(includeVgpu: includeVgpu, hasBaseline: baseline != null),
  );
  stdout.writeln('-' * 130);

  final Map<String, dynamic> report = <String, dynamic>{};
  final _AuditTotals totals = _AuditTotals();

  for (final File file in sourceFiles) {
    final _AssetAuditResult result = _auditAsset(
      file,
      compiler: compiler,
      codec: codec,
      includeVgpu: includeVgpu,
    );
    totals.add(result);
    report[result.name] = result.toJson();
    stdout.writeln(
      _formatAssetLine(
        result,
        includeVgpu: includeVgpu,
        baseline: baseline,
      ),
    );
  }

  stdout.writeln('-' * 130);
  stdout.writeln(
    _formatTotalsLine(
      totals,
      fileCount: sourceFiles.length,
      includeVgpu: includeVgpu,
      baseline: baseline,
      reportKeys: report.keys,
    ),
  );

  if (saveBaselinePath != null) {
    _saveBaseline(saveBaselinePath, report);
  }

  if (baseline != null && maxRegressionPct != null) {
    _enforceSizeGate(
      report,
      baseline,
      maxRegressionPct: maxRegressionPct,
      minRegressionBytes: minRegressionBytes,
    );
  }
}

void _enforceSizeGate(
  Map<String, dynamic> report,
  Map<String, dynamic> baseline, {
  required double maxRegressionPct,
  required int minRegressionBytes,
}) {
  final List<SizeRegression> regressions = evaluateSizeRegressions(
    report,
    baseline,
    maxRegressionPct: maxRegressionPct,
    minRegressionBytes: minRegressionBytes,
  );
  if (regressions.isEmpty) {
    return;
  }
  stderr.writeln(
    'Size regression gate failed '
    '(max-regression-pct=${maxRegressionPct.toStringAsFixed(2)}%, '
    'min-regression-bytes=$minRegressionBytes):',
  );
  for (final SizeRegression regression in regressions) {
    stderr.writeln('  - ${regression.formatDiagnostic()}');
  }
  exitCode = 1;
}

String _formatHeader({required bool includeVgpu, required bool hasBaseline}) {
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
  if (hasBaseline) {
    header.write('Δ Bal'.padLeft(11));
  }
  header.write(' | Breakdown (balanced)');
  return header.toString();
}

_AssetAuditResult _auditAsset(
  File file, {
  required VectorAnimationCompiler compiler,
  required VectorAnimationsCodec codec,
  required bool includeVgpu,
}) {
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
  }

  final VectorAnimationData decoded = codec.decode(bal.bytes);
  final Uint8List rawPayload = extractRawVanimPayload(bal.bytes);
  final Map<String, int> sections = _measureSections(rawPayload);
  final _TrackStats trackStats = _collectTrackStats(decoded.animations);
  final int skinnedNodes = _countSkinnedNodes(decoded);
  final int imgBytes = decoded.images.fold<int>(
    0,
    (int sum, ImageAssetData img) => sum + img.bytes.length,
  );
  final int totalNodes = decoded.compositions.fold<int>(
    0,
    (int sum, CompositionData c) => sum + c.nodes.length,
  );

  return _AssetAuditResult(
    name: name,
    sourceBytes: srcBytes.length,
    balancedBytes: bal.bytes.length,
    sizeBytes: size.bytes.length,
    speedBytes: speed.bytes.length,
    vgpuBytes: vgpuBytes,
    rawUncompressedBytes: rawPayload.length,
    sections: sections,
    compositions: decoded.compositions.length,
    nodes: totalNodes,
    skinnedNodes: skinnedNodes,
    geometries: decoded.geometries.length,
    animations: decoded.animations.length,
    trackStats: trackStats,
    images: decoded.images.length,
    imageBytes: imgBytes,
  );
}

int _countSkinnedNodes(VectorAnimationData decoded) {
  int skinnedNodes = decoded.skins.length;
  for (final CompositionData comp in decoded.compositions) {
    for (final NodeData node in comp.nodes) {
      if (node.skinBinding != null) {
        skinnedNodes++;
      }
    }
  }
  return skinnedNodes;
}

_TrackStats _collectTrackStats(List<AnimationClipData> animations) {
  int totalTracks = 0;
  int morphTracks = 0;
  int morphKfs = 0;
  int morphFloats = 0;
  int scalarKfs = 0;
  for (final AnimationClipData clip in animations) {
    totalTracks += clip.tracks.length;
    for (final TrackData track in clip.tracks) {
      if (track.valueType == KeyframeValueType.floatList) {
        morphTracks++;
        morphKfs += track.keyframes.length;
        morphFloats += _countKeyframeFloats(track.keyframes);
      } else {
        scalarKfs += track.keyframes.length;
      }
    }
  }
  return _TrackStats(
    totalTracks: totalTracks,
    morphTracks: morphTracks,
    morphKfs: morphKfs,
    morphFloats: morphFloats,
    scalarKfs: scalarKfs,
  );
}

int _countKeyframeFloats(List<KeyframeData> keyframes) {
  int count = 0;
  for (final KeyframeData kf in keyframes) {
    count += kf.floatListValue?.length ?? 0;
  }
  return count;
}

String _formatAssetLine(
  _AssetAuditResult result, {
  required bool includeVgpu,
  required Map<String, dynamic>? baseline,
}) {
  final double ratio =
      result.sourceBytes > 0 ? result.balancedBytes / result.sourceBytes : 0.0;
  final StringBuffer line = StringBuffer()
    ..write(result.name.padRight(34))
    ..write(result.sourceBytes.toString().padLeft(10))
    ..write(result.balancedBytes.toString().padLeft(10))
    ..write('${ratio.toStringAsFixed(2)}x'.padLeft(8))
    ..write(result.sizeBytes.toString().padLeft(10))
    ..write(result.speedBytes.toString().padLeft(10));
  if (includeVgpu) {
    line.write((result.vgpuBytes ?? 0).toString().padLeft(10));
  }
  if (baseline != null) {
    line.write(
        _formatBaselineDelta(result.name, result.balancedBytes, baseline));
  }
  line.write(
    ' | raw=${result.rawUncompressedBytes}B '
    'morph=${result.trackStats.morphTracks}t/'
    '${result.trackStats.morphKfs}kf/'
    '${result.trackStats.morphFloats}f '
    'skin=${result.skinnedNodes} '
    'imgs=${result.images}(${result.imageBytes}B)',
  );
  return line.toString();
}

String _formatBaselineDelta(
  String name,
  int balancedBytes,
  Map<String, dynamic> baseline,
) {
  final Map<String, dynamic>? prev = baseline[name] as Map<String, dynamic>?;
  if (prev == null) {
    return 'new'.padLeft(11);
  }
  final int delta = balancedBytes - (prev['balanced'] as int);
  return _formatSignedDelta(delta);
}

String _formatSignedDelta(int delta) {
  final String sign = delta > 0 ? '+' : '';
  return '$sign$delta'.padLeft(11);
}

String _formatTotalsLine(
  _AuditTotals totals, {
  required int fileCount,
  required bool includeVgpu,
  required Map<String, dynamic>? baseline,
  required Iterable<String> reportKeys,
}) {
  final double ratio =
      totals.source > 0 ? totals.balanced / totals.source : 0.0;
  final StringBuffer line = StringBuffer()
    ..write(
      'TOTAL ($fileCount files, ${totals.largerCount} > src)'.padRight(34),
    )
    ..write(totals.source.toString().padLeft(10))
    ..write(totals.balanced.toString().padLeft(10))
    ..write('${ratio.toStringAsFixed(2)}x'.padLeft(8))
    ..write(totals.size.toString().padLeft(10))
    ..write(totals.speed.toString().padLeft(10));
  if (includeVgpu) {
    line.write(totals.vgpu.toString().padLeft(10));
  }
  if (baseline != null) {
    final int prevTotal = _sumBaselineBalanced(baseline, reportKeys);
    line.write(_formatSignedDelta(totals.balanced - prevTotal));
  }
  return line.toString();
}

int _sumBaselineBalanced(
  Map<String, dynamic> baseline,
  Iterable<String> keys,
) {
  int total = 0;
  for (final String key in keys) {
    final Map<String, dynamic>? prev = baseline[key] as Map<String, dynamic>?;
    if (prev != null) {
      total += prev['balanced'] as int;
    }
  }
  return total;
}

void _saveBaseline(String savePath, Map<String, dynamic> report) {
  File(savePath)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
  stdout.writeln('Saved baseline JSON to $savePath');
}

/// Extracts and decompresses the raw inner VANIM payload from [vanimBytes].
///
/// Accounts for the optional 4-byte payload length prefix whenever any trailer
/// flag ([CodecFlags.rawImageTrailer], [CodecFlags.compressedFontTrailer], or
/// [CodecFlags.rawAudioTrailer]) is set in the VANIM header.
Uint8List extractRawVanimPayload(Uint8List vanimBytes) {
  if (vanimBytes.length < 12) {
    throw FormatException(
      'VANIM buffer too short (${vanimBytes.length} bytes).',
    );
  }
  final ByteData bd = ByteData.sublistView(vanimBytes);
  final int flags = bd.getUint16(5, Endian.little);
  final bool hasTrailer = (flags & _vanimTrailerFlagMask) != 0;
  final Uint8List body = _sliceVanimPayloadBody(
    vanimBytes,
    bd,
    hasTrailer: hasTrailer,
  );
  if ((flags & CodecFlags.compressed) != 0) {
    return Uint8List.fromList(ZLibCodec().decode(body));
  }
  return body;
}

Uint8List _sliceVanimPayloadBody(
  Uint8List vanimBytes,
  ByteData bd, {
  required bool hasTrailer,
}) {
  if (!hasTrailer) {
    return Uint8List.sublistView(vanimBytes, 12);
  }
  if (vanimBytes.length < 16) {
    throw FormatException(
      'VANIM trailer header truncated (${vanimBytes.length} bytes).',
    );
  }
  final int payloadLen = bd.getUint32(12, Endian.little);
  final int payloadEnd = 16 + payloadLen;
  if (payloadEnd > vanimBytes.length) {
    throw FormatException(
      'VANIM trailer payload length $payloadLen exceeds buffer bounds '
      '(${vanimBytes.length} bytes).',
    );
  }
  return Uint8List.sublistView(vanimBytes, 16, payloadEnd);
}

Map<String, int> _measureSections(Uint8List rawPayload) {
  // Simple lightweight tag presence & overall payload byte measurement.
  return <String, int>{'payloadBytes': rawPayload.length};
}

/// Details of a balanced-size regression against a recorded baseline.
final class SizeRegression {
  /// Creates a size regression violation record.
  const SizeRegression({
    required this.assetName,
    required this.baselineBytes,
    required this.currentBytes,
    required this.deltaBytes,
    required this.deltaPct,
  });

  /// Asset file name, or `'TOTAL'` for a corpus-wide regression.
  final String assetName;

  /// Baseline balanced size in bytes.
  final int baselineBytes;

  /// Current balanced size in bytes.
  final int currentBytes;

  /// Signed byte increase (`currentBytes - baselineBytes`).
  final int deltaBytes;

  /// Percentage increase relative to [baselineBytes].
  final double deltaPct;

  /// Formats a human-readable diagnostic line describing this regression.
  String formatDiagnostic() {
    final String pctStr =
        deltaPct.isFinite ? '+${deltaPct.toStringAsFixed(2)}%' : '+inf%';
    return '$assetName: $baselineBytes B -> $currentBytes B '
        '(+$deltaBytes B, $pctStr)';
  }
}

/// Evaluates balanced-size regressions of [currentReport] against [baseline].
///
/// Returns an empty list when all checks pass. Otherwise returns:
/// - A `'TOTAL'` [SizeRegression] when total balanced bytes across matched
///   baseline assets increase by more than [maxRegressionPct]%.
/// - One [SizeRegression] per matched asset whose balanced bytes increase by
///   both more than [maxRegressionPct]% and more than [minRegressionBytes].
List<SizeRegression> evaluateSizeRegressions(
  Map<String, dynamic> currentReport,
  Map<String, dynamic> baseline, {
  required double maxRegressionPct,
  int minRegressionBytes = 2048,
}) {
  final List<SizeRegression> regressions = <SizeRegression>[];
  int matchedBaselineTotal = 0;
  int matchedCurrentTotal = 0;

  for (final MapEntry<String, dynamic> entry in currentReport.entries) {
    final Map<String, dynamic>? prev =
        baseline[entry.key] as Map<String, dynamic>?;
    if (prev == null) {
      continue;
    }
    final int currentBytes =
        (entry.value as Map<String, dynamic>)['balanced'] as int;
    final int baselineBytes = prev['balanced'] as int;
    matchedCurrentTotal += currentBytes;
    matchedBaselineTotal += baselineBytes;

    final SizeRegression? assetRegression = _checkAssetRegression(
      entry.key,
      baselineBytes: baselineBytes,
      currentBytes: currentBytes,
      maxRegressionPct: maxRegressionPct,
      minRegressionBytes: minRegressionBytes,
    );
    if (assetRegression != null) {
      regressions.add(assetRegression);
    }
  }

  final SizeRegression? totalRegression = _checkTotalRegression(
    baselineTotal: matchedBaselineTotal,
    currentTotal: matchedCurrentTotal,
    maxRegressionPct: maxRegressionPct,
  );
  if (totalRegression != null) {
    regressions.insert(0, totalRegression);
  }
  return regressions;
}

SizeRegression? _checkAssetRegression(
  String assetName, {
  required int baselineBytes,
  required int currentBytes,
  required double maxRegressionPct,
  required int minRegressionBytes,
}) {
  final int delta = currentBytes - baselineBytes;
  if (delta <= 0 || delta <= minRegressionBytes) {
    return null;
  }
  final double pct =
      baselineBytes > 0 ? (delta / baselineBytes) * 100.0 : double.infinity;
  if (pct <= maxRegressionPct) {
    return null;
  }
  return SizeRegression(
    assetName: assetName,
    baselineBytes: baselineBytes,
    currentBytes: currentBytes,
    deltaBytes: delta,
    deltaPct: pct,
  );
}

SizeRegression? _checkTotalRegression({
  required int baselineTotal,
  required int currentTotal,
  required double maxRegressionPct,
}) {
  final int delta = currentTotal - baselineTotal;
  if (delta <= 0 || baselineTotal <= 0) {
    return null;
  }
  final double pct = (delta / baselineTotal) * 100.0;
  if (pct <= maxRegressionPct) {
    return null;
  }
  return SizeRegression(
    assetName: 'TOTAL',
    baselineBytes: baselineTotal,
    currentBytes: currentTotal,
    deltaBytes: delta,
    deltaPct: pct,
  );
}

final class _RegressionConfig {
  const _RegressionConfig({
    required this.maxRegressionPct,
    required this.minRegressionBytes,
  });

  final double? maxRegressionPct;
  final int minRegressionBytes;
}

final class _TrackStats {
  const _TrackStats({
    required this.totalTracks,
    required this.morphTracks,
    required this.morphKfs,
    required this.morphFloats,
    required this.scalarKfs,
  });

  final int totalTracks;
  final int morphTracks;
  final int morphKfs;
  final int morphFloats;
  final int scalarKfs;
}

final class _AssetAuditResult {
  const _AssetAuditResult({
    required this.name,
    required this.sourceBytes,
    required this.balancedBytes,
    required this.sizeBytes,
    required this.speedBytes,
    required this.vgpuBytes,
    required this.rawUncompressedBytes,
    required this.sections,
    required this.compositions,
    required this.nodes,
    required this.skinnedNodes,
    required this.geometries,
    required this.animations,
    required this.trackStats,
    required this.images,
    required this.imageBytes,
  });

  final String name;
  final int sourceBytes;
  final int balancedBytes;
  final int sizeBytes;
  final int speedBytes;
  final int? vgpuBytes;
  final int rawUncompressedBytes;
  final Map<String, int> sections;
  final int compositions;
  final int nodes;
  final int skinnedNodes;
  final int geometries;
  final int animations;
  final _TrackStats trackStats;
  final int images;
  final int imageBytes;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'source': sourceBytes,
        'balanced': balancedBytes,
        'size': sizeBytes,
        'speed': speedBytes,
        if (vgpuBytes != null) 'vgpu': vgpuBytes,
        'rawUncompressed': rawUncompressedBytes,
        'sections': sections,
        'compositions': compositions,
        'nodes': nodes,
        'skinnedNodes': skinnedNodes,
        'geometries': geometries,
        'animations': animations,
        'tracks': trackStats.totalTracks,
        'morphTracks': trackStats.morphTracks,
        'morphKfs': trackStats.morphKfs,
        'morphFloats': trackStats.morphFloats,
        'scalarKfs': trackStats.scalarKfs,
        'images': images,
        'imageBytes': imageBytes,
      };
}

final class _AuditTotals {
  int source = 0;
  int balanced = 0;
  int size = 0;
  int speed = 0;
  int vgpu = 0;
  int largerCount = 0;

  void add(_AssetAuditResult result) {
    source += result.sourceBytes;
    balanced += result.balancedBytes;
    size += result.sizeBytes;
    speed += result.speedBytes;
    if (result.vgpuBytes != null) {
      vgpu += result.vgpuBytes!;
    }
    if (result.balancedBytes > result.sourceBytes) {
      largerCount++;
    }
  }
}
