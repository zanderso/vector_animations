# vector_animations_codec

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations_codec` provides a pure-Dart binary encoder, decoder, and immutable data model for VANIM (`.vanim`) and Flutter GPU (`.vgpu`) animation streams.

## When to Use vector_animations_codec

Most Flutter apps do not import `vector_animations_codec` directly because `vector_animations`, `vector_animations_gpu`, and `vector_animations_compiler` depend on it automatically. Use this package directly when you build pure-Dart tools, servers, build scripts, or inspection utilities that read or write `.vanim` and `.vgpu` binaries without Flutter.

Using `vector_animations_codec` offers these measured benefits across our gallery corpus and Android arm64 benchmarks:

- **Compact binary storage**: Across the 134-file gallery corpus in `--optimize=size` mode, VANIM shrinks Lottie JSON by 94% (2.61 MB to 148 KB). dotLottie shrinks by 92% (699 KB to 55 KB), and Animated SVG shrinks by 82% (323 KB to 57 KB). Rive `.riv` shrinks by 65% (31.3 MB to 10.9 MB), and SVGA shrinks by 15% (852 KB to 724 KB). The codec uses delta float lists, `fp16` quantization with `float32` overflow fallback, and raw or individually compressed media trailers.
- **Fast binary decoding**: Flat table indexing and uncompressed media trailers avoid runtime text parsing and double decompression. In our Android arm64 benchmarks, decoding 6 compiled assets takes 17–29 ms for SVG, Lottie, and Rive, compared to 145–560 ms with canonical source parsers.
- **Zero Flutter dependency**: Run the codec in pure-Dart CLI tools, servers, build pipelines, and Flutter Web without importing `package:flutter`.
- **Strict binary checks**: Protect decoders with bounds checks, enum range checks, allocation caps, RFC 1950 zlib checks, and section-order checks.
- **Shared immutable model**: Inspect or transform the exact data model that `vector_animations_compiler` writes and the Flutter runtimes decode.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Features

- **No Flutter dependency**: Runs in pure-Dart CLI tools, servers, build tools, and Flutter Web. Uses conditional imports to switch between `dart:io` and `package:archive` for zlib decompression.
- **Checked binary decoding**: Applies bounds checks on varuint, `fp16`, and float-list readers. Enforces enum range checks across tables, allocation caps, RFC 1950 zlib checks, and section-order checks.
- **Compact encoding options**: Supports delta-encoded float lists and half-precision (`fp16`) path and keyframe quantization with `float32` overflow fallback. Supports embedded image, compressed font, and audio binary trailers.

## Usage

```dart
import 'dart:typed_data';
import 'package:vector_animations_codec/vector_animations_codec.dart';

const VectorAnimationsCodec codec = VectorAnimationsCodec();
final VectorAnimationData animation = codec.decode(vanimBytes);
final Uint8List reencoded = codec.encode(animation);
```

Most apps do not construct `VectorAnimationData` manually. Instead, compile source assets with `vector_animations_compiler` and play them with `vector_animations` or `vector_animations_gpu`.

## Related packages

- [`vector_animations`](https://pub.dev/packages/vector_animations): Flutter Canvas/Impeller runtime and widgets for `.vanim` assets.
- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, optimizer, CLI, and Flutter asset transformer.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` assets.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for compiled `.frag` shaders.

See the [repository README](https://github.com/zanderso/vector_animations#limitations) for format coverage and current limitations.
