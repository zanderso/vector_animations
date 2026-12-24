# vector_animations

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations` compiles **Animated SVG (SMIL and CSS)**, **Lottie JSON**, **dotLottie (`.lottie` and `.tgs`)**, **SVGA 1.x/2.0**, and **Rive (`.riv` v7+)** assets ahead of time. The suite provides a compact binary codec and Flutter runtimes for mobile, desktop, and Web.

## When to Use vector_animations

Choose `vector_animations` when your Flutter app matches one or more of these needs:

- Your app mixes multiple formats (Animated SVG, Lottie, dotLottie, SVGA, or Rive) and benefits from one shared renderer.
- Your app wants to avoid native C++ or Rust engine SDK binaries and PlatformView compositing limits.
- Your app targets Flutter Web alongside Android, iOS, macOS, Linux, and Windows.
- Your app wants ahead-of-time compilation with zero runtime XML, JSON, CSS, Protobuf, or ZIP parsing.
- Your app wants optional GPU compute (`.vgpu`) or single-draw-call GLSL (`.frag`) rendering from the same source assets.

Using this suite offers these measured benefits across our Android arm64 benchmarks and 134-file gallery corpus:

- **Smaller release binaries (up to 58% smaller APKs)**: Replacing `rive` removes `librive_native.so` (7.68 MB on `arm64-v8a`, or 22.5 MB across 3 ABIs). The Dart runtime adds 0.72 MB to `libapp.so`. Replacing `dotlottie_flutter` removes 3.96 MB of `arm64-v8a` native libraries (11.2 MB across 3 ABIs). In our benchmark APKs, Rive drops from 37.7 MB to 15.9 MB (-58%). Lottie and dotLottie drop from 26.9 MB to 15.9 MB (-41%).
- **Faster cold asset loading (2.6× to 18× faster)**: Ahead-of-time compilation removes runtime XML, JSON, CSS, Protobuf, and ZIP parsing plus native engine init. In our Android arm64 benchmarks (6 assets per app), SVG load time drops from 310 ms to 17 ms (18× faster). Lottie drops from 560 ms to 29–91 ms, and dotLottie drops from 535 ms to 112 ms (4.8× faster). Rive drops from 145–153 ms plus native init to 25–29 ms (~5× faster). SVGA drops from 260 ms to 98 ms (2.6× faster).
- **Smaller compiled assets (up to 94% smaller than raw source)**: Across the 134-file gallery corpus (`--optimize=size`), Lottie JSON shrinks from 2.61 MB to 148 KB (-94%). dotLottie shrinks from 699 KB to 55 KB (-92%), and Animated SVG shrinks from 323 KB to 57 KB (-82%). Rive `.riv` shrinks from 31.3 MB to 10.9 MB (-65%), and SVGA shrinks from 852 KB to 724 KB (-15%). Automatic image, audio, and font optimization also trims embedded media payloads. In the Lottie benchmark APK, compiled VANIM assets are 42% smaller than zip-deflated JSON (77 KB vs. 133 KB).
- **Zero runtime compiler code**: Keep `vector_animations_compiler` in `dev_dependencies` as a Flutter build-time asset transformer. Release builds contain only compiled binary assets and zero source parser or compiler code.
- **Direct Flutter `Canvas` compositing**: Render directly onto Flutter's `Canvas` (Impeller or Skia) without native `.so` or `.xcframework` engine wrappers. Flutter widgets clip, mask, transform, and composite animations directly without PlatformView overhead, including on Flutter Web.
- **Interactive features and optional audio**: Run Rive State Machines, ViewModels, DataBindings, converter chains, skeletal skinning, live IK/FollowPath constraints, and dynamic Flexbox text reflow. Support dotLottie v2 themes and state machines. Play embedded audio assets and timed or event cues in Rive, Lottie, and SVGA through `VectorAnimationAudioDelegate`. Supply an audio backend such as `flutter_soloud` or `just_audio` without adding mandatory audio plugin dependencies.
- **Opt-in GPU and GLSL backends**: Compile the same source assets to `.vgpu` (`vector_animations_gpu`) or `.frag` (`vector_animations_glsl`). You can also let `BackendSelector` (`--output-format=auto`) select a backend per asset.

| Format (Android arm64 benchmark, 6 assets) | Canonical APK | VANIM APK | Canonical Load | VANIM Load | Gallery Size (`--optimize=size`) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Rive (`.riv`)** | 37.7 MB | 15.9 MB (-58%) | 145–153 ms | 25–29 ms | -65% (37 files) |
| **Lottie JSON** | 26.9 MB | 15.9 MB (-41%) | 560 ms | 29–91 ms | -94% (52 files) |
| **dotLottie (`.lottie`)** | 26.9 MB | 15.9 MB (-41%) | 535 ms | 112 ms | -92% `.lottie` / -30% `.tgs` |
| **SVGA** | 16.4 MB | 15.9 MB (-3%) | 260 ms | 98 ms | -15% (17 files) |
| **Animated SVG** | 15.5 MB | 15.8 MB (+2%) | 310 ms | 17 ms | -82% (24 files) |

> Benchmark APK numbers compare single-format apps in [`vector_animations/benchmarks/`](vector_animations/benchmarks/README.md) (median of 3 Android arm64 runs). Actual savings depend on target ABI splitting and embedded raster or audio content.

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

## Limitations

`vector_animations` covers most real-world vector animations, but the pipeline and backends include several limits:

- **Ahead-of-time compilation**: `vector_animations` decodes compiled `.vanim` binaries rather than raw `.svg`, `.json`, `.lottie`, `.svga`, or `.riv` files. To load arbitrary user-supplied source animations at runtime, compile them beforehand or bundle `vector_animations_compiler`.
- **Format-specific limits (VANIM and all backends)**:
  - **Rive**: Requires `.riv` v7 or newer. Does not support embedded Luau scripts or Rive vector feathering.
  - **Lottie and dotLottie**: Does not support After Effects JavaScript expressions or full 3D camera projection layers (uses a 2D + Z-rotation fallback).
  - **Animated SVG**: Does not support embedded JavaScript, `<foreignObject>`, or interactive CSS pseudo-classes such as `:hover`. Supports blur, drop-shadow, and color-matrix effects rather than arbitrary `<filter>` chains.
  - **Audio playback**: Playing embedded audio assets and timed or event cues in Rive, Lottie, and SVGA requires an app-supplied `VectorAnimationAudioDelegate`. Without a delegate, the runtime skips audio playback.
- **Flutter GPU backend (`vector_animations_gpu` / `.vgpu`)**:
  - Requires Flutter `>=3.51.0-0.1.pre`, experimental `package:flutter_gpu`, and Impeller on native platforms. Does not run on Flutter Web or Skia, and requires platform manifest flags (`FLTEnableFlutterGPU` or `EnableFlutterGPU`).
  - Does not support text nodes, pointer hit-test listeners, or Rive ViewModels, `DataBindings`, and `ArtboardLists`. Also omits live nested StateMachines, live runtime constraints (IK, `FollowPath`, Joystick), and nested, clipped, or non-W3C blend modes. `BackendSelector` selects VANIM instead for animations that use these features.
- **GLSL fragment shader backend (`vector_animations_glsl` / `.frag`)**:
  - Fits small, simple, non-interactive vector animations such as icons, loaders, and short loops. Large shaders can increase `impellerc` build time and per-pixel fragment cost.
  - Requires Impeller because generated shaders use GLSL 460 array initializers that Skia SkSL does not support. Compile `.frag` files with the CLI and list them under `flutter: shaders:` because Flutter does not support asset transformers there.
  - Does not support interactivity (StateMachines, listeners, ViewModels), text, embedded raster images, or skeletal skinning, bones, and solos. Also omits track mattes, offscreen effects (blur, drop-shadow, tint, color matrix), dynamic precomp `timeRemap`, animated `roundCorners` or `repeater.copies`, and sweep gradients.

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

## Repository Layout

- [`docs/`](docs/README.md) — Architecture and specification documents (`IR.md`, `CODEC.md`, `OPTIMIZATIONS.md`, `GPU.md`, `GLSL.md`).
- [`vector_animations/`](vector_animations/README.md) — Core Flutter runtime package, [`examples/`](vector_animations/examples/README.md), and standalone [`benchmarks/`](vector_animations/benchmarks/README.md).
- [`vector_animations_codec/`](vector_animations_codec/README.md) — Pure-Dart `.vanim` and `.vgpu` binary codec.
- [`vector_animations_compiler/`](vector_animations_compiler/README.md) — Frontends, optimizer, backends, CLI, and Flutter asset transformer.
- [`vector_animations_gpu/`](vector_animations_gpu/README.md) — Opt-in Flutter GPU compute + MSAA runtime.
- [`vector_animations_glsl/`](vector_animations_glsl/README.md) — Opt-in GLSL `FragmentProgram` runtime.
- [`test_corpus/`](test_corpus/README.md) & [`rive_marketplace/`](rive_marketplace/README.md) — Multi-format regression and visual parity test fixtures.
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
