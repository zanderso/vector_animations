# vector_animations_glsl

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations_glsl` is an opt-in Flutter `ui.FragmentProgram` runtime and widget package. It renders vector animations that `GlslShaderBackend` compiles to GLSL `.frag` shaders.

## When to Use vector_animations_glsl

Choose `vector_animations_glsl` on Impeller for small, simple, non-interactive vector animations such as icons, spinners, loaders, and short loops. Use `vector_animations` instead for interactivity, text, raster images, skinning, audio cues, or Skia support.

- **Single draw call (~2 µs CPU/frame)**: Renders an entire animation in one `canvas.drawRect` call with four uniforms.
- **Zero runtime binary decoding**: Evaluates shapes directly in the fragment shader without `.vanim` decoding or CPU `ui.Path` construction.
- **Opt-in isolation**: Keeps GLSL shader runtime code outside `vector_animations` and avoids third-party native animation SDKs.

See [Benchmarks and Footprint](#benchmarks-and-footprint) below for shader size guidance.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Features

- **Single draw call**: Renders a compiled animation in one `canvas.drawRect` call with four uniforms (`uSize.xy`, `uFrame`, `uDpr`).
- **Shader lifecycle management**: Caches and disposes one `ui.FragmentShader` per painter or widget instance, with load-generation checks when switching assets.
- **Widget API**: Supports `VectorAnimationShader.asset(...)`, `.program(...)`, external `VectorAnimationController` sync, `BoxFit`, `Alignment`, `designSize`, `placeholderBuilder`, and `errorBuilder`.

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

3. Render the shader with `VectorAnimationShader.asset`:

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

- Flutter compiles `flutter: shaders:` directly with `impellerc` and does not support build-time asset transformers on shader entries. Pre-compile `.frag` files with the CLI.
- Fits small, simple vector animations. Large or complex animations produce large shaders that can compile slowly, increase per-pixel cost, or exceed GPU driver limits.
- Requires Impeller because generated shaders use GLSL 460 array initializers that Skia SkSL does not support.
- Does not support embedded raster images, text, skeletal skinning, audio cues, or state machines. Use [`vector_animations`](https://pub.dev/packages/vector_animations) for those features.
- See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for full details.

## Benchmarks and Footprint

- **Shader source size**: Across 48 `.frag` shaders in our gallery corpus, shader source averages 27 KB and starts at 10 KB for simple icons. Keep `.frag` sources under ~70 KB to limit `impellerc` build time and per-pixel fragment cost.
- **No third-party native SDKs**: Compiling SVG, Lottie, dotLottie, SVGA, or Rive files to `.frag` with `vector_animations_compiler` avoids `librive_native.so` (7.68 MB on `arm64-v8a`) and `libdotlottie_player.so` (3.96 MB on `arm64-v8a`).

## Related packages

- [`vector_animations`](https://pub.dev/packages/vector_animations): Flutter Canvas/Impeller runtime for `.vanim` assets.
- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, CLI, and Flutter asset transformer.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` assets.
