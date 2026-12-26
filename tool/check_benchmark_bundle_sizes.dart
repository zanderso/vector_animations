// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Lightweight CI bundle-size regression gate for `benchmarks-linux`.
///
/// Parses `APP_RAW_BYTES` and `APP_ZIP_BYTES` from `results_linux/*_bundle.txt`,
/// a `bench linux` stdout log (`--log`), or a JSON measurements file
/// (`--input-json`), evaluates each measured app against a checked-in JSON
/// baseline (`--baseline`), emits a Markdown summary table, and exits with:
///   - `0` on pass (or `--write-baseline` / `--help`)
///   - `1` on any bundle-size regression, ceiling breach, or relative violation
///   - `2` on usage errors or missing/malformed inputs
library;

import 'dart:convert';
import 'dart:io';

const String _kDefaultResultsDir = 'vector_animations/benchmarks/results_linux';
const String _kDefaultBaselinePath = 'tool/benchmark_bundle_size_baseline.json';
const double _kDefaultMaxRegressionPct = 5.0;
const double _kFloatEpsilon = 1e-9;

final RegExp _kBenchHeaderPattern = RegExp(
  r'^(?:(?:LINUX|MACOS)\s+)?BENCHMARKING:\s*([A-Za-z0-9_.-]+)',
);
final RegExp _kMetricLinePattern = RegExp(
  r'^(APP_RAW_BYTES|APP_ZIP_BYTES)=(.+)$',
);

/// Entrypoint for `dart run tool/check_benchmark_bundle_sizes.dart`.
void main(List<String> arguments) {
  exitCode = runBundleSizeCheck(arguments, stdout, stderr);
}

/// Runs the bundle-size check CLI against [out] and [err] sinks and returns an
/// exit code (`0` pass, `1` regression, `2` input/CLI error).
int runBundleSizeCheck(
  List<String> arguments,
  StringSink out,
  StringSink err,
) {
  try {
    final _Options opts = _parseOptions(arguments);
    if (opts.showHelp) {
      out.writeln(_kUsageText);
      return 0;
    }

    final Map<String, _BundleMetrics> measured = _loadMeasurements(opts);
    if (measured.isEmpty) {
      throw const _CliInputException(
        'No benchmark bundle measurements (APP_RAW_BYTES / APP_ZIP_BYTES) found.',
      );
    }

    if (opts.writeBaseline) {
      final File targetFile = File(opts.baselinePath);
      final _BaselineDoc updated = _updateBaselineFile(targetFile, measured);
      final _EvaluationReport report = _evaluateAll(
        measured: measured,
        baseline: updated,
        maxRegressionPct: opts.maxRegressionPct,
        minRegressionBytes: opts.minRegressionBytes,
        strictBaseline: false,
      );
      out.write(
        _renderMarkdown(
          report: report,
          modeLabel: opts.modeLabel,
          maxRegressionPct: opts.maxRegressionPct,
          baselineWrittenTo: targetFile.path,
        ),
      );
      return 0;
    }

    final _BaselineDoc baseline = _loadBaselineFile(File(opts.baselinePath));
    final _EvaluationReport report = _evaluateAll(
      measured: measured,
      baseline: baseline,
      maxRegressionPct: opts.maxRegressionPct,
      minRegressionBytes: opts.minRegressionBytes,
      strictBaseline: opts.strictBaseline,
    );
    out.write(
      _renderMarkdown(
        report: report,
        modeLabel: opts.modeLabel,
        maxRegressionPct: opts.maxRegressionPct,
      ),
    );
    return report.passed ? 0 : 1;
  } on _CliInputException catch (error) {
    err.writeln('Error: ${error.message}');
    return 2;
  }
}

final class _CliInputException implements Exception {
  const _CliInputException(this.message);
  final String message;
}

enum _InputKind { resultsDir, logFile, jsonFile }

final class _Options {
  const _Options({
    required this.inputKind,
    required this.inputPath,
    required this.baselinePath,
    required this.maxRegressionPct,
    required this.minRegressionBytes,
    required this.modeLabel,
    required this.writeBaseline,
    required this.strictBaseline,
    required this.showHelp,
  });

  final _InputKind inputKind;
  final String inputPath;
  final String baselinePath;
  final double maxRegressionPct;
  final int minRegressionBytes;
  final String? modeLabel;
  final bool writeBaseline;
  final bool strictBaseline;
  final bool showHelp;
}

final class _BundleMetrics {
  const _BundleMetrics({required this.rawBytes, required this.zipBytes});

  final int rawBytes;
  final int zipBytes;
}

final class _AppThreshold {
  const _AppThreshold({
    this.rawBytes,
    this.zipBytes,
    this.maxRawBytes,
    this.maxZipBytes,
  });

  final int? rawBytes;
  final int? zipBytes;
  final int? maxRawBytes;
  final int? maxZipBytes;
}

final class _ComparePairRule {
  const _ComparePairRule({
    required this.candidate,
    required this.reference,
    required this.maxRawRatio,
    required this.maxZipRatio,
  });

  final String candidate;
  final String reference;
  final double maxRawRatio;
  final double maxZipRatio;
}

final class _BaselineDoc {
  const _BaselineDoc({
    required this.rawJson,
    required this.defaults,
    required this.apps,
    required this.comparePairs,
  });

  final Map<String, Object?> rawJson;
  final _AppThreshold defaults;
  final Map<String, _AppThreshold> apps;
  final List<_ComparePairRule> comparePairs;
}

final class _MetricEval {
  const _MetricEval({
    required this.summary,
    required this.failures,
    required this.checked,
  });

  final String summary;
  final List<String> failures;
  final bool checked;
}

final class _AppEvalRow {
  const _AppEvalRow({
    required this.app,
    required this.measured,
    required this.rawEval,
    required this.zipEval,
    required this.extraFailures,
  });

  final String app;
  final _BundleMetrics measured;
  final _MetricEval rawEval;
  final _MetricEval zipEval;
  final List<String> extraFailures;

  bool get hasFailure =>
      rawEval.failures.isNotEmpty ||
      zipEval.failures.isNotEmpty ||
      extraFailures.isNotEmpty;

  bool get isChecked => rawEval.checked || zipEval.checked;
}

final class _PairEvalRow {
  const _PairEvalRow({
    required this.rule,
    required this.candidate,
    required this.reference,
    required this.failures,
  });

  final _ComparePairRule rule;
  final _BundleMetrics candidate;
  final _BundleMetrics reference;
  final List<String> failures;

  bool get passed => failures.isEmpty;
}

final class _EvaluationReport {
  const _EvaluationReport({
    required this.rows,
    required this.pairRows,
    required this.failures,
  });

  final List<_AppEvalRow> rows;
  final List<_PairEvalRow> pairRows;
  final List<String> failures;

  bool get passed => failures.isEmpty;
}

const String _kUsageText = '''
Usage: dart run tool/check_benchmark_bundle_sizes.dart [options]

Checks Linux benchmark bundle sizes (APP_RAW_BYTES and APP_ZIP_BYTES) against a
JSON baseline and/or absolute ceilings, emitting a Markdown summary table.

Input sources (mutually exclusive; default: --results-dir $_kDefaultResultsDir):
  --results-dir <dir>         Directory containing <app>_bundle.txt files
  --log <file>                Raw `bench linux` stdout log file
  --input-json <file>         JSON file containing measured app bundle sizes

Threshold & output options:
  --baseline <file>           Baseline/ceiling JSON file (default: $_kDefaultBaselinePath)
  --max-regression-pct <num>  Max allowed % growth over baseline (default: 5.0)
  --min-regression-bytes <n>  Minimum byte delta to fail % gate (default: 0)
  --mode <name>               Optional mode label for summary header
  --write-baseline            Write/merge measured sizes into --baseline and exit 0
  --strict-baseline           Fail if a measured app has no baseline or ceiling
  -h, --help                  Show this help message''';

_Options _parseOptions(List<String> arguments) {
  final _OptionBuilder builder = _OptionBuilder();
  final Iterator<String> it = arguments.iterator;
  while (it.moveNext()) {
    builder.consume(it.current, it);
  }
  return builder.build();
}

final class _OptionBuilder {
  _InputKind? _inputKind;
  String? _inputPath;
  String _baselinePath = _kDefaultBaselinePath;
  double _maxRegressionPct = _kDefaultMaxRegressionPct;
  int _minRegressionBytes = 0;
  String? _modeLabel;
  bool _writeBaseline = false;
  bool _strictBaseline = false;
  bool _showHelp = false;

  void consume(String token, Iterator<String> it) {
    final (String flag, String? inlineVal) = _splitFlag(token);
    switch (flag) {
      case '-h':
      case '--help':
        _showHelp = true;
      case '--write-baseline':
        _writeBaseline = true;
        if (inlineVal != null) _baselinePath = inlineVal;
      case '--strict-baseline':
        _strictBaseline = true;
      case '--results-dir':
        _setInput(_InputKind.resultsDir, _readVal(flag, inlineVal, it));
      case '--log':
        _setInput(_InputKind.logFile, _readVal(flag, inlineVal, it));
      case '--input-json':
        _setInput(_InputKind.jsonFile, _readVal(flag, inlineVal, it));
      case '--baseline':
        _baselinePath = _readVal(flag, inlineVal, it);
      case '--mode':
        _modeLabel = _readVal(flag, inlineVal, it);
      case '--max-regression-pct':
        _maxRegressionPct = _parseNonNegDouble(
          flag,
          _readVal(flag, inlineVal, it),
        );
      case '--min-regression-bytes':
        _minRegressionBytes = _parseNonNegInt(
          flag,
          _readVal(flag, inlineVal, it),
        );
      default:
        throw _CliInputException('Unknown argument "$token".');
    }
  }

  void _setInput(_InputKind kind, String path) {
    if (_inputKind != null) {
      throw const _CliInputException(
        'Specify at most one of --results-dir, --log, or --input-json.',
      );
    }
    _inputKind = kind;
    _inputPath = path;
  }

  _Options build() => _Options(
        inputKind: _inputKind ?? _InputKind.resultsDir,
        inputPath: _inputPath ?? _kDefaultResultsDir,
        baselinePath: _baselinePath,
        maxRegressionPct: _maxRegressionPct,
        minRegressionBytes: _minRegressionBytes,
        modeLabel: _modeLabel,
        writeBaseline: _writeBaseline,
        strictBaseline: _strictBaseline,
        showHelp: _showHelp,
      );
}

(String, String?) _splitFlag(String token) {
  final int eqIdx = token.indexOf('=');
  if (eqIdx <= 0) return (token, null);
  return (token.substring(0, eqIdx), token.substring(eqIdx + 1));
}

String _readVal(String flag, String? inlineVal, Iterator<String> it) {
  if (inlineVal != null) {
    if (inlineVal.isEmpty) {
      throw _CliInputException('$flag requires a non-empty value.');
    }
    return inlineVal;
  }
  if (!it.moveNext()) {
    throw _CliInputException('$flag requires an argument.');
  }
  return it.current;
}

double _parseNonNegDouble(String flag, String raw) {
  final double? parsed = double.tryParse(raw);
  if (parsed == null || !parsed.isFinite || parsed < 0.0) {
    throw _CliInputException(
      'Invalid $flag value "$raw": expected a finite non-negative number.',
    );
  }
  return parsed;
}

int _parseNonNegInt(String flag, String raw) {
  final int? parsed = int.tryParse(raw);
  if (parsed == null || parsed < 0) {
    throw _CliInputException(
      'Invalid $flag value "$raw": expected a non-negative integer.',
    );
  }
  return parsed;
}

Map<String, _BundleMetrics> _loadMeasurements(_Options opts) {
  return switch (opts.inputKind) {
    _InputKind.resultsDir => _loadFromResultsDir(Directory(opts.inputPath)),
    _InputKind.logFile => _loadFromLogFile(File(opts.inputPath)),
    _InputKind.jsonFile => _loadFromJsonFile(File(opts.inputPath)),
  };
}

Map<String, _BundleMetrics> _loadFromResultsDir(Directory dir) {
  if (!dir.existsSync()) {
    throw _CliInputException('Results directory not found: ${dir.path}');
  }
  final List<File> bundleFiles = dir
      .listSync()
      .whereType<File>()
      .where((File f) => _basename(f.path).endsWith('_bundle.txt'))
      .toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));

  final Map<String, _BundleMetrics> result = <String, _BundleMetrics>{};
  for (final File file in bundleFiles) {
    final String name = _basename(file.path);
    final String app = name.substring(0, name.length - '_bundle.txt'.length);
    if (app.isEmpty) {
      throw _CliInputException('Invalid bundle filename: $name');
    }
    result[app] = _parseBundleReport(file.readAsStringSync(), file.path);
  }
  return result;
}

_BundleMetrics _parseBundleReport(String content, String sourceLabel) {
  int? rawBytes;
  int? zipBytes;
  for (final String rawLine in content.split(RegExp(r'\r?\n'))) {
    final RegExpMatch? match = _kMetricLinePattern.firstMatch(rawLine.trim());
    if (match == null) continue;
    final String key = match.group(1)!;
    final int value = _parsePositiveBytes(
      match.group(2)!.trim(),
      '$sourceLabel ($key)',
    );
    if (key == 'APP_RAW_BYTES') {
      rawBytes = value;
    } else {
      zipBytes = value;
    }
  }
  if (rawBytes == null || zipBytes == null) {
    throw _CliInputException(
      'Malformed bundle report "$sourceLabel": missing '
      '${rawBytes == null ? 'APP_RAW_BYTES' : 'APP_ZIP_BYTES'}.',
    );
  }
  return _BundleMetrics(rawBytes: rawBytes, zipBytes: zipBytes);
}

Map<String, _BundleMetrics> _loadFromLogFile(File file) {
  if (!file.existsSync()) {
    throw _CliInputException('Log file not found: ${file.path}');
  }
  final Map<String, ({int? raw, int? zip})> partial =
      <String, ({int? raw, int? zip})>{};
  String? currentApp;

  for (final String rawLine in file.readAsLinesSync()) {
    final String line = rawLine.trim();
    final RegExpMatch? header = _kBenchHeaderPattern.firstMatch(line);
    if (header != null) {
      currentApp = header.group(1)!;
      continue;
    }
    final RegExpMatch? metric = _kMetricLinePattern.firstMatch(line);
    if (metric == null) continue;
    if (currentApp == null) {
      throw _CliInputException(
        'Malformed log "${file.path}": found ${metric.group(1)} before any '
        'BENCHMARKING header.',
      );
    }
    final int value = _parsePositiveBytes(
      metric.group(2)!.trim(),
      '${file.path} ($currentApp ${metric.group(1)})',
    );
    final ({int? raw, int? zip}) prev =
        partial[currentApp] ?? (raw: null, zip: null);
    partial[currentApp] = metric.group(1) == 'APP_RAW_BYTES'
        ? (raw: value, zip: prev.zip)
        : (raw: prev.raw, zip: value);
  }

  return _finalizePartialMeasurements(partial, file.path);
}

Map<String, _BundleMetrics> _finalizePartialMeasurements(
  Map<String, ({int? raw, int? zip})> partial,
  String sourceLabel,
) {
  final Map<String, _BundleMetrics> out = <String, _BundleMetrics>{};
  final List<String> keys = partial.keys.toList()..sort();
  for (final String app in keys) {
    final ({int? raw, int? zip}) entry = partial[app]!;
    if (entry.raw == null || entry.zip == null) {
      throw _CliInputException(
        'Incomplete metrics for "$app" in "$sourceLabel": '
        'raw=${entry.raw}, zip=${entry.zip}.',
      );
    }
    out[app] = _BundleMetrics(rawBytes: entry.raw!, zipBytes: entry.zip!);
  }
  return out;
}

Map<String, _BundleMetrics> _loadFromJsonFile(File file) {
  final Map<String, Object?> root = _decodeJsonMap(file, 'Input JSON');
  final Map<String, Object?> appsMap = _extractAppsObject(root, file.path);
  final Map<String, _BundleMetrics> out = <String, _BundleMetrics>{};
  final List<String> keys = appsMap.keys.toList()..sort();
  for (final String app in keys) {
    final Object? rawEntry = appsMap[app];
    if (rawEntry is! Map<String, Object?>) {
      throw _CliInputException(
        'Invalid entry for "$app" in "${file.path}": expected JSON object.',
      );
    }
    out[app] = _parseJsonMetricsEntry(rawEntry, '${file.path} ($app)');
  }
  return out;
}

Map<String, Object?> _extractAppsObject(
  Map<String, Object?> root,
  String sourceLabel,
) {
  if (!root.containsKey('apps')) {
    return root;
  }
  final Object? nested = root['apps'];
  if (nested is! Map<String, Object?>) {
    throw _CliInputException(
      'Malformed JSON "$sourceLabel": "apps" must be an object.',
    );
  }
  return nested;
}

_BundleMetrics _parseJsonMetricsEntry(
  Map<String, Object?> entry,
  String label,
) {
  final Object? rawObj = entry['rawBytes'] ?? entry['APP_RAW_BYTES'];
  final Object? zipObj = entry['zipBytes'] ?? entry['APP_ZIP_BYTES'];
  if (rawObj == null || zipObj == null) {
    throw _CliInputException(
      'Malformed entry $label: both rawBytes and zipBytes are required.',
    );
  }
  return _BundleMetrics(
    rawBytes: _requirePositiveInt(rawObj, '$label rawBytes'),
    zipBytes: _requirePositiveInt(zipObj, '$label zipBytes'),
  );
}

_BaselineDoc _loadBaselineFile(File file) {
  final Map<String, Object?> root = _decodeJsonMap(file, 'Baseline JSON');
  return _parseBaselineDoc(root, file.path);
}

_BaselineDoc _parseBaselineDoc(Map<String, Object?> root, String sourceLabel) {
  final _AppThreshold defaults = _parseOptionalThreshold(
    root['defaults'],
    '$sourceLabel defaults',
  );
  final Map<String, _AppThreshold> apps = _parseBaselineApps(
    root['apps'],
    sourceLabel,
  );
  final List<_ComparePairRule> pairs = _parseComparePairs(
    root['comparePairs'],
    sourceLabel,
  );
  return _BaselineDoc(
    rawJson: root,
    defaults: defaults,
    apps: apps,
    comparePairs: pairs,
  );
}

_AppThreshold _parseOptionalThreshold(Object? raw, String label) {
  if (raw == null) return const _AppThreshold();
  if (raw is! Map<String, Object?>) {
    throw _CliInputException('Malformed $label: expected JSON object.');
  }
  return _AppThreshold(
    rawBytes: _optionalPositiveInt(raw['rawBytes'], '$label.rawBytes'),
    zipBytes: _optionalPositiveInt(raw['zipBytes'], '$label.zipBytes'),
    maxRawBytes: _optionalPositiveInt(raw['maxRawBytes'], '$label.maxRawBytes'),
    maxZipBytes: _optionalPositiveInt(raw['maxZipBytes'], '$label.maxZipBytes'),
  );
}

Map<String, _AppThreshold> _parseBaselineApps(
  Object? raw,
  String sourceLabel,
) {
  if (raw == null) return const <String, _AppThreshold>{};
  if (raw is! Map<String, Object?>) {
    throw _CliInputException(
      'Malformed baseline "$sourceLabel": "apps" must be a JSON object.',
    );
  }
  final Map<String, _AppThreshold> apps = <String, _AppThreshold>{};
  for (final MapEntry<String, Object?> e in raw.entries) {
    apps[e.key] = _parseOptionalThreshold(
      e.value,
      '$sourceLabel apps.${e.key}',
    );
  }
  return apps;
}

List<_ComparePairRule> _parseComparePairs(Object? raw, String sourceLabel) {
  if (raw == null) return const <_ComparePairRule>[];
  if (raw is! List<Object?>) {
    throw _CliInputException(
      'Malformed baseline "$sourceLabel": "comparePairs" must be a JSON array.',
    );
  }
  final List<_ComparePairRule> rules = <_ComparePairRule>[];
  for (int i = 0; i < raw.length; i++) {
    final Object? item = raw[i];
    if (item is! Map<String, Object?>) {
      throw _CliInputException(
        'Malformed baseline "$sourceLabel": comparePairs[$i] must be an object.',
      );
    }
    rules.add(_parsePairRule(item, '$sourceLabel comparePairs[$i]'));
  }
  return rules;
}

_ComparePairRule _parsePairRule(Map<String, Object?> item, String label) {
  final Object? candidate = item['candidate'];
  final Object? reference = item['reference'];
  if (candidate is! String ||
      candidate.isEmpty ||
      reference is! String ||
      reference.isEmpty) {
    throw _CliInputException(
      'Malformed $label: "candidate" and "reference" must be non-empty strings.',
    );
  }
  final double baseRatio =
      _optionalPositiveDouble(item['maxRatio'], '$label.maxRatio') ?? 1.0;
  final double maxRawRatio =
      _optionalPositiveDouble(item['maxRawRatio'], '$label.maxRawRatio') ??
          baseRatio;
  final double maxZipRatio =
      _optionalPositiveDouble(item['maxZipRatio'], '$label.maxZipRatio') ??
          baseRatio;
  return _ComparePairRule(
    candidate: candidate,
    reference: reference,
    maxRawRatio: maxRawRatio,
    maxZipRatio: maxZipRatio,
  );
}

_BaselineDoc _updateBaselineFile(
  File file,
  Map<String, _BundleMetrics> measured,
) {
  final Map<String, Object?> doc = file.existsSync()
      ? Map<String, Object?>.of(_decodeJsonMap(file, 'Baseline JSON'))
      : <String, Object?>{'schemaVersion': 1, 'platform': 'linux'};

  final Object? existingAppsObj = doc['apps'];
  if (existingAppsObj != null && existingAppsObj is! Map<String, Object?>) {
    throw _CliInputException(
      'Malformed baseline "${file.path}": "apps" must be a JSON object.',
    );
  }
  final Map<String, Object?> mergedApps = existingAppsObj != null
      ? Map<String, Object?>.of(existingAppsObj as Map<String, Object?>)
      : <String, Object?>{};

  for (final MapEntry<String, _BundleMetrics> entry in measured.entries) {
    final Object? prev = mergedApps[entry.key];
    final Map<String, Object?> nextEntry = prev is Map<String, Object?>
        ? Map<String, Object?>.of(prev)
        : <String, Object?>{};
    nextEntry['rawBytes'] = entry.value.rawBytes;
    nextEntry['zipBytes'] = entry.value.zipBytes;
    mergedApps[entry.key] = nextEntry;
  }

  final List<String> sortedKeys = mergedApps.keys.toList()..sort();
  doc['apps'] = <String, Object?>{
    for (final String k in sortedKeys) k: mergedApps[k],
  };

  final _BaselineDoc validated = _parseBaselineDoc(doc, file.path);
  file.parent.createSync(recursive: true);
  const JsonEncoder encoder = JsonEncoder.withIndent('  ');
  file.writeAsStringSync('${encoder.convert(doc)}\n');
  return validated;
}

_EvaluationReport _evaluateAll({
  required Map<String, _BundleMetrics> measured,
  required _BaselineDoc baseline,
  required double maxRegressionPct,
  required int minRegressionBytes,
  required bool strictBaseline,
}) {
  final List<String> failures = <String>[];
  final List<_AppEvalRow> rows = <_AppEvalRow>[];
  final List<String> appNames = measured.keys.toList()..sort();

  for (final String app in appNames) {
    final _AppEvalRow row = _evaluateSingleApp(
      app: app,
      measured: measured[app]!,
      appThreshold: baseline.apps[app],
      defaults: baseline.defaults,
      maxRegressionPct: maxRegressionPct,
      minRegressionBytes: minRegressionBytes,
      strictBaseline: strictBaseline,
    );
    rows.add(row);
    failures
      ..addAll(row.rawEval.failures)
      ..addAll(row.zipEval.failures)
      ..addAll(row.extraFailures);
  }

  final List<_PairEvalRow> pairRows = _evaluatePairs(
    measured: measured,
    rules: baseline.comparePairs,
  );
  for (final _PairEvalRow pairRow in pairRows) {
    failures.addAll(pairRow.failures);
  }

  return _EvaluationReport(rows: rows, pairRows: pairRows, failures: failures);
}

_AppEvalRow _evaluateSingleApp({
  required String app,
  required _BundleMetrics measured,
  required _AppThreshold? appThreshold,
  required _AppThreshold defaults,
  required double maxRegressionPct,
  required int minRegressionBytes,
  required bool strictBaseline,
}) {
  final _MetricEval rawEval = _evaluateMetric(
    app: app,
    metricLabel: 'APP_RAW_BYTES',
    measuredBytes: measured.rawBytes,
    baselineBytes: appThreshold?.rawBytes,
    ceilingBytes: appThreshold?.maxRawBytes ?? defaults.maxRawBytes,
    maxRegressionPct: maxRegressionPct,
    minRegressionBytes: minRegressionBytes,
  );
  final _MetricEval zipEval = _evaluateMetric(
    app: app,
    metricLabel: 'APP_ZIP_BYTES',
    measuredBytes: measured.zipBytes,
    baselineBytes: appThreshold?.zipBytes,
    ceilingBytes: appThreshold?.maxZipBytes ?? defaults.maxZipBytes,
    maxRegressionPct: maxRegressionPct,
    minRegressionBytes: minRegressionBytes,
  );
  final List<String> extra = <String>[];
  if (strictBaseline && !rawEval.checked && !zipEval.checked) {
    extra.add('`$app`: no baseline or ceiling configured (--strict-baseline).');
  }
  return _AppEvalRow(
    app: app,
    measured: measured,
    rawEval: rawEval,
    zipEval: zipEval,
    extraFailures: extra,
  );
}

_MetricEval _evaluateMetric({
  required String app,
  required String metricLabel,
  required int measuredBytes,
  required int? baselineBytes,
  required int? ceilingBytes,
  required double maxRegressionPct,
  required int minRegressionBytes,
}) {
  final List<String> failures = <String>[];
  final List<String> summaryParts = <String>[];

  if (baselineBytes != null) {
    final int delta = measuredBytes - baselineBytes;
    final double pct = (100.0 * delta) / baselineBytes;
    final double allowed = baselineBytes * (1.0 + maxRegressionPct / 100.0);
    summaryParts.add('${_formatSignedPct(pct)} vs ${_formatMb(baselineBytes)}');
    if (measuredBytes > allowed + _kFloatEpsilon &&
        delta >= minRegressionBytes) {
      failures.add(
        '`$app`: `$metricLabel` regressed to ${_formatBytes(measuredBytes)} '
        '(${_formatSignedPct(pct)} vs baseline ${_formatBytes(baselineBytes)}, '
        'max allowed ${_formatBytes(allowed.floor())}).',
      );
    }
  }

  if (ceilingBytes != null) {
    summaryParts.add('<= ${_formatMb(ceilingBytes)}');
    if (measuredBytes > ceilingBytes) {
      failures.add(
        '`$app`: `$metricLabel` ${_formatBytes(measuredBytes)} exceeds '
        'ceiling ${_formatBytes(ceilingBytes)}.',
      );
    }
  }

  return _MetricEval(
    summary: summaryParts.isEmpty ? '—' : summaryParts.join(' / '),
    failures: failures,
    checked: baselineBytes != null || ceilingBytes != null,
  );
}

List<_PairEvalRow> _evaluatePairs({
  required Map<String, _BundleMetrics> measured,
  required List<_ComparePairRule> rules,
}) {
  final List<_PairEvalRow> pairRows = <_PairEvalRow>[];
  for (final _ComparePairRule rule in rules) {
    final _BundleMetrics? cand = measured[rule.candidate];
    final _BundleMetrics? ref = measured[rule.reference];
    if (cand == null || ref == null) continue;
    final List<String> failures = <String>[];
    _checkRatio(
      failures: failures,
      candidateApp: rule.candidate,
      referenceApp: rule.reference,
      metricLabel: 'APP_RAW_BYTES',
      candidateBytes: cand.rawBytes,
      referenceBytes: ref.rawBytes,
      maxRatio: rule.maxRawRatio,
    );
    _checkRatio(
      failures: failures,
      candidateApp: rule.candidate,
      referenceApp: rule.reference,
      metricLabel: 'APP_ZIP_BYTES',
      candidateBytes: cand.zipBytes,
      referenceBytes: ref.zipBytes,
      maxRatio: rule.maxZipRatio,
    );
    pairRows.add(
      _PairEvalRow(
        rule: rule,
        candidate: cand,
        reference: ref,
        failures: failures,
      ),
    );
  }
  return pairRows;
}

void _checkRatio({
  required List<String> failures,
  required String candidateApp,
  required String referenceApp,
  required String metricLabel,
  required int candidateBytes,
  required int referenceBytes,
  required double maxRatio,
}) {
  final double ratio = candidateBytes / referenceBytes;
  if (ratio > maxRatio + _kFloatEpsilon) {
    failures.add(
      '`$candidateApp` vs `$referenceApp`: `$metricLabel` ratio '
      '${ratio.toStringAsFixed(3)}x (${_formatBytes(candidateBytes)} vs '
      '${_formatBytes(referenceBytes)}) exceeds max ${maxRatio.toStringAsFixed(3)}x.',
    );
  }
}

String _renderMarkdown({
  required _EvaluationReport report,
  required String? modeLabel,
  required double maxRegressionPct,
  String? baselineWrittenTo,
}) {
  final StringBuffer buf = StringBuffer();
  final String pctStr = maxRegressionPct == maxRegressionPct.roundToDouble()
      ? maxRegressionPct.toInt().toString()
      : maxRegressionPct.toStringAsFixed(1);
  final String scope =
      modeLabel != null && modeLabel.isNotEmpty ? '$modeLabel, ' : '';
  buf
    ..writeln(
      '### Linux Benchmark Bundle Sizes (${scope}Max Regression: $pctStr%)',
    )
    ..writeln()
    ..writeln(
      '| App | `APP_RAW_BYTES` | Raw Check | `APP_ZIP_BYTES` | Zip Check | Status |',
    )
    ..writeln('| :--- | ---: | ---: | ---: | ---: | :---: |');

  for (final _AppEvalRow row in report.rows) {
    final String status = row.hasFailure
        ? 'FAIL'
        : row.isChecked
            ? 'PASS'
            : 'INFO';
    buf.writeln(
      '| `${row.app}` | ${_formatCell(row.measured.rawBytes)} | '
      '${row.rawEval.summary} | ${_formatCell(row.measured.zipBytes)} | '
      '${row.zipEval.summary} | $status |',
    );
  }

  if (report.pairRows.isNotEmpty) {
    _appendPairTable(buf, report.pairRows);
  }

  _appendReportFooter(
    buf: buf,
    report: report,
    baselineWrittenTo: baselineWrittenTo,
  );
  return buf.toString();
}

void _appendReportFooter({
  required StringBuffer buf,
  required _EvaluationReport report,
  required String? baselineWrittenTo,
}) {
  buf.writeln();
  if (baselineWrittenTo != null) {
    buf.writeln(
      '**Baseline updated:** wrote ${report.rows.length} app(s) to `$baselineWrittenTo`.',
    );
    return;
  }
  if (report.passed) {
    buf.writeln(
      '**Result: PASS** (${report.rows.length} app(s) checked, 0 regression(s))',
    );
    return;
  }
  buf
    ..writeln(
      '**Result: FAIL** (${report.failures.length} failure(s) across ${report.rows.length} app(s))',
    )
    ..writeln();
  for (final String failure in report.failures) {
    buf.writeln('- $failure');
  }
}

void _appendPairTable(StringBuffer buf, List<_PairEvalRow> pairRows) {
  buf
    ..writeln()
    ..writeln('#### Relative Bundle Size Invariants')
    ..writeln()
    ..writeln(
      '| Candidate | Reference | Raw Ratio | Zip Ratio | Status |',
    )
    ..writeln('| :--- | :--- | ---: | ---: | :---: |');
  for (final _PairEvalRow row in pairRows) {
    final double rawRatio = row.candidate.rawBytes / row.reference.rawBytes;
    final double zipRatio = row.candidate.zipBytes / row.reference.zipBytes;
    buf.writeln(
      '| `${row.rule.candidate}` | `${row.rule.reference}` | '
      '${rawRatio.toStringAsFixed(3)}x (<= ${row.rule.maxRawRatio.toStringAsFixed(2)}x) | '
      '${zipRatio.toStringAsFixed(3)}x (<= ${row.rule.maxZipRatio.toStringAsFixed(2)}x) | '
      '${row.passed ? 'PASS' : 'FAIL'} |',
    );
  }
}

Map<String, Object?> _decodeJsonMap(File file, String label) {
  if (!file.existsSync()) {
    throw _CliInputException('$label file not found: ${file.path}');
  }
  try {
    final Object? decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, Object?>) {
      throw _CliInputException(
        'Malformed $label "${file.path}": top-level JSON must be an object.',
      );
    }
    return decoded;
  } on FormatException catch (e) {
    throw _CliInputException(
      'Malformed $label "${file.path}": ${e.message}',
    );
  }
}

int _parsePositiveBytes(String raw, String label) {
  final int? parsed = int.tryParse(raw);
  if (parsed == null || parsed <= 0) {
    throw _CliInputException(
      'Invalid byte count "$raw" in $label: expected a positive integer.',
    );
  }
  return parsed;
}

int _requirePositiveInt(Object value, String label) {
  if (value is! int || value <= 0) {
    throw _CliInputException(
      'Invalid value "$value" for $label: expected a positive integer.',
    );
  }
  return value;
}

int? _optionalPositiveInt(Object? value, String label) {
  if (value == null) return null;
  return _requirePositiveInt(value, label);
}

double? _optionalPositiveDouble(Object? value, String label) {
  if (value == null) return null;
  if (value is! num || !value.isFinite || value <= 0) {
    throw _CliInputException(
      'Invalid value "$value" for $label: expected a positive number.',
    );
  }
  return value.toDouble();
}

String _basename(String filePath) {
  final String normalized = filePath.replaceAll('\\', '/');
  final int slash = normalized.lastIndexOf('/');
  return slash < 0 ? normalized : normalized.substring(slash + 1);
}

String _formatCell(int bytes) =>
    '${_formatMb(bytes)} (${_formatCommas(bytes)})';

String _formatBytes(int bytes) => '${_formatCommas(bytes)} B';

String _formatMb(int bytes) =>
    '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';

String _formatSignedPct(double pct) =>
    '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(1)}%';

String _formatCommas(int value) {
  final String digits = value.abs().toString();
  final StringBuffer out = StringBuffer(value < 0 ? '-' : '');
  final int firstGroup = digits.length % 3;
  for (int i = 0; i < digits.length; i++) {
    if (i > 0 && (i - firstGroup) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}
