// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Subprocess execution abstraction enabling unit testing without OS calls.
library;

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
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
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
  }) async {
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
