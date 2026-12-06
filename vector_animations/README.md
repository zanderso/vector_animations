# vector_animations

Flutter runtime, renderer, controller, and widget package for playing compiled `.vanim` vector animations originating from Animated SVG (SMIL & CSS), Lottie, dotLottie, SVGA 1.x/2.0, and Rive v7 assets.

## Highlights

- **Single unified Canvas/Impeller runtime** supporting transforms, paths, morphs, gradients, trim/dash/round-corners/repeater modifiers, alpha & luminance mattes (`luminance_matte.frag`), blurs, drop shadows, tint (`tint_effect.frag`), text runs, embedded fonts, skeletal skinning, live IK/constraints, and interactive Rive State Machines + ViewModels.
- **Build-time asset transformation**: Add `vector_animations_compiler` to `dev_dependencies` and declare `transformers:` in `pubspec.yaml` to compile `.svg`, `.json`, `.lottie`, `.tgs`, `.svga`, and `.riv` files into `.vanim` binaries automatically during `flutter build` / `flutter test` with zero compiler overhead in release binaries.
- **Flutter Web compatible**: Uses conditional imports for zlib decompression and file loading (`VectorAnimation.asset`, `VectorAnimation.memory`, `VectorAnimation.file`).
- **Lifecycle & memory safety**: Ref-counted `CompiledAnimation` pool keyed by `AnimationBytesLoader.cacheKey`, deterministic `AnimationRenderer.dispose()` and `VectorAnimationController.dispose()`, and `RepaintBoundary` isolation.
- **Opt-in GPU & GLSL packages**: For Flutter GPU (`.vgpu`) or compiled FragmentShader (`.frag`) rendering, depend on `vector_animations_gpu` or `vector_animations_glsl` separately so VANIM-only apps pay zero extra APK/IPA overhead.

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
