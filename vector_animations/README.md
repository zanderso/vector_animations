# vector_animations

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations` provides the Flutter Canvas and Impeller runtime, controller, and widget for compiled `.vanim` vector animations. It plays assets compiled from Animated SVG (SMIL and CSS), Lottie, dotLottie, SVGA 1.x/2.0, and Rive v7.

## When to Use vector_animations

Use `vector_animations` as the default runtime for most Flutter apps in this suite:

- Your app mixes multiple formats (Animated SVG, Lottie, dotLottie, SVGA, or Rive) and needs one renderer.
- Your app targets Flutter Web alongside Android, iOS, macOS, Linux, and Windows.
- Your app wants to avoid native C++ or Rust engine SDK binaries and PlatformView compositing limits.
- Your app needs interactive features such as Rive State Machines, ViewModels, text reflow, or audio cues.

Using `vector_animations` offers these potential benefits:

- **One Canvas and Impeller runtime**: Replace separate format-specific packages with one Flutter renderer. This can reduce release binary size and maintenance scope.
- **Zero runtime parsing**: Keep `vector_animations_compiler` in `dev_dependencies` so release builds contain compiled `.vanim` binaries instead of source parsers.
- **Direct widget compositing**: Clip, mask, transform, and composite animations directly on Flutter's `Canvas` without PlatformView overhead.
- **Configurable optimization profiles**: Choose `size`, `balanced`, or `speed` profiles at build time to balance asset size against cold start and frame cost.
- **Optional audio playback**: Play embedded audio assets and timed or event cues in Rive, Lottie, and SVGA through `VectorAnimationAudioDelegate`. Connect an app-supplied backend such as `flutter_soloud` or `just_audio` without adding mandatory audio plugin dependencies.
- **Opt-in GPU and GLSL upgrade path**: Compile the same source assets to `.vgpu` or `.frag` later if specific scenes benefit from GPU compute or single-draw-call shaders.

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

## Related packages & Limitations

- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, CLI, and Flutter asset transformer.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` assets.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for compiled `.frag` shaders.

See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for unsupported source features and known differences from canonical runtimes.
