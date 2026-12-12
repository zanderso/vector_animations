# vector_animations

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

Flutter runtime, renderer, controller, and widget package for playing compiled `.vanim` vector animations originating from Animated SVG (SMIL & CSS), Lottie, dotLottie, SVGA 1.x/2.0, and Rive v7 assets.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Features

- **Canvas/Impeller runtime**: Supports transforms, paths, morphs, gradients, trim/dash/round-corners/repeater modifiers, alpha and luminance mattes (`luminance_matte.frag`), blurs, drop shadows, tint (`tint_effect.frag`), text runs, embedded fonts, skeletal skinning, live IK/constraints, and interactive Rive State Machines and ViewModels.
- **Build-time asset transformation**: Add `vector_animations_compiler` to `dev_dependencies` and declare `transformers:` in `pubspec.yaml` to compile `.svg`, `.json`, `.lottie`, `.tgs`, `.svga`, and `.riv` files into `.vanim` binaries during `flutter build` and `flutter test` without bundling the compiler or source parsers into release apps.
- **Flutter Web support**: Uses conditional imports for zlib decompression and file loading (`VectorAnimation.asset`, `VectorAnimation.memory`, and `VectorAnimation.file` on platforms with `dart:io`).
- **Explicit resource management**: Reference-counted `CompiledAnimation` sharing keyed by `AnimationBytesLoader.cacheKey`, explicit `AnimationRenderer.dispose()` and `VectorAnimationController.dispose()`, and `RepaintBoundary` isolation.
- **Separate GPU and GLSL packages**: Flutter GPU (`.vgpu`) and GLSL FragmentShader (`.frag`) runtimes live in `vector_animations_gpu` and `vector_animations_glsl` so VANIM-only apps do not bundle extra shader assets.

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

Then play any transformed animation using its original asset path:

```dart
VectorAnimation.asset(
  'assets/animations/hero.riv',
  autoPlay: true,
  loopMode: AnimationLoopMode.loop,
  fit: BoxFit.contain,
)
```

Pre-compiled `.vanim` files generated via the CLI can also be loaded directly with `VectorAnimation.asset('assets/hero_size.vanim')`.

## Related packages & Limitations

- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, CLI, and Flutter asset transformer.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` assets.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for compiled `.frag` shaders.

See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for unsupported source features and known differences from canonical runtimes.
