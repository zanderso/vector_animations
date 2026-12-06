# vector_animations_codec

Pure-Dart binary encoder, decoder, and immutable data model for the VANIM (`.vanim`) and Flutter GPU (`.vgpu`) vector animation formats.

## Highlights

- **Zero Flutter dependencies**: Runs in pure Dart CLI tools, servers, build hooks, and Flutter Web (conditional `dart:io` vs `package:archive` zlib decompression).
- **Hardened binary decoding**: Bounds-checked varuint/fp16/float-list readers, validated enum decoding across all tables, allocation caps, RFC 1950 zlib verification, and section-ordering checks.
- **Compact encoding**: Supports delta-encoded float lists, half-precision (`fp16`) path/keyframe quantization with automatic float32 overflow fallback, and raw image/compressed font binary trailers.
