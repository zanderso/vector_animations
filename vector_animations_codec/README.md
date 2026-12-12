# vector_animations_codec

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

Pure-Dart binary encoder, decoder, and immutable data model for the VANIM (`.vanim`) and Flutter GPU (`.vgpu`) vector animation formats.

## Screenshots

| Showcase (Rive across backends) | Compare (Lottie across backends) |
| :---: | :---: |
| ![Showcase view rendering a Rive animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/showcase_rive_little_machine.png) | ![Compare view rendering a Lottie animation across VANIM, canonical, Flutter GPU, and GLSL backends](screenshots/compare_lottie_orbital.png) |

## Features

- **No Flutter dependency**: Runs in pure Dart CLI tools, servers, build tools, and Flutter Web (uses conditional imports for `dart:io` vs `package:archive` zlib decompression).
- **Validated binary decoding**: Bounds-checked varuint, fp16, and float-list readers, enum range checks across tables, allocation caps, RFC 1950 zlib verification, and section-ordering validation.
- **Compact encoding options**: Supports delta-encoded float lists, half-precision (`fp16`) path and keyframe quantization with float32 overflow fallback, and embedded image and compressed font binary trailers.

## Usage

```dart
import 'dart:typed_data';
import 'package:vector_animations_codec/vector_animations_codec.dart';

const VectorAnimationsCodec codec = VectorAnimationsCodec();
final VectorAnimationData animation = codec.decode(vanimBytes);
final Uint8List reencoded = codec.encode(animation);
```

Most applications do not construct `VectorAnimationData` manually; instead, source assets are compiled with `vector_animations_compiler` and played with `vector_animations` or `vector_animations_gpu`.

## Related packages

- [`vector_animations`](https://pub.dev/packages/vector_animations): Flutter Canvas/Impeller runtime and widgets for `.vanim` assets.
- [`vector_animations_compiler`](https://pub.dev/packages/vector_animations_compiler): Ahead-of-time compiler, optimizer, CLI, and Flutter asset transformer.
- [`vector_animations_gpu`](https://pub.dev/packages/vector_animations_gpu): Opt-in `package:flutter_gpu` runtime for `.vgpu` assets.
- [`vector_animations_glsl`](https://pub.dev/packages/vector_animations_glsl): Opt-in `ui.FragmentProgram` widget for compiled `.frag` shaders.

See the [repository README](https://github.com/zanderso/vector_animations#limitations) for format coverage and current limitations.
