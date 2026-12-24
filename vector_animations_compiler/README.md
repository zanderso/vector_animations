# vector_animations_compiler

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations_compiler` compiles Animated SVG (SMIL and CSS `@keyframes`), Lottie JSON, dotLottie (`.lottie` and `.tgs`), SVGA (1.x and 2.0), and Rive v7 (`.riv`) assets ahead of time. It emits `.vanim`, `.vgpu` (Flutter GPU), or `.frag` (GLSL FragmentShader) files through a CLI or Flutter asset transformer.

## When to Use vector_animations_compiler

Add `vector_animations_compiler` to `dev_dependencies` whenever a Flutter app plays animations with `vector_animations`, `vector_animations_gpu`, or `vector_animations_glsl`. Use it as a Flutter build-time asset transformer for `.vanim` and `.vgpu` assets. Run the CLI to pre-compile `.frag` shaders and CI artifacts.

Using `vector_animations_compiler` offers these measured benefits across our 134-file gallery corpus and Android arm64 benchmarks:

- **Smaller compiled assets**: In `--optimize=size` mode across the gallery corpus, `.vanim` files shrink Lottie JSON by 94% (2.61 MB to 148 KB). dotLottie shrinks by 92% (699 KB to 55 KB), and Animated SVG shrinks by 82% (323 KB to 57 KB). Rive `.riv` shrinks by 65% (31.3 MB to 10.9 MB), and SVGA shrinks by 15% (852 KB to 724 KB). In the 6-asset Lottie benchmark APK, compiled assets are also 42% smaller than zip-deflated JSON (77 KB vs. 133 KB).
- **Faster cold asset loading (2.6× to 18× faster)**: Lowering XML, JSON, CSS, Protobuf, ZIP, and SVG path strings during `flutter build` removes runtime parsing. In our Android arm64 benchmarks (6 assets per app), SVG load drops from 310 ms to 17 ms (18× faster). Lottie drops from 560 ms to 29–91 ms, and dotLottie drops from 535 ms to 112 ms (4.8× faster). Rive drops from 145–153 ms to 25–29 ms (~5× faster), and SVGA drops from 260 ms to 98 ms (2.6× faster).
- **No compiler code in release builds**: Keep the compiler and all format parsers in `dev_dependencies`. Release binaries contain only compiled assets and avoid 3.96–7.68 MB per ABI of native canonical engine libraries.
- **Configurable optimization passes**: Choose `size`, `balanced`, `speed`, or `none` profiles to trade compression ratio against cold-start and frame-render speed.
- **One pipeline for three backends**: Target `.vanim`, `.vgpu`, or `.frag` from the same source files, or let `BackendSelector` (`--output-format=auto`) choose a backend per asset.
- **Embedded media optimization**: Re-encode embedded PNG, JPEG, and raw RGBA sprites into the smallest safe format (PNG, opaque JPEG, or WebP via `cwebp`/`magick`). Compress WAV and FLAC audio to MP3 (`package:wav` + `package:glint_audio_pure` with `ffmpeg` fallback) and subset static TTF/OTF fonts via `hb-subset` or `pyftsubset`.
- **Audio asset preservation**: Package embedded audio assets and timed or event cues from Rive, Lottie, and SVGA into `.vanim` binaries for `VectorAnimationAudioDelegate`.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Flutter Asset Transformer (Recommended)

`vector_animations_compiler` implements Flutter's [build-time asset transformation](https://docs.flutter.dev/ui/assets/asset-transformation) protocol, like `vector_graphics_compiler`. Add `vector_animations_compiler` to `dev_dependencies` so release builds exclude the compiler and source parsers. Declare a `transformers:` entry in `pubspec.yaml`:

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

Load the transformed asset with its original source path:

```dart
VectorAnimation.asset(
  'assets/animations/hero.riv',
  autoPlay: true,
  loopMode: AnimationLoopMode.loop,
)
```

### Compiling to Flutter GPU (`.vgpu`) via Asset Transformer

For `package:vector_animations_gpu`, pass `--output-format=flutter_gpu` or `--output-format=vgpu`:

```yaml
flutter:
  assets:
    - path: assets/gpu_animations/
      transformers:
        - package: vector_animations_compiler
          args: ['--output-format=flutter_gpu']
```

Load the transformed asset with `FlutterGpuAnimationWidget.asset('assets/gpu_animations/hero.json')`.

> **Note on GLSL shaders:** Flutter compiles `flutter: shaders:` entries directly with `impellerc` and does not support `transformers:` on shader declarations. Use the CLI (`--output-format=glsl`) to pre-compile `.frag` files for `package:vector_animations_glsl`.

## CLI Usage

```sh
dart run vector_animations_compiler -i <input> [-o <output>] \
  [--optimize=size|balanced|speed|none] \
  [--output-format=vanim|flutter_gpu|vgpu|glsl|auto] \
  [--input-format=auto|svg|svga|lottie|dotlottie|tgs|rive] \
  [--artboard=<name>] [--[no-]prune-unused-artboards] [--strip-audio] \
  [--image-format=auto|original|webp|png|jpeg] [--image-quality=85] \
  [--audio-format=auto|original|mp3|ogg] [--audio-bitrate=128] \
  [--[no-]subset-fonts] \
  [--animation-id=<id>] [--theme-id=<id>] [--list-animations] \
  [--dump-ir] [--stats]
```

## Architecture

1. **Frontends**: `SvgFrontend`, `LottieFrontend`, `SvgaFrontend`, and `RiveFrontend` lower source assets into a shared Intermediate Representation (`IrDocument`).
2. **Optimizer and media optimizer**: Runs `IrOptimizer` (`OptimizationGoal.{size, balanced, speed, none}`) and `MediaOptimizer`. IR passes fold constants, reduce keyframes, simplify paths, coalesce static siblings, simplify opacity, deduplicate resources, eliminate dead code, and tag static subtrees. `MediaOptimizer` optimizes embedded images, audio, and fonts.
3. **Backends and selector**: `CodecEmitter` (`.vanim`), `FlutterGpuBackend` (`.vgpu`), and `GlslShaderBackend` (`.frag`) emit target files, while `BackendSelector` chooses targets automatically.

## Related packages & Limitations

- [`vector_animations`](https://pub.dev/packages/vector_animations): Flutter Canvas/Impeller runtime for `.vanim` outputs.
- [`vector_animations_codec`](https://pub.dev/packages/vector_animations_codec): Shared `.vanim` and `.vgpu` binary codec.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` outputs.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for `.frag` outputs.

Format support is partial across SVG/SMIL, Lottie, SVGA, and Rive, and each backend has specific feature limits. See the [repository Limitations](https://github.com/zanderso/vector_animations#limitations) for details.
