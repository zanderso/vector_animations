# `vector_animations` Example Apps

This directory contains two Flutter apps that demonstrate `vector_animations`:

- **[`basic/`](basic/README.md)**: A minimal end-user app. It configures `vector_animations_compiler` in `dev_dependencies` as a Flutter asset transformer at build time. It demonstrates all five supported source formats (`.svg`, `.json`, `.lottie`, `.svga`, `.riv`), `--optimize=size`, and `--output-format=flutter_gpu`.
- **[`gallery/`](gallery/README.md)**: A desktop and mobile showcase app. It compares Canonical, VANIM (`none`/`size`/`balanced`/`speed`), Flutter GPU, and GLSL renderers side by side. It includes an interactive inspector for Rive State Machines and ViewModels, and a pixel-conformance test harness.
