// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Linux desktop release benchmark builder and runner.
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'bundle_analyzer.dart';
import 'macos_runner.dart';
import 'process_runner.dart';
import 'targets.dart';

/// Configuration options for a Linux desktop benchmark run.
final class LinuxBenchmarkOptions {
  /// Creates a [LinuxBenchmarkOptions].
  const LinuxBenchmarkOptions({
    this.modeFilter,
    this.nameFilter,
    this.totalRuns = 3,
    this.buildOnly = false,
    this.betweenRunsDelay = const Duration(milliseconds: 500),
  });

  /// Optional mode filter (`canonical`, `vanim_size`, `vanim_speed`, `vgpu`,
  /// `glsl`, or `all`).
  final String? modeFilter;

  /// Optional substring filter matched against `BenchmarkTarget.appDir`.
  final String? nameFilter;

  /// Number of cold launches per benchmark target.
  final int totalRuns;

  /// When `true`, only builds release bundles and records size reports without
  /// launching the binaries.
  final bool buildOnly;

  /// Pause between consecutive cold runs.
  final Duration betweenRunsDelay;
}

/// Regex matching structured benchmark output lines emitted by Linux binaries.
final RegExp kLinuxMetricLinePattern = RegExp(
  r'^(?:A2A_LOAD|A2A_FRAMES|A2A_LINUX_METRICS|A2A_ERROR) ',
);

/// Filters stdout lines from a Linux benchmark binary to structured `A2A_*` lines.
List<String> extractLinuxMetricLines(String binaryStdout) {
  return binaryStdout
      .split(RegExp(r'\r?\n'))
      .where(kLinuxMetricLinePattern.hasMatch)
      .toList();
}

/// Builds and executes standalone Linux desktop release benchmark apps.
final class LinuxBenchmarkRunner {
  /// Creates a [LinuxBenchmarkRunner].
  LinuxBenchmarkRunner({
    required this.benchmarksDir,
    this.processRunner = const SystemProcessRunner(),
    StringSink? outSink,
    StringSink? errSink,
  })  : outSink = outSink ?? stdout,
        errSink = errSink ?? stderr;

  /// Path to `vector_animations/benchmarks/`.
  final String benchmarksDir;

  /// Subprocess runner.
  final ProcessRunner processRunner;

  /// Standard output sink.
  final StringSink outSink;

  /// Standard error sink.
  final StringSink errSink;

  /// Runs all targets matching [options] and returns `0` on success.
  Future<int> run(LinuxBenchmarkOptions options) => runDesktopTargetSuite(
        benchmarksDir: benchmarksDir,
        resultsSubdir: 'results_linux',
        platformLabel: 'Linux',
        modeFilter: options.modeFilter,
        nameFilter: options.nameFilter,
        outSink: outSink,
        errSink: errSink,
        runTarget: (BenchmarkTarget target, Directory resultsDir) =>
            _runTarget(target, resultsDir, options),
      );

  Directory? _resolveBundleDir(String appDir, String binaryName) {
    Directory? fallback;
    for (final String arch in const <String>['x64', 'arm64']) {
      final Directory candidate = Directory(
        p.join(appDir, 'build', 'linux', arch, 'release', 'bundle'),
      );
      if (File(p.join(candidate.path, binaryName)).existsSync()) {
        return candidate;
      }
      if (fallback == null && candidate.existsSync()) {
        fallback = candidate;
      }
    }
    return fallback;
  }

  Future<int> _runTarget(
    BenchmarkTarget target,
    Directory resultsDir,
    LinuxBenchmarkOptions options,
  ) async {
    final String appDir = p.join(benchmarksDir, target.appDir);
    final String binName = target.linuxBinaryName;

    outSink
      ..writeln()
      ..writeln(
        '==================================================================',
      )
      ..writeln(
        'LINUX BENCHMARKING: ${target.appDir} (${target.mode.cliName} / $binName)',
      )
      ..writeln(
        '==================================================================',
      );

    final ProcessRunResult buildRes = await processRunner.run(
      'flutter',
      <String>['build', 'linux', '--release'],
      workingDirectory: appDir,
      stdoutSink: outSink,
      stderrSink: errSink,
    );
    if (buildRes.exitCode != 0) {
      errSink
          .writeln('flutter build linux --release failed for ${target.appDir}');
      return buildRes.exitCode;
    }

    final Directory? bundleDir = _resolveBundleDir(appDir, binName);
    if (bundleDir == null) {
      errSink.writeln(
        'Built Linux release bundle not found for ${target.appDir} under '
        '${p.join(appDir, 'build', 'linux')}.',
      );
      return 1;
    }

    final LinuxBundleReport bundleReport = await analyzeLinuxBundle(
      bundleDir,
      processRunner: processRunner,
      tag: target.appDir,
    );
    File(p.join(resultsDir.path, '${target.appDir}_bundle.txt'))
        .writeAsStringSync(bundleReport.formatReport());
    outSink
      ..writeln('APP_RAW_BYTES=${bundleReport.rawBytes}')
      ..writeln('APP_ZIP_BYTES=${bundleReport.zipBytes}');

    if (options.buildOnly) {
      return 0;
    }

    return runDesktopColdRuns(
      target: target,
      platformName: 'Linux',
      binPath: p.join(bundleDir.path, binName),
      resultsDir: resultsDir,
      totalRuns: options.totalRuns,
      betweenRunsDelay: options.betweenRunsDelay,
      processRunner: processRunner,
      extractMetrics: extractLinuxMetricLines,
      outSink: outSink,
      errSink: errSink,
    );
  }
}
