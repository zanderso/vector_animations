# vector_animations_gpu

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

Opt-in Flutter GPU (`package:flutter_gpu`) runtime and widget package for rendering ahead-of-time tessellated `.vgpu` vector animations with GPU compute evaluation and 4× MSAA rasterization.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Features

- **Multi-backend shader bundle**: Ships `assets/vector_gpu.shaderbundle` (Metal, Vulkan, OpenGL ES, OpenGL Desktop) and `tool/build_shader_bundle.dart` for rebuilding shaders.
- **Build-time asset transformation**: Configure `vector_animations_compiler` in `dev_dependencies` with `args: ['--output-format=flutter_gpu']` to compile source `.svg`, `.json`, `.lottie`, `.svga`, and `.riv` files into `.vgpu` binaries at build time.
- **Widget API**: `FlutterGpuAnimationWidget.asset(...)` and `.memory(...)` support `BoxFit`, `Alignment`, `AnimationLoopMode.pingPong`, `placeholderBuilder`, `errorBuilder`, `onRendererReady`, and `onStateMachineReady`.
- **Lifecycle and fallback**: Explicit `dispose()` on `FlutterGpuAnimation`, `FlutterGpuRenderer`, and `FlutterGpuPipelineCache`, with CPU host-buffer evaluation fallback when GPU compute shaders are unavailable.

## Requirements & Limitations

- Requires **Flutter `>=3.51.0-0.1.pre`** (for `package:flutter_gpu` compute shader and `storageBuffers` support).
- Depends on `package:flutter_gpu`, which is experimental and requires Flutter's Impeller backend on native platforms (`android`, `ios`, `linux`, `macos`, `windows`). Flutter Web is not supported.
- Some advanced features supported by the `vector_animations` Canvas backend (such as live flex layout reflow and certain effect chains) are not implemented on the `.vgpu` backend. See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for details.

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
