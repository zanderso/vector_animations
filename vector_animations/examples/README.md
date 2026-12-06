# `vector_animations` Example Apps

Two Flutter applications demonstrating `vector_animations`:

- **[`basic/`](basic/README.md)**: Minimal, idiomatic end-user app using `vector_animations_compiler` as a `dev_dependencies` Flutter build-time asset transformer across all five supported source formats (`.svg`, `.json`, `.lottie`, `.svga`, `.riv`), `--optimize=size`, and `--output-format=flutter_gpu`.
- **[`gallery/`](gallery/README.md)**: Comprehensive desktop/mobile showcase, side-by-side renderer comparator (Canonical vs. VANIM `none`/`size`/`balanced`/`speed` vs. Flutter GPU vs. GLSL), interactive Rive State Machine / ViewModel inspector, and pixel-conformance test harness.
