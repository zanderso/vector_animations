// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Benchmark target catalog, modes, and filtering logic.
library;

/// Supported benchmark implementation modes.
enum BenchmarkMode {
  /// Canonical third-party runtime for the format.
  canonical('canonical'),

  /// `vector_animations` compiled with `--optimize=size`.
  vanimSize('vanim_size'),

  /// `vector_animations` compiled with `--optimize=speed`.
  vanimSpeed('vanim_speed'),

  /// `vector_animations_gpu` compiled with `--output-format=flutter_gpu`.
  vgpu('vgpu'),

  /// `vector_animations_glsl` pre-compiled GLSL `.frag` shaders.
  glsl('glsl');

  const BenchmarkMode(this.cliName);

  /// CLI flag name (e.g. `vanim_size`).
  final String cliName;

  /// Parses a CLI mode string into a [BenchmarkMode], or `null` if unknown.
  static BenchmarkMode? tryParse(String value) {
    for (final BenchmarkMode mode in BenchmarkMode.values) {
      if (mode.cliName == value) return mode;
    }
    return null;
  }
}

/// A single standalone benchmark Flutter app under `vector_animations/benchmarks/`.
final class BenchmarkTarget {
  /// Creates a [BenchmarkTarget].
  const BenchmarkTarget(this.appDir, this.mode);

  /// Subdirectory name under `vector_animations/benchmarks/` (e.g. `lottie_vanim_size`).
  final String appDir;

  /// Implementation mode for this benchmark app.
  final BenchmarkMode mode;

  /// macOS `.app` bundle product name (without `.app` suffix).
  String get macosProductName => 'bench_$appDir';

  /// Linux desktop executable name inside `build/linux/<arch>/release/bundle/`.
  String get linuxBinaryName => 'bench_$appDir';

  /// Android applicationId / package name.
  String get androidPackageId => 'com.example.bench_$appDir';

  @override
  String toString() => '$appDir (${mode.cliName})';
}

/// Complete catalog of standalone benchmark apps.
const List<BenchmarkTarget> kBenchmarkTargets = <BenchmarkTarget>[
  BenchmarkTarget('lottie_canonical', BenchmarkMode.canonical),
  BenchmarkTarget('lottie_vanim_size', BenchmarkMode.vanimSize),
  BenchmarkTarget('lottie_vanim_speed', BenchmarkMode.vanimSpeed),
  BenchmarkTarget('lottie_vgpu', BenchmarkMode.vgpu),
  BenchmarkTarget('lottie_glsl', BenchmarkMode.glsl),
  BenchmarkTarget('dotlottie_canonical', BenchmarkMode.canonical),
  BenchmarkTarget('dotlottie_vanim_size', BenchmarkMode.vanimSize),
  BenchmarkTarget('dotlottie_vanim_speed', BenchmarkMode.vanimSpeed),
  BenchmarkTarget('dotlottie_vgpu', BenchmarkMode.vgpu),
  BenchmarkTarget('dotlottie_glsl', BenchmarkMode.glsl),
  BenchmarkTarget('rive_canonical_rive', BenchmarkMode.canonical),
  BenchmarkTarget('rive_canonical_flutter', BenchmarkMode.canonical),
  BenchmarkTarget('rive_vanim_size', BenchmarkMode.vanimSize),
  BenchmarkTarget('rive_vanim_speed', BenchmarkMode.vanimSpeed),
  BenchmarkTarget('rive_vgpu', BenchmarkMode.vgpu),
  BenchmarkTarget('rive_glsl', BenchmarkMode.glsl),
  BenchmarkTarget('svga_canonical', BenchmarkMode.canonical),
  BenchmarkTarget('svga_vanim_size', BenchmarkMode.vanimSize),
  BenchmarkTarget('svga_vanim_speed', BenchmarkMode.vanimSpeed),
  BenchmarkTarget('svga_vgpu', BenchmarkMode.vgpu),
  BenchmarkTarget('svga_glsl', BenchmarkMode.glsl),
  BenchmarkTarget('svg_canonical', BenchmarkMode.canonical),
  BenchmarkTarget('svg_vanim_size', BenchmarkMode.vanimSize),
  BenchmarkTarget('svg_vanim_speed', BenchmarkMode.vanimSpeed),
  BenchmarkTarget('svg_vgpu', BenchmarkMode.vgpu),
  BenchmarkTarget('svg_glsl', BenchmarkMode.glsl),
];

/// Filters [targets] by optional [modeFilter] and [nameFilter].
///
/// When [modeFilter] is omitted or empty, defaults to the baseline set
/// (`canonical` + `vanim_size`). Passing `'all'` includes all modes.
/// Throws a [FormatException] if [modeFilter] is not a recognized mode.
List<BenchmarkTarget> filterTargets(
  List<BenchmarkTarget> targets, {
  String? modeFilter,
  String? nameFilter,
}) {
  final List<BenchmarkTarget> modeMatched = switch (modeFilter) {
    null || '' => targets
        .where(
          (BenchmarkTarget t) =>
              t.mode == BenchmarkMode.canonical ||
              t.mode == BenchmarkMode.vanimSize,
        )
        .toList(),
    'all' => List<BenchmarkTarget>.of(targets),
    final String raw => _filterBySpecificMode(targets, raw),
  };

  if (nameFilter == null || nameFilter.isEmpty) {
    return modeMatched;
  }

  // Prefer an exact appDir match (e.g. `lottie_vanim_size` does not also run
  // `dotlottie_vanim_size`), falling back to substring matching.
  final List<BenchmarkTarget> exact =
      modeMatched.where((BenchmarkTarget t) => t.appDir == nameFilter).toList();
  if (exact.isNotEmpty) {
    return exact;
  }
  return modeMatched
      .where((BenchmarkTarget t) => t.appDir.contains(nameFilter))
      .toList();
}

List<BenchmarkTarget> _filterBySpecificMode(
  List<BenchmarkTarget> targets,
  String modeFilter,
) {
  final BenchmarkMode? parsed = BenchmarkMode.tryParse(modeFilter);
  if (parsed == null) {
    final String allowed = <String>[
      'all',
      for (final BenchmarkMode m in BenchmarkMode.values) m.cliName,
    ].join(', ');
    throw FormatException(
      'Unknown mode "$modeFilter". Expected one of: $allowed.',
    );
  }
  return targets.where((BenchmarkTarget t) => t.mode == parsed).toList();
}
