// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:vector_animations_benchmarks/vector_animations_benchmarks.dart';

/// Minimal valid empty ZIP archive (End of Central Directory record) so
/// [analyzeAndroidApk] parses it cleanly.
final Uint8List _kEmptyApkBytes = Uint8List.fromList(const <int>[
  0x50,
  0x4b,
  0x05,
  0x06,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
]);

/// Creates a minimal valid Perfetto SQLite database at [dbPath] with the
/// schema expected by [PerfettoAnalyzer.analyzeDatabase].
void _writeMockPerfettoSqliteDb(String dbPath) {
  final Database db = sqlite3.open(dbPath);
  try {
    db.execute('''
      CREATE TABLE __intrinsic_slice (
        id INT, ts INT, dur INT, track_id INT, category TEXT,
        name TEXT, depth INT, parent_id INT, arg_set_id INT
      );
      CREATE TABLE __intrinsic_track (
        id INT, name TEXT, type TEXT, dimension_arg_set_id INT
      );
      CREATE TABLE __intrinsic_args (
        id INT, arg_set_id INT, key TEXT,
        int_value INT, string_value TEXT, real_value REAL
      );
      CREATE TABLE __intrinsic_sched_slice (
        id INT, ts INT, dur INT, utid INT, ucpu INT
      );
      CREATE TABLE __intrinsic_thread (
        id INT, tid INT, name TEXT, upid INT
      );
      CREATE TABLE __intrinsic_cpu (id INT, cpu INT);
      CREATE TABLE __intrinsic_counter (
        id INT, ts INT, track_id INT, value REAL
      );
      INSERT INTO __intrinsic_cpu (id, cpu) VALUES (0, 0);
      INSERT INTO __intrinsic_track (id, name, type, dimension_arg_set_id)
        VALUES (1, 'a2a_cold_start', 'atrace_async_slice', 100);
      INSERT INTO __intrinsic_args (id, arg_set_id, key, int_value)
        VALUES (1, 100, 'upid', 42);
      INSERT INTO __intrinsic_slice (id, ts, dur, track_id, name) VALUES
        (1, 100000000, 25000000, 1, 'a2a_cold_start'),
        (2, 500000000, 1000000000, 1, 'a2a_steady_state');
      INSERT INTO __intrinsic_thread (id, tid, name, upid)
        VALUES (10, 1000, '1.ui', 42);
      INSERT INTO __intrinsic_sched_slice (id, ts, dur, utid, ucpu)
        VALUES (1, 500000000, 100000000, 10, 0);
    ''');
  } finally {
    db.dispose();
  }
}

final class _FakeProcess implements Process {
  _FakeProcess({int exitCode = 0})
      : _exitCodeCompleter = Completer<int>()..complete(exitCode) {
    _stdinController.stream.listen((List<int> bytes) {
      stdinBytes.addAll(bytes);
    });
    stdin = IOSink(_stdinController.sink);
  }

  final Completer<int> _exitCodeCompleter;
  final StreamController<List<int>> _stdinController =
      StreamController<List<int>>();
  final List<int> stdinBytes = <int>[];

  String get stdinString => utf8.decode(stdinBytes);

  @override
  Future<int> get exitCode => _exitCodeCompleter.future;

  @override
  late final IOSink stdin;

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  int get pid => 12345;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

final class _MockProcessRunner implements ProcessRunner {
  _MockProcessRunner({
    required this.onRun,
    this.onStart,
  });

  final Future<ProcessRunResult> Function(
    String executable,
    List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
  ) onRun;

  final Future<Process> Function(
    String executable,
    List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
  )? onStart;

  final List<({String executable, List<String> arguments})> runCalls =
      <({String executable, List<String> arguments})>[];
  final List<({String executable, List<String> arguments})> startCalls =
      <({String executable, List<String> arguments})>[];

  @override
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    StringSink? stdoutSink,
    StringSink? stderrSink,
  }) {
    runCalls.add((executable: executable, arguments: arguments));
    return onRun(executable, arguments, workingDirectory, environment);
  }

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    startCalls.add((executable: executable, arguments: arguments));
    final callback = onStart;
    if (callback != null) {
      return callback(executable, arguments, workingDirectory, environment);
    }
    throw UnimplementedError('Unexpected start($executable, $arguments)');
  }
}

void main() {
  group('resolveAdbExecutable & ABI mapping', () {
    test(
        'resolveAdbExecutable checks ANDROID_HOME, ANDROID_SDK_ROOT, HOME macOS/Linux, then falls back',
        () {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_adb_resolve_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      // 1. ANDROID_HOME wins when platform-tools/adb exists.
      final Directory androidHome = Directory(p.join(tmp.path, 'sdk_home'));
      final File homeAdb =
          File(p.join(androidHome.path, 'platform-tools', 'adb'))
            ..createSync(recursive: true);
      expect(
        resolveAdbExecutable(
          environment: <String, String>{'ANDROID_HOME': androidHome.path},
        ),
        equals(homeAdb.path),
      );

      // 2. ANDROID_SDK_ROOT used when ANDROID_HOME does not contain adb.
      final Directory sdkRoot = Directory(p.join(tmp.path, 'sdk_root'));
      final File sdkRootAdb =
          File(p.join(sdkRoot.path, 'platform-tools', 'adb'))
            ..createSync(recursive: true);
      expect(
        resolveAdbExecutable(
          environment: <String, String>{
            'ANDROID_HOME': p.join(tmp.path, 'missing_sdk'),
            'ANDROID_SDK_ROOT': sdkRoot.path,
          },
        ),
        equals(sdkRootAdb.path),
      );

      // 3. macOS default SDK location under HOME.
      final Directory macHome = Directory(p.join(tmp.path, 'mac_home'));
      final File macAdb = File(
        p.join(
            macHome.path, 'Library', 'Android', 'sdk', 'platform-tools', 'adb'),
      )..createSync(recursive: true);
      expect(
        resolveAdbExecutable(
          environment: <String, String>{'HOME': macHome.path},
        ),
        equals(macAdb.path),
      );

      // 4. Linux default SDK location under HOME.
      final Directory linuxHome = Directory(p.join(tmp.path, 'linux_home'));
      final File linuxAdb = File(
        p.join(linuxHome.path, 'Android', 'Sdk', 'platform-tools', 'adb'),
      )..createSync(recursive: true);
      expect(
        resolveAdbExecutable(
          environment: <String, String>{'HOME': linuxHome.path},
        ),
        equals(linuxAdb.path),
      );

      // 5. Fallback to bare 'adb' when no candidate exists.
      expect(
        resolveAdbExecutable(
          environment: <String, String>{'HOME': p.join(tmp.path, 'empty_home')},
        ),
        equals('adb'),
      );
    });

    test('flutterTargetPlatformForAbi maps unknown ABI to android-arm64', () {
      expect(flutterTargetPlatformForAbi('riscv64'), equals('android-arm64'));
    });

    test('AndroidBenchmarkRunner defaults outSink and errSink to stdout/stderr',
        () {
      final AndroidBenchmarkRunner runner = AndroidBenchmarkRunner(
        benchmarksDir: '/tmp/nonexistent',
        adbExecutable: 'adb',
      );
      expect(runner.outSink, same(stdout));
      expect(runner.errSink, same(stderr));
    });
  });

  group('AndroidBenchmarkRunner full lifecycle & error paths', () {
    test('returns exit 64 when no targets match filters', () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_android_nomatch_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final StringBuffer err = StringBuffer();
      final int code = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: err,
      ).run(
        const AndroidBenchmarkOptions(
          nameFilter: 'definitely_not_a_real_benchmark_target',
        ),
      );
      expect(code, equals(64));
      expect(err.toString(), contains('No benchmark targets matched'));
    });

    test(
        'runs full multi-run Perfetto trace, dumpsys, polling, and SQLite analysis pipeline',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_android_perfetto_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      // Pre-populate cached trace_processor_shell so ensureTraceProcessor uses it.
      final File cachedTp = File(
        p.join(
          tmp.path,
          '.dart_tool',
          'vector_animations_benchmarks',
          'trace_processor_shell',
        ),
      )..createSync(recursive: true);

      // Pre-create built APK in flutter-apk/ (but NOT results/<appDir>.apk) to
      // exercise the skipBuild fallback copy branch too.
      final File builtApk = File(
        p.join(
          appDir,
          'build',
          'app',
          'outputs',
          'flutter-apk',
          'app-release.apk',
        ),
      )..createSync(recursive: true);
      builtApk.writeAsBytesSync(_kEmptyApkBytes);

      final List<_FakeProcess> startedPfProcesses = <_FakeProcess>[];
      int logcatPollCount = 0;

      final _MockProcessRunner runner = _MockProcessRunner(
        onStart: (
          String exe,
          List<String> args,
          String? cwd,
          Map<String, String>? env,
        ) async {
          expect(exe, equals('adb'));
          expect(args, contains('perfetto'));
          final _FakeProcess proc = _FakeProcess();
          startedPfProcesses.add(proc);
          return proc;
        },
        onRun: (
          String exe,
          List<String> args,
          String? cwd,
          Map<String, String>? env,
        ) async {
          // Exercise _runAdbBestEffort catching ProcessException & TimeoutException
          // during device wake-up without aborting the benchmark.
          if (args.contains('KEYCODE_WAKEUP')) {
            throw const ProcessException(
                'adb', <String>['shell'], 'wakeup err');
          }
          if (args.contains('dismiss-keyguard')) {
            throw TimeoutException('dismiss-keyguard timed out');
          }
          if (args.length >= 2 && args[0] == 'logcat' && args[1] == '-c') {
            logcatPollCount = 0;
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (args.length >= 2 && args[0] == 'logcat' && args[1] == '-d') {
            logcatPollCount++;
            // First poll has no A2A_FRAMES yet -> exercises poll interval retry.
            if (logcatPollCount == 1) {
              return const ProcessRunResult(
                exitCode: 0,
                stdout: 'I flutter : A2A_LOAD {"app":"Lottie"}\n',
                stderr: '',
              );
            }
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'I flutter : A2A_LOAD {"app":"Lottie"}\n'
                  'I ActivityTaskManager: Fully drawn com.example.bench_lottie_vanim_size/.MainActivity: +400ms\n'
                  'I flutter : A2A_FRAMES {"fps":60.0}\n',
              stderr: '',
            );
          }
          if (args.length >= 3 &&
              args[0] == 'shell' &&
              args[1] == 'am' &&
              args[2] == 'start') {
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'Status: ok\nTotalTime: 410\n',
              stderr: '',
            );
          }
          if (args.length >= 3 &&
              args[0] == 'shell' &&
              args[1] == 'dumpsys' &&
              args[2] == 'meminfo') {
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'TOTAL PSS: 50000\n',
              stderr: '',
            );
          }
          if (args.length >= 3 &&
              args[0] == 'shell' &&
              args[1] == 'dumpsys' &&
              args[2] == 'gfxinfo') {
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'Total frames rendered: 300\n',
              stderr: '',
            );
          }
          if (args.length >= 3 && args[0] == 'pull') {
            File(args[2]).writeAsBytesSync(Uint8List(64));
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (exe == cachedTp.path && args.length >= 6 && args[0] == 'export') {
            _writeMockPerfettoSqliteDb(args[4]);
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
        },
      );

      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: runner,
        adbExecutable: 'adb',
        outSink: out,
        errSink: err,
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          targetPlatform: 'android-arm',
          skipBuild: true,
          totalRuns: 2,
          pfRuns: 2,
          perfettoDurationMs: 4200,
          betweenRunsDelay: Duration(milliseconds: 1),
          logcatPollInterval: Duration(milliseconds: 1),
          logcatMaxPolls: 5,
        ),
      );

      expect(code, equals(0), reason: err.toString());
      expect(err.toString(), isEmpty);
      expect(out.toString(), contains('Android target platform: android-arm'));
      expect(out.toString(), contains('Perfetto trace saved:'));
      expect(startedPfProcesses.length, equals(2));
      expect(
        startedPfProcesses.first.stdinString,
        contains('atrace_apps: "com.example.bench_lottie_vanim_size"'),
      );
      expect(
        startedPfProcesses.first.stdinString,
        contains('duration_ms: 4200'),
      );

      final String resultsPath = p.join(tmp.path, 'results');
      final String tracesPath = p.join(resultsPath, 'traces');

      // Per-run artifacts for both runs
      for (final int r in const <int>[1, 2]) {
        expect(
          File(p.join(resultsPath, 'lottie_vanim_size_run${r}_meminfo.txt'))
              .readAsStringSync(),
          contains('TOTAL PSS: 50000'),
        );
        expect(
          File(p.join(resultsPath, 'lottie_vanim_size_run${r}_gfxinfo.txt'))
              .readAsStringSync(),
          contains('Total frames rendered: 300'),
        );
        expect(
          File(p.join(resultsPath, 'lottie_vanim_size_run${r}_perfetto.txt'))
              .readAsStringSync(),
          contains('=== APP TRACE SLICES'),
        );
        expect(
          File(p.join(tracesPath, 'lottie_vanim_size_run$r.pftrace'))
              .existsSync(),
          isTrue,
        );
      }

      // Final unsuffixed copies created on runIdx == totalRuns
      expect(
        File(p.join(resultsPath, 'lottie_vanim_size_meminfo.txt')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(resultsPath, 'lottie_vanim_size_gfxinfo.txt')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(resultsPath, 'lottie_vanim_size_perfetto.txt'))
            .readAsStringSync(),
        contains('"1.ui"'),
      );
      expect(
        File(p.join(tracesPath, 'lottie_vanim_size.pftrace')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(resultsPath, 'lottie_vanim_size_runs.txt'))
            .readAsStringSync(),
        contains('A2A_FRAMES {"fps":60.0}'),
      );
    });

    test('runs thermal soak and records CPU frequencies and filtered gfxinfo',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_android_soak_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final File savedApk =
          File(p.join(tmp.path, 'results', 'lottie_vanim_size.apk'))
            ..createSync(recursive: true);
      savedApk.writeAsBytesSync(_kEmptyApkBytes);

      final _MockProcessRunner runner = _MockProcessRunner(
        onRun: (
          String exe,
          List<String> args,
          String? cwd,
          Map<String, String>? env,
        ) async {
          // Exercise _resolveTargetPlatform ProcessException fallback to arm64.
          if (args.length >= 3 &&
              args[0] == 'shell' &&
              args[1] == 'getprop' &&
              args[2] == 'ro.product.cpu.abi') {
            throw const ProcessException('adb', <String>['shell'], 'no device');
          }
          if (args.length >= 2 && args[0] == 'logcat' && args[1] == '-d') {
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'I flutter : A2A_LOAD {}\nI flutter : A2A_FRAMES {}\n',
              stderr: '',
            );
          }
          if (args.length >= 3 && args[0] == 'shell' && args[1] == 'cat') {
            if (args[2].contains('cpu0')) {
              return const ProcessRunResult(
                exitCode: 0,
                stdout: '1804800\n',
                stderr: '',
              );
            }
            return const ProcessRunResult(
              exitCode: 0,
              stdout: '2400000\n',
              stderr: '',
            );
          }
          if (args.length >= 3 &&
              args[0] == 'shell' &&
              args[1] == 'dumpsys' &&
              args[2] == 'gfxinfo') {
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'Noise header\n'
                  'Total frames rendered: 600\n'
                  'Janky frames: 3 (0.50%)\n'
                  '95th percentile: 12ms\n'
                  'Unrelated footer\n',
              stderr: '',
            );
          }
          return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
        },
      );

      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: runner,
        adbExecutable: 'adb',
        outSink: out,
        errSink: err,
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          skipBuild: true,
          totalRuns: 1,
          pfRuns: 0,
          thermalSoakSeconds: 1,
          betweenRunsDelay: Duration.zero,
          logcatPollInterval: Duration.zero,
          thermalSampleInterval: Duration(milliseconds: 600),
        ),
      );

      expect(code, equals(0), reason: err.toString());
      expect(
          out.toString(), contains('Android target platform: android-arm64'));
      expect(out.toString(), contains('Thermal soak log saved:'));

      final File soakFile = File(
        p.join(tmp.path, 'results', 'lottie_vanim_size_thermal_soak.txt'),
      );
      expect(soakFile.existsSync(), isTrue);
      final String soakText = soakFile.readAsStringSync();
      expect(soakText, contains('1804800'));
      expect(soakText, contains('2400000'));
      expect(soakText, contains('Total frames rendered: 600'));
      expect(soakText, contains('Janky frames: 3 (0.50%)'));
      expect(soakText, contains('95th percentile: 12ms'));
      expect(soakText, isNot(contains('Noise header')));
      expect(soakText, isNot(contains('Unrelated footer')));
    });

    test(
        'fails cleanly on flutter build failure, missing pre-built APK, and adb install failure',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_android_errs_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      // 1. flutter build apk failure propagates non-zero exit code.
      final StringBuffer errBuild = StringBuffer();
      final int buildCode = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: _MockProcessRunner(
          onRun: (exe, args, cwd, env) async => const ProcessRunResult(
              exitCode: 2, stdout: '', stderr: 'gradle err'),
        ),
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: errBuild,
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          buildOnly: true,
        ),
      );
      expect(buildCode, equals(2));
      expect(errBuild.toString(), contains('flutter build apk failed'));

      // 2. skipBuild with neither savedApk nor builtApk fails with exit 1.
      final StringBuffer errMissing = StringBuffer();
      final int missingCode = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: _MockProcessRunner(
          onRun: (exe, args, cwd, env) async => const ProcessRunResult(
              exitCode: 0, stdout: 'arm64-v8a\n', stderr: ''),
        ),
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: errMissing,
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          skipBuild: true,
          pfRuns: 0,
        ),
      );
      expect(missingCode, equals(1));
      expect(errMissing.toString(), contains('Pre-built APK not found'));

      // 3. adb install failure returns install exit code and writes diagnostic.
      final File savedApk =
          File(p.join(tmp.path, 'results', 'lottie_vanim_size.apk'))
            ..createSync(recursive: true);
      savedApk.writeAsBytesSync(_kEmptyApkBytes);

      final StringBuffer errInstall = StringBuffer();
      final int installCode = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: _MockProcessRunner(
          onRun: (exe, args, cwd, env) async {
            if (args.isNotEmpty && args.first == 'install') {
              return const ProcessRunResult(
                exitCode: 17,
                stdout: '',
                stderr: 'INSTALL_FAILED_INSUFFICIENT_STORAGE',
              );
            }
            return const ProcessRunResult(
                exitCode: 0, stdout: 'arm64-v8a\n', stderr: '');
          },
        ),
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: errInstall,
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          skipBuild: true,
          pfRuns: 0,
        ),
      );
      expect(installCode, equals(17));
      expect(
        errInstall.toString(),
        contains('INSTALL_FAILED_INSUFFICIENT_STORAGE'),
      );
    });

    test('fails non-zero on A2A_ERROR or missing A2A_FRAMES in logcat',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_android_metrics_err_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final File savedApk =
          File(p.join(tmp.path, 'results', 'lottie_vanim_size.apk'))
            ..createSync(recursive: true);
      savedApk.writeAsBytesSync(_kEmptyApkBytes);

      // 1. A2A_ERROR reported in logcat
      final StringBuffer errA2a = StringBuffer();
      final int a2aCode = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: _MockProcessRunner(
          onRun: (exe, args, cwd, env) async {
            if (args.length >= 2 && args[0] == 'logcat' && args[1] == '-d') {
              return const ProcessRunResult(
                exitCode: 0,
                stdout: 'I flutter : A2A_ERROR shader compile failed\n'
                    'I flutter : A2A_FRAMES {"fps":0}\n',
                stderr: '',
              );
            }
            return const ProcessRunResult(
                exitCode: 0, stdout: 'arm64-v8a\n', stderr: '');
          },
        ),
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: errA2a,
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          skipBuild: true,
          totalRuns: 1,
          pfRuns: 0,
          betweenRunsDelay: Duration.zero,
          logcatPollInterval: Duration.zero,
        ),
      );
      expect(a2aCode, equals(1));
      expect(errA2a.toString(), contains('reported errors'));
      expect(errA2a.toString(), contains('A2A_ERROR shader compile failed'));

      // 2. Missing A2A_FRAMES after exhausting logcatMaxPolls
      final StringBuffer errMissing = StringBuffer();
      final int missingFramesCode = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: _MockProcessRunner(
          onRun: (exe, args, cwd, env) async {
            if (args.length >= 2 && args[0] == 'logcat' && args[1] == '-d') {
              return const ProcessRunResult(
                exitCode: 0,
                stdout: 'I flutter : A2A_LOAD {"app":"Lottie"}\n',
                stderr: '',
              );
            }
            return const ProcessRunResult(
                exitCode: 0, stdout: 'arm64-v8a\n', stderr: '');
          },
        ),
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: errMissing,
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          skipBuild: true,
          totalRuns: 1,
          pfRuns: 0,
          betweenRunsDelay: Duration.zero,
          logcatPollInterval: Duration(milliseconds: 1),
          logcatMaxPolls: 2,
        ),
      );
      expect(missingFramesCode, equals(1));
      expect(
        errMissing.toString(),
        contains('timed out waiting for A2A_FRAMES'),
      );
    });
  });
}
