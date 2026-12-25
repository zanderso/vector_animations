// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

const List<String> _kDefaultPackages = <String>[
  'vector_animations_codec',
  'vector_animations_compiler',
  'vector_animations',
  'vector_animations_gpu',
  'vector_animations_glsl',
  'vector_animations/examples/basic',
  'vector_animations/examples/gallery',
  'vector_animations/benchmarks',
];

void main(List<String> args) {
  final _CliOptions opts = _parseArgs(args);
  final Directory rootDir = _resolveRootDir(opts.rootDir);
  final String rootPrefix = _rootPrefix(rootDir);
  final List<String> packages =
      opts.packages.isEmpty ? _kDefaultPackages : opts.packages;

  final StringBuffer merged = StringBuffer();
  final Map<String, ({int hit, int found})> perFile =
      <String, ({int hit, int found})>{};
  int totalHit = 0;
  int totalFound = 0;
  bool foundAny = false;

  stdout
    ..writeln('### Unit Test Line Coverage')
    ..writeln()
    ..writeln('| Package | Lines Hit | Total Lines | Coverage |')
    ..writeln('| :--- | ---: | ---: | ---: |');

  for (final String pkg in packages) {
    final String normPkg = _normalizeSlashes(pkg);
    final File lcovFile = File('${rootDir.path}/$normPkg/coverage/lcov.info');
    if (!lcovFile.existsSync()) continue;
    foundAny = true;

    final ({int hit, int found}) counts = _processPackageLcov(
      lcovFile: lcovFile,
      rootPrefix: rootPrefix,
      pkgPrefix: '$normPkg/',
      mergedOut: opts.mergeOut != null ? merged : null,
      perFile: opts.showFiles ? perFile : null,
    );
    totalHit += counts.hit;
    totalFound += counts.found;
    stdout.writeln(
      '| `$normPkg` | ${counts.hit} | ${counts.found} | '
      '${_formatPercent(counts.hit, counts.found)} |',
    );
  }

  if (!foundAny) {
    stdout.writeln('| *(no coverage reports found)* | 0 | 0 | 0.0% |');
    return;
  }

  stdout.writeln(
    '| **Total** | **$totalHit** | **$totalFound** | '
    '**${_formatPercent(totalHit, totalFound)}** |',
  );

  if (opts.mergeOut != null) {
    final File outFile = _resolvePath(rootDir, opts.mergeOut!);
    outFile.parent.createSync(recursive: true);
    outFile.writeAsStringSync(merged.toString());
  }

  if (opts.showFiles && perFile.isNotEmpty) {
    _printPerFileTable(perFile);
  }
}

final class _CliOptions {
  const _CliOptions({
    required this.showFiles,
    required this.mergeOut,
    required this.rootDir,
    required this.packages,
  });

  final bool showFiles;
  final String? mergeOut;
  final String? rootDir;
  final List<String> packages;
}

_CliOptions _parseArgs(List<String> args) {
  bool showFiles = false;
  String? mergeOut = 'coverage/lcov.info';
  String? rootDir;
  final List<String> packages = <String>[];

  for (int i = 0; i < args.length; i++) {
    final String arg = args[i];
    switch (arg) {
      case '--by-file':
        showFiles = true;
      case '--merge':
        mergeOut = _requireArgValue(
          args,
          ++i,
          '--merge',
          'a file path argument',
        );
      case '--no-merge':
        mergeOut = null;
      case '--root':
        rootDir = _requireArgValue(
          args,
          ++i,
          '--root',
          'a directory path argument',
        );
      case '-h':
      case '--help':
        stdout.writeln(
          'Usage: dart run tool/coverage_summary.dart '
          '[--by-file] [--root <dir>] [--merge <path> | --no-merge] '
          '[package_dir...]',
        );
        exit(0);
      default:
        packages.add(arg);
    }
  }
  return _CliOptions(
    showFiles: showFiles,
    mergeOut: mergeOut,
    rootDir: rootDir,
    packages: packages,
  );
}

String _requireArgValue(
  List<String> args,
  int idx,
  String flag,
  String description,
) {
  if (idx >= args.length) {
    stderr.writeln('Error: $flag requires $description.');
    exit(2);
  }
  return args[idx];
}

Directory _resolveRootDir(String? rootDir) => rootDir != null
    ? Directory(rootDir)
    : File.fromUri(Platform.script).parent.parent;

String _rootPrefix(Directory rootDir) {
  final String normalized =
      _normalizeSlashes(rootDir.path).replaceFirst(RegExp(r'/+$'), '');
  return '$normalized/';
}

({int hit, int found}) _processPackageLcov({
  required File lcovFile,
  required String rootPrefix,
  required String pkgPrefix,
  required StringBuffer? mergedOut,
  required Map<String, ({int hit, int found})>? perFile,
}) {
  int hit = 0;
  int found = 0;
  String currentFile = '';

  for (final String line in lcovFile.readAsLinesSync()) {
    if (line.startsWith('SF:')) {
      currentFile = _normalizeLcovSourcePath(
        line.substring(3),
        rootPrefix: rootPrefix,
        pkgPrefix: pkgPrefix,
      );
      mergedOut?.writeln('SF:$currentFile');
      continue;
    }
    mergedOut?.writeln(line);
    if (!line.startsWith('DA:')) continue;
    final List<String> parts = line.substring(3).split(',');
    if (parts.length < 2) continue;
    final int hits = int.tryParse(parts[1]) ?? 0;
    found++;
    if (hits > 0) hit++;
    if (perFile != null && currentFile.isNotEmpty) {
      final ({int hit, int found}) prev =
          perFile[currentFile] ?? (hit: 0, found: 0);
      perFile[currentFile] = (
        hit: prev.hit + (hits > 0 ? 1 : 0),
        found: prev.found + 1,
      );
    }
  }
  return (hit: hit, found: found);
}

void _printPerFileTable(Map<String, ({int hit, int found})> perFile) {
  final List<MapEntry<String, ({int hit, int found})>> entries = perFile.entries
      .toList()
    ..sort((a, b) {
      final double pa = a.value.found == 0 ? 0.0 : a.value.hit / a.value.found;
      final double pb = b.value.found == 0 ? 0.0 : b.value.hit / b.value.found;
      final int cmp = pa.compareTo(pb);
      return cmp != 0 ? cmp : a.key.compareTo(b.key);
    });

  stdout
    ..writeln()
    ..writeln('### Per-File Line Coverage (Lowest First)')
    ..writeln()
    ..writeln('| File | Lines Hit | Total Lines | Coverage |')
    ..writeln('| :--- | ---: | ---: | ---: |');
  for (final MapEntry<String, ({int hit, int found})> e in entries) {
    stdout.writeln(
      '| `${e.key}` | ${e.value.hit} | ${e.value.found} | '
      '${_formatPercent(e.value.hit, e.value.found)} |',
    );
  }
}

String _normalizeLcovSourcePath(
  String rawPath, {
  required String rootPrefix,
  required String pkgPrefix,
}) {
  final String normalized = _normalizeSlashes(rawPath);
  if (normalized.startsWith(rootPrefix)) {
    return normalized.substring(rootPrefix.length);
  }
  if (!normalized.startsWith('/') && !normalized.startsWith(pkgPrefix)) {
    return '$pkgPrefix$normalized';
  }
  return normalized;
}

File _resolvePath(Directory rootDir, String path) {
  final String norm = _normalizeSlashes(path);
  if (norm.startsWith('/') || RegExp(r'^[A-Za-z]:/').hasMatch(norm)) {
    return File(path);
  }
  return File('${rootDir.path}/$path');
}

String _normalizeSlashes(String path) => path.replaceAll('\\', '/');

String _formatPercent(int hit, int found) {
  if (found == 0) return '0.0%';
  return '${((100.0 * hit) / found).toStringAsFixed(1)}%';
}
