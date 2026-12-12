# vector_animations_glsl

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

Opt-in Flutter `ui.FragmentProgram` runtime and widget package for rendering vector animations compiled to GLSL `.frag` shaders via `GlslShaderBackend`.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Features

- **Single draw call**: Renders a compiled animation in a single `canvas.drawRect` call with four uniforms (`uSize.xy`, `uFrame`, `uDpr`).
- **Shader lifecycle management**: Caches and disposes a single `ui.FragmentShader` per painter or widget instance, with load-generation checks when switching assets.
- **Widget API**: Supports `VectorAnimationShader.asset(...)` and `.program(...)`, external `VectorAnimationController` synchronization, `BoxFit`, `Alignment`, `designSize`, `placeholderBuilder`, and `errorBuilder`.

## Quick Start

1. Compile a source animation to a `.frag` shader with `vector_animations_compiler`:

```sh
dart run vector_animations_compiler \
  -i assets/spinner.svg \
  -o shaders/spinner.frag \
  --output-format=glsl
```

2. Declare the shader under `flutter: shaders:` in `pubspec.yaml`:

```yaml
dependencies:
  flutter:
    sdk: flutter
  vector_animations_glsl: ^0.1.0

flutter:
  shaders:
    - shaders/spinner.frag
```

3. Display the shader with `VectorAnimationShader.asset`:

```dart
VectorAnimationShader.asset(
  'shaders/spinner.frag',
  duration: const Duration(seconds: 2),
  outPoint: 120,
  autoPlay: true,
  repeat: true,
  fit: BoxFit.contain,
)
```

## Limitations

- Flutter compiles `flutter: shaders:` directly via `impellerc` and does not support build-time asset transformers on shader entries; `.frag` files must be pre-compiled with the CLI.
- Best suited for small, simple vector animations. Large or complex animations produce large shaders that can be slow to compile or exceed GPU driver limits. Features such as embedded raster images, text, skeletal skinning, and state machines are not supported by the GLSL backend; use [`vector_animations`](https://pub.dev/packages/vector_animations) for those.
- See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for full details.

## Related packages

- [`vector_animations`](https://pub.dev/packages/vector_animations): Flutter Canvas/Impeller runtime for `.vanim` assets.
- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, CLI, and Flutter asset transformer.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` assets.
