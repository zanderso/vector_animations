// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Command-line interface for the `vector_animations` benchmark driver.
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:io/io.dart' show ExitCode;
import 'package:path/path.dart' as p;

import 'android_runner.dart';
import 'macos_runner.dart';
import 'perfetto_analyzer.dart';
import 'process_runner.dart';
import 'targets.dart';

/// Resolves the `vector_animations/benchmarks` directory from [workingDir].
String resolveBenchmarksDir({String? workingDir}) {
  final String cwd = p.normalize(workingDir ?? Directory.current.path);
  if (Directory(p.join(cwd, 'lottie_vanim_size')).existsSync()) {
    return cwd;
  }
  final String nestedFromRoot = p.join(cwd, 'vector_animations', 'benchmarks');
  if (Directory(p.join(nestedFromRoot, 'lottie_vanim_size')).existsSync()) {
    return nestedFromRoot;
  }
  final String nestedFromPkg = p.join(cwd, 'benchmarks');
  if (Directory(p.join(nestedFromPkg, 'lottie_vanim_size')).existsSync()) {
    return nestedFromPkg;
  }
  return cwd;
}

/// Runs the `bench` CLI with [args] and returns a standard POSIX exit code.
Future<int> runBenchCli(
  List<String> args, {
  String? benchmarksDir,
  ProcessRunner processRunner = const SystemProcessRunner(),
  PerfettoAnalyzer perfettoAnalyzer = const PerfettoAnalyzer(),
  StringSink? outSink,
  StringSink? errSink,
}) async {
  final StringSink out = outSink ?? stdout;
  final StringSink err = errSink ?? stderr;
  final String resolvedDir = benchmarksDir ?? resolveBenchmarksDir();

  final CommandRunner<int> runner = CommandRunner<int>(
    'bench',
    'Unified macOS and Android benchmark driver for vector_animations.',
  )
    ..addCommand(
      _MacosCommand(
        benchmarksDir: resolvedDir,
        processRunner: processRunner,
        outSink: out,
        errSink: err,
      ),
    )
    ..addCommand(
      _AndroidCommand(
        benchmarksDir: resolvedDir,
        processRunner: processRunner,
        perfettoAnalyzer: perfettoAnalyzer,
        outSink: out,
        errSink: err,
      ),
    )
    ..addCommand(
      _ListCommand(outSink: out, errSink: err),
    )
    ..addCommand(
      _AnalyzeTraceCommand(
        benchmarksDir: resolvedDir,
        processRunner: processRunner,
        perfettoAnalyzer: perfettoAnalyzer,
        outSink: out,
        errSink: err,
      ),
    );

  // Intercept top-level --help / -h or empty args so output routes through outSink.
  if (args.isEmpty ||
      (args.length == 1 && (args.first == '-h' || args.first == '--help'))) {
    out.writeln(runner.usage);
    return ExitCode.success.code;
  }

  try {
    final int? code = await runner.run(args);
    return code ?? ExitCode.success.code;
  } on UsageException catch (e) {
    err
      ..writeln(e.message)
      ..writeln()
      ..writeln(e.usage);
    return ExitCode.usage.code;
  } on FormatException catch (e) {
    err.writeln('Error: ${e.message}');
    return ExitCode.usage.code;
  }
}

void _addCommonFilterOptions(ArgParser parser) {
  parser.addOption(
    'mode',
    help:
        'Implementation mode to run (canonical, vanim_size, vanim_speed, vgpu, glsl, or all). '
        'Defaults to baseline (canonical + vanim_size).',
  );
}

int _parsePositiveInt(String raw, String optionName) {
  final int? parsed = int.tryParse(raw);
  if (parsed == null || parsed < 1) {
    throw FormatException(
      'Invalid --$optionName "$raw". Expected an integer >= 1.',
    );
  }
  return parsed;
}

int _parseNonNegativeInt(String raw, String optionName) {
  final int? parsed = int.tryParse(raw);
  if (parsed == null || parsed < 0) {
    throw FormatException(
      'Invalid --$optionName "$raw". Expected an integer >= 0.',
    );
  }
  return parsed;
}

final class _MacosCommand extends Command<int> {
  _MacosCommand({
    required this.benchmarksDir,
    required this.processRunner,
    required this.outSink,
    required this.errSink,
  }) {
    _addCommonFilterOptions(argParser);
    argParser
      ..addOption(
        'runs',
        defaultsTo: '3',
        help: 'Number of cold start runs per target.',
      )
      ..addOption(
        'pf-runs',
        defaultsTo: '1',
        help: 'Number of final runs to sample M1 GPU utilization.',
      );
  }

  final String benchmarksDir;
  final ProcessRunner processRunner;
  final StringSink outSink;
  final StringSink errSink;

  @override
  String get name => 'macos';

  @override
  String get description =>
      'Build and run macOS release benchmarks with bundle size & GPU sampling.';

  @override
  String get invocation => 'bench macos [options] [filter]';

  @override
  Future<int> run() async {
    final ArgResults results = argResults!;
    final String? mode = results.option('mode');
    final int runs = _parsePositiveInt(results.option('runs')!, 'runs');
    final int pfRuns = _parseNonNegativeInt(results.option('pf-runs')!, 'pf-runs');
    final String? filter = results.rest.isNotEmpty ? results.rest.first : null;

    final MacosBenchmarkRunner runner = MacosBenchmarkRunner(
      benchmarksDir: benchmarksDir,
      processRunner: processRunner,
      outSink: outSink,
      errSink: errSink,
    );
    return runner.run(
      MacosBenchmarkOptions(
        modeFilter: mode,
        nameFilter: filter,
        totalRuns: runs,
        pfRuns: pfRuns,
      ),
    );
  }
}

final class _AndroidCommand extends Command<int> {
  _AndroidCommand({
    required this.benchmarksDir,
    required this.processRunner,
    required this.perfettoAnalyzer,
    required this.outSink,
    required this.errSink,
  }) {
    _addCommonFilterOptions(argParser);
    argParser
      ..addOption(
        'runs',
        defaultsTo: '3',
        help: 'Number of cold start runs per target.',
      )
      ..addOption(
        'pf-runs',
        defaultsTo: '1',
        help: 'Number of final runs to capture Perfetto traces & dumpsys stats.',
      )
      ..addOption(
        'thermal-soak',
        defaultsTo: '0',
        help: 'Optional sustained thermal soak duration in seconds (0 = off).',
      )
      ..addOption(
        'target-platform',
        allowed: const <String>['auto', 'android-arm64', 'android-x64', 'android-arm'],
        defaultsTo: 'auto',
        help:
            'Flutter Android target platform ABI (defaults to auto-detecting from adb).',
      )
      ..addFlag(
        'build-only',
        negatable: false,
        help: 'Only build release APKs and size reports without running on a device.',
      )
      ..addFlag(
        'skip-build',
        negatable: false,
        help: 'Skip `flutter build apk` and install/run pre-built APKs.',
      );
  }

  final String benchmarksDir;
  final ProcessRunner processRunner;
  final PerfettoAnalyzer perfettoAnalyzer;
  final StringSink outSink;
  final StringSink errSink;

  @override
  String get name => 'android';

  @override
  String get description =>
      'Build, install, and profile Android release benchmarks with Perfetto.';

  @override
  String get invocation => 'bench android [options] [filter]';

  @override
  Future<int> run() async {
    final ArgResults results = argResults!;
    final String? mode = results.option('mode');
    final int runs = _parsePositiveInt(results.option('runs')!, 'runs');
    final int pfRuns = _parseNonNegativeInt(results.option('pf-runs')!, 'pf-runs');
    final int thermalSoak = _parseNonNegativeInt(
      results.option('thermal-soak')!,
      'thermal-soak',
    );
    final String rawTargetPlatform = results.option('target-platform')!;
    final String? targetPlatform =
        rawTargetPlatform == 'auto' ? null : rawTargetPlatform;
    final bool buildOnly = results.flag('build-only');
    final bool skipBuild = results.flag('skip-build');
    final String? filter = results.rest.isNotEmpty ? results.rest.first : null;

    final AndroidBenchmarkRunner runner = AndroidBenchmarkRunner(
      benchmarksDir: benchmarksDir,
      processRunner: processRunner,
      perfettoAnalyzer: perfettoAnalyzer,
      outSink: outSink,
      errSink: errSink,
    );
    return runner.run(
      AndroidBenchmarkOptions(
        modeFilter: mode,
        nameFilter: filter,
        targetPlatform: targetPlatform,
        buildOnly: buildOnly,
        skipBuild: skipBuild,
        totalRuns: runs,
        pfRuns: pfRuns,
        thermalSoakSeconds: thermalSoak,
      ),
    );
  }
}

final class _ListCommand extends Command<int> {
  _ListCommand({
    required this.outSink,
    required this.errSink,
  }) {
    _addCommonFilterOptions(argParser);
  }

  final StringSink outSink;
  final StringSink errSink;

  @override
  String get name => 'list';

  @override
  String get description => 'List benchmark targets matching optional filters.';

  @override
  String get invocation => 'bench list [options] [filter]';

  @override
  Future<int> run() async {
    final ArgResults results = argResults!;
    final String? mode = results.option('mode');
    final String? filter = results.rest.isNotEmpty ? results.rest.first : null;
    final List<BenchmarkTarget> targets = filterTargets(
      kBenchmarkTargets,
      modeFilter: mode,
      nameFilter: filter,
    );
    for (final BenchmarkTarget t in targets) {
      outSink.writeln('${t.appDir.padRight(28)} ${t.mode.cliName}');
    }
    return ExitCode.success.code;
  }
}

final class _AnalyzeTraceCommand extends Command<int> {
  _AnalyzeTraceCommand({
    required this.benchmarksDir,
    required this.processRunner,
    required this.perfettoAnalyzer,
    required this.outSink,
    required this.errSink,
  }) {
    argParser
      ..addOption(
        'package',
        abbr: 'p',
        mandatory: true,
        help: 'Android package name for report labels (e.g. com.example.bench_lottie_vanim_size).',
      )
      ..addOption(
        'output',
        abbr: 'o',
        help: 'Optional output report file path (prints to stdout when omitted).',
      );
  }

  final String benchmarksDir;
  final ProcessRunner processRunner;
  final PerfettoAnalyzer perfettoAnalyzer;
  final StringSink outSink;
  final StringSink errSink;

  @override
  String get name => 'analyze-trace';

  @override
  String get description =>
      'Export a Perfetto .pftrace to SQLite and run programmatic SQLite analytics.';

  @override
  String get invocation => 'bench analyze-trace --package=<pkg> <trace.pftrace>';

  @override
  Future<int> run() async {
    final ArgResults results = argResults!;
    if (results.rest.isEmpty) {
      usageException('Missing required <trace.pftrace> path.');
    }
    final File traceFile = File(results.rest.first);
    if (!traceFile.existsSync()) {
      errSink.writeln('Trace file not found: ${traceFile.path}');
      return ExitCode.noInput.code;
    }

    final String packageName = results.option('package')!;
    final String? outputPath = results.option('output');
    final String tpCacheDir = p.join(
      benchmarksDir,
      '.dart_tool',
      'vector_animations_benchmarks',
    );
    final String tpPath = await perfettoAnalyzer.ensureTraceProcessor(
      cacheDir: tpCacheDir,
      processRunner: processRunner,
      logSink: errSink,
    );
    final PerfettoReport report = await perfettoAnalyzer.analyzeTraceFile(
      traceFile,
      packageName: packageName,
      traceProcessorPath: tpPath,
      processRunner: processRunner,
    );
    final String text = report.formatReport();
    if (outputPath != null && outputPath.isNotEmpty) {
      File(outputPath)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    } else {
      outSink.write(text);
    }
    return ExitCode.success.code;
  }
}
