# vector_animations_codec

[![CI](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml/badge.svg)](https://github.com/zanderso/vector_animations/actions/workflows/ci.yml)

`vector_animations_codec` provides a pure-Dart binary encoder, decoder, and immutable data model for VANIM (`.vanim`) and Flutter GPU (`.vgpu`) animation streams.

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
