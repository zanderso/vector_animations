# `vector_animations` Gallery Showcase & Conformance Suite

Comprehensive interactive Flutter application comparing `vector_animations` (VANIM `none`/`size`/`balanced`/`speed`), `vector_animations_gpu` (`.vgpu`), and `vector_animations_glsl` (`.frag`) side-by-side against canonical third-party implementations (`dotlottie_flutter`, `rive`, `flutter_svga`, and `vector_graphics`) across **Animated SVG (SMIL & CSS)**, **Lottie**, **dotLottie / `.tgs`**, **SVGA 1.x/2.0**, and **Rive v7+**.

> Looking for a minimal end-user example using `vector_animations_compiler` as a Flutter build-time asset transformer? See [`../basic/`](../basic/README.md).

## Features

- **Showcase Tab**: Inspect the full catalog of test and Rive Marketplace animations, switch live between `none`/`size`/`balanced`/`speed` VANIM optimization outputs, scrub timelines, toggle multi-artboard/multi-clip/dotLottie-theme selectors, interact with Rive State Machines & ViewModels, and inspect `BackendSelector` recommendations.
- **Compare Tab**: Side-by-side live playback comparing VANIM, Flutter GPU, GLSL, and Canonical renderers.
- **Benchmarks Tab**: In-app asset-size, decode-latency, CPU overhead, sustained FPS, and memory profiling.
- **Conformance & Parity Test Suite (`test/`)**: Visual pixel-parity tests, interactive Rive Marketplace tests, Lottie/SVG conformance tests, asset freshness guards, and stress/leak soak tests.

## Running & Testing

```sh
cd vector_animations/examples/gallery
flutter pub get
flutter run -d macos

# Run full static analysis and test suite:
flutter analyze --fatal-infos
flutter test --enable-impeller --enable-flutter-gpu

# Regenerate pre-compiled comparison assets after compiler changes:
dart run tool/generate_assets.dart
dart run tool/compile_vgpu_assets.dart
```
