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
  final Map<String, int> sections = measureVanimSections(bal.bytes);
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
Uint8List extractRawVanimPayload(Uint8List vanimBytes) =>
    _parseVanimFrame(vanimBytes).rawPayload;

/// Measures per-section uncompressed payload and trailer byte sizes in
/// [vanimBytes].
///
/// Payload section entries (`'header'`, each present [SectionTag] name, and
/// `'endOfStream'`) sum to the uncompressed payload length. When trailer flags
/// are set, `'imageTrailer'`, `'fontTrailer'`, and `'audioTrailer'` report the
/// exact byte counts stored in the binary trailer following the payload.
Map<String, int> measureVanimSections(Uint8List vanimBytes) {
  final _VanimFrame frame = _parseVanimFrame(vanimBytes);
  return _measureSections(
    frame.rawPayload,
    flags: frame.flags,
    trailerLength: frame.trailerLength,
  );
}

_VanimFrame _parseVanimFrame(Uint8List vanimBytes) {
  if (vanimBytes.length < 12) {
    throw FormatException(
      'VANIM buffer too short (${vanimBytes.length} bytes).',
    );
  }
  final ByteData bd = ByteData.sublistView(vanimBytes);
  final int magic = bd.getUint32(0, Endian.little);
  if (magic != kVanimMagicNumber) {
    throw FormatException(
      'Invalid VANIM magic number: 0x${magic.toRadixString(16)}.',
    );
  }
  final int version = bd.getUint8(4);
  if (version != kVanimVersion) {
    throw FormatException(
      'Unsupported VANIM version: $version (expected $kVanimVersion).',
    );
  }
  final int flags = bd.getUint16(5, Endian.little);
  final int declaredUncompressed = bd.getUint32(8, Endian.little);
  final bool hasTrailer = (flags & _vanimTrailerFlagMask) != 0;
  final ({Uint8List body, int trailerLength}) sliced = _sliceVanimPayloadBody(
    vanimBytes,
    bd,
    hasTrailer: hasTrailer,
  );
  final Uint8List rawPayload = (flags & CodecFlags.compressed) != 0
      ? Uint8List.fromList(ZLibCodec().decode(sliced.body))
      : sliced.body;
  if (rawPayload.length != declaredUncompressed) {
    throw FormatException(
      'VANIM payload size mismatch: header declared $declaredUncompressed '
      'bytes, got ${rawPayload.length}.',
    );
  }
  return _VanimFrame(
    flags: flags,
    rawPayload: rawPayload,
    trailerLength: sliced.trailerLength,
  );
}

({Uint8List body, int trailerLength}) _sliceVanimPayloadBody(
  Uint8List vanimBytes,
  ByteData bd, {
  required bool hasTrailer,
}) {
  if (!hasTrailer) {
    return (
      body: Uint8List.sublistView(vanimBytes, 12),
      trailerLength: 0,
    );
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
  return (
    body: Uint8List.sublistView(vanimBytes, 16, payloadEnd),
    trailerLength: vanimBytes.length - payloadEnd,
  );
}

Map<String, int> _measureSections(
  Uint8List rawPayload, {
  required int flags,
  required int trailerLength,
}) {
  final AnimationReadBuffer buf = AnimationReadBuffer(rawPayload);
  final _SectionParseContext ctx = _SectionParseContext(flags);
  final Map<String, int> sections = <String, int>{};

  // Global payload header: width, height, fps, inPoint, outPoint,
  // defaultCompositionIndex, defaultAnimationIndex.
  buf.getBytes(20);
  buf.getVarUint();
  buf.getVarUint();
  sections['header'] = buf.offset;

  while (buf.hasRemaining) {
    final int start = buf.offset;
    final int tag = buf.getUint8();
    if (tag == SectionTag.endOfStream) {
      sections['endOfStream'] = (sections['endOfStream'] ?? 0) + 1;
      break;
    }
    _skipSectionBody(buf, tag, ctx);
    final String name = _sectionTagName(tag);
    sections[name] = (sections[name] ?? 0) + (buf.offset - start);
  }

  _recordTrailerSections(sections, ctx, trailerLength);
  return sections;
}

void _recordTrailerSections(
  Map<String, int> sections,
  _SectionParseContext ctx,
  int trailerLength,
) {
  if (ctx.totalTrailerBytes > trailerLength) {
    throw FormatException(
      'VANIM trailer sections declare ${ctx.totalTrailerBytes} bytes, '
      'exceeding available trailer length $trailerLength.',
    );
  }
  if (ctx.imageTrailerBytes > 0) {
    sections['imageTrailer'] = ctx.imageTrailerBytes;
  }
  if (ctx.fontTrailerBytes > 0) {
    sections['fontTrailer'] = ctx.fontTrailerBytes;
  }
  if (ctx.audioTrailerBytes > 0) {
    sections['audioTrailer'] = ctx.audioTrailerBytes;
  }
}

String _sectionTagName(int tag) => switch (tag) {
      SectionTag.strings => 'strings',
      SectionTag.images => 'images',
      SectionTag.geometries => 'geometries',
      SectionTag.shaders => 'shaders',
      SectionTag.paints => 'paints',
      SectionTag.textConfigs => 'textConfigs',
      SectionTag.effects => 'effects',
      SectionTag.compositions => 'compositions',
      SectionTag.animations => 'animations',
      SectionTag.stateMachines => 'stateMachines',
      SectionTag.floatListPool => 'floatListPool',
      SectionTag.skins => 'skins',
      SectionTag.compositionFlags => 'compositionFlags',
      SectionTag.fonts => 'fonts',
      SectionTag.textRuns => 'textRuns',
      SectionTag.viewModels => 'viewModels',
      SectionTag.nestedStateMachines => 'nestedStateMachines',
      SectionTag.followPaths => 'followPaths',
      SectionTag.liveConstraints => 'liveConstraints',
      SectionTag.liveFlexLayouts => 'liveFlexLayouts',
      SectionTag.audioAssets => 'audioAssets',
      SectionTag.audioCues => 'audioCues',
      _ => throw FormatException(
          'Unknown VANIM section tag: 0x${tag.toRadixString(16)}',
        ),
    };

void _skipSectionBody(
  AnimationReadBuffer buf,
  int tag,
  _SectionParseContext ctx,
) {
  switch (tag) {
    case SectionTag.strings:
      _skipStringsSection(buf);
    case SectionTag.images:
      _skipImagesSection(buf, ctx);
    case SectionTag.geometries:
      _skipGeometriesSection(buf, fp16Paths: ctx.fp16Paths);
    case SectionTag.shaders:
      _skipShadersSection(buf);
    case SectionTag.paints:
      _skipPaintsSection(buf);
    case SectionTag.textConfigs:
      buf.getBytes(buf.getVarUint() * 28);
    case SectionTag.textRuns:
      _skipTextRunsSection(buf);
    case SectionTag.fonts:
      _skipFontsSection(buf, ctx);
    case SectionTag.effects:
      _skipEffectsSection(buf);
    case SectionTag.compositions:
      _skipCompositionsSection(buf);
    case SectionTag.compositionFlags:
      buf.getBytes(buf.getVarUint());
    case SectionTag.skins:
      _skipSkinsSection(buf);
    case SectionTag.floatListPool:
      _skipFloatListPoolSection(buf, fp16Keyframes: ctx.fp16Keyframes);
    case SectionTag.animations:
      _skipAnimationsSection(buf, ctx);
    case SectionTag.stateMachines:
      _skipStateMachinesSection(buf);
    case SectionTag.viewModels:
      _skipViewModelsSection(buf);
    case SectionTag.nestedStateMachines:
      _skipNestedStateMachinesSection(buf);
    case SectionTag.followPaths:
      _skipFollowPathsSection(buf);
    case SectionTag.liveConstraints:
      _skipLiveConstraintsSection(buf);
    case SectionTag.liveFlexLayouts:
      _skipLiveFlexLayoutsSection(buf);
    case SectionTag.audioAssets:
      _skipAudioAssetsSection(buf, ctx);
    case SectionTag.audioCues:
      _skipAudioCuesSection(buf);
    default:
      throw FormatException(
        'Unknown VANIM section tag: 0x${tag.toRadixString(16)}',
      );
  }
}

T _readEnum<T>(AnimationReadBuffer buf, List<T> values, String name) =>
    _enumAt(buf.getUint8(), values, name);

T _enumAt<T>(int index, List<T> values, String name) {
  if (index < 0 || index >= values.length) {
    throw FormatException('Invalid $name enum index: $index.');
  }
  return values[index];
}

int _popCount16(int bits) {
  int x = bits & 0xFFFF;
  x = (x & 0x5555) + ((x >> 1) & 0x5555);
  x = (x & 0x3333) + ((x >> 2) & 0x3333);
  x = (x & 0x0F0F) + ((x >> 4) & 0x0F0F);
  return (x & 0x00FF) + ((x >> 8) & 0x00FF);
}

void _skipLengthPrefixed(AnimationReadBuffer buf) {
  buf.getBytes(buf.getVarUint());
}

void _skipFloatList(AnimationReadBuffer buf, {bool halfPrecision = false}) {
  final int count = buf.getVarUint();
  buf.getBytes(count * (halfPrecision ? 2 : 4));
}

void _skipUint16List(AnimationReadBuffer buf) {
  buf.getBytes(buf.getVarUint() * 2);
}

void _skipUint32List(AnimationReadBuffer buf) {
  buf.getBytes(buf.getVarUint() * 4);
}

void _skipVarUintList(AnimationReadBuffer buf, int count) {
  for (int i = 0; i < count; i++) {
    buf.getVarUint();
  }
}

void _skipVarIntList(AnimationReadBuffer buf, int count) {
  for (int i = 0; i < count; i++) {
    buf.getVarInt();
  }
}

void _skipStringsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    _skipLengthPrefixed(buf);
  }
}

bool _isPrecompressedImageFormat(CodecImageFormat format) =>
    format == CodecImageFormat.png ||
    format == CodecImageFormat.jpeg ||
    format == CodecImageFormat.webp;

void _skipImagesSection(AnimationReadBuffer buf, _SectionParseContext ctx) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    final CodecImageFormat fmt =
        _readEnum(buf, CodecImageFormat.values, 'CodecImageFormat');
    buf.getVarUint(); // width
    buf.getVarUint(); // height
    buf.getUint16(); // nameId
    if (ctx.useRawImageTrailer && _isPrecompressedImageFormat(fmt)) {
      ctx.imageTrailerBytes += buf.getVarUint();
    } else {
      _skipLengthPrefixed(buf);
    }
  }
}

void _skipGeometriesSection(
  AnimationReadBuffer buf, {
  required bool fp16Paths,
}) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    final GeometryKind kind =
        _readEnum(buf, GeometryKind.values, 'GeometryKind');
    buf.getUint8(); // fillRule
    switch (kind) {
      case GeometryKind.staticPath:
      case GeometryKind.morphPath:
        final bool isStatic = kind == GeometryKind.staticPath;
        _skipLengthPrefixed(buf);
        _skipFloatList(buf, halfPrecision: fp16Paths && isStatic);
      case GeometryKind.rect:
      case GeometryKind.ellipse:
      case GeometryKind.polystar:
        _skipFloatList(buf, halfPrecision: fp16Paths);
      case GeometryKind.uvMesh:
        _skipFloatList(buf);
        _skipFloatList(buf);
        _skipVarUintList(buf, buf.getVarUint());
    }
  }
}

void _skipShadersSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    final ShaderKind kind = _readEnum(buf, ShaderKind.values, 'ShaderKind');
    buf.getUint8(); // tileMode
    if (kind == ShaderKind.customGlsl) {
      buf.getUint16();
      _skipFloatList(buf);
    } else {
      _skipGradientShader(buf, kind);
    }
  }
}

void _skipGradientShader(AnimationReadBuffer buf, ShaderKind kind) {
  buf.getBytes(16); // startX, startY, endX, endY
  if (kind == ShaderKind.radialGradient) {
    buf.getBytes(4); // radius
    if (buf.getBool()) {
      buf.getBytes(12); // focalX, focalY, focalRadius
    }
  }
  _skipUint32List(buf); // colors
  _skipFloatList(buf); // stops
  if (buf.getBool()) {
    buf.getBytes(24); // 6-float transform
  }
}

void _skipPaintsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    final CodecPaintStyle style =
        _readEnum(buf, CodecPaintStyle.values, 'CodecPaintStyle');
    buf.getBytes(11); // color(4) + opacity(4) + blendMode(1) + shaderId(2)
    if (style == CodecPaintStyle.stroke) {
      buf.getBytes(10); // strokeWidth(4) + cap(1) + join(1) + miterLimit(4)
      _skipFloatList(buf); // dashArray
      buf.getBytes(4); // dashOffset
    }
  }
}

void _skipTextRunsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    final int bmByte = buf.getUint8();
    if ((bmByte & 0x10) != 0) {
      buf.getBytes(4); // boxHeight
    }
    final int runCount = buf.getVarUint();
    for (int r = 0; r < runCount; r++) {
      _skipTextRun(buf);
    }
  }
}

void _skipTextRun(AnimationReadBuffer buf) {
  buf.getBytes(10); // textId(2) + fontFamId(2) + fontSize(4) + fontWeight(2)
  final int runFlags = buf.getUint8();
  buf.getBytes(12); // letterSpacing(4) + fill(2) + stroke(2) + blurSigma(4)
  if ((runFlags & 0x02) != 0) {
    buf.getBytes(buf.getVarUint() * 6); // extraFillPaintId(2) + blurSigma(4)
  }
}

void _skipFontsSection(AnimationReadBuffer buf, _SectionParseContext ctx) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    buf.getUint16(); // nameId
    if (!ctx.useCompressedFontTrailer) {
      _skipLengthPrefixed(buf);
    } else {
      buf.getBytes(5); // ascent(4) + varWght(1)
      ctx.fontTrailerBytes += buf.getVarUint();
    }
  }
}

void _skipAudioAssetsSection(
  AnimationReadBuffer buf,
  _SectionParseContext ctx,
) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    buf.getUint8(); // format
    buf.getUint16(); // nameId
    buf.getVarUint(); // durationMs
    final int assetFlags = buf.getUint8();
    if ((assetFlags & 0x01) == 0) {
      continue; // external audio asset
    }
    if (ctx.useRawAudioTrailer) {
      ctx.audioTrailerBytes += buf.getVarUint();
    } else {
      _skipLengthPrefixed(buf);
    }
  }
}

void _skipAudioCuesSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    _skipAudioCue(buf);
  }
}

void _skipAudioCue(AnimationReadBuffer buf) {
  buf.getUint16(); // assetId
  final int kindFlags = buf.getUint8();
  final AudioCueKind kind =
      _enumAt(kindFlags & 0x03, AudioCueKind.values, 'AudioCueKind');
  buf.getVarUint(); // compositionIndex
  if ((kindFlags & (1 << 6)) != 0) buf.getUint16(); // animationIndex
  if ((kindFlags & (1 << 5)) != 0) buf.getUint16(); // eventNameId
  buf.getBytes(kind == AudioCueKind.ranged ? 8 : 4); // startFrame [+ endFrame]
  if ((kindFlags & (1 << 4)) != 0) buf.getVarUint(); // clipOffsetMs
  if ((kindFlags & (1 << 3)) != 0) buf.getBytes(4); // volume
}

void _skipEffectsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    buf.getUint8(); // kind
    _skipFloatList(buf);
    _skipUint32List(buf);
  }
}

void _skipCompositionsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    buf.getBytes(10); // nameId(2) + width(4) + height(4)
    final int nodeCount = buf.getVarUint();
    for (int n = 0; n < nodeCount; n++) {
      _skipNode(buf);
    }
  }
}

void _skipNode(AnimationReadBuffer buf) {
  final NodeKind kind = _readEnum(buf, NodeKind.values, 'NodeKind');
  buf.getVarInt(); // parentIndex
  final int mask = buf.getUint16();
  _skipNodeCoreFields(buf, mask);
  _skipNodeAuxFields(buf, mask);
  _skipNodeKindPayload(buf, kind, mask);
}

void _skipNodeCoreFields(AnimationReadBuffer buf, int mask) {
  final int fixedBytes = ((mask & (1 << 0)) != 0 ? 2 : 0) +
      ((mask & (1 << 1)) != 0 ? 8 : 0) +
      ((mask & (1 << 3)) != 0 ? 4 : 0) +
      ((mask & (1 << 4)) != 0 ? 1 : 0);
  if (fixedBytes > 0) {
    buf.getBytes(fixedBytes);
  }
  if ((mask & (1 << 5)) != 0) {
    _skipTransform(buf);
  }
}

void _skipNodeAuxFields(AnimationReadBuffer buf, int mask) {
  if ((mask & (1 << 6)) != 0) {
    buf.getUint8(); // matteMode
    buf.getVarInt(); // matteSourceNodeIndex
    buf.getUint8(); // isMatteSource
  }
  if ((mask & (1 << 7)) != 0) {
    buf.getBytes(buf.getVarUint() * 8); // masks
  }
  if ((mask & (1 << 8)) != 0) {
    _skipUint16List(buf); // effectIds
  }
  if ((mask & (1 << 10)) != 0) {
    buf.getBytes(3); // motionPathGeometryId(2) + motionAutoOrient(1)
  }
  if ((mask & (1 << 11)) != 0) {
    _skipUint16List(buf); // boneNodeIndices
    _skipFloatList(buf); // weights
    _skipFloatList(buf); // bindMatrices
  }
}

void _skipNodeKindPayload(AnimationReadBuffer buf, NodeKind kind, int mask) {
  switch (kind) {
    case NodeKind.shape:
      _skipUint16List(buf); // geometryIds
      _skipUint16List(buf); // paintIds
    case NodeKind.image:
      buf.getBytes(10); // imageId(2) + width(4) + height(4)
      if ((mask & (1 << 12)) != 0) {
        _skipUint16List(buf); // geometryIds
      }
    case NodeKind.text:
      buf.getUint16(); // textConfigId
    case NodeKind.precomp:
      buf.getBytes((mask & (1 << 13)) != 0 ? 8 : 6);
    case NodeKind.bone:
      buf.getBytes(4); // boneLength
    case NodeKind.solo:
      buf.getVarUint(); // soloActiveChild
    case NodeKind.group:
    case NodeKind.nullNode:
      break;
  }
}

void _skipTransform(AnimationReadBuffer buf) {
  final int mask = buf.getUint8();
  if ((mask & 0x80) != 0) {
    buf.getBytes(24); // affineMatrix (6 x float32)
    return;
  }
  final int pairCount = _popCount16(mask & 0x17); // bits 0, 1, 2, 4 (2 floats)
  final int rotBytes = (mask & (1 << 3)) != 0 ? 4 : 0;
  buf.getBytes(pairCount * 8 + rotBytes);
}

void _skipSkinsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    buf.getVarUint(); // compIdx
    buf.getVarUint(); // shapeNodeIdx
    buf.getVarUint(); // geomId
    _skipUint16List(buf); // tendonBones
    _skipFloatList(buf); // invBinds
    _skipFloatList(buf); // baseCoords
    buf.getBytes(buf.getVarUint() * 8); // packedIdxs(4) + packedWeights(4)
  }
}

void _skipFloatListPoolSection(
  AnimationReadBuffer buf, {
  required bool fp16Keyframes,
}) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    final int mode = buf.getUint8();
    if (mode == 1) {
      _skipVarIntList(buf, buf.getVarUint());
    } else {
      _skipFloatList(buf, halfPrecision: fp16Keyframes);
    }
  }
}

void _skipAnimationsSection(
  AnimationReadBuffer buf,
  _SectionParseContext ctx,
) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    buf.getUint16(); // nameId
    buf.getVarUint(); // compIndex
    buf.getBytes(12); // fps, inPoint, outPoint
    final int loopByte = buf.getUint8();
    buf.getBytes(4); // speed
    final int trackCount = buf.getVarUint();
    for (int t = 0; t < trackCount; t++) {
      _skipTrack(buf, ctx);
    }
    if ((loopByte & 0x80) != 0) {
      buf.getBytes(buf.getVarUint() * 6); // events: frame(4) + nameId(2)
    }
  }
}

void _skipTrack(AnimationReadBuffer buf, _SectionParseContext ctx) {
  buf.getUint8(); // targetKind
  buf.getVarUint(); // compIndex
  buf.getVarUint(); // targetId
  final AnimatedProperty property =
      _readEnum(buf, AnimatedProperty.values, 'AnimatedProperty');
  final KeyframeValueType valueType =
      _readEnum(buf, KeyframeValueType.values, 'KeyframeValueType');
  final int kfCount = buf.getVarUint();
  final bool canDeltaPath = ctx.deltaFloatLists &&
      valueType == KeyframeValueType.floatList &&
      property == AnimatedProperty.pathVertices;
  final bool useQuantDelta = canDeltaPath && buf.getUint8() != 0;
  for (int i = 0; i < kfCount; i++) {
    _skipKeyframe(
      buf,
      valueType: valueType,
      fp16Keyframes: ctx.fp16Keyframes,
      useQuantDelta: useQuantDelta,
    );
  }
}

void _skipKeyframe(
  AnimationReadBuffer buf, {
  required KeyframeValueType valueType,
  required bool fp16Keyframes,
  required bool useQuantDelta,
}) {
  buf.getBytes(4); // frame
  final int kfFlags = buf.getUint8();
  final int fBytes = fp16Keyframes ? 2 : 4;
  final bool isCubic = (kfFlags & 0x07) == InterpolationMode.cubicBezier.index;
  final bool hasSpatial = (kfFlags & 0x08) != 0;
  final int curveBytes =
      (isCubic ? 4 * fBytes : 0) + (hasSpatial ? 4 * fBytes : 0);
  if (curveBytes > 0) {
    buf.getBytes(curveBytes);
  }
  switch (valueType) {
    case KeyframeValueType.scalar:
      buf.getBytes(fBytes);
    case KeyframeValueType.vec2:
      buf.getBytes(2 * fBytes);
    case KeyframeValueType.color:
      buf.getBytes(4);
    case KeyframeValueType.boolVal:
      buf.getUint8();
    case KeyframeValueType.intVal:
      buf.getVarInt();
    case KeyframeValueType.floatList:
      _skipFloatListKeyframe(
        buf,
        kfFlags: kfFlags,
        fp16Keyframes: fp16Keyframes,
        useQuantDelta: useQuantDelta,
      );
  }
}

void _skipFloatListKeyframe(
  AnimationReadBuffer buf, {
  required int kfFlags,
  required bool fp16Keyframes,
  required bool useQuantDelta,
}) {
  if ((kfFlags & 0x20) != 0) {
    return; // rest geometry reuse
  }
  if ((kfFlags & 0x10) != 0) {
    buf.getVarUint(); // pool index
    return;
  }
  if (!useQuantDelta) {
    _skipFloatList(buf, halfPrecision: fp16Keyframes);
    return;
  }
  _skipVarIntList(buf, buf.getVarUint());
}

void _skipStateMachinesSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    _skipStateMachine(buf);
  }
}

void _skipStateMachine(AnimationReadBuffer buf) {
  buf.getUint16(); // nameId
  buf.getVarUint(); // compIndex
  _skipStateMachineInputs(buf);
  final int layerCount = buf.getVarUint();
  for (int l = 0; l < layerCount; l++) {
    _skipStateMachineLayer(buf);
  }
  final int listenerCount = buf.getVarUint();
  for (int li = 0; li < listenerCount; li++) {
    _skipStateMachineListener(buf);
  }
}

void _skipStateMachineInputs(AnimationReadBuffer buf) {
  final int inputCount = buf.getVarUint();
  for (int i = 0; i < inputCount; i++) {
    buf.getUint16(); // nameId
    final StateMachineInputKind kind =
        _readEnum(buf, StateMachineInputKind.values, 'StateMachineInputKind');
    switch (kind) {
      case StateMachineInputKind.boolean:
        buf.getUint8();
      case StateMachineInputKind.number:
        buf.getBytes(4);
      case StateMachineInputKind.trigger:
        break;
    }
  }
}

void _skipStateMachineLayer(AnimationReadBuffer buf) {
  buf.getUint16(); // layerNameId
  final int stateCount = buf.getVarUint();
  for (int s = 0; s < stateCount; s++) {
    _skipStateMachineState(buf);
  }
  final int trCount = buf.getVarUint();
  for (int t = 0; t < trCount; t++) {
    _skipStateMachineTransition(buf);
  }
}

void _skipStateMachineState(AnimationReadBuffer buf) {
  final int kindByte = buf.getUint8();
  final StateKind kind =
      _enumAt(kindByte & 0x1F, StateKind.values, 'StateKind');
  final bool hasSpeed = (kindByte & 0x20) != 0;
  final bool hasBlendVmPath = (kindByte & 0x40) != 0;
  final bool hasStateExt = (kindByte & 0x80) != 0;
  buf.getUint16(); // stateNameId
  int blendChildCount = 0;
  switch (kind) {
    case StateKind.animation:
      buf.getBytes(hasSpeed ? 6 : 2);
    case StateKind.blend1D:
    case StateKind.blendDirect:
      buf.getUint16(); // blendInputIdx
      blendChildCount = buf.getVarUint();
      buf.getBytes(blendChildCount * 6);
      if (hasBlendVmPath) {
        _skipUint16List(buf);
      }
    case StateKind.entry:
    case StateKind.exit:
    case StateKind.any:
      break;
  }
  if (hasStateExt) {
    _skipStateExt(buf, blendChildCount);
  }
}

void _skipStateExt(AnimationReadBuffer buf, int blendChildCount) {
  final int extFlags = buf.getUint8();
  if ((extFlags & 2) != 0) _skipUint16List(buf);
  if ((extFlags & 4) != 0) _skipUint16List(buf);
  if ((extFlags & 8) != 0) {
    for (int ci = 0; ci < blendChildCount; ci++) {
      _skipUint16List(buf);
    }
  }
}

void _skipStateMachineTransition(AnimationReadBuffer buf) {
  buf.getVarUint(); // fromIdx
  buf.getVarUint(); // toIdx
  buf.getBytes(4); // durationSeconds
  final int trFlags = buf.getUint8();
  buf.getBytes((trFlags & 10) != 0 ? 20 : 4); // exitTime [+ 4 easing floats]
  final int condCount = buf.getVarUint();
  for (int c = 0; c < condCount; c++) {
    buf.getVarUint(); // inputIndex
    buf.getBytes(6); // op(1) + boolVal(1) + numberVal(4)
  }
  if ((trFlags & 16) != 0) _skipUint16List(buf);
  if ((trFlags & 32) != 0) _skipUint16List(buf);
}

void _skipStateMachineListener(AnimationReadBuffer buf) {
  buf.getVarUint(); // targetNode
  final int evByte = buf.getUint8();
  buf.getVarUint(); // inputIndex
  buf.getBytes(5); // boolVal(1) + numVal(4)
  if ((evByte & 0x20) != 0) {
    _skipListenerExt(buf);
  }
}

void _skipListenerExt(AnimationReadBuffer buf) {
  final int extFlags = buf.getUint8();
  if ((extFlags & (1 << 0)) != 0) buf.getVarUint();
  if ((extFlags & (1 << 1)) != 0) buf.getUint16();
  if ((extFlags & (1 << 2)) != 0) buf.getUint16();
  if ((extFlags & (1 << 3)) != 0) buf.getVarUint();
}

void _skipViewModelsSection(AnimationReadBuffer buf) {
  final int enumCount = buf.getVarUint();
  for (int i = 0; i < enumCount; i++) {
    buf.getUint16();
    _skipUint16List(buf);
  }
  _skipViewModelDefs(buf);
  _skipViewModelInstances(buf);
  _skipUint16List(buf); // compositionViewModelIds
  _skipDataBindings(buf);
  _skipArtboardLists(buf);
  _skipVmTransitionConditions(buf);
  _skipVmListenerActions(buf);
}

void _skipViewModelDefs(AnimationReadBuffer buf) {
  final int vmCount = buf.getVarUint();
  for (int i = 0; i < vmCount; i++) {
    buf.getUint16(); // nameId
    final int rawPropCount = buf.getVarUint();
    if ((rawPropCount & 0x40000000) != 0) {
      buf.getVarUint(); // defaultInstanceId
    }
    buf.getBytes((rawPropCount & ~0x40000000) * 5);
  }
}

void _skipViewModelInstances(AnimationReadBuffer buf) {
  final int instCount = buf.getVarUint();
  for (int i = 0; i < instCount; i++) {
    buf.getUint16(); // nameId
    buf.getVarUint(); // vmIndex
    final int valCount = buf.getVarUint();
    for (int v = 0; v < valCount; v++) {
      final int rawPropIdx = buf.getVarUint();
      buf.getBytes(10); // numberValue(4) + intValue(4) + stringValueId(2)
      if ((rawPropIdx & 0x40000000) != 0) {
        _skipVarUintList(buf, buf.getVarUint());
      }
    }
  }
}

void _skipDataBindings(AnimationReadBuffer buf) {
  final int dbCount = buf.getVarUint();
  for (int i = 0; i < dbCount; i++) {
    buf.getVarUint(); // compIdx
    buf.getUint8(); // targetKind
    buf.getVarUint(); // targetId
    buf.getUint16(); // targetSubId
    _skipUint16List(buf); // sourcePath
    final int rawCKind = buf.getUint8();
    buf.getBytes(4); // converterParam
    if ((rawCKind & 0x80) != 0) {
      final int stepCount = buf.getVarUint();
      for (int s = 0; s < stepCount; s++) {
        buf.getUint8(); // kind
        buf.getVarUint(); // flags
        buf.getBytes(20); // p0..p4
      }
    }
  }
}

void _skipArtboardLists(AnimationReadBuffer buf) {
  final int alCount = buf.getVarUint();
  for (int i = 0; i < alCount; i++) {
    _skipVarUintList(buf, 4); // compIdx, hostNode, itemComp, maxItems
    _skipUint16List(buf); // sourcePath
  }
}

void _skipVmTransitionConditions(AnimationReadBuffer buf) {
  final int vcCount = buf.getVarUint();
  for (int i = 0; i < vcCount; i++) {
    _skipVarUintList(buf, 3); // smIdx, layerIdx, trIdx
    buf.getBytes(10); // kind(1) + op(1) + cmpVal(4) + cmpInt(4)
    final int condFlags = buf.getUint8();
    _skipUint16List(buf); // sourcePath
    if ((condFlags & 0x02) != 0) _skipUint16List(buf); // rhsSourcePath
    if ((condFlags & 0x04) != 0) buf.getUint16(); // compareStringId
  }
}

void _skipVmListenerActions(AnimationReadBuffer buf) {
  final int vaCount = buf.getVarUint();
  for (int i = 0; i < vaCount; i++) {
    buf.getBytes(2); // triggerKind(1) + op(1)
    buf.getVarUint(); // stateMachineIndex
    buf.getBytes(19); // fixed action payload
    _skipUint16List(buf); // targetPath
    _skipUint16List(buf); // valuePath
  }
}

void _skipNestedStateMachinesSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    _skipVarUintList(buf, 3); // compIdx, precompNid, targetSm
    final int bpHeader = buf.getVarUint();
    final int bpLen =
        (bpHeader & 0x80) != 0 ? buf.getVarUint() : (bpHeader & 0x3F);
    buf.getBytes(bpLen * 2 + ((bpHeader & 0x40) != 0 ? 4 : 0));
    final int initCount = buf.getVarUint();
    for (int j = 0; j < initCount; j++) {
      buf.getVarUint(); // inputIndex
      buf.getBytes(5); // numberValue(4) + boolValue(1)
    }
  }
}

void _skipFollowPathsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    _skipVarUintList(buf, 4); // compIdx, ownerNid, pathGid, pathShapeNid
    buf.getBytes(9); // defaultDist(4) + strength(4) + flagsByte(1)
  }
}

void _skipLiveConstraintsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    buf.getUint8(); // kind
    _skipVarUintList(buf, 3); // compIdx, ownerNid, targetNid
    buf.getUint16(); // secondaryNodeIndex
    final int rawFlags = buf.getUint8();
    buf.getBytes(16); // param0..param3
    if ((rawFlags & 0x80) != 0) {
      buf.getBytes(_popCount16(buf.getUint8() & 0x0F) * 4);
    }
  }
}

void _skipLiveFlexLayoutsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  for (int i = 0; i < count; i++) {
    _skipVarUintList(buf, 4); // compIdx, nodeIdx, rawParent, rawRectGeom
    buf.getUint16(); // packed0
    final int packed1 = buf.getUint8();
    final int mask = buf.getUint16();
    buf.getBytes(_popCount16(mask) * 4);
    if ((packed1 & 0x80) != 0) {
      final int extMask = buf.getUint8();
      if ((extMask & 1) != 0) buf.getVarUint();
      if ((extMask & 2) != 0) buf.getUint8();
      buf.getBytes(_popCount16((extMask >> 2) & 0x0F) * 4);
    }
  }
}

final class _VanimFrame {
  const _VanimFrame({
    required this.flags,
    required this.rawPayload,
    required this.trailerLength,
  });

  final int flags;
  final Uint8List rawPayload;
  final int trailerLength;
}

final class _SectionParseContext {
  _SectionParseContext(int flags)
      : fp16Paths = (flags & CodecFlags.fp16Paths) != 0,
        fp16Keyframes = (flags & CodecFlags.fp16Keyframes) != 0,
        deltaFloatLists = (flags & CodecFlags.deltaFloatLists) != 0,
        useRawImageTrailer = (flags & CodecFlags.rawImageTrailer) != 0,
        useCompressedFontTrailer =
            (flags & CodecFlags.compressedFontTrailer) != 0,
        useRawAudioTrailer = (flags & CodecFlags.rawAudioTrailer) != 0;

  final bool fp16Paths;
  final bool fp16Keyframes;
  final bool deltaFloatLists;
  final bool useRawImageTrailer;
  final bool useCompressedFontTrailer;
  final bool useRawAudioTrailer;

  int imageTrailerBytes = 0;
  int fontTrailerBytes = 0;
  int audioTrailerBytes = 0;

  int get totalTrailerBytes =>
      imageTrailerBytes + fontTrailerBytes + audioTrailerBytes;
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
