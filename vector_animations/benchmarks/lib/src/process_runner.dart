// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Subprocess execution abstraction enabling unit testing without OS calls.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Captured result of running an external command to completion.
final class ProcessRunResult {
  /// Creates a [ProcessRunResult].
  const ProcessRunResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  /// Process exit code (`0` indicates success).
  final int exitCode;

  /// Decoded standard output.
  final String stdout;

  /// Decoded standard error.
  final String stderr;
}

/// Interface for spawning external commands.
abstract interface class ProcessRunner {
  /// Runs [executable] with [arguments] to completion and returns its output.
  ///
  /// When [stdoutSink] or [stderrSink] are provided, output is streamed live
  /// as it arrives while still being captured in the returned [ProcessRunResult].
  /// When [timeout] is provided and exceeded, the child process is terminated
  /// and a [TimeoutException] is thrown.
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    StringSink? stdoutSink,
    StringSink? stderrSink,
  });

  /// Starts [executable] with [arguments] for interactive streaming I/O.
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  });
}

/// Default [ProcessRunner] backed by `dart:io`'s [Process].
final class SystemProcessRunner implements ProcessRunner {
  /// Creates a [SystemProcessRunner].
  const SystemProcessRunner();

  @override
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    StringSink? stdoutSink,
    StringSink? stderrSink,
  }) async {
    if (timeout == null && stdoutSink == null && stderrSink == null) {
      final ProcessResult res = await Process.run(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
      );
      return ProcessRunResult(
        exitCode: res.exitCode,
        stdout: res.stdout is String ? res.stdout as String : '${res.stdout}',
        stderr: res.stderr is String ? res.stderr as String : '${res.stderr}',
      );
    }

    final Process proc = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
    final StringBuffer outBuf = StringBuffer();
    final StringBuffer errBuf = StringBuffer();
    final Future<void> stdoutDone = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach((String chunk) {
      outBuf.write(chunk);
      stdoutSink?.write(chunk);
    });
    final Future<void> stderrDone = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach((String chunk) {
      errBuf.write(chunk);
      stderrSink?.write(chunk);
    });
    try {
      final Future<int> exitFuture = proc.exitCode;
      final int code = timeout == null
          ? await exitFuture
          : await exitFuture.timeout(timeout);
      await (stdoutDone, stderrDone).wait;
      return ProcessRunResult(
        exitCode: code,
        stdout: outBuf.toString(),
        stderr: errBuf.toString(),
      );
    } on TimeoutException {
      proc.kill(ProcessSignal.sigkill);
      unawaited(stdoutDone.catchError((_) {}));
      unawaited(stderrDone.catchError((_) {}));
      rethrow;
    }
  }

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) =>
      Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
      );
}
