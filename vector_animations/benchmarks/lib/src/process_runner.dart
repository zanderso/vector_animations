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
  /// When [timeout] is provided and exceeded, the child process is terminated
  /// and a [TimeoutException] is thrown.
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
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
  }) async {
    if (timeout == null) {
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
    final Future<String> stdoutFuture =
        proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
    final Future<String> stderrFuture =
        proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
    try {
      final int code = await proc.exitCode.timeout(timeout);
      final (String out, String err) = await (stdoutFuture, stderrFuture).wait;
      return ProcessRunResult(exitCode: code, stdout: out, stderr: err);
    } on TimeoutException {
      proc.kill(ProcessSignal.sigkill);
      unawaited(stdoutFuture.catchError((_) => ''));
      unawaited(stderrFuture.catchError((_) => ''));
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
