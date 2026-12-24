// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:vector_animations_benchmarks/vector_animations_benchmarks.dart';

void _writeMinimalPerfettoDb(String dbPath) {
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
      INSERT INTO __intrinsic_track (id, name, type, dimension_arg_set_id)
        VALUES (1, 'a2a_cold_start', 'atrace_async_slice', 100);
      INSERT INTO __intrinsic_args (id, arg_set_id, key, int_value)
        VALUES (1, 100, 'upid', 42);
      INSERT INTO __intrinsic_slice (id, ts, dur, track_id, name)
        VALUES (1, 100000000, 15000000, 1, 'a2a_cold_start');
    ''');
  } finally {
    db.dispose();
  }
}

final class _RecordingProcessRunner implements ProcessRunner {
  _RecordingProcessRunner({
    required this.onRun,
  });

  final Future<ProcessRunResult> Function(
    String executable,
    List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
  ) onRun;

  final List<({String executable, List<String> arguments})> calls =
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
    calls.add((executable: executable, arguments: arguments));
    return onRun(executable, arguments, workingDirectory, environment);
  }

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    throw UnimplementedError();
  }
}

void main() {
  group('CLI commands & parsing', () {
    test('--help writes usage to stdout and exits 0', () async {
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await runBenchCli(
        <String>['--help'],
        outSink: out,
        errSink: err,
      );
      expect(code, equals(0));
      expect(out.toString(), contains('linux'));
      expect(out.toString(), contains('macos'));
      expect(out.toString(), contains('android'));
      expect(out.toString(), contains('list'));
      expect(out.toString(), contains('analyze-trace'));
      expect(err.toString(), isEmpty);
    });

    test('list subcommand respects --mode and substring filter', () async {
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await runBenchCli(
        <String>['list', '--mode=vgpu', 'lottie'],
        outSink: out,
        errSink: err,
      );
      expect(code, equals(0));
      expect(err.toString(), isEmpty);
      final List<String> lines = out
          .toString()
          .trim()
          .split('\n')
          .where((String l) => l.isNotEmpty)
          .toList();
      expect(lines.length, equals(2));
      expect(lines[0], contains('lottie_vgpu'));
      expect(lines[1], contains('dotlottie_vgpu'));
    });

    test(
        'invalid mode or invalid --runs writes diagnostic to stderr and exits 64',
        () async {
      for (final List<String> badArgs in <List<String>>[
        <String>['list', '--mode=invalid'],
        <String>['linux', '--runs=0'],
        <String>['macos', '--runs=0'],
        <String>['android', '--pf-runs=-1'],
        <String>['android', '--thermal-soak=abc'],
        <String>['unknown-subcommand'],
      ]) {
        final StringBuffer out = StringBuffer();
        final StringBuffer err = StringBuffer();
        final int code = await runBenchCli(
          badArgs,
          outSink: out,
          errSink: err,
        );
        expect(code, equals(64), reason: 'Expected exit 64 for $badArgs');
        expect(err.toString().trim(), isNotEmpty);
      }
    });

    test(
        'macos runner executes build, bundle analysis, and cold launch via fake ProcessRunner',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_macos_cli_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      final _RecordingProcessRunner runner = _RecordingProcessRunner(
        onRun: (
          String exe,
          List<String> args,
          String? cwd,
          Map<String, String>? env,
        ) async {
          if (exe == 'flutter' &&
              args.length >= 2 &&
              args[0] == 'build' &&
              args[1] == 'macos') {
            final Directory bundle = Directory(
              p.join(
                appDir,
                'build',
                'macos',
                'Build',
                'Products',
                'Release',
                'bench_lottie_vanim_size.app',
              ),
            );
            final File asset = File(
              p.join(
                bundle.path,
                'Contents',
                'Frameworks',
                'App.framework',
                'Resources',
                'flutter_assets',
                'assets',
                'animations',
                'complex_lottie.json',
              ),
            )..parent.createSync(recursive: true);
            asset.writeAsBytesSync(Uint8List(3614));
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (exe == 'zip' && args.length >= 4) {
            File(args[3]).writeAsBytesSync(Uint8List(999));
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (exe == 'ioreg') {
            return const ProcessRunResult(
              exitCode: 0,
              stdout:
                  '"Device Utilization %"=12,"Renderer Utilization %"=9,"In use system memory"=1048576',
              stderr: '',
            );
          }
          if (exe.endsWith('bench_lottie_vanim_size')) {
            expect(env?['A2A_AUTO_EXIT'], equals('1'));
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'noise line\n'
                  'A2A_LOAD {"app":"Lottie"}\n'
                  'A2A_FRAMES {"fps":144.0}\n',
              stderr: '',
            );
          }
          return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
        },
      );

      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final MacosBenchmarkRunner benchRunner = MacosBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: runner,
        outSink: out,
        errSink: err,
      );

      final int code = await benchRunner.run(
        const MacosBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          totalRuns: 1,
          pfRuns: 1,
          idleSampleDuration: Duration.zero,
          betweenRunsDelay: Duration.zero,
          gpuSampleInterval: Duration(milliseconds: 5),
        ),
      );
      expect(code, equals(0), reason: err.toString());
      expect(err.toString(), isEmpty);

      final File runsFile = File(
        p.join(tmp.path, 'results_macos', 'lottie_vanim_size_runs.txt'),
      );
      expect(runsFile.existsSync(), isTrue);
      final String runsText = runsFile.readAsStringSync();
      expect(runsText, contains('A2A_LOAD {"app":"Lottie"}'));
      expect(runsText, contains('A2A_FRAMES {"fps":144.0}'));
      expect(runsText, isNot(contains('noise line')));

      final File bundleFile = File(
        p.join(tmp.path, 'results_macos', 'lottie_vanim_size_bundle.txt'),
      );
      expect(bundleFile.existsSync(), isTrue);
      expect(
        bundleFile.readAsStringSync(),
        contains('assets/animations/complex_lottie.json'),
      );
    });

    test(
        'macos runner fails non-zero on A2A_ERROR, crash, or missing telemetry and skips ioreg when pfRuns=0',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_macos_err_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      Future<int> runScenario({
        required int appExitCode,
        required String appStdout,
        required StringBuffer errOut,
        required List<String> executablesSeen,
      }) async {
        final _RecordingProcessRunner runner = _RecordingProcessRunner(
          onRun: (String exe, List<String> args, String? cwd,
              Map<String, String>? env) async {
            executablesSeen.add(exe);
            if (exe == 'flutter') {
              final File f = File(
                p.join(
                  appDir,
                  'build',
                  'macos',
                  'Build',
                  'Products',
                  'Release',
                  'bench_lottie_vanim_size.app',
                  'Contents',
                  'MacOS',
                  'bench_lottie_vanim_size',
                ),
              )..parent.createSync(recursive: true);
              f.writeAsBytesSync(Uint8List(16));
              return const ProcessRunResult(
                  exitCode: 0, stdout: '', stderr: '');
            }
            if (exe == 'zip' && args.length >= 4) {
              File(args[3]).writeAsBytesSync(Uint8List(32));
              return const ProcessRunResult(
                  exitCode: 0, stdout: '', stderr: '');
            }
            if (exe.endsWith('bench_lottie_vanim_size')) {
              return ProcessRunResult(
                exitCode: appExitCode,
                stdout: appStdout,
                stderr: appExitCode != 0 ? 'segfault' : '',
              );
            }
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          },
        );
        return MacosBenchmarkRunner(
          benchmarksDir: tmp.path,
          processRunner: runner,
          outSink: StringBuffer(),
          errSink: errOut,
        ).run(
          const MacosBenchmarkOptions(
            modeFilter: 'vanim_size',
            nameFilter: 'lottie_vanim_size',
            totalRuns: 1,
            pfRuns: 0,
            betweenRunsDelay: Duration.zero,
          ),
        );
      }

      // 1. A2A_ERROR fails with exit 1 and skips ioreg when pfRuns == 0.
      final StringBuffer err1 = StringBuffer();
      final List<String> exes1 = <String>[];
      expect(
        await runScenario(
          appExitCode: 0,
          appStdout: 'A2A_ERROR vanim load failed: complex_lottie\n'
              'A2A_LOAD {}\nA2A_FRAMES {}\n',
          errOut: err1,
          executablesSeen: exes1,
        ),
        equals(1),
      );
      expect(err1.toString(), contains('A2A_ERROR'));
      expect(exes1, isNot(contains('ioreg')));

      // 2. Non-zero exit code propagates crash failure.
      final StringBuffer err2 = StringBuffer();
      expect(
        await runScenario(
          appExitCode: 139,
          appStdout: '',
          errOut: err2,
          executablesSeen: <String>[],
        ),
        equals(139),
      );
      expect(err2.toString(), contains('exited with code 139'));

      // 3. Missing A2A_FRAMES telemetry fails with exit 1.
      final StringBuffer err3 = StringBuffer();
      expect(
        await runScenario(
          appExitCode: 0,
          appStdout: 'A2A_LOAD {}\n',
          errOut: err3,
          executablesSeen: <String>[],
        ),
        equals(1),
      );
      expect(err3.toString(), contains('hasFrames=false'));
    });
  });

  group('Helper parsers & Perfetto config', () {
    test('parseIoregGpuSample extracts utilization & memory fields', () {
      const String raw =
          '"PerformanceStatistics" = {"Device Utilization %"=42,"Tiler Utilization %"=7,"Renderer Utilization %"=39,"In use system memory"=204800}';
      expect(
        parseIoregGpuSample(raw),
        equals(
          '"Device Utilization %"=42 "Tiler Utilization %"=7 "Renderer Utilization %"=39 "In use system memory"=204800',
        ),
      );
    });

    test('extractAndroidLogcatMetrics filters A2A and Fully drawn lines', () {
      const String raw = '''
12-05 14:04:32.273 I flutter : A2A_LOAD {"app":"Lottie"}
12-05 14:04:32.300 D random : ignore me
12-05 14:04:32.575 I ActivityTaskManager: Fully drawn com.example.bench_lottie_vanim_size/.MainActivity: +634ms
12-05 14:04:37.282 I flutter : A2A_FRAMES {"fps":56.7}
''';
      final List<String> lines = extractAndroidLogcatMetrics(
        raw,
        'com.example.bench_lottie_vanim_size',
      );
      expect(lines.length, equals(3));
      expect(lines[0], contains('A2A_LOAD '));
      expect(lines[1], contains('Fully drawn '));
      expect(lines[2], contains('A2A_FRAMES '));
    });

    test('buildPerfettoConfig embeds package name and duration', () {
      final String cfg = buildPerfettoConfig(
        packageName: 'com.example.bench_rive_vanim_size',
        durationMs: 11500,
      );
      expect(cfg, contains('duration_ms: 11500'));
      expect(cfg, contains('atrace_apps: "com.example.bench_rive_vanim_size"'));
      expect(cfg, contains('android.surfaceflinger.frametimeline'));
    });

    test(
        'flutterTargetPlatformForAbi maps Android ABIs to Flutter target platforms',
        () {
      expect(
          flutterTargetPlatformForAbi('arm64-v8a\n'), equals('android-arm64'));
      expect(flutterTargetPlatformForAbi('x86_64\r\n'), equals('android-x64'));
      expect(flutterTargetPlatformForAbi('armeabi-v7a'), equals('android-arm'));
      expect(flutterTargetPlatformForAbi(''), equals('android-arm64'));
    });

    test(
        'android runner auto-detects x86_64 emulator ABI and builds android-x64 APK',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_android_abi_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      List<String>? flutterBuildArgs;
      final _RecordingProcessRunner runner = _RecordingProcessRunner(
        onRun: (
          String exe,
          List<String> args,
          String? cwd,
          Map<String, String>? env,
        ) async {
          if (args.length >= 3 &&
              args[0] == 'shell' &&
              args[1] == 'getprop' &&
              args[2] == 'ro.product.cpu.abi') {
            return const ProcessRunResult(
                exitCode: 0, stdout: 'x86_64\n', stderr: '');
          }
          if (exe == 'flutter' &&
              args.length >= 2 &&
              args[0] == 'build' &&
              args[1] == 'apk') {
            flutterBuildArgs = List<String>.of(args);
            final File apk = File(
              p.join(
                appDir,
                'build',
                'app',
                'outputs',
                'flutter-apk',
                'app-release.apk',
              ),
            )..parent.createSync(recursive: true);
            // Minimal valid empty ZIP archive (End of Central Directory record).
            apk.writeAsBytesSync(
              Uint8List.fromList(const <int>[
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
              ]),
            );
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (args.length >= 2 && args[0] == 'logcat' && args[1] == '-d') {
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'I flutter : A2A_LOAD {"app":"Lottie"}\n'
                  'I flutter : A2A_FRAMES {"fps":60.0}\n',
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
          totalRuns: 1,
          pfRuns: 0,
          betweenRunsDelay: Duration.zero,
          logcatPollInterval: Duration.zero,
        ),
      );
      expect(code, equals(0), reason: err.toString());
      expect(
        flutterBuildArgs,
        equals(<String>[
          'build',
          'apk',
          '--release',
          '--target-platform',
          'android-x64'
        ]),
      );
      expect(out.toString(), contains('Android target platform: android-x64'));
    });

    test('android runner supports --build-only and --skip-build cleanly',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_android_split_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      // 1. --build-only builds APK without ever invoking adb.
      final _RecordingProcessRunner buildRunner = _RecordingProcessRunner(
        onRun: (String exe, List<String> args, String? cwd,
            Map<String, String>? env) async {
          if (exe == 'flutter' && args.length >= 2 && args[0] == 'build') {
            final File apk = File(
              p.join(appDir, 'build', 'app', 'outputs', 'flutter-apk',
                  'app-release.apk'),
            )..parent.createSync(recursive: true);
            apk.writeAsBytesSync(
              Uint8List.fromList(const <int>[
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
              ]),
            );
          }
          return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
        },
      );
      final int buildCode = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: buildRunner,
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: StringBuffer(),
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          targetPlatform: 'android-x64',
          buildOnly: true,
        ),
      );
      expect(buildCode, equals(0));
      expect(buildRunner.calls.any((c) => c.executable == 'adb'), isFalse);
      expect(
          File(p.join(tmp.path, 'results', 'lottie_vanim_size.apk'))
              .existsSync(),
          isTrue);

      // 2. --skip-build installs & runs pre-built APK without calling flutter build.
      final _RecordingProcessRunner runOnlyRunner = _RecordingProcessRunner(
        onRun: (String exe, List<String> args, String? cwd,
            Map<String, String>? env) async {
          if (args.length >= 2 && args[0] == 'logcat' && args[1] == '-d') {
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'I flutter : A2A_LOAD {"app":"Lottie"}\n'
                  'I flutter : A2A_FRAMES {"fps":60.0}\n',
              stderr: '',
            );
          }
          return const ProcessRunResult(
              exitCode: 0, stdout: 'x86_64\n', stderr: '');
        },
      );
      final int runCode = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: runOnlyRunner,
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: StringBuffer(),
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
      expect(runCode, equals(0));
      expect(
          runOnlyRunner.calls.any((c) => c.executable == 'flutter'), isFalse);

      // 3. Combining --build-only and --skip-build returns exit 64.
      final StringBuffer errBoth = StringBuffer();
      final int bothCode = await runBenchCli(
        <String>['android', '--build-only', '--skip-build'],
        benchmarksDir: tmp.path,
        processRunner: runOnlyRunner,
        outSink: StringBuffer(),
        errSink: errBoth,
      );
      expect(bothCode, equals(64));
      expect(errBoth.toString(), contains('--build-only'));

      // 4. Hung adb command throwing TimeoutException fails fast with exit 1.
      final _RecordingProcessRunner timeoutRunner = _RecordingProcessRunner(
        onRun: (String exe, List<String> args, String? cwd,
            Map<String, String>? env) async {
          if (args.isNotEmpty && args.first == 'install') {
            throw TimeoutException('adb install timed out');
          }
          return const ProcessRunResult(
              exitCode: 0, stdout: 'x86_64\n', stderr: '');
        },
      );
      final StringBuffer errTimeout = StringBuffer();
      final int timeoutCode = await AndroidBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: timeoutRunner,
        adbExecutable: 'adb',
        outSink: StringBuffer(),
        errSink: errTimeout,
      ).run(
        const AndroidBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          skipBuild: true,
          totalRuns: 1,
          pfRuns: 0,
          betweenRunsDelay: Duration.zero,
        ),
      );
      expect(timeoutCode, equals(1));
      expect(errTimeout.toString(), contains('timed out waiting for adb'));
    });
  });

  group('resolveBenchmarksDir & CLI subcommands', () {
    test(
        'resolveBenchmarksDir detects direct, repo-root, package-root, and fallback layouts',
        () {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_resolve_dir_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      // 1. Direct benchmarks directory containing lottie_vanim_size
      final Directory direct = Directory(p.join(tmp.path, 'direct'));
      Directory(p.join(direct.path, 'lottie_vanim_size'))
          .createSync(recursive: true);
      expect(
        resolveBenchmarksDir(workingDir: direct.path),
        equals(p.normalize(direct.path)),
      );

      // 2. Repo root containing vector_animations/benchmarks/lottie_vanim_size
      final Directory repoRoot = Directory(p.join(tmp.path, 'repo_root'));
      Directory(
        p.join(repoRoot.path, 'vector_animations', 'benchmarks',
            'lottie_vanim_size'),
      ).createSync(recursive: true);
      expect(
        resolveBenchmarksDir(workingDir: repoRoot.path),
        equals(p.join(repoRoot.path, 'vector_animations', 'benchmarks')),
      );

      // 3. Package root containing benchmarks/lottie_vanim_size
      final Directory pkgRoot = Directory(p.join(tmp.path, 'pkg_root'));
      Directory(p.join(pkgRoot.path, 'benchmarks', 'lottie_vanim_size'))
          .createSync(recursive: true);
      expect(
        resolveBenchmarksDir(workingDir: pkgRoot.path),
        equals(p.join(pkgRoot.path, 'benchmarks')),
      );

      // 4. Fallback returns normalized workingDir when no layout matches
      final Directory empty = Directory(p.join(tmp.path, 'empty'))
        ..createSync(recursive: true);
      expect(
        resolveBenchmarksDir(workingDir: empty.path),
        equals(p.normalize(empty.path)),
      );
    });

    test(
        'empty args and -h print usage; subcommand --help returns 0; default sinks work',
        () async {
      for (final List<String> helpArgs in <List<String>>[
        const <String>[],
        const <String>['-h'],
      ]) {
        final StringBuffer out = StringBuffer();
        final StringBuffer err = StringBuffer();
        final int code = await runBenchCli(
          helpArgs,
          outSink: out,
          errSink: err,
        );
        expect(code, equals(0));
        expect(out.toString(), contains('Available commands:'));
        expect(err.toString(), isEmpty);
      }

      // Default outSink/errSink omitted: filtering to zero matches produces no output.
      final int quietCode = await runBenchCli(
        const <String>['list', 'nonexistent_target_xyz'],
      );
      expect(quietCode, equals(0));

      // Subcommand --help returns null from CommandRunner.run -> coalesced to 0.
      final List<String> printed = <String>[];
      final int subHelpCode = await runZoned(
        () => runBenchCli(
          const <String>['list', '--help'],
          outSink: StringBuffer(),
          errSink: StringBuffer(),
        ),
        zoneSpecification: ZoneSpecification(
          print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
            printed.add(line);
          },
        ),
      );
      expect(subHelpCode, equals(0));
      expect(printed.join('\n'), contains('bench list [options] [filter]'));
    });

    test(
        'command-specific UsageException includes custom invocation for all subcommands',
        () async {
      final Map<List<String>, String> cases = <List<String>, String>{
        const <String>['linux', '--bogus-flag']:
            'bench linux [options] [filter]',
        const <String>['macos', '--bogus-flag']:
            'bench macos [options] [filter]',
        const <String>['android', '--bogus-flag']:
            'bench android [options] [filter]',
        const <String>['list', '--bogus-flag']: 'bench list [options] [filter]',
        const <String>['analyze-trace', '--package=com.example.app']:
            'bench analyze-trace --package=<pkg> <trace.pftrace>',
      };

      for (final MapEntry<List<String>, String> entry in cases.entries) {
        final StringBuffer err = StringBuffer();
        final int code = await runBenchCli(
          entry.key,
          outSink: StringBuffer(),
          errSink: err,
        );
        expect(code, equals(64), reason: 'Expected exit 64 for ${entry.key}');
        expect(err.toString(), contains(entry.value));
      }
    });

    test('runBenchCli dispatches macos subcommand end-to-end', () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_cli_macos_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      // 1. Build failure via CLI returns flutter's exit code.
      final StringBuffer errFail = StringBuffer();
      final int failCode = await runBenchCli(
        const <String>[
          'macos',
          '--mode=vanim_size',
          '--runs=1',
          '--pf-runs=0',
          'lottie_vanim_size',
        ],
        benchmarksDir: tmp.path,
        processRunner: _RecordingProcessRunner(
          onRun: (exe, args, cwd, env) async =>
              const ProcessRunResult(exitCode: 3, stdout: '', stderr: 'fail'),
        ),
        outSink: StringBuffer(),
        errSink: errFail,
      );
      expect(failCode, equals(3));
      expect(
          errFail.toString(), contains('flutter build macos --release failed'));

      // 2. Full success path via CLI.
      final _RecordingProcessRunner okRunner = _RecordingProcessRunner(
        onRun: (exe, args, cwd, env) async {
          if (exe == 'flutter') {
            final File bin = File(
              p.join(
                appDir,
                'build',
                'macos',
                'Build',
                'Products',
                'Release',
                'bench_lottie_vanim_size.app',
                'Contents',
                'MacOS',
                'bench_lottie_vanim_size',
              ),
            )..parent.createSync(recursive: true);
            bin.writeAsBytesSync(Uint8List(32));
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (exe == 'zip' && args.length >= 4) {
            File(args[3]).writeAsBytesSync(Uint8List(64));
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (exe.endsWith('bench_lottie_vanim_size')) {
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'A2A_LOAD {}\nA2A_FRAMES {"fps":120.0}\n',
              stderr: '',
            );
          }
          return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
        },
      );
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int okCode = await runBenchCli(
        const <String>[
          'macos',
          '--mode=vanim_size',
          '--runs=1',
          '--pf-runs=0',
          'lottie_vanim_size',
        ],
        benchmarksDir: tmp.path,
        processRunner: okRunner,
        outSink: out,
        errSink: err,
      );
      expect(okCode, equals(0), reason: err.toString());
      expect(
        out.toString(),
        contains('All requested macOS M1 benchmarks completed!'),
      );
    });

    test(
        'linux runner executes build, bundle analysis, and cold launch via fake ProcessRunner',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_linux_cli_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      final _RecordingProcessRunner runner = _RecordingProcessRunner(
        onRun: (
          String exe,
          List<String> args,
          String? cwd,
          Map<String, String>? env,
        ) async {
          if (exe == 'flutter' &&
              args.length >= 2 &&
              args[0] == 'build' &&
              args[1] == 'linux') {
            final Directory bundle = Directory(
              p.join(appDir, 'build', 'linux', 'x64', 'release', 'bundle'),
            );
            File(p.join(bundle.path, 'bench_lottie_vanim_size'))
              ..parent.createSync(recursive: true)
              ..writeAsBytesSync(Uint8List(512));
            File(p.join(bundle.path, 'lib', 'libapp.so'))
              ..parent.createSync(recursive: true)
              ..writeAsBytesSync(Uint8List(1024));
            File(
              p.join(
                bundle.path,
                'data',
                'flutter_assets',
                'assets',
                'animations',
                'complex_lottie.vanim',
              ),
            )
              ..parent.createSync(recursive: true)
              ..writeAsBytesSync(Uint8List(3614));
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (exe == 'zip' && args.length >= 4) {
            File(args[3]).writeAsBytesSync(Uint8List(777));
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          if (exe.endsWith('bench_lottie_vanim_size')) {
            expect(env?['A2A_AUTO_EXIT'], equals('1'));
            return const ProcessRunResult(
              exitCode: 0,
              stdout: 'gtk noise line\n'
                  'A2A_LOAD {"app":"Lottie"}\n'
                  'A2A_LINUX_METRICS {"wallMs":5000.0,"cpuPct1Core":42.5}\n'
                  'A2A_FRAMES {"fps":60.0}\n',
              stderr: '',
            );
          }
          return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
        },
      );

      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await runBenchCli(
        const <String>[
          'linux',
          '--mode=vanim_size',
          '--runs=1',
          'lottie_vanim_size',
        ],
        benchmarksDir: tmp.path,
        processRunner: runner,
        outSink: out,
        errSink: err,
      );
      expect(code, equals(0), reason: err.toString());
      expect(err.toString(), isEmpty);
      expect(
        out.toString(),
        contains('All requested Linux benchmarks completed!'),
      );

      final File runsFile = File(
        p.join(tmp.path, 'results_linux', 'lottie_vanim_size_runs.txt'),
      );
      expect(runsFile.existsSync(), isTrue);
      final String runsText = runsFile.readAsStringSync();
      expect(runsText, contains('A2A_LOAD {"app":"Lottie"}'));
      expect(runsText, contains('A2A_LINUX_METRICS {"wallMs":5000.0'));
      expect(runsText, contains('A2A_FRAMES {"fps":60.0}'));
      expect(runsText, isNot(contains('gtk noise line')));

      final File bundleFile = File(
        p.join(tmp.path, 'results_linux', 'lottie_vanim_size_bundle.txt'),
      );
      expect(bundleFile.existsSync(), isTrue);
      expect(
        bundleFile.readAsStringSync(),
        contains('assets/animations/complex_lottie.vanim'),
      );
    });

    test(
        'linux runner supports --build-only, arm64 fallback, and reports errors cleanly',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_linux_err_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      // 1. No matching targets returns exit 64.
      final StringBuffer errNoMatch = StringBuffer();
      final int noMatchCode = await LinuxBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: _RecordingProcessRunner(
          onRun: (exe, args, cwd, env) async =>
              const ProcessRunResult(exitCode: 0, stdout: '', stderr: ''),
        ),
        outSink: StringBuffer(),
        errSink: errNoMatch,
      ).run(
        const LinuxBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'nonexistent_target_xyz',
          betweenRunsDelay: Duration.zero,
        ),
      );
      expect(noMatchCode, equals(64));
      expect(errNoMatch.toString(), contains('No benchmark targets matched'));

      // 2. Build failure propagates flutter's exit code.
      final StringBuffer errBuildFail = StringBuffer();
      final int buildFailCode = await runBenchCli(
        const <String>[
          'linux',
          '--mode=vanim_size',
          '--runs=1',
          'lottie_vanim_size',
        ],
        benchmarksDir: tmp.path,
        processRunner: _RecordingProcessRunner(
          onRun: (exe, args, cwd, env) async =>
              const ProcessRunResult(exitCode: 4, stdout: '', stderr: 'cmake'),
        ),
        outSink: StringBuffer(),
        errSink: errBuildFail,
      );
      expect(buildFailCode, equals(4));
      expect(
        errBuildFail.toString(),
        contains('flutter build linux --release failed'),
      );

      // 3. Missing bundle directory after successful build returns exit 1.
      final StringBuffer errMissingBundle = StringBuffer();
      final int missingBundleCode = await LinuxBenchmarkRunner(
        benchmarksDir: tmp.path,
        processRunner: _RecordingProcessRunner(
          onRun: (exe, args, cwd, env) async =>
              const ProcessRunResult(exitCode: 0, stdout: '', stderr: ''),
        ),
        outSink: StringBuffer(),
        errSink: errMissingBundle,
      ).run(
        const LinuxBenchmarkOptions(
          modeFilter: 'vanim_size',
          nameFilter: 'lottie_vanim_size',
          buildOnly: true,
          betweenRunsDelay: Duration.zero,
        ),
      );
      expect(missingBundleCode, equals(1));
      expect(
        errMissingBundle.toString(),
        contains('Built Linux release bundle not found'),
      );

      // 4. --build-only with arm64 bundle directory succeeds without launching binary.
      final List<String> buildOnlyExes = <String>[];
      final int buildOnlyCode = await runBenchCli(
        const <String>[
          'linux',
          '--build-only',
          '--mode=vanim_size',
          'lottie_vanim_size',
        ],
        benchmarksDir: tmp.path,
        processRunner: _RecordingProcessRunner(
          onRun: (exe, args, cwd, env) async {
            buildOnlyExes.add(exe);
            if (exe == 'flutter') {
              Directory(
                p.join(appDir, 'build', 'linux', 'arm64', 'release', 'bundle'),
              ).createSync(recursive: true);
            }
            if (exe == 'zip' && args.length >= 4) {
              File(args[3]).writeAsBytesSync(Uint8List(64));
            }
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          },
        ),
        outSink: StringBuffer(),
        errSink: StringBuffer(),
      );
      expect(buildOnlyCode, equals(0));
      expect(
        buildOnlyExes.any((String e) => e.endsWith('bench_lottie_vanim_size')),
        isFalse,
      );

      // 5. Validation failures: crash exit code with stderr, and A2A_ERROR.
      Future<int> runWithBinaryResult(
        ProcessRunResult result,
        StringBuffer errSink,
      ) async {
        return LinuxBenchmarkRunner(
          benchmarksDir: tmp.path,
          processRunner: _RecordingProcessRunner(
            onRun: (exe, args, cwd, env) async {
              if (exe == 'flutter') {
                File(
                  p.join(
                    appDir,
                    'build',
                    'linux',
                    'arm64',
                    'release',
                    'bundle',
                    'bench_lottie_vanim_size',
                  ),
                )
                  ..parent.createSync(recursive: true)
                  ..writeAsBytesSync(Uint8List(16));
                return const ProcessRunResult(
                  exitCode: 0,
                  stdout: '',
                  stderr: '',
                );
              }
              if (exe == 'zip' && args.length >= 4) {
                File(args[3]).writeAsBytesSync(Uint8List(32));
                return const ProcessRunResult(
                  exitCode: 0,
                  stdout: '',
                  stderr: '',
                );
              }
              if (exe.endsWith('bench_lottie_vanim_size')) {
                return result;
              }
              return const ProcessRunResult(
                exitCode: 0,
                stdout: '',
                stderr: '',
              );
            },
          ),
          outSink: StringBuffer(),
          errSink: errSink,
        ).run(
          const LinuxBenchmarkOptions(
            modeFilter: 'vanim_size',
            nameFilter: 'lottie_vanim_size',
            totalRuns: 1,
            betweenRunsDelay: Duration.zero,
          ),
        );
      }

      final StringBuffer errCrash = StringBuffer();
      expect(
        await runWithBinaryResult(
          const ProcessRunResult(exitCode: 139, stdout: '', stderr: 'segfault'),
          errCrash,
        ),
        equals(139),
      );
      expect(errCrash.toString(), contains('exited with code 139'));
      expect(errCrash.toString(), contains('segfault'));

      final StringBuffer errA2a = StringBuffer();
      expect(
        await runWithBinaryResult(
          const ProcessRunResult(
            exitCode: 0,
            stdout: 'A2A_ERROR load failed\nA2A_LOAD {}\nA2A_FRAMES {}\n',
            stderr: '',
          ),
          errA2a,
        ),
        equals(1),
      );
      expect(errA2a.toString(), contains('A2A_ERROR'));
    });

    test(
        'runBenchCli dispatches android subcommand with explicit --target-platform',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_cli_android_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final String appDir = p.join(tmp.path, 'lottie_vanim_size');
      Directory(appDir).createSync(recursive: true);

      List<String>? seenBuildArgs;
      final _RecordingProcessRunner runner = _RecordingProcessRunner(
        onRun: (exe, args, cwd, env) async {
          if (exe == 'flutter') {
            seenBuildArgs = List<String>.of(args);
            final File apk = File(
              p.join(
                appDir,
                'build',
                'app',
                'outputs',
                'flutter-apk',
                'app-release.apk',
              ),
            )..parent.createSync(recursive: true);
            apk.writeAsBytesSync(
              Uint8List.fromList(const <int>[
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
              ]),
            );
          }
          return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
        },
      );

      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await runBenchCli(
        const <String>[
          'android',
          '--build-only',
          '--target-platform=android-x64',
          '--mode=vanim_size',
          'lottie_vanim_size',
        ],
        benchmarksDir: tmp.path,
        processRunner: runner,
        outSink: out,
        errSink: err,
      );
      expect(code, equals(0), reason: err.toString());
      expect(seenBuildArgs, contains('android-x64'));
      expect(out.toString(), contains('Android target platform: android-x64'));
    });

    test(
        'runBenchCli analyze-trace handles missing file, stdout output, and --output file',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_cli_trace_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      // Pre-populate cached trace_processor_shell so no download occurs.
      final File cachedTp = File(
        p.join(
          tmp.path,
          '.dart_tool',
          'vector_animations_benchmarks',
          'trace_processor_shell',
        ),
      )..createSync(recursive: true);

      final _RecordingProcessRunner runner = _RecordingProcessRunner(
        onRun: (exe, args, cwd, env) async {
          if (exe == cachedTp.path && args.length >= 6 && args[0] == 'export') {
            _writeMinimalPerfettoDb(args[4]);
            return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
          }
          return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
        },
      );

      // 1. Non-existent trace file returns ExitCode.noInput (66).
      final StringBuffer errMissing = StringBuffer();
      final int missingCode = await runBenchCli(
        <String>[
          'analyze-trace',
          '--package=com.example.bench_lottie_vanim_size',
          p.join(tmp.path, 'does_not_exist.pftrace'),
        ],
        benchmarksDir: tmp.path,
        processRunner: runner,
        outSink: StringBuffer(),
        errSink: errMissing,
      );
      expect(missingCode, equals(66));
      expect(errMissing.toString(), contains('Trace file not found'));

      // Create dummy trace file.
      final File traceFile = File(p.join(tmp.path, 'sample.pftrace'))
        ..writeAsBytesSync(Uint8List(16));

      // 2. Output written to stdout when --output is omitted.
      final StringBuffer outStdout = StringBuffer();
      final StringBuffer errStdout = StringBuffer();
      final int stdoutCode = await runBenchCli(
        <String>[
          'analyze-trace',
          '--package=com.example.bench_lottie_vanim_size',
          traceFile.path,
        ],
        benchmarksDir: tmp.path,
        processRunner: runner,
        outSink: outStdout,
        errSink: errStdout,
      );
      expect(stdoutCode, equals(0), reason: errStdout.toString());
      expect(outStdout.toString(), contains('=== APP TRACE SLICES'));
      expect(outStdout.toString(), contains('"a2a_cold_start"'));

      // 3. Output written to file when --output is specified (creating parents).
      final String reportPath =
          p.join(tmp.path, 'nested', 'reports', 'perfetto_report.txt');
      final StringBuffer outFile = StringBuffer();
      final StringBuffer errFile = StringBuffer();
      final int fileCode = await runBenchCli(
        <String>[
          'analyze-trace',
          '--package=com.example.bench_lottie_vanim_size',
          '--output=$reportPath',
          traceFile.path,
        ],
        benchmarksDir: tmp.path,
        processRunner: runner,
        outSink: outFile,
        errSink: errFile,
      );
      expect(fileCode, equals(0), reason: errFile.toString());
      expect(outFile.toString(), isEmpty);
      expect(File(reportPath).existsSync(), isTrue);
      expect(
        File(reportPath).readAsStringSync(),
        contains('=== APP TRACE SLICES'),
      );
    });
  });
}
