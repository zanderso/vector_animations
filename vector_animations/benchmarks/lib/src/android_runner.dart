// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Android release benchmark builder, runner, and Perfetto SQLite pipeline.
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'bundle_analyzer.dart';
import 'perfetto_analyzer.dart';
import 'process_runner.dart';
import 'targets.dart';

/// Maps an Android `ro.product.cpu.abi` value to a Flutter `--target-platform`.
String flutterTargetPlatformForAbi(String abi) => switch (abi.trim()) {
      'x86_64' => 'android-x64',
      'armeabi-v7a' => 'android-arm',
      'arm64-v8a' || '' => 'android-arm64',
      _ => 'android-arm64',
    };

/// Configuration options for an Android benchmark run.
final class AndroidBenchmarkOptions {
  /// Creates an [AndroidBenchmarkOptions].
  const AndroidBenchmarkOptions({
    this.modeFilter,
    this.nameFilter,
    this.targetPlatform,
    this.buildOnly = false,
    this.skipBuild = false,
    this.totalRuns = 3,
    this.pfRuns = 1,
    this.thermalSoakSeconds = 0,
    this.perfettoDurationMs = 11500,
    this.betweenRunsDelay = const Duration(seconds: 1),
    this.logcatPollInterval = const Duration(milliseconds: 500),
    this.logcatMaxPolls = 120,
    this.adbCommandTimeout = const Duration(minutes: 2),
    this.thermalSampleInterval = const Duration(seconds: 15),
  });

  /// Optional mode filter (`canonical`, `vanim_size`, `vanim_speed`, `vgpu`, `glsl`, or `all`).
  final String? modeFilter;

  /// Optional substring filter matched against `BenchmarkTarget.appDir`.
  final String? nameFilter;

  /// Optional Flutter `--target-platform` override (`android-arm64`,
  /// `android-x64`, or `android-arm`). When `null`, auto-detected from
  /// `adb shell getprop ro.product.cpu.abi`.
  final String? targetPlatform;

  /// When `true`, only builds release APKs and writes size reports without
  /// touching `adb` or launching apps on a device/emulator.
  final bool buildOnly;

  /// When `true`, skips `flutter build apk` and installs/runs pre-built APKs
  /// from `results/<appDir>.apk` (or `<appDir>/build/app/outputs/flutter-apk/`).
  final bool skipBuild;

  /// Number of cold launches per benchmark target.
  final int totalRuns;

  /// Number of final runs on which Perfetto traces and dumpsys snapshots are captured.
  final int pfRuns;

  /// Optional sustained thermal soak duration in seconds (`0` disables soak).
  final int thermalSoakSeconds;

  /// Perfetto capture duration in milliseconds.
  final int perfettoDurationMs;

  /// Delay after `am force-stop` before launching the next cold start.
  final Duration betweenRunsDelay;

  /// Interval between `adb logcat -d` polls waiting for `A2A_FRAMES `.
  final Duration logcatPollInterval;

  /// Maximum number of `adb logcat -d` polls per cold launch.
  final int logcatMaxPolls;

  /// Per-command timeout for `adb` subprocess calls so a wedged emulator fails
  /// fast instead of hanging indefinitely.
  final Duration adbCommandTimeout;

  /// Sampling interval during optional thermal soak.
  final Duration thermalSampleInterval;
}

/// Builds a Perfetto textproto capture config targeting [packageName].
String buildPerfettoConfig({
  required String packageName,
  required int durationMs,
}) =>
    '''
duration_ms: $durationMs
buffers { size_kb: 32768 }
data_sources {
  config {
    name: "linux.ftrace"
    ftrace_config {
      ftrace_events: "sched/sched_switch"
      ftrace_events: "sched/sched_waking"
      ftrace_events: "power/cpu_frequency"
      ftrace_events: "power/cpu_idle"
      atrace_categories: "gfx"
      atrace_categories: "view"
      atrace_categories: "am"
      atrace_categories: "wm"
      atrace_categories: "app"
      atrace_apps: "$packageName"
    }
  }
}
data_sources {
  config {
    name: "linux.process_stats"
    process_stats_config { proc_stats_poll_ms: 200 }
  }
}
data_sources {
  config {
    name: "android.surfaceflinger.frametimeline"
  }
}
''';

/// Extracts benchmark log lines from `adb logcat -d` output for [packageName].
List<String> extractAndroidLogcatMetrics(
  String logcatOutput,
  String packageName,
) {
  final RegExp pattern = RegExp(
    'A2A_LOAD |A2A_FRAMES |A2A_ERROR |Fully drawn ${RegExp.escape(packageName)}',
  );
  return logcatOutput.split(RegExp(r'\r?\n')).where(pattern.hasMatch).toList();
}

/// Resolves the `adb` binary path, checking Android SDK platform-tools on macOS/Linux.
String resolveAdbExecutable({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? Platform.environment;
  for (final String sdkVar in const <String>[
    'ANDROID_HOME',
    'ANDROID_SDK_ROOT'
  ]) {
    final String? sdkRoot = env[sdkVar];
    if (sdkRoot != null && sdkRoot.isNotEmpty) {
      final File sdkAdb = File(p.join(sdkRoot, 'platform-tools', 'adb'));
      if (sdkAdb.existsSync()) {
        return sdkAdb.path;
      }
    }
  }
  final String? home = env['HOME'];
  if (home != null && home.isNotEmpty) {
    final File macSdkAdb = File(
      p.join(home, 'Library', 'Android', 'sdk', 'platform-tools', 'adb'),
    );
    if (macSdkAdb.existsSync()) {
      return macSdkAdb.path;
    }
    final File linuxSdkAdb = File(
      p.join(home, 'Android', 'Sdk', 'platform-tools', 'adb'),
    );
    if (linuxSdkAdb.existsSync()) {
      return linuxSdkAdb.path;
    }
  }
  return 'adb';
}

/// Builds and executes standalone Android release benchmark apps on a connected device or emulator.
final class AndroidBenchmarkRunner {
  /// Creates an [AndroidBenchmarkRunner].
  AndroidBenchmarkRunner({
    required this.benchmarksDir,
    this.processRunner = const SystemProcessRunner(),
    this.perfettoAnalyzer = const PerfettoAnalyzer(),
    String? adbExecutable,
    StringSink? outSink,
    StringSink? errSink,
  })  : adbExecutable = adbExecutable ?? resolveAdbExecutable(),
        outSink = outSink ?? stdout,
        errSink = errSink ?? stderr;

  /// Path to `vector_animations/benchmarks/`.
  final String benchmarksDir;

  /// Subprocess runner.
  final ProcessRunner processRunner;

  /// Perfetto SQLite analyzer.
  final PerfettoAnalyzer perfettoAnalyzer;

  /// Path or command name for `adb`.
  final String adbExecutable;

  /// Standard output sink.
  final StringSink outSink;

  /// Standard error sink.
  final StringSink errSink;

  /// Runs all targets matching [options] on the connected Android device.
  Future<int> run(AndroidBenchmarkOptions options) async {
    if (options.buildOnly && options.skipBuild) {
      errSink.writeln('Cannot specify both --build-only and --skip-build.');
      return 64;
    }

    final List<BenchmarkTarget> targets = filterTargets(
      kBenchmarkTargets,
      modeFilter: options.modeFilter,
      nameFilter: options.nameFilter,
    );
    if (targets.isEmpty) {
      errSink.writeln('No benchmark targets matched the given filters.');
      return 64;
    }

    final Directory resultsDir = Directory(p.join(benchmarksDir, 'results'))
      ..createSync(recursive: true);
    final Directory tracesDir = Directory(p.join(resultsDir.path, 'traces'))
      ..createSync(recursive: true);
    final String? traceProcessorPath =
        (!options.buildOnly && options.pfRuns > 0)
            ? await perfettoAnalyzer.ensureTraceProcessor(
                cacheDir: p.join(
                  benchmarksDir,
                  '.dart_tool',
                  'vector_animations_benchmarks',
                ),
                processRunner: processRunner,
                logSink: outSink,
              )
            : null;

    try {
      if (!options.buildOnly) {
        await _prepareDeviceAwake(options.adbCommandTimeout);
      }

      final String targetPlatform = options.buildOnly
          ? (options.targetPlatform ?? 'android-arm64')
          : await _resolveTargetPlatform(
              options.targetPlatform,
              timeout: options.adbCommandTimeout,
            );
      outSink.writeln('Android target platform: $targetPlatform');

      final ({
        Directory resultsDir,
        Directory tracesDir,
        String targetPlatform,
        String? traceProcessorPath,
      }) env = (
        resultsDir: resultsDir,
        tracesDir: tracesDir,
        targetPlatform: targetPlatform,
        traceProcessorPath: traceProcessorPath,
      );

      for (final BenchmarkTarget target in targets) {
        final int exitCode = await _runTarget(target, env, options);
        if (exitCode != 0) return exitCode;
      }
    } on TimeoutException catch (e) {
      errSink.writeln('Android benchmark timed out waiting for adb: $e');
      return 1;
    }

    outSink
      ..writeln()
      ..writeln(
        options.buildOnly
            ? 'All requested Android benchmark APKs built! Results in ${resultsDir.path}'
            : 'All requested Android benchmarks completed! Results in ${resultsDir.path}',
      );
    return 0;
  }

  Future<void> _prepareDeviceAwake(Duration adbTimeout) async {
    // Ensure device screen stays awake during benchmarking.
    await _runAdbBestEffort(
      const <String>['shell', 'input', 'keyevent', 'KEYCODE_WAKEUP'],
      timeout: adbTimeout,
    );
    await _runAdbBestEffort(
      const <String>['shell', 'wm', 'dismiss-keyguard'],
      timeout: adbTimeout,
    );
    await _runAdbBestEffort(
      const <String>['shell', 'svc', 'power', 'stayon', 'usb'],
      timeout: adbTimeout,
    );
  }

  Future<int> _runTarget(
    BenchmarkTarget target,
    ({
      Directory resultsDir,
      Directory tracesDir,
      String targetPlatform,
      String? traceProcessorPath,
    }) env,
    AndroidBenchmarkOptions options,
  ) async {
    final String pkg = target.androidPackageId;

    outSink
      ..writeln()
      ..writeln(
        '==================================================================',
      )
      ..writeln(
        'BENCHMARKING: ${target.appDir} '
        '(${target.mode.cliName} / $pkg / ${env.targetPlatform} / PF_RUNS=${options.pfRuns})',
      )
      ..writeln(
        '==================================================================',
      );

    final (:File? apk, :int exitCode) = await _prepareTargetApk(
      target,
      env.resultsDir,
      env.targetPlatform,
      options,
    );
    if (exitCode != 0 || apk == null) return exitCode;

    final AndroidApkReport apkReport = analyzeAndroidApk(apk);
    File(p.join(env.resultsDir.path, '${target.appDir}_apk.txt'))
        .writeAsStringSync(apkReport.formatReport());
    outSink.writeln('APK size: ${apkReport.apkBytes} bytes');

    if (options.buildOnly) return 0;

    // Uninstall old version first so disk/shader caches start completely fresh.
    await _runAdbBestEffort(
      <String>['uninstall', pkg],
      timeout: options.adbCommandTimeout,
    );
    final ProcessRunResult installRes = await _runAdb(
      <String>['install', '-r', apk.path],
      timeout: options.adbCommandTimeout,
    );
    if (installRes.exitCode != 0) {
      errSink.writeln(
        'adb install failed for ${target.appDir}: ${installRes.stderr}',
      );
      return installRes.exitCode;
    }

    final StringBuffer runLog = StringBuffer();
    for (int runIdx = 1; runIdx <= options.totalRuns; runIdx++) {
      final int runExit = await _executeColdRun(
        target,
        env,
        runIdx,
        runLog,
        options,
      );
      if (runExit != 0) return runExit;
    }

    if (options.thermalSoakSeconds > 0) {
      await _runThermalSoak(target, env.resultsDir, runLog, options);
    }

    File(p.join(env.resultsDir.path, '${target.appDir}_runs.txt'))
        .writeAsStringSync(runLog.toString());
    return 0;
  }

  Future<({File? apk, int exitCode})> _prepareTargetApk(
    BenchmarkTarget target,
    Directory resultsDir,
    String targetPlatform,
    AndroidBenchmarkOptions options,
  ) async {
    final String appDir = p.join(benchmarksDir, target.appDir);
    final File builtApk = File(
      p.join(
        appDir,
        'build',
        'app',
        'outputs',
        'flutter-apk',
        'app-release.apk',
      ),
    );
    final File savedApk = File(p.join(resultsDir.path, '${target.appDir}.apk'));

    if (!options.skipBuild) {
      final ProcessRunResult buildRes = await processRunner.run(
        'flutter',
        <String>[
          'build',
          'apk',
          '--release',
          '--target-platform',
          targetPlatform,
        ],
        workingDirectory: appDir,
        stdoutSink: outSink,
        stderrSink: errSink,
      );
      if (buildRes.exitCode != 0) {
        errSink.writeln('flutter build apk failed for ${target.appDir}');
        return (apk: null, exitCode: buildRes.exitCode);
      }
      builtApk.copySync(savedApk.path);
      return (apk: savedApk, exitCode: 0);
    }

    if (!savedApk.existsSync()) {
      if (!builtApk.existsSync()) {
        errSink.writeln(
          'Pre-built APK not found for ${target.appDir} at '
          '${savedApk.path} or ${builtApk.path}. Run with --build-only first.',
        );
        return (apk: null, exitCode: 1);
      }
      builtApk.copySync(savedApk.path);
    }
    return (apk: savedApk, exitCode: 0);
  }

  Future<int> _executeColdRun(
    BenchmarkTarget target,
    ({
      Directory resultsDir,
      Directory tracesDir,
      String targetPlatform,
      String? traceProcessorPath,
    }) env,
    int runIdx,
    StringBuffer runLog,
    AndroidBenchmarkOptions options,
  ) async {
    final String pkg = target.androidPackageId;
    final Duration adbTimeout = options.adbCommandTimeout;
    final String header =
        '--- ${target.appDir} cold start run $runIdx/${options.totalRuns} ---';
    outSink.writeln(header);
    runLog.writeln(header);

    await _runAdb(<String>['shell', 'am', 'force-stop', pkg],
        timeout: adbTimeout);
    await _runAdb(const <String>['logcat', '-c'], timeout: adbTimeout);
    if (options.betweenRunsDelay > Duration.zero) {
      await Future<void>.delayed(options.betweenRunsDelay);
    }

    final int pfStart = options.totalRuns - options.pfRuns + 1;
    final String? traceProcessorPath = env.traceProcessorPath;
    final Process? pfProcess = (runIdx >= pfStart && traceProcessorPath != null)
        ? await _startPerfettoTrace(pkg, options)
        : null;

    final ProcessRunResult startRes = await _runAdb(
      <String>['shell', 'am', 'start', '-W', '-n', '$pkg/.MainActivity'],
      timeout: adbTimeout,
    );
    if (startRes.stdout.isNotEmpty) {
      outSink.write(startRes.stdout);
      runLog.write(startRes.stdout);
    }

    final String logcatText = await _pollLogcatForFrames(options);
    final List<String> metricLines =
        extractAndroidLogcatMetrics(logcatText, pkg);
    for (final String line in metricLines) {
      outSink.writeln(line);
      runLog.writeln(line);
    }

    final String? runError = _validateAndroidMetrics(
      target: target,
      runIdx: runIdx,
      metricLines: metricLines,
    );
    if (runError != null) {
      await _runAdbBestEffort(
        <String>['shell', 'am', 'force-stop', pkg],
        timeout: adbTimeout,
      );
      File(p.join(env.resultsDir.path, '${target.appDir}_runs.txt'))
          .writeAsStringSync(runLog.toString());
      errSink.writeln(runError);
      return 1;
    }

    if (pfProcess != null && traceProcessorPath != null) {
      await _collectPerfettoArtifacts(
        target,
        env,
        runIdx,
        pfProcess,
        traceProcessorPath,
        options,
      );
    }

    await _runAdb(<String>['shell', 'am', 'force-stop', pkg],
        timeout: adbTimeout);
    return 0;
  }

  Future<Process> _startPerfettoTrace(
    String pkg,
    AndroidBenchmarkOptions options,
  ) async {
    await _runAdb(
      const <String>[
        'shell',
        'rm',
        '-f',
        '/data/misc/perfetto-traces/a2a.pftrace',
      ],
      timeout: options.adbCommandTimeout,
    );
    final Process pfProcess = await processRunner.start(
      adbExecutable,
      const <String>[
        'shell',
        'perfetto',
        '--txt',
        '-c',
        '-',
        '-o',
        '/data/misc/perfetto-traces/a2a.pftrace',
      ],
    );
    pfProcess.stdin.write(
      buildPerfettoConfig(
        packageName: pkg,
        durationMs: options.perfettoDurationMs,
      ),
    );
    await pfProcess.stdin.close();
    // Drain stdout/stderr so Perfetto never blocks on a full pipe.
    unawaited(pfProcess.stdout.drain<void>());
    unawaited(pfProcess.stderr.drain<void>());
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return pfProcess;
  }

  Future<String> _pollLogcatForFrames(AndroidBenchmarkOptions options) async {
    String logcatText = '';
    for (int poll = 0; poll < options.logcatMaxPolls; poll++) {
      final ProcessRunResult logRes = await _runAdb(
        const <String>['logcat', '-d'],
        timeout: options.adbCommandTimeout,
      );
      logcatText = logRes.stdout;
      if (logcatText.contains('A2A_FRAMES ')) {
        break;
      }
      await Future<void>.delayed(options.logcatPollInterval);
    }
    return logcatText;
  }

  String? _validateAndroidMetrics({
    required BenchmarkTarget target,
    required int runIdx,
    required List<String> metricLines,
  }) {
    final List<String> a2aErrors =
        metricLines.where((String l) => l.contains('A2A_ERROR ')).toList();
    if (a2aErrors.isNotEmpty) {
      return 'Benchmark ${target.appDir} (run $runIdx) reported errors:\n'
          '${a2aErrors.join('\n')}';
    }
    if (!metricLines.any((String l) => l.contains('A2A_FRAMES '))) {
      return 'Benchmark ${target.appDir} (run $runIdx) timed out waiting for A2A_FRAMES.';
    }
    return null;
  }

  Future<void> _collectPerfettoArtifacts(
    BenchmarkTarget target,
    ({
      Directory resultsDir,
      Directory tracesDir,
      String targetPlatform,
      String? traceProcessorPath,
    }) env,
    int runIdx,
    Process pfProcess,
    String traceProcessorPath,
    AndroidBenchmarkOptions options,
  ) async {
    final String pkg = target.androidPackageId;
    final Duration adbTimeout = options.adbCommandTimeout;

    final ProcessRunResult memRes = await _runAdb(
      <String>['shell', 'dumpsys', 'meminfo', pkg],
      timeout: adbTimeout,
    );
    final File memFile = File(
      p.join(env.resultsDir.path, '${target.appDir}_run${runIdx}_meminfo.txt'),
    )..writeAsStringSync(memRes.stdout);

    final ProcessRunResult gfxRes = await _runAdb(
      <String>['shell', 'dumpsys', 'gfxinfo', pkg],
      timeout: adbTimeout,
    );
    final File gfxFile = File(
      p.join(env.resultsDir.path, '${target.appDir}_run${runIdx}_gfxinfo.txt'),
    )..writeAsStringSync(gfxRes.stdout);

    await pfProcess.exitCode;

    final File runTrace = File(
      p.join(env.tracesDir.path, '${target.appDir}_run$runIdx.pftrace'),
    );
    await _runAdb(
      <String>[
        'pull',
        '/data/misc/perfetto-traces/a2a.pftrace',
        runTrace.path,
      ],
      timeout: adbTimeout,
    );

    final PerfettoReport report = await perfettoAnalyzer.analyzeTraceFile(
      runTrace,
      packageName: pkg,
      traceProcessorPath: traceProcessorPath,
      processRunner: processRunner,
    );
    final File runQuery = File(
      p.join(env.resultsDir.path, '${target.appDir}_run${runIdx}_perfetto.txt'),
    )..writeAsStringSync(report.formatReport());

    if (runIdx == options.totalRuns) {
      runTrace.copySync(p.join(env.tracesDir.path, '${target.appDir}.pftrace'));
      runQuery.copySync(
        p.join(env.resultsDir.path, '${target.appDir}_perfetto.txt'),
      );
      memFile.copySync(
        p.join(env.resultsDir.path, '${target.appDir}_meminfo.txt'),
      );
      gfxFile.copySync(
        p.join(env.resultsDir.path, '${target.appDir}_gfxinfo.txt'),
      );
    }
    outSink.writeln(
      'Perfetto trace saved: ${runTrace.path} (${runTrace.lengthSync()} bytes)',
    );
  }

  Future<void> _runThermalSoak(
    BenchmarkTarget target,
    Directory resultsDir,
    StringBuffer runLog,
    AndroidBenchmarkOptions options,
  ) async {
    final String pkg = target.androidPackageId;
    final Duration adbTimeout = options.adbCommandTimeout;
    final String soakHeader =
        '--- ${target.appDir} thermal soak (${options.thermalSoakSeconds}s) ---';
    outSink.writeln(soakHeader);
    runLog.writeln(soakHeader);

    final File soakLog = File(
      p.join(resultsDir.path, '${target.appDir}_thermal_soak.txt'),
    );
    final StringBuffer soakBuf = StringBuffer();
    await _runAdb(
      <String>['shell', 'am', 'start', '-W', '-n', '$pkg/.MainActivity'],
      timeout: adbTimeout,
    );
    final DateTime soakEnd = DateTime.now().add(
      Duration(seconds: options.thermalSoakSeconds),
    );
    final RegExp gfxPat = RegExp(
      'Total frames rendered|Janky frames|95th percentile',
    );
    while (DateTime.now().isBefore(soakEnd)) {
      soakBuf.writeln(DateTime.now().toUtc().toIso8601String());
      for (final String cpuPath in const <String>[
        '/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq',
        '/sys/devices/system/cpu/cpu6/cpufreq/scaling_cur_freq',
      ]) {
        final ProcessRunResult freqRes = await _runAdb(
          <String>['shell', 'cat', cpuPath],
          timeout: adbTimeout,
        );
        if (freqRes.exitCode == 0 && freqRes.stdout.trim().isNotEmpty) {
          soakBuf.writeln(freqRes.stdout.trim());
        }
      }
      final ProcessRunResult gfxRes = await _runAdb(
        <String>['shell', 'dumpsys', 'gfxinfo', pkg],
        timeout: adbTimeout,
      );
      for (final String line in gfxRes.stdout.split(RegExp(r'\r?\n'))) {
        if (gfxPat.hasMatch(line)) {
          soakBuf.writeln(line);
        }
      }
      await Future<void>.delayed(options.thermalSampleInterval);
    }
    soakLog.writeAsStringSync(soakBuf.toString());
    await _runAdb(<String>['shell', 'am', 'force-stop', pkg],
        timeout: adbTimeout);
    outSink.writeln('Thermal soak log saved: ${soakLog.path}');
  }

  Future<ProcessRunResult> _runAdb(
    List<String> args, {
    required Duration timeout,
  }) =>
      processRunner.run(adbExecutable, args, timeout: timeout);

  Future<String> _resolveTargetPlatform(
    String? override, {
    required Duration timeout,
  }) async {
    if (override != null && override.isNotEmpty) {
      return override;
    }
    try {
      final ProcessRunResult res = await _runAdb(
        const <String>['shell', 'getprop', 'ro.product.cpu.abi'],
        timeout: timeout,
      );
      if (res.exitCode == 0) {
        return flutterTargetPlatformForAbi(res.stdout);
      }
    } on ProcessException {
      // Fall back to default arm64 target.
    }
    return 'android-arm64';
  }

  Future<void> _runAdbBestEffort(
    List<String> args, {
    required Duration timeout,
  }) async {
    try {
      await _runAdb(args, timeout: timeout);
    } on ProcessException {
      // Best-effort device setup command.
    } on TimeoutException {
      // Best-effort device setup command.
    }
  }
}
