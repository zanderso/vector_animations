# vector_animations_gpu

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations_gpu` is an opt-in Flutter GPU (`package:flutter_gpu`) runtime and widget package for `.vgpu` vector animations. It renders ahead-of-time tessellated geometry with GPU compute evaluation and 4× MSAA rasterization.

## When to Use vector_animations_gpu

Choose `vector_animations_gpu` when your app meets these conditions:

- Your app targets native Impeller platforms (Android, iOS, Linux, macOS, Windows) on Flutter `>=3.51.0-0.1.pre` with Flutter GPU enabled.
- Your scenes are geometry-heavy and fit the `.vgpu` feature subset.
- Your app does not need Flutter Web, Skia, text nodes, live Flexbox reflow, Rive ViewModels, or live runtime constraints for those assets. (Use `vector_animations` for those cases.)

Using `vector_animations_gpu` offers these measured characteristics and potential benefits:

- **GPU compute evaluation**: Offload keyframe, morph, repeater, and 4-bone skeletal skinning to GPU compute shaders. Fall back to CPU host buffers when compute shaders are unavailable.
- **Pre-tessellated 4× MSAA rendering**: Move curve tessellation to compile time. Runtime frames replay a fixed-stride command tape on Metal, Vulkan, OpenGL ES, and OpenGL Desktop without per-frame CPU path tessellation.
- **Shared shader bundle overhead**: Keep `assets/vector_gpu.shaderbundle` (3.85 MB uncompressed before APK/IPA compression) in this opt-in package so VANIM-only apps omit Flutter GPU shaders. Every `.vgpu` asset in the app shares that single bundle.
- **No third-party native animation SDKs**: Compile `.svg`, `.json`, `.lottie`, `.svga`, and `.riv` files to `.vgpu` through `vector_animations_compiler` in `dev_dependencies`. This avoids `librive_native.so` (7.68 MB on `arm64-v8a`) and `libdotlottie_player.so` (3.96 MB on `arm64-v8a`).

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Features

- **Multi-backend shader bundle**: Ships `assets/vector_gpu.shaderbundle` (Metal, Vulkan, OpenGL ES, OpenGL Desktop) and `tool/build_shader_bundle.dart` to rebuild shaders.
- **Build-time asset transformation**: Configure `vector_animations_compiler` in `dev_dependencies` with `args: ['--output-format=flutter_gpu']`. Flutter compiles `.svg`, `.json`, `.lottie`, `.svga`, and `.riv` files into `.vgpu` binaries at build time.
- **Widget API**: `FlutterGpuAnimationWidget.asset(...)` and `.memory(...)` support `BoxFit`, `Alignment`, `AnimationLoopMode.pingPong`, `placeholderBuilder`, `errorBuilder`, `onRendererReady`, and `onStateMachineReady`.
- **Lifecycle and fallback**: Provides explicit `dispose()` on `FlutterGpuAnimation`, `FlutterGpuRenderer`, and `FlutterGpuPipelineCache`. Switches to CPU host-buffer evaluation when GPU compute shaders are unavailable.

## Requirements & Limitations

- Requires **Flutter `>=3.51.0-0.1.pre`** for `package:flutter_gpu` compute shader and `storageBuffers` support.
- Depends on experimental `package:flutter_gpu` and Impeller on native platforms (`android`, `ios`, `linux`, `macos`, `windows`). Does not support Flutter Web or Skia, and requires platform manifest opt-in (`FLTEnableFlutterGPU` or `EnableFlutterGPU`).
- Omits some features that the `vector_animations` Canvas runtime supports, including text nodes, pointer hit-test listeners, live flex layout reflow, Rive ViewModels, and certain effect chains. See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for details.

## Quick Start

```yaml
dependencies:
  flutter:
    sdk: flutter
  vector_animations_gpu: ^0.1.0

dev_dependencies:
  vector_animations_compiler: ^0.1.0

flutter:
  assets:
    - path: assets/animations/
      transformers:
        - package: vector_animations_compiler
          args: ['--output-format=flutter_gpu']
```

```dart
FlutterGpuAnimationWidget.asset(
  'assets/animations/hero.json',
  autoplay: true,
  loop: true,
  fit: BoxFit.contain,
)
```

## Related packages

- [`vector_animations`](https://pub.dev/packages/vector_animations): Flutter Canvas/Impeller runtime for `.vanim` assets.
- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, CLI, and Flutter asset transformer.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for compiled `.frag` shaders.
