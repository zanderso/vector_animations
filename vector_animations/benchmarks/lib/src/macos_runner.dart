// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// macOS release benchmark builder and runner.
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'bundle_analyzer.dart';
import 'process_runner.dart';
import 'targets.dart';

/// Configuration options for a macOS benchmark run.
final class MacosBenchmarkOptions {
  /// Creates a [MacosBenchmarkOptions].
  const MacosBenchmarkOptions({
    this.modeFilter,
    this.nameFilter,
    this.totalRuns = 3,
    this.pfRuns = 1,
    this.idleSampleDuration = const Duration(seconds: 2),
    this.betweenRunsDelay = const Duration(milliseconds: 800),
    this.gpuSampleInterval = const Duration(milliseconds: 250),
  });

  /// Optional mode filter (`canonical`, `vanim_size`, `vanim_speed`, `vgpu`, `glsl`, or `all`).
  final String? modeFilter;

  /// Optional substring filter matched against `BenchmarkTarget.appDir`.
  final String? nameFilter;

  /// Number of cold launches per benchmark target.
  final int totalRuns;

  /// Number of final runs during which M1 GPU utilization is sampled.
  final int pfRuns;

  /// Duration to sample idle GPU baseline before running targets.
  final Duration idleSampleDuration;

  /// Pause between consecutive cold runs.
  final Duration betweenRunsDelay;

  /// Interval between `ioreg` GPU utilization samples.
  final Duration gpuSampleInterval;
}

/// Regex matching M1/Apple Silicon `IOAccelerator` utilization metrics.
final RegExp kIoregGpuMetricPattern = RegExp(
  r'"(?:Device|Renderer|Tiler) Utilization %"=\d+|"In use system memory"=\d+',
);

/// Regex matching structured benchmark output lines emitted by `bench_harness.dart`.
final RegExp kMacosMetricLinePattern = RegExp(
  r'^(?:A2A_LOAD|A2A_FRAMES|A2A_MACOS_METRICS|A2A_ERROR) ',
);

/// Extracts a single space-separated sample line from raw `ioreg` output.
String parseIoregGpuSample(String ioregStdout) {
  final Iterable<RegExpMatch> matches =
      kIoregGpuMetricPattern.allMatches(ioregStdout);
  return matches.map((RegExpMatch m) => m.group(0)!).join(' ');
}

/// Validates stdout and exit status from a single desktop benchmark cold run.
///
/// Returns `null` when the run succeeded and emitted both `A2A_LOAD` and
/// `A2A_FRAMES` telemetry without any `A2A_ERROR` lines, or a diagnostic
/// message describing the failure.
String? validateDesktopBenchmarkRun({
  required BenchmarkTarget target,
  required int runIdx,
  required ProcessRunResult launchRes,
  required List<String> metricLines,
}) {
  if (launchRes.exitCode != 0) {
    return 'Benchmark ${target.appDir} (run $runIdx) exited with code '
        '${launchRes.exitCode}.';
  }
  final List<String> errors =
      metricLines.where((String l) => l.startsWith('A2A_ERROR ')).toList();
  if (errors.isNotEmpty) {
    return 'Benchmark ${target.appDir} (run $runIdx) reported errors:\n'
        '${errors.join('\n')}';
  }
  final bool hasLoad = metricLines.any((String l) => l.startsWith('A2A_LOAD '));
  final bool hasFrames =
      metricLines.any((String l) => l.startsWith('A2A_FRAMES '));
  if (!hasLoad || !hasFrames) {
    return 'Benchmark ${target.appDir} (run $runIdx) did not emit required '
        'telemetry (hasLoad=$hasLoad, hasFrames=$hasFrames).';
  }
  return null;
}

/// Filters stdout lines from a macOS benchmark binary to structured `A2A_*` lines.
List<String> extractMacosMetricLines(String binaryStdout) {
  return binaryStdout
      .split(RegExp(r'\r?\n'))
      .where(kMacosMetricLinePattern.hasMatch)
      .toList();
}

/// Shared lifecycle driver for desktop (macOS / Linux) benchmark suites.
Future<int> runDesktopTargetSuite({
  required String benchmarksDir,
  required String resultsSubdir,
  required String platformLabel,
  required String? modeFilter,
  required String? nameFilter,
  required StringSink outSink,
  required StringSink errSink,
  required Future<int> Function(BenchmarkTarget target, Directory resultsDir)
      runTarget,
  Future<void> Function(Directory resultsDir)? beforeTargets,
}) async {
  final List<BenchmarkTarget> targets = filterTargets(
    kBenchmarkTargets,
    modeFilter: modeFilter,
    nameFilter: nameFilter,
  );
  if (targets.isEmpty) {
    errSink.writeln('No benchmark targets matched the given filters.');
    return 64;
  }

  final Directory resultsDir = Directory(
    p.join(benchmarksDir, resultsSubdir),
  )..createSync(recursive: true);

  if (beforeTargets != null) {
    await beforeTargets(resultsDir);
  }

  for (final BenchmarkTarget target in targets) {
    final int exitCode = await runTarget(target, resultsDir);
    if (exitCode != 0) return exitCode;
  }

  outSink
    ..writeln()
    ..writeln(
      'All requested $platformLabel benchmarks completed! Results in ${resultsDir.path}',
    );
  return 0;
}

/// Shared cold-run loop for desktop benchmark targets.
Future<int> runDesktopColdRuns({
  required BenchmarkTarget target,
  required String platformName,
  required String binPath,
  required Directory resultsDir,
  required int totalRuns,
  required Duration betweenRunsDelay,
  required ProcessRunner processRunner,
  required List<String> Function(String stdout) extractMetrics,
  required StringSink outSink,
  required StringSink errSink,
  Future<void> Function(int runIdx)? beforeRun,
  Future<void> Function(int runIdx)? afterRun,
}) async {
  final StringBuffer runLog = StringBuffer();
  for (int runIdx = 1; runIdx <= totalRuns; runIdx++) {
    final int exitCode = await _executeSingleDesktopColdRun(
      target: target,
      platformName: platformName,
      binPath: binPath,
      resultsDir: resultsDir,
      runIdx: runIdx,
      totalRuns: totalRuns,
      betweenRunsDelay: betweenRunsDelay,
      processRunner: processRunner,
      extractMetrics: extractMetrics,
      runLog: runLog,
      outSink: outSink,
      errSink: errSink,
      beforeRun: beforeRun,
      afterRun: afterRun,
    );
    if (exitCode != 0) return exitCode;
  }

  File(p.join(resultsDir.path, '${target.appDir}_runs.txt'))
      .writeAsStringSync(runLog.toString());
  return 0;
}

Future<int> _executeSingleDesktopColdRun({
  required BenchmarkTarget target,
  required String platformName,
  required String binPath,
  required Directory resultsDir,
  required int runIdx,
  required int totalRuns,
  required Duration betweenRunsDelay,
  required ProcessRunner processRunner,
  required List<String> Function(String stdout) extractMetrics,
  required StringBuffer runLog,
  required StringSink outSink,
  required StringSink errSink,
  Future<void> Function(int runIdx)? beforeRun,
  Future<void> Function(int runIdx)? afterRun,
}) async {
  final String header =
      '--- ${target.appDir} $platformName cold run $runIdx/$totalRuns ---';
  outSink.writeln(header);
  runLog.writeln(header);

  if (beforeRun != null) {
    await beforeRun(runIdx);
  }
  if (betweenRunsDelay > Duration.zero) {
    await Future<void>.delayed(betweenRunsDelay);
  }

  final ProcessRunResult launchRes = await processRunner.run(
    binPath,
    const <String>[],
    environment: <String, String>{
      ...Platform.environment,
      'A2A_AUTO_EXIT': '1',
    },
  );
  final List<String> metricLines = extractMetrics(launchRes.stdout);
  for (final String line in metricLines) {
    outSink.writeln(line);
    runLog.writeln(line);
  }

  if (afterRun != null) {
    await afterRun(runIdx);
  }

  final String? validationError = validateDesktopBenchmarkRun(
    target: target,
    runIdx: runIdx,
    launchRes: launchRes,
    metricLines: metricLines,
  );
  if (validationError != null) {
    File(p.join(resultsDir.path, '${target.appDir}_runs.txt'))
        .writeAsStringSync(runLog.toString());
    errSink.writeln(validationError);
    if (launchRes.stderr.trim().isNotEmpty) {
      errSink.writeln(launchRes.stderr.trim());
    }
    return launchRes.exitCode != 0 ? launchRes.exitCode : 1;
  }
  return 0;
}

/// Builds and executes standalone macOS release benchmark apps.
final class MacosBenchmarkRunner {
  /// Creates a [MacosBenchmarkRunner].
  MacosBenchmarkRunner({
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
  Future<int> run(MacosBenchmarkOptions options) => runDesktopTargetSuite(
        benchmarksDir: benchmarksDir,
        resultsSubdir: 'results_macos',
        platformLabel: 'macOS M1',
        modeFilter: options.modeFilter,
        nameFilter: options.nameFilter,
        outSink: outSink,
        errSink: errSink,
        beforeTargets: (Directory resultsDir) async {
          await _keepDisplayAwake();
          await _sampleIdleGpu(resultsDir, options);
        },
        runTarget: (BenchmarkTarget target, Directory resultsDir) =>
            _runTarget(target, resultsDir, options),
      );

  Future<void> _sampleIdleGpu(
    Directory resultsDir,
    MacosBenchmarkOptions options,
  ) async {
    if (options.pfRuns <= 0 || options.idleSampleDuration <= Duration.zero) {
      return;
    }
    final File idleFile = File(p.join(resultsDir.path, 'idle_gpu.txt'));
    final _GpuSampler idleSampler = _GpuSampler(
      outputFile: idleFile,
      processRunner: processRunner,
      interval: options.gpuSampleInterval,
    )..start();
    await Future<void>.delayed(options.idleSampleDuration);
    await idleSampler.stop();
  }

  Future<int> _runTarget(
    BenchmarkTarget target,
    Directory resultsDir,
    MacosBenchmarkOptions options,
  ) async {
    final String appDir = p.join(benchmarksDir, target.appDir);
    final String prod = target.macosProductName;

    outSink
      ..writeln()
      ..writeln(
        '==================================================================',
      )
      ..writeln(
        'MACOS M1 BENCHMARKING: ${target.appDir} '
        '(${target.mode.cliName} / $prod / PF_RUNS=${options.pfRuns})',
      )
      ..writeln(
        '==================================================================',
      );

    final Directory appBundle = Directory(
      p.join(
        appDir,
        'build',
        'macos',
        'Build',
        'Products',
        'Release',
        '$prod.app',
      ),
    );
    if (appBundle.existsSync()) {
      appBundle.deleteSync(recursive: true);
    }

    final ProcessRunResult buildRes = await processRunner.run(
      'flutter',
      <String>['build', 'macos', '--release'],
      workingDirectory: appDir,
      stdoutSink: outSink,
      stderrSink: errSink,
    );
    if (buildRes.exitCode != 0) {
      errSink
          .writeln('flutter build macos --release failed for ${target.appDir}');
      return buildRes.exitCode;
    }

    final MacosBundleReport bundleReport = await analyzeMacosBundle(
      appBundle,
      processRunner: processRunner,
      tag: target.appDir,
    );
    File(p.join(resultsDir.path, '${target.appDir}_bundle.txt'))
        .writeAsStringSync(bundleReport.formatReport());
    outSink
      ..writeln('APP_RAW_BYTES=${bundleReport.rawBytes}')
      ..writeln('APP_ZIP_BYTES=${bundleReport.zipBytes}');

    final String binPath = p.join(appBundle.path, 'Contents', 'MacOS', prod);
    final int gpuStart = options.totalRuns - options.pfRuns + 1;
    _GpuSampler? activeSampler;
    File? activeGpuFile;

    return runDesktopColdRuns(
      target: target,
      platformName: 'macOS',
      binPath: binPath,
      resultsDir: resultsDir,
      totalRuns: options.totalRuns,
      betweenRunsDelay: options.betweenRunsDelay,
      processRunner: processRunner,
      extractMetrics: extractMacosMetricLines,
      outSink: outSink,
      errSink: errSink,
      beforeRun: (int runIdx) async {
        await _keepDisplayAwake();
        if (runIdx >= gpuStart) {
          activeGpuFile = File(
            p.join(resultsDir.path, '${target.appDir}_run${runIdx}_gpu.txt'),
          );
          activeSampler = _GpuSampler(
            outputFile: activeGpuFile!,
            processRunner: processRunner,
            interval: options.gpuSampleInterval,
          )..start();
        } else {
          activeGpuFile = null;
          activeSampler = null;
        }
      },
      afterRun: (int runIdx) async {
        if (activeSampler != null) {
          await activeSampler!.stop();
          if (runIdx == options.totalRuns && activeGpuFile!.existsSync()) {
            activeGpuFile!.copySync(
              p.join(resultsDir.path, '${target.appDir}_gpu.txt'),
            );
          }
          activeSampler = null;
        }
      },
    );
  }

  Future<void> _keepDisplayAwake() async {
    try {
      await processRunner.run('caffeinate', const <String>['-u', '-t', '2']);
    } on ProcessException {
      // Best-effort on non-macOS or sandboxed test environments.
    }
  }
}

final class _GpuSampler {
  _GpuSampler({
    required this.outputFile,
    required this.processRunner,
    required this.interval,
  });

  final File outputFile;
  final ProcessRunner processRunner;
  final Duration interval;

  bool _running = false;
  Future<void>? _loopFuture;
  final StringBuffer _samples = StringBuffer();

  void start() {
    _running = true;
    _loopFuture = _loop();
  }

  Future<void> _loop() async {
    while (_running) {
      try {
        final ProcessRunResult res = await processRunner.run(
          'ioreg',
          const <String>['-r', '-d', '1', '-w', '0', '-c', 'IOAccelerator'],
        );
        if (res.exitCode == 0) {
          final String sample = parseIoregGpuSample(res.stdout);
          if (sample.isNotEmpty) {
            _samples.writeln(sample);
          }
        }
      } on ProcessException {
        // Ignore if ioreg is unavailable.
      }
      if (!_running) break;
      await Future<void>.delayed(interval);
    }
  }

  Future<void> stop() async {
    _running = false;
    await _loopFuture;
    outputFile.writeAsStringSync(_samples.toString());
  }
}
