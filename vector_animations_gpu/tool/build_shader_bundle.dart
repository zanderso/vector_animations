// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

/// Compiles the shared Flutter GPU shader bundle
/// (`assets/vector_gpu.shaderbundle`) from `shaders/gpu/*` using ImpellerC.
void main(List<String> args) {
  String? explicitFlutterRoot;
  for (int i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg.startsWith('--flutter-root=')) {
      explicitFlutterRoot = arg.substring('--flutter-root='.length);
    } else if (arg == '--flutter-root' && i + 1 < args.length) {
      explicitFlutterRoot = args[++i];
    }
  }

  final String? flutterRoot = _discoverFlutterRoot(explicitFlutterRoot);
  if (flutterRoot == null) {
    stderr.writeln(
      'Unable to locate Flutter SDK root. Set FLUTTER_ROOT, pass '
      '--flutter-root=<path>, or ensure `flutter` is on PATH.',
    );
    exitCode = 1;
    return;
  }

  final List<String> hostDirs = _detectHostEngineArtifactDirs();
  final String exeName = Platform.isWindows ? 'impellerc.exe' : 'impellerc';
  String? impellerc;
  final List<String> searchedPaths = <String>[];
  for (final String dir in hostDirs) {
    final String candidate = _joinPath(<String>[
      flutterRoot,
      'bin',
      'cache',
      'artifacts',
      'engine',
      dir,
      exeName,
    ]);
    searchedPaths.add(candidate);
    if (File(candidate).existsSync()) {
      impellerc = candidate;
      break;
    }
  }

  if (impellerc == null) {
    stderr.writeln(
      'impellerc not found in Flutter SDK ($flutterRoot). Checked:\n'
      '  ${searchedPaths.join('\n  ')}',
    );
    exitCode = 1;
    return;
  }

  final String pkgRoot = _resolvePackageRoot();
  final Map<String, Map<String, String>> spec = <String, Map<String, String>>{
    'NodeEval': <String, String>{
      'type': 'compute',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'node_eval.comp']),
    },
    'InstanceEval': <String, String>{
      'type': 'compute',
      'file':
          _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'instance_eval.comp']),
    },
    'MorphEval': <String, String>{
      'type': 'compute',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'morph_eval.comp']),
    },
    'SkinEval': <String, String>{
      'type': 'compute',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'skin_eval.comp']),
    },
    'FillVert': <String, String>{
      'type': 'vertex',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'fill.vert']),
    },
    'FillFrag': <String, String>{
      'type': 'fragment',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'fill.frag']),
    },
    'StaticFillVert': <String, String>{
      'type': 'vertex',
      'file':
          _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'static_fill.vert']),
    },
    'StaticFillFrag': <String, String>{
      'type': 'fragment',
      'file':
          _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'static_fill.frag']),
    },
    'StencilVert': <String, String>{
      'type': 'vertex',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'stencil.vert']),
    },
    'StencilFrag': <String, String>{
      'type': 'fragment',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'stencil.frag']),
    },
    'StrokeVert': <String, String>{
      'type': 'vertex',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'stroke.vert']),
    },
    'StrokeFrag': <String, String>{
      'type': 'fragment',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'stroke.frag']),
    },
    'ImageVert': <String, String>{
      'type': 'vertex',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'image.vert']),
    },
    'ImageFrag': <String, String>{
      'type': 'fragment',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'image.frag']),
    },
    'BlitVert': <String, String>{
      'type': 'vertex',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'blit.vert']),
    },
    'BlitFrag': <String, String>{
      'type': 'fragment',
      'file': _joinPath(<String>[pkgRoot, 'shaders', 'gpu', 'blit.frag']),
    },
  };

  final File outFile = File(
    _joinPath(<String>[pkgRoot, 'assets', 'vector_gpu.shaderbundle']),
  );
  outFile.parent.createSync(recursive: true);

  final ProcessResult res = Process.runSync(impellerc, <String>[
    '--sl=${outFile.path}',
    '--shader-bundle=${jsonEncode(spec)}',
    '--verbose',
  ]);
  if (res.stdout.toString().isNotEmpty) stdout.write(res.stdout);
  if (res.stderr.toString().isNotEmpty) stderr.write(res.stderr);
  if (res.exitCode != 0) {
    exitCode = res.exitCode;
    return;
  }
  stdout.writeln(
    'Compiled ${spec.length} shaders -> ${outFile.path} (${outFile.lengthSync()} bytes)',
  );
}

String? _discoverFlutterRoot(String? explicitRoot) {
  if (explicitRoot != null && explicitRoot.trim().isNotEmpty) {
    return explicitRoot.trim();
  }
  final String? envRoot = Platform.environment['FLUTTER_ROOT'];
  if (envRoot != null && envRoot.trim().isNotEmpty) {
    return envRoot.trim();
  }

  // Locate `flutter` executable via `which` / `where`.
  final String locator = Platform.isWindows ? 'where' : 'which';
  try {
    final ProcessResult res =
        Process.runSync(locator, const <String>['flutter']);
    if (res.exitCode == 0) {
      final List<String> lines = res.stdout
          .toString()
          .split(RegExp(r'\r?\n'))
          .map((String l) => l.trim())
          .where((String l) => l.isNotEmpty)
          .toList();
      for (final String binPath in lines) {
        final String? root = _flutterRootFromBinary(binPath);
        if (root != null) return root;
      }
    }
  } catch (_) {
    // Fall through to PATH scan below.
  }

  // Fallback: scan PATH directly without relying on external locator binaries.
  final String pathEnv = Platform.environment['PATH'] ?? '';
  final String pathSep = Platform.isWindows ? ';' : ':';
  final List<String> binNames = Platform.isWindows
      ? const <String>['flutter.bat', 'flutter']
      : const <String>['flutter'];
  for (final String entry in pathEnv.split(pathSep)) {
    if (entry.isEmpty) continue;
    for (final String name in binNames) {
      final File candidate = File(_joinPath(<String>[entry, name]));
      if (candidate.existsSync()) {
        final String? root = _flutterRootFromBinary(candidate.path);
        if (root != null) return root;
      }
    }
  }
  return null;
}

String? _flutterRootFromBinary(String binPath) {
  try {
    final File resolved = File(File(binPath).resolveSymbolicLinksSync());
    final Directory binDir = resolved.parent;
    final Directory sdkRoot = binDir.parent;
    if (Directory(_joinPath(<String>[sdkRoot.path, 'bin', 'cache']))
        .existsSync()) {
      return sdkRoot.path;
    }
  } catch (_) {
    return null;
  }
  return null;
}

List<String> _detectHostEngineArtifactDirs() {
  final bool isArm64 = _isHostArm64();
  if (Platform.isMacOS) {
    return isArm64
        ? const <String>['darwin-arm64', 'darwin-x64']
        : const <String>['darwin-x64', 'darwin-arm64'];
  }
  if (Platform.isLinux) {
    return isArm64
        ? const <String>['linux-arm64', 'linux-x64']
        : const <String>['linux-x64'];
  }
  if (Platform.isWindows) {
    return isArm64
        ? const <String>['windows-arm64', 'windows-x64']
        : const <String>['windows-x64'];
  }
  return const <String>[
    'linux-x64',
    'darwin-arm64',
    'darwin-x64',
    'windows-x64'
  ];
}

bool _isHostArm64() {
  final String version = Platform.version.toLowerCase();
  if (version.contains('arm64') || version.contains('aarch64')) {
    return true;
  }
  if (version.contains('x64') || version.contains('x86_64')) {
    return false;
  }
  if (Platform.isWindows) {
    final String arch =
        (Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '').toLowerCase();
    return arch.contains('arm64') || arch.contains('aarch64');
  }
  try {
    final ProcessResult res = Process.runSync('uname', const <String>['-m']);
    if (res.exitCode == 0) {
      final String arch = res.stdout.toString().trim().toLowerCase();
      return arch == 'arm64' || arch == 'aarch64';
    }
  } catch (_) {
    // Ignore uname failure.
  }
  return false;
}

String _resolvePackageRoot() {
  try {
    final Uri scriptUri = Platform.script;
    if (scriptUri.scheme == 'file') {
      final Directory scriptDir = File.fromUri(scriptUri).parent;
      final Directory candidate = scriptDir.parent;
      if (Directory(_joinPath(<String>[candidate.path, 'shaders', 'gpu']))
          .existsSync()) {
        return candidate.path;
      }
    }
  } catch (_) {
    // Fall back to current directory.
  }
  return Directory.current.path;
}

String _joinPath(List<String> parts) => parts.join(Platform.pathSeparator);
