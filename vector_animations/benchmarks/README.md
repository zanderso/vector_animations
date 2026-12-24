# `vector_animations` Standalone Benchmark Apps and CLI Driver

Each subdirectory under `vector_animations/benchmarks/` is a self-contained Flutter app for a single **(format × implementation)** combination. All apps belong to the root Dart Pub Workspace. The unified Dart CLI driver (`bin/bench.dart`, `lib/`, `test/`) runs these apps.

- **`*_vanim_size`, `*_vanim_speed`, `*_vgpu` (15 apps)**: These apps store raw canonical source assets under `assets/animations/`. At build time, `vector_animations_compiler` compiles them as a Flutter asset transformer under `dev_dependencies` (`flutter: assets: transformers:`). Release builds bundle only the compiled `.vanim` or `.vgpu` bytes with zero compiler code.
- **`*_canonical*` (6 apps)**: These apps load raw canonical source assets with third-party runtimes (`dotlottie_flutter`, `rive`, `flutter_svga`, `vector_graphics`).
- **`*_glsl` (5 apps)**: These apps include pre-compiled `.frag` shaders under `shaders/`. Flutter compiles `flutter: shaders:` directly with `impellerc`, which does not support asset transformers.

## Apps

| Format | Canonical | VANIM (size) | VANIM (speed) | Flutter GPU (`.vgpu`) | GLSL (`.frag`) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Lottie** | `lottie_canonical` | `lottie_vanim_size` | `lottie_vanim_speed` | `lottie_vgpu` | `lottie_glsl` |
| **dotLottie** | `dotlottie_canonical` | `dotlottie_vanim_size` | `dotlottie_vanim_speed` | `dotlottie_vgpu` | `dotlottie_glsl` |
| **Rive** | `rive_canonical_rive`, `rive_canonical_flutter` | `rive_vanim_size` | `rive_vanim_speed` | `rive_vgpu` | `rive_glsl` |
| **SVGA** | `svga_canonical` | `svga_vanim_size` | `svga_vanim_speed` | `svga_vgpu` | `svga_glsl` |
| **SVG** | `svg_canonical` | `svg_vanim_size` | `svg_vanim_speed` | `svg_vgpu` | `svg_glsl` |

## Run the Unified Dart Benchmark CLI

Run these commands from the repository root or from `vector_animations/benchmarks/`:

```sh
# List matching benchmark targets (default = canonical + vanim_size baseline)
dart run vector_animations_benchmarks:bench list
dart run vector_animations_benchmarks:bench list --mode=all

# Run Linux release benchmarks (bundle size, cold load, FPS, CPU/RSS)
dart run vector_animations_benchmarks:bench linux
dart run vector_animations_benchmarks:bench linux --mode=vanim_speed --runs=1 lottie_vanim_speed

# Run macOS release benchmarks (bundle size, cold load, FPS, CPU/RSS, M1 GPU)
dart run vector_animations_benchmarks:bench macos
dart run vector_animations_benchmarks:bench macos --mode=vanim_speed --runs=1 lottie_vanim_speed

# Run Android arm64 release benchmarks on a connected device (APK breakdown,
# cold start, Perfetto trace -> SQLite analysis via package:sqlite3, dumpsys)
dart run vector_animations_benchmarks:bench android
dart run vector_animations_benchmarks:bench android --runs=1 lottie_vanim_size
dart run vector_animations_benchmarks:bench android --runs=1 --thermal-soak=180 rive_vanim_size

# Re-analyze any captured Perfetto .pftrace directly with package:sqlite3
dart run vector_animations_benchmarks:bench analyze-trace \
  --package=com.example.bench_lottie_vanim_size \
  vector_animations/benchmarks/results/traces/lottie_vanim_size.pftrace
```

## Run a Single Benchmark App Directly

```sh
cd vector_animations/benchmarks/lottie_vanim_size
flutter run -d macos --release
# or:
flutter build apk --release --target-platform android-arm64
```

## Unit Tests

```sh
cd vector_animations/benchmarks
dart analyze --fatal-infos bin lib test
dart test
```
