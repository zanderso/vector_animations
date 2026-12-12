# vector_animations_compiler

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

Ahead-of-time compiler, optimizer, backend selector, CLI, and Flutter build-time asset transformer for translating Animated SVG (SMIL & CSS `@keyframes`), Lottie JSON, dotLottie (`.lottie` / `.tgs`), SVGA (1.x & 2.0), and Rive v7 (`.riv`) assets into `.vanim`, `.vgpu` (Flutter GPU), or `.frag` (GLSL FragmentShader) outputs.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Flutter Asset Transformer (Recommended)

`vector_animations_compiler` implements Flutter's [build-time asset transformation](https://docs.flutter.dev/ui/assets/asset-transformation) protocol (just like `vector_graphics_compiler`). Add `vector_animations_compiler` to `dev_dependencies` so the compiler and its parsing dependencies are never bundled into release builds, then declare a `transformers:` entry in `pubspec.yaml`:

```yaml
dependencies:
  flutter:
    sdk: flutter
  vector_animations: ^0.1.0

dev_dependencies:
  vector_animations_compiler: ^0.1.0

flutter:
  assets:
    # Compile an entire directory of .svg, .json, .lottie, .tgs, .svga, or .riv
    # assets into balanced VANIM binaries at build time:
    - path: assets/animations/
      transformers:
        - package: vector_animations_compiler

    # Or customize optimization goal / artboard / dotLottie animation & theme per entry:
    - path: assets/hero.riv
      transformers:
        - package: vector_animations_compiler
          args: ['--optimize=size', '--artboard=Main']
```

Load the transformed asset using its original source path:

```dart
VectorAnimation.asset(
  'assets/animations/hero.riv',
  autoPlay: true,
  loopMode: AnimationLoopMode.loop,
)
```

### Compiling to Flutter GPU (`.vgpu`) via Asset Transformer

When using `package:vector_animations_gpu`, pass `--output-format=flutter_gpu` (or `--output-format=vgpu`):

```yaml
flutter:
  assets:
    - path: assets/gpu_animations/
      transformers:
        - package: vector_animations_compiler
          args: ['--output-format=flutter_gpu']
```

Then load the transformed asset with `FlutterGpuAnimationWidget.asset('assets/gpu_animations/hero.json')`.

> **Note on GLSL shaders:** Flutter compiles `flutter: shaders:` entries directly via `impellerc` and does not support `transformers:` on shader declarations. Use the CLI (`--output-format=glsl`) to pre-compile `.frag` files for `package:vector_animations_glsl`.

## CLI Usage

```sh
dart run vector_animations_compiler -i <input> [-o <output>] \
  [--optimize=size|balanced|speed|none] \
  [--output-format=vanim|flutter_gpu|vgpu|glsl|auto] \
  [--input-format=auto|svg|svga|lottie|dotlottie|tgs|rive] \
  [--artboard=<name>] [--[no-]prune-unused-artboards] \
  [--image-format=original|webp] [--image-quality=85] \
  [--animation-id=<id>] [--theme-id=<id>] [--list-animations] \
  [--dump-ir] [--stats]
```

## Architecture

1. **Frontends**: `SvgFrontend`, `LottieFrontend`, `SvgaFrontend`, and `RiveFrontend` lower source assets into a shared Intermediate Representation (`IrDocument`).
2. **Optimizer**: Configurable pass pipeline (`OptimizationGoal.{size, balanced, speed, none}`) performing constant folding, keyframe reduction, path simplification, static sibling coalescing, opacity peepholes, resource deduplication, dead-code elimination, and static subtree tagging.
3. **Backends & Selector**: `CodecEmitter` (`.vanim`), `FlutterGpuBackend` (`.vgpu`), `GlslShaderBackend` (`.frag`), and `BackendSelector` for automatic target selection.

## Related packages & Limitations

- [`vector_animations`](https://pub.dev/packages/vector_animations): Flutter Canvas/Impeller runtime for `.vanim` outputs.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` outputs.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for `.frag` outputs.

Format support is partial across SVG/SMIL, Lottie, SVGA, and Rive, and each backend has specific feature constraints. See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for details.
