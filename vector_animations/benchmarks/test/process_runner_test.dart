// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:vector_animations_benchmarks/vector_animations_benchmarks.dart';

void main() {
  group('SystemProcessRunner', () {
    const SystemProcessRunner runner = SystemProcessRunner();

    test('run() captures stdout, stderr, and exitCode on fast path', () async {
      final ProcessRunResult ok = await runner.run(
        '/bin/sh',
        const <String>[
          '-c',
          'printf "hello out\\n"; printf "hello err\\n" >&2'
        ],
      );
      expect(ok.exitCode, equals(0));
      expect(ok.stdout, equals('hello out\n'));
      expect(ok.stderr, equals('hello err\n'));

      final ProcessRunResult fail = await runner.run(
        '/bin/sh',
        const <String>['-c', 'printf "bad\\n" >&2; exit 42'],
      );
      expect(fail.exitCode, equals(42));
      expect(fail.stdout, isEmpty);
      expect(fail.stderr, equals('bad\n'));
    });

    test('run() forwards workingDirectory and environment on fast path',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_proc_fast_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final ProcessRunResult res = await runner.run(
        '/bin/sh',
        const <String>['-c', 'pwd -P; printf "%s" "\$VANIM_TEST_ENV"'],
        workingDirectory: tmp.path,
        environment: const <String, String>{'VANIM_TEST_ENV': 'value_123'},
      );
      expect(res.exitCode, equals(0));
      final List<String> lines = res.stdout.split('\n');
      expect(lines[0], equals(tmp.resolveSymbolicLinksSync()));
      expect(lines[1], equals('value_123'));
    });

    test('run() streams stdout and stderr to sinks while capturing result',
        () async {
      final StringBuffer outSink = StringBuffer();
      final StringBuffer errSink = StringBuffer();

      final ProcessRunResult res = await runner.run(
        '/bin/sh',
        const <String>[
          '-c',
          'printf "stream out\\n"; printf "stream err\\n" >&2; exit 7',
        ],
        stdoutSink: outSink,
        stderrSink: errSink,
      );

      expect(res.exitCode, equals(7));
      expect(res.stdout, equals('stream out\n'));
      expect(res.stderr, equals('stream err\n'));
      expect(outSink.toString(), equals('stream out\n'));
      expect(errSink.toString(), equals('stream err\n'));
    });

    test('run() tolerates malformed UTF-8 in streaming mode', () async {
      final StringBuffer outSink = StringBuffer();
      final ProcessRunResult res = await runner.run(
        '/bin/sh',
        const <String>['-c', r'printf "\377\376ok"'],
        stdoutSink: outSink,
      );

      expect(res.exitCode, equals(0));
      expect(res.stdout, endsWith('ok'));
      expect(outSink.toString(), equals(res.stdout));
    });

    test('run() completes normally when within timeout', () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_proc_timeout_ok_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final ProcessRunResult res = await runner.run(
        '/bin/sh',
        const <String>['-c', 'pwd -P; printf "%s" "\$VANIM_TIMEOUT_ENV"'],
        workingDirectory: tmp.path,
        environment: const <String, String>{'VANIM_TIMEOUT_ENV': 'fast_ok'},
        timeout: const Duration(seconds: 5),
      );

      expect(res.exitCode, equals(0));
      final List<String> lines = res.stdout.split('\n');
      expect(lines[0], equals(tmp.resolveSymbolicLinksSync()));
      expect(lines[1], equals('fast_ok'));
    });

    test('run() kills process and throws TimeoutException when timeout elapses',
        () async {
      final StringBuffer outSink = StringBuffer();
      final StringBuffer errSink = StringBuffer();

      await expectLater(
        runner.run(
          '/bin/sh',
          const <String>['-c', 'exec sleep 10'],
          timeout: const Duration(milliseconds: 50),
          stdoutSink: outSink,
          stderrSink: errSink,
        ),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('start() spawns interactive process with stdin/stdout/stderr and env',
        () async {
      final Directory tmp =
          Directory.systemTemp.createTempSync('vanim_proc_start_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final Process proc = await runner.start(
        '/bin/sh',
        const <String>[
          '-c',
          'read line; pwd -P; printf "%s:%s\\n" "\$VANIM_START_ENV" "\$line"; printf "err_line\\n" >&2',
        ],
        workingDirectory: tmp.path,
        environment: const <String, String>{'VANIM_START_ENV': 'started'},
      );

      proc.stdin.writeln('ping');
      await proc.stdin.close();

      final String outText = await proc.stdout.transform(utf8.decoder).join();
      final String errText = await proc.stderr.transform(utf8.decoder).join();
      final int code = await proc.exitCode;

      expect(code, equals(0));
      final List<String> lines = outText.trim().split('\n');
      expect(lines[0], equals(tmp.resolveSymbolicLinksSync()));
      expect(lines[1], equals('started:ping'));
      expect(errText, equals('err_line\n'));
    });
  });
}
