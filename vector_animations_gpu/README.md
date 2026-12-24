# vector_animations_gpu

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations_gpu` is an opt-in Flutter GPU (`package:flutter_gpu`) runtime and widget package for `.vgpu` vector animations. It renders ahead-of-time tessellated geometry with GPU compute evaluation and 4× MSAA rasterization.

## When to Use vector_animations_gpu

Choose `vector_animations_gpu` for geometry-heavy scenes on native Impeller platforms (Flutter `>=3.51.0-0.1.pre` with Flutter GPU enabled) that fit the `.vgpu` feature subset. Use `vector_animations` instead for Flutter Web, Skia, text nodes, live Flexbox reflow, Rive ViewModels, or live constraints.

- **GPU compute evaluation**: Offloads keyframe, morph, repeater, and 4-bone skeletal skinning to compute shaders (with CPU fallback).
- **Pre-tessellated 4× MSAA**: Moves curve tessellation to compile time so frames replay a fixed-stride command tape.
- **Opt-in isolation**: Keeps the shared shader bundle outside `vector_animations` while avoiding third-party native animation SDKs.

See [Benchmarks and Footprint](#benchmarks-and-footprint) below for bundle details.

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

## Benchmarks and Footprint

- **Shared shader bundle**: `assets/vector_gpu.shaderbundle` is 3.85 MB uncompressed before APK or IPA compression. Every `.vgpu` asset in the app shares this single bundle.
- **No third-party native SDKs**: Compiling `.svg`, `.json`, `.lottie`, `.svga`, and `.riv` files to `.vgpu` with `vector_animations_compiler` in `dev_dependencies` avoids `librive_native.so` (7.68 MB on `arm64-v8a`) and `libdotlottie_player.so` (3.96 MB on `arm64-v8a`).

## Related packages

- [`vector_animations`](https://pub.dev/packages/vector_animations): Flutter Canvas/Impeller runtime for `.vanim` assets.
- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, CLI, and Flutter asset transformer.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for compiled `.frag` shaders.
