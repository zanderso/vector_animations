# vector_animations

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations` compiles **Animated SVG**, **Lottie JSON**, **dotLottie**, **SVGA**, and **Rive** assets ahead of time. The suite provides a compact binary codec and Flutter runtimes for mobile, desktop, and Web.

## When to Use vector_animations

Choose `vector_animations` to reduce the binary size of your app, and the load latency of your animations.

- **One Canvas and Impeller runtime**: Play Animated SVG, Lottie, dotLottie, SVGA, and Rive through one pure-Dart renderer with direct widget compositing and optional audio.
- **Smaller binaries and assets**: Remove native runtimes from you APK. Shrink assets by 15%–94%.
- **Faster cold loads**: Ahead-of-time compilation removes runtime XML, JSON, CSS, Protobuf, and ZIP parsing, cutting cold asset load times by 2.6×–18×.
- **Opt-in GPU and GLSL backends**: Compile the same source assets to GLSL fragment shaders or to use `flutter_gpu` when scenes benefit from GPU compute or single-draw-call shaders.


See [Benchmarks and Measured Results](#benchmarks-and-measured-results) below for the full per-format numbers and caveats.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Packages

| Package | Role |
| :--- | :--- |
| [`vector_animations`](vector_animations/README.md) | Unified Flutter Canvas/Impeller runtime, `VectorAnimation` widget, controller, state machine and ViewModel engine, skeletal skinning, live constraints, and dynamic Flexbox layout. |
| [`vector_animations_compiler`](vector_animations_compiler/README.md) | Pure-Dart AOT compiler, multi-pass optimizer, automatic `BackendSelector`, CLI, and **Flutter build-time asset transformer** (`dev_dependencies`). |
| [`vector_animations_codec`](vector_animations_codec/README.md) | Pure-Dart binary encoder, decoder, and immutable data model for `.vanim` and `.vgpu` streams. |
| [`vector_animations_gpu`](vector_animations_gpu/README.md) | Opt-in Flutter GPU (`package:flutter_gpu`) compute + 4× MSAA runtime for `.vgpu` animations. |
| [`vector_animations_glsl`](vector_animations_glsl/README.md) | Opt-in Flutter `ui.FragmentProgram` runtime for single-draw-call `.frag` GLSL animations. |

## Typical Usage

Add `vector_animations` to `dependencies` and `vector_animations_compiler` to `dev_dependencies`. Configure the asset transformer in `pubspec.yaml`:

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

Load any transformed animation with its original source path:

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

See [`vector_animations/examples/basic`](vector_animations/examples/basic/README.md) for a minimal example covering all five source formats.

## Benchmarks and Measured Results

The table below summarizes single-format Android arm64 release benchmarks (6 assets per app, median of 3 runs) and compiled sizes across our 134-file gallery corpus:

| Format (Android arm64 benchmark, 6 assets) | Canonical APK | VANIM APK | Canonical Load | VANIM Load | Gallery Size (`--optimize=size`) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Rive (`.riv`)** | 37.7 MB | 15.9 MB (-58%) | 145–153 ms | 25–29 ms | -65% (37 files) |
| **Lottie JSON** | 26.9 MB | 15.9 MB (-41%) | 560 ms | 29–91 ms | -94% (52 files) |
| **dotLottie (`.lottie`)** | 26.9 MB | 15.9 MB (-41%) | 535 ms | 112 ms | -92% `.lottie` / -30% `.tgs` |
| **SVGA** | 16.4 MB | 15.9 MB (-3%) | 260 ms | 98 ms | -15% (17 files) |
| **Animated SVG** | 15.5 MB | 15.8 MB (+2%) | 310 ms | 17 ms | -82% (24 files) |

- **Native library overhead**: Replacing `rive` removes `librive_native.so` (7.68 MB on `arm64-v8a`, or 22.5 MB across 3 ABIs) while adding 0.72 MB to `libapp.so`. Replacing `dotlottie_flutter` removes 3.96 MB of `arm64-v8a` native libraries (11.2 MB across 3 ABIs). For SVG-only apps against `vector_graphics`, APK size is comparable.
- **Cold asset loading**: Ahead-of-time compilation removes runtime XML, JSON, CSS, Protobuf, and ZIP parsing plus native engine init. SVG drops from 310 ms to 17 ms (18× faster), and Lottie drops from 560 ms to 29–91 ms (6×–19× faster). dotLottie drops from 535 ms to 112 ms (4.8× faster), and Rive drops from 145–153 ms plus native init to 25–29 ms (~5× faster). SVGA drops from 260 ms to 98 ms (2.6× faster).
- **Compiled asset sizes**: Across the 134-file gallery corpus (`--optimize=size`), Lottie JSON shrinks from 2.61 MB to 148 KB (-94%). dotLottie shrinks from 699 KB to 55 KB (-92%), and Animated SVG shrinks from 323 KB to 57 KB (-82%). Rive `.riv` shrinks from 31.3 MB to 10.9 MB (-65%), and SVGA shrinks from 852 KB to 724 KB (-15%). In the Lottie benchmark APK, compiled VANIM assets are 42% smaller than zip-deflated JSON (77 KB vs. 133 KB).
- **Interactive features and optional audio**: VANIM supports Rive State Machines, ViewModels, DataBindings, converter chains, skeletal skinning, live IK/FollowPath constraints, and dynamic Flexbox text reflow. It also supports dotLottie v2 themes and state machines, plus optional audio cues through `VectorAnimationAudioDelegate` (for example backed by `flutter_soloud` or `just_audio`).

> Benchmark APK numbers compare single-format apps in [`vector_animations/benchmarks/`](vector_animations/benchmarks/README.md). Actual savings depend on target ABI splitting and embedded raster or audio content.

## Limitations

`vector_animations` covers most real-world vector animations, but the pipeline and backends include several limits:

- **Ahead-of-time compilation**: `vector_animations` decodes compiled `.vanim` binaries rather than raw `.svg`, `.json`, `.lottie`, `.svga`, or `.riv` files. To load arbitrary user-supplied source animations at runtime, compile them beforehand or bundle `vector_animations_compiler`.
- **Format-specific limits (VANIM and all backends)**:
  - **Rive**: Requires `.riv` v7 or newer. Does not support embedded Luau scripts or Rive vector feathering.
  - **Lottie and dotLottie**: Does not support After Effects JavaScript expressions or full 3D camera projection layers (uses a 2D + Z-rotation fallback).
  - **Animated SVG**: Does not support embedded JavaScript, `<foreignObject>`, or interactive CSS pseudo-classes such as `:hover`. Supports blur, drop-shadow, and color-matrix effects rather than arbitrary `<filter>` chains.
  - **Audio playback**: Playing embedded audio assets and timed or event cues in Rive, Lottie, and SVGA requires an app-supplied `VectorAnimationAudioDelegate`. Without a delegate, the runtime skips audio playback. See the gallery app for an example that uses `flutter_soloud`.
- **Flutter GPU backend (`vector_animations_gpu` / `.vgpu`)**:
  - Requires Flutter `>=3.51.0-0.1.pre`, experimental `package:flutter_gpu`, and Impeller on native platforms. Does not run on Flutter Web or Skia, and requires platform manifest flags (`FLTEnableFlutterGPU` or `EnableFlutterGPU`).
  - Does not support text nodes, pointer hit-test listeners, or Rive ViewModels, `DataBindings`, and `ArtboardLists`. Also omits live nested StateMachines, live runtime constraints (IK, `FollowPath`, Joystick), and nested, clipped, or non-W3C blend modes. The compiler's backend auto-selector chooses the conventional runtime instead for animations that use these features.
- **GLSL fragment shader backend (`vector_animations_glsl` / `.frag`)**:
  - Fits small, simple, non-interactive vector animations such as icons, loaders, and short loops. Large shaders can increase per-pixel fragment cost.
  - Requires Impeller because generated shaders use GLSL 460 array initializers that Skia SkSL does not support. Compile `.frag` files with the CLI and list them under `flutter: shaders:` because Flutter does not support asset transformers there.
  - Does not support interactivity (StateMachines, listeners, ViewModels), text, embedded raster images, or skeletal skinning, bones, and solos. Also omits track mattes, offscreen effects (blur, drop-shadow, tint, color matrix), dynamic precomp `timeRemap`, animated `roundCorners` or `repeater.copies`, and sweep gradients.

## Repository Layout

- [`docs/`](docs/README.md) — Architecture and specification documents (`IR.md`, `CODEC.md`, `OPTIMIZATIONS.md`, `GPU.md`, `GLSL.md`).
- [`vector_animations/`](vector_animations/README.md) — Core Flutter runtime package, [`examples/`](vector_animations/examples/README.md), and standalone [`benchmarks/`](vector_animations/benchmarks/README.md).
- [`vector_animations_codec/`](vector_animations_codec/README.md) — Pure-Dart `.vanim` and `.vgpu` binary codec.
- [`vector_animations_compiler/`](vector_animations_compiler/README.md) — Frontends, optimizer, backends, CLI, and Flutter asset transformer.
- [`vector_animations_gpu/`](vector_animations_gpu/README.md) — Opt-in Flutter GPU compute + MSAA runtime.
- [`vector_animations_glsl/`](vector_animations_glsl/README.md) — Opt-in GLSL `FragmentProgram` runtime.
- [`test_corpus/`](test_corpus/README.md) — Multi-format regression and visual parity test fixtures.
- [`pubspec.yaml`](pubspec.yaml) — Root Dart Pub Workspace and [Melos](https://pub.dev/packages/melos) config linking all 34 packages, examples, and benchmarks.

## Monorepo Development (Melos)

This repository uses Dart Pub Workspaces with **Melos** (configured under `melos:` in root [`pubspec.yaml`](pubspec.yaml)):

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
