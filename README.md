# vector_animations

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

A unified ahead-of-time compiler, compact binary codec, and Flutter runtime suite for playing **Animated SVG (SMIL & CSS)**, **Lottie JSON**, **dotLottie (`.lottie` / `.tgs`)**, **SVGA 1.x/2.0**, and **Rive (`.riv` v7+)** animations across mobile, desktop, and Web.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Packages

| Package | Role |
| :--- | :--- |
| [`vector_animations`](vector_animations/README.md) | Unified Flutter Canvas/Impeller runtime, `VectorAnimation` widget, controller, state machine & ViewModel engine, skeletal skinning, live constraints, and dynamic Flexbox layout. |
| [`vector_animations_compiler`](vector_animations_compiler/README.md) | Pure-Dart AOT compiler, multi-pass optimizer, automatic `BackendSelector`, CLI, and **Flutter build-time asset transformer** (`dev_dependencies`). |
| [`vector_animations_codec`](vector_animations_codec/README.md) | Pure-Dart hardened binary encoder/decoder and immutable data model for `.vanim` and `.vgpu` streams. |
| [`vector_animations_gpu`](vector_animations_gpu/README.md) | Opt-in Flutter GPU (`package:flutter_gpu`) compute + 4× MSAA runtime for `.vgpu` animations. |
| [`vector_animations_glsl`](vector_animations_glsl/README.md) | Opt-in Flutter `ui.FragmentProgram` runtime for single-draw-call `.frag` GLSL animations. |

## Why `vector_animations`?

Compared to bundling separate format-specific Flutter animation packages (`dotlottie_flutter`, `rive`, `flutter_svga`, `lottie`, `vector_graphics`), `vector_animations` offers several structural advantages:

- **One lightweight runtime for five formats**: Replace multiple per-format parsers and runtimes with a single unified Canvas/Impeller renderer—dramatically reducing app binary size and maintenance surface when an app mixes SVG, Lottie, dotLottie, SVGA, and Rive assets.
- **Zero runtime parsing & zero compiler bloat**: `vector_animations_compiler` integrates directly as a Flutter build-time asset transformer under `dev_dependencies`. XML, JSON, CSS, Protobuf, ZIP, and SVG path strings are lowered and optimized during `flutter build`, so release APKs, IPAs, and desktop bundles contain only compact binary assets and zero parser/compiler code.
- **No native SDK or PlatformView overhead**: Unlike native C++/Rust engine wrappers or PlatformView-based players, `vector_animations` renders directly onto Flutter's `Canvas` (Impeller/Skia). Animations clip, mask, transform, and composite seamlessly with Flutter widgets, avoid native `.so`/`.xcframework` binary bloat, and run out of the box on **Flutter Web**.
- **Configurable size vs. speed optimization**: Choose `size`, `balanced`, or `speed` optimization profiles to trade off `fp16`/delta/zlib compression against zero-inflate cold start, `saveLayer` elimination, static-subtree `ui.Picture` caching, and fast cubic-easing LUTs.
- **Opt-in GPU acceleration when you need it**: For scenes that benefit from GPU compute evaluation or single-draw-call fragment shaders, compile the exact same source assets to `.vgpu` (`vector_animations_gpu`) or `.frag` (`vector_animations_glsl`), or let `BackendSelector` (`--output-format=auto`) pick the best backend automatically.
- **Deep interactive fidelity**: First-class support for Rive State Machines, ViewModels, DataBindings, converter chains, skeletal skinning, live IK/FollowPath constraints, dynamic Flexbox text reflow, and dotLottie v2 themes and state machines.

## Limitations

While `vector_animations` covers the vast majority of real-world vector animations, there are several intentional and current limitations across the pipeline and backends:

- **Ahead-of-time compilation required**: The runtime (`vector_animations`) decodes compiled `.vanim` binaries rather than raw `.svg`/`.json`/`.lottie`/`.svga`/`.riv` files. Dynamic loading of arbitrary user-supplied source animations at runtime requires compiling them beforehand (or explicitly bundling `vector_animations_compiler`).
- **Format-specific gaps (VANIM / all backends)**:
  - **Rive**: Requires `.riv` v7+; embedded **Luau scripts** and **audio** assets are not supported, and Rive-specific vector feathering is not natively reproduced.
  - **Lottie / dotLottie**: After Effects JavaScript **expressions**, full **3D camera/projection layers** (only 2D + Z-rotation fallback), and **audio** layers are not supported.
  - **SVGA**: Embedded **audio** tracks (`AudioEntity`) are ignored; only visual bitmap and vector layers are played.
  - **Animated SVG**: No embedded JavaScript, `<foreignObject>`, interactive CSS pseudo-classes (e.g., `:hover`), or arbitrary SVG `<filter>` chains beyond standard blur, drop-shadow, and color-matrix effects.
- **Flutter GPU backend (`vector_animations_gpu` / `.vgpu`)**:
  - Relies on Flutter's experimental `package:flutter_gpu` and Impeller (unavailable on Flutter Web or Skia) and requires platform manifest opt-in (`FLTEnableFlutterGPU` / `EnableFlutterGPU`).
  - Does not support text nodes, pointer hit-test listeners, Rive ViewModels/`DataBindings`/`ArtboardLists`, live nested StateMachines, live runtime constraints (IK/`FollowPath`/Joystick), or nested/clipped/non-W3C blend modes (`BackendSelector` automatically falls back to VANIM for these).
- **GLSL fragment shader backend (`vector_animations_glsl` / `.frag`)**:
  - Best suited only to **small, simple, non-interactive vector animations** (icons, loaders, lightweight loops); large shaders cause long `impellerc` build times and high per-pixel fragment cost.
  - Requires **Impeller** (generated shaders use GLSL 460 array initializers incompatible with Skia's SkSL) and must be compiled via the CLI and declared under `flutter: shaders:` (Flutter does not support asset transformers on `flutter: shaders:`).
  - Does not support interactivity (StateMachines, listeners, ViewModels), text, embedded raster images, skeletal skinning/bones/solos, track mattes, offscreen effects (blur/drop-shadow/tint/color matrix), dynamic precomp `timeRemap`, animated `roundCorners`/`repeater.copies`, or sweep gradients.

## Typical Usage

Add `vector_animations` to `dependencies` and `vector_animations_compiler` to `dev_dependencies`, then configure the asset transformer in `pubspec.yaml`:

```yaml
dependencies:
  flutter:
    sdk: flutter
  vector_animations: ^0.1.0

dev_dependencies:
  vector_animations_compiler: ^0.1.0

flutter:
  assets:
    # Automatically compiles .svg, .json, .lottie, .tgs, .svga, and .riv files
    # into optimized VANIM binaries at build time:
    - path: assets/animations/
      transformers:
        - package: vector_animations_compiler
          args: ['--optimize=size']
```

Load any transformed animation using its original source path:

```dart
import 'package:flutter/material.dart';
import 'package:vector_animations/vector_animations.dart';

class HeroAnimation extends StatelessWidget {
  const HeroAnimation({super.key});

  @override
  Widget build(BuildContext context) {
    return VectorAnimation.asset(
      'assets/animations/hero.riv',
      autoPlay: true,
      loopMode: AnimationLoopMode.loop,
      fit: BoxFit.contain,
    );
  }
}
```

See [`vector_animations/examples/basic`](vector_animations/examples/basic/README.md) for a complete minimal example covering all five source formats.

## Repository Layout

- [`docs/`](docs/README.md) — Architecture and specification documents (`IR.md`, `CODEC.md`, `OPTIMIZATIONS.md`, `GPU.md`, `GLSL.md`).
- [`vector_animations/`](vector_animations/README.md) — Core Flutter runtime package, [`examples/`](vector_animations/examples/README.md), and standalone [`benchmarks/`](vector_animations/benchmarks/README.md).
- [`vector_animations_codec/`](vector_animations_codec/README.md) — Pure-Dart `.vanim` and `.vgpu` binary codec.
- [`vector_animations_compiler/`](vector_animations_compiler/README.md) — Frontends, optimizer, backends, CLI, and Flutter asset transformer.
- [`vector_animations_gpu/`](vector_animations_gpu/README.md) — Opt-in Flutter GPU compute + MSAA runtime.
- [`vector_animations_glsl/`](vector_animations_glsl/README.md) — Opt-in GLSL `FragmentProgram` runtime.
- [`test_corpus/`](test_corpus/README.md) & [`rive_marketplace/`](rive_marketplace/README.md) — Multi-format regression and visual parity test fixtures.
- [`pubspec.yaml`](pubspec.yaml) — Root Dart Pub Workspace & [Melos](https://pub.dev/packages/melos) configuration linking all 34 packages, examples, the benchmark CLI driver, and standalone benchmark apps.

## Monorepo Development (Melos)

This repository uses Dart Pub Workspaces managed with **Melos** (configured under `melos:` in root [`pubspec.yaml`](pubspec.yaml)):

```sh
# Resolve dependencies and bootstrap all 34 workspace packages
flutter pub get
dart run melos bootstrap

# List all workspace packages or available scripts
dart run melos list
dart run melos run --list

# Static analysis across all Dart & Flutter packages, examples, and benchmarks
dart run melos run analyze

# Run all Dart & Flutter test suites
dart run melos run test

# Audit compiled gallery asset sizes or run macOS/Android benchmarks
dart run melos run audit-sizes
dart run melos run bench-macos
```
