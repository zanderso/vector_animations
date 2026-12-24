# `vector_animations` Gallery Showcase and Conformance Suite

This interactive Flutter app compares `vector_animations` (VANIM `none`/`size`/`balanced`/`speed`), `vector_animations_gpu` (`.vgpu`), and `vector_animations_glsl` (`.frag`) against canonical third-party implementations side by side. The canonical implementations are `dotlottie_flutter`, `rive`, `flutter_svga`, and `vector_graphics`. The app covers **Animated SVG (SMIL & CSS)**, **Lottie**, **dotLottie / `.tgs`**, **SVGA 1.x/2.0**, and **Rive v7+**.

> For a minimal end-user example that uses `vector_animations_compiler` as a Flutter asset transformer at build time, see [`../basic/`](../basic/README.md).

## Features

- **Showcase Tab**: This tab displays the full catalog of test and Rive Marketplace animations. You can switch live between `none`/`size`/`balanced`/`speed` VANIM optimization outputs and scrub timelines. You can toggle multi-artboard, multi-clip, and dotLottie theme selectors. You can also interact with Rive State Machines and ViewModels and inspect `BackendSelector` recommendations.
- **Optional VANIM Audio**: The gallery app also demonstrates optional VANIM audio playback via `VectorAnimationAudioDelegate` (backed by `flutter_soloud`) for examples with embedded audio.
- **Compare Tab**: This tab compares live playback from VANIM, Flutter GPU, GLSL, and Canonical renderers side by side.
- **Benchmarks Tab**: This tab profiles asset size, decode latency, CPU overhead, sustained FPS, and memory inside the app.
- **Conformance and Parity Test Suite (`test/`)**: This suite includes visual pixel-parity tests, interactive Rive Marketplace tests, and Lottie/SVG conformance tests. It also runs asset freshness guards and stress/leak soak tests.

## Run and Test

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
