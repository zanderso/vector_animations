// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

final RegExp _kHunkHeaderPattern = RegExp(
  r'^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@',
);

void main(List<String> args) {
  final _DiffCoverageOptions opts = _parseArgs(args);
  final Directory rootDir = _resolveRootDir(opts.rootDir);
  final String rootPrefix = _rootPrefix(rootDir);

  final List<String> lcovArgs = opts.lcovFiles.isEmpty
      ? <String>['${rootDir.path}/coverage/lcov.info']
      : opts.lcovFiles;
  final List<File> existingLcov = <File>[
    for (final String p in lcovArgs)
      if (File(p).existsSync()) File(p),
  ];
  if (existingLcov.isEmpty) {
    stderr.writeln(
      'Error: no LCOV files found (checked: ${lcovArgs.join(', ')})',
    );
    exit(2);
  }

  final Map<String, Set<int>> changedLinesByFile = _collectChangedDartLines(
    rootDir: rootDir,
    baseRef: opts.baseRef,
    headRef: opts.headRef,
  );
  final Map<String, Map<int, int>> hitsByFile = _collectDiffHits(
    lcovFiles: existingLcov,
    changedLinesByFile: changedLinesByFile,
    rootPrefix: rootPrefix,
  );

  final bool passed = _printReport(
    hitsByFile: hitsByFile,
    threshold: opts.threshold,
  );
  if (!passed) exit(1);
}

final class _DiffCoverageOptions {
  const _DiffCoverageOptions({
    required this.baseRef,
    required this.headRef,
    required this.rootDir,
    required this.threshold,
    required this.lcovFiles,
  });

  final String baseRef;
  final String headRef;
  final String? rootDir;
  final double threshold;
  final List<String> lcovFiles;
}

_DiffCoverageOptions _parseArgs(List<String> args) {
  String baseRef = 'main';
  String headRef = 'HEAD';
  String? rootDir;
  double threshold = 75.0;
  final List<String> lcovFiles = <String>[];

  for (int i = 0; i < args.length; i++) {
    final String arg = args[i];
    switch (arg) {
      case '--base':
        baseRef = _requireArgValue(args, ++i, '--base');
      case '--head':
        headRef = _requireArgValue(args, ++i, '--head');
      case '--root':
        rootDir = _requireArgValue(args, ++i, '--root');
      case '--threshold':
        final String raw = _requireArgValue(args, ++i, '--threshold');
        final double? parsed = double.tryParse(raw);
        if (parsed == null || parsed < 0.0 || parsed > 100.0) {
          stderr.writeln('Error: invalid --threshold value "$raw".');
          exit(2);
        }
        threshold = parsed;
      case '-h':
      case '--help':
        _printUsage();
        exit(0);
      default:
        lcovFiles.add(arg);
    }
  }
  return _DiffCoverageOptions(
    baseRef: baseRef,
    headRef: headRef,
    rootDir: rootDir,
    threshold: threshold,
    lcovFiles: lcovFiles,
  );
}

Directory _resolveRootDir(String? rootDir) => rootDir != null
    ? Directory(rootDir)
    : File.fromUri(Platform.script).parent.parent;

String _rootPrefix(Directory rootDir) {
  final String normalized =
      _normalizeSlashes(rootDir.path).replaceFirst(RegExp(r'/+$'), '');
  return '$normalized/';
}

String _requireArgValue(List<String> args, int idx, String flag) {
  if (idx >= args.length) {
    stderr.writeln('Error: $flag requires an argument.');
    exit(2);
  }
  return args[idx];
}

void _printUsage() {
  stdout.writeln('''
Usage: dart run tool/diff_coverage.dart [options] [lcov_file...]

Computes line coverage over Dart lines added or modified in git diff
(<base>...<head>) against one or more LCOV files, failing with exit code 1
when diff coverage is below --threshold.

Options:
  --base <ref>        Git base ref or SHA (default: main)
  --head <ref>        Git head ref or SHA (default: HEAD)
  --root <dir>        Repository root directory (default: script repo root)
  --threshold <num>   Minimum required diff coverage percent (default: 75)
  -h, --help          Show this help message''');
}

Map<String, Set<int>> _collectChangedDartLines({
  required Directory rootDir,
  required String baseRef,
  required String headRef,
}) {
  final ProcessResult mergeBase = Process.runSync(
    'git',
    <String>['merge-base', baseRef, headRef],
    workingDirectory: rootDir.path,
  );
  final String diffRange =
      mergeBase.exitCode == 0 ? '$baseRef...$headRef' : baseRef;

  final ProcessResult diff = Process.runSync(
    'git',
    <String>[
      'diff',
      '--unified=0',
      '--no-color',
      '--diff-filter=AM',
      diffRange,
      '--',
      '*.dart',
    ],
    workingDirectory: rootDir.path,
  );
  if (diff.exitCode != 0) {
    stderr.writeln('Error: git diff failed: ${diff.stderr}');
    exit(2);
  }
  return _parseUnifiedDiffDartLines(diff.stdout as String);
}

Map<String, Set<int>> _parseUnifiedDiffDartLines(String diffOutput) {
  final Map<String, Set<int>> changed = <String, Set<int>>{};
  String currentFile = '';
  for (final String line in diffOutput.split('\n')) {
    if (line.startsWith('+++ b/')) {
      currentFile = _normalizeSlashes(line.substring(6).trim());
      continue;
    }
    if (currentFile.isEmpty || !line.startsWith('@@ ')) continue;
    _recordHunkLines(line, currentFile, changed);
  }
  return changed;
}

void _recordHunkLines(
  String hunkHeader,
  String file,
  Map<String, Set<int>> changed,
) {
  final RegExpMatch? m = _kHunkHeaderPattern.firstMatch(hunkHeader);
  if (m == null) return;
  final int start = int.parse(m.group(1)!);
  final int count = m.group(2) != null ? int.parse(m.group(2)!) : 1;
  if (count <= 0) return;
  final Set<int> lines = changed.putIfAbsent(file, () => <int>{});
  for (int offset = 0; offset < count; offset++) {
    lines.add(start + offset);
  }
}

Map<String, Map<int, int>> _collectDiffHits({
  required List<File> lcovFiles,
  required Map<String, Set<int>> changedLinesByFile,
  required String rootPrefix,
}) {
  final Map<String, Map<int, int>> hitsByFile = <String, Map<int, int>>{};
  for (final File lcovFile in lcovFiles) {
    _mergeLcovFileDiffHits(
      lcovFile: lcovFile,
      changedLinesByFile: changedLinesByFile,
      rootPrefix: rootPrefix,
      hitsByFile: hitsByFile,
    );
  }
  return hitsByFile;
}

void _mergeLcovFileDiffHits({
  required File lcovFile,
  required Map<String, Set<int>> changedLinesByFile,
  required String rootPrefix,
  required Map<String, Map<int, int>> hitsByFile,
}) {
  String currentFile = '';
  for (final String line in lcovFile.readAsLinesSync()) {
    if (line.startsWith('SF:')) {
      currentFile = _stripRootPrefix(line.substring(3), rootPrefix);
      continue;
    }
    if (!line.startsWith('DA:') || currentFile.isEmpty) continue;
    _recordDaLineHit(
      daPayload: line.substring(3),
      file: currentFile,
      changedLines: changedLinesByFile[currentFile],
      hitsByFile: hitsByFile,
    );
  }
}

String _stripRootPrefix(String rawPath, String rootPrefix) {
  final String normalized = _normalizeSlashes(rawPath);
  return normalized.startsWith(rootPrefix)
      ? normalized.substring(rootPrefix.length)
      : normalized;
}

void _recordDaLineHit({
  required String daPayload,
  required String file,
  required Set<int>? changedLines,
  required Map<String, Map<int, int>> hitsByFile,
}) {
  if (changedLines == null) return;
  final List<String> parts = daPayload.split(',');
  if (parts.length < 2) return;
  final int lineNo = int.tryParse(parts[0]) ?? 0;
  if (!changedLines.contains(lineNo)) return;
  final int hits = int.tryParse(parts[1]) ?? 0;
  final Map<int, int> fileHits =
      hitsByFile.putIfAbsent(file, () => <int, int>{});
  fileHits[lineNo] = (fileHits[lineNo] ?? 0) + hits;
}

bool _printReport({
  required Map<String, Map<int, int>> hitsByFile,
  required double threshold,
}) {
  final String threshLabel = threshold == threshold.roundToDouble()
      ? threshold.toInt().toString()
      : threshold.toStringAsFixed(1);
  stdout
    ..writeln('### Diff Coverage Check (Threshold: $threshLabel%)')
    ..writeln();

  if (hitsByFile.isEmpty) {
    stdout
      ..writeln(
        'No instrumented library lines were added or modified in this diff.',
      )
      ..writeln()
      ..writeln('**Result: PASS**');
    return true;
  }

  stdout
    ..writeln(
      '| File | Lines Hit | Changed Executable Lines | '
      'Diff Coverage | Uncovered Lines |',
    )
    ..writeln('| :--- | ---: | ---: | ---: | :--- |');

  final List<String> files = hitsByFile.keys.toList()..sort();
  int totalHit = 0;
  int totalFound = 0;

  for (final String file in files) {
    final Map<int, int> lineHits = hitsByFile[file]!;
    int fileHit = 0;
    final List<int> uncovered = <int>[];
    for (final MapEntry<int, int> entry in lineHits.entries) {
      if (entry.value > 0) {
        fileHit++;
      } else {
        uncovered.add(entry.key);
      }
    }
    uncovered.sort();
    final int fileFound = lineHits.length;
    totalHit += fileHit;
    totalFound += fileFound;
    final double pct = (100.0 * fileHit) / fileFound;
    stdout.writeln(
      '| `$file` | $fileHit | $fileFound | ${pct.toStringAsFixed(1)}% | '
      '${_formatUncoveredLines(uncovered)} |',
    );
  }

  final double totalPct = (100.0 * totalHit) / totalFound;
  stdout
    ..writeln(
      '| **Total** | **$totalHit** | **$totalFound** | '
      '**${totalPct.toStringAsFixed(1)}%** | |',
    )
    ..writeln();

  final bool passed = (totalHit * 100.0) + 1e-9 >= threshold * totalFound;
  if (passed) {
    stdout.writeln(
      '**Result: PASS** (${totalPct.toStringAsFixed(1)}% >= $threshLabel%)',
    );
  } else {
    stdout.writeln(
      '**Result: FAIL** (${totalPct.toStringAsFixed(1)}% < $threshLabel%)',
    );
  }
  return passed;
}

String _formatUncoveredLines(List<int> uncovered) {
  if (uncovered.isEmpty) return '—';
  const int maxShown = 15;
  final String head = uncovered.take(maxShown).join(', ');
  if (uncovered.length <= maxShown) return head;
  return '$head, … (+${uncovered.length - maxShown} more)';
}

String _normalizeSlashes(String path) => path.replaceAll('\\', '/');
