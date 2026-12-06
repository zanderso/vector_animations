// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:vector_animations_benchmarks/vector_animations_benchmarks.dart';

Future<void> main(List<String> args) async {
  exitCode = await runBenchCli(args);
}
