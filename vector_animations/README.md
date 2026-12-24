# vector_animations

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations` provides the Flutter Canvas and Impeller runtime, controller, and widget for compiled `.vanim` vector animations. It plays assets compiled from Animated SVG (SMIL and CSS), Lottie, dotLottie, SVGA 1.x/2.0, and Rive v7.

## When to Use vector_animations

Choose `vector_animations` to reduce the binary size of your app, and the load latency of your animations.

- **One Canvas and Impeller runtime**: Play Animated SVG, Lottie, dotLottie, SVGA, and Rive through one pure-Dart renderer with direct widget compositing and optional audio.
- **Smaller binaries and assets**: Remove native runtimes from you APK. Shrink assets by 15%–94%.
- **Faster cold loads**: Ahead-of-time compilation removes runtime XML, JSON, CSS, Protobuf, and ZIP parsing, cutting cold asset load times by 2.6×–18×.
- **Opt-in GPU and GLSL backends**: Compile the same source assets to GLSL fragment shaders or to use `flutter_gpu` when scenes benefit from GPU compute or single-draw-call shaders.

See [Benchmarks and Measured Results](#benchmarks-and-measured-results) below for per-format measurements.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Features

- **Canvas and Impeller runtime**: Supports transforms, paths, morphs, gradients, trim, dash, round-corners, repeater modifiers, and alpha or luminance mattes (`luminance_matte.frag`). Also supports blurs, drop shadows, tint (`tint_effect.frag`), text runs, embedded fonts, skeletal skinning, live IK/constraints, and interactive Rive State Machines and ViewModels.
- **Audio cue scheduling**: Passes embedded audio assets and timed or event cues from Rive, Lottie, and SVGA to an app-supplied `VectorAnimationAudioDelegate`.
- **Build-time asset transformation**: Add `vector_animations_compiler` to `dev_dependencies` and declare `transformers:` in `pubspec.yaml`. Flutter compiles `.svg`, `.json`, `.lottie`, `.tgs`, `.svga`, and `.riv` files into `.vanim` binaries during `flutter build` and `flutter test` without bundling compiler code.
- **Flutter Web support**: Uses conditional imports for zlib decompression and file loading. Supports `VectorAnimation.asset`, `VectorAnimation.memory`, and `VectorAnimation.file` on platforms with `dart:io`.
- **Explicit resource management**: Shares `CompiledAnimation` instances by `AnimationBytesLoader.cacheKey` with reference counting. Provides explicit `AnimationRenderer.dispose()`, `VectorAnimationController.dispose()`, and `RepaintBoundary` isolation.
- **Separate GPU and GLSL packages**: Keeps Flutter GPU (`.vgpu`) and GLSL FragmentShader (`.frag`) runtimes in `vector_animations_gpu` and `vector_animations_glsl` so VANIM-only apps omit extra shader assets.

## Quick Start

Configure `vector_animations_compiler` as a Flutter asset transformer in `pubspec.yaml`:

```yaml
dependencies:
  flutter:
    sdk: flutter
  vector_animations: ^0.1.0

dev_dependencies:
  vector_animations_compiler: ^0.1.0

flutter:
  assets:
    - path: assets/animations/
      transformers:
        - package: vector_animations_compiler
          args: ['--optimize=size']
```

Play any transformed animation with its original asset path:

```dart
VectorAnimation.asset(
  'assets/animations/hero.riv',
  autoPlay: true,
  loopMode: AnimationLoopMode.loop,
  fit: BoxFit.contain,
)
```

You can also load pre-compiled `.vanim` files from the CLI directly with `VectorAnimation.asset('assets/hero_size.vanim')`.

## Benchmarks and Measured Results

Across our single-format Android arm64 benchmarks (6 assets per app, median of 3 runs) and 134-file gallery corpus:

- **Release APK size**: Replacing `rive` removes `librive_native.so` (7.68 MB on `arm64-v8a`, 22.5 MB across 3 ABIs) and adds 0.72 MB to `libapp.so`. That cuts the Rive APK from 37.7 MB to 15.9 MB (-58%). Replacing `dotlottie_flutter` removes 3.96 MB on `arm64-v8a` and cuts the Lottie and dotLottie APKs from 26.9 MB to 15.9 MB (-41%). SVGA drops from 16.4 MB to 15.9 MB (-3%), and SVG vs. `vector_graphics` is comparable (15.8 MB vs. 15.5 MB).
- **Cold asset load time**: SVG drops from 310 ms to 17 ms (18× faster), and Lottie drops from 560 ms to 29–91 ms (6×–19× faster). dotLottie drops from 535 ms to 112 ms (4.8× faster), and Rive drops from 145–153 ms plus native init to 25–29 ms (~5× faster). SVGA drops from 260 ms to 98 ms (2.6× faster).
- **Compiled asset size (`--optimize=size`)**: Lottie JSON shrinks from 2.61 MB to 148 KB (-94%), and dotLottie shrinks from 699 KB to 55 KB (-92%). Animated SVG shrinks from 323 KB to 57 KB (-82%). Rive `.riv` shrinks from 31.3 MB to 10.9 MB (-65%), and SVGA shrinks from 852 KB to 724 KB (-15%).

## Related packages & Limitations

- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, CLI, and Flutter asset transformer.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` assets.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for compiled `.frag` shaders.

See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for unsupported source features and known differences from canonical runtimes.
