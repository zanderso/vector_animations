## 0.1.1+1

 - Graduate package to a stable release. See pre-releases prior to this version for changelog entries.

## 0.1.1-dev.0+1

 - Update a dependency to the latest release.

## 0.1.1

- Updated the minimum Flutter SDK constraint to `>=3.51.0-0.1.pre` to match the `package:flutter_gpu` compute shader and `storageBuffers` APIs used by this package.
- Documented the Flutter SDK version requirement in `README.md`.

## 0.1.0

- Initial release of `vector_animations_gpu` with `FlutterGpuAnimation`, `FlutterGpuRenderer`, `FlutterGpuPipelineCache`, and `FlutterGpuAnimationWidget.asset`/`.memory`.
- Includes `assets/vector_gpu.shaderbundle` (Metal, Vulkan, OpenGL ES, OpenGL Desktop), `BoxFit`/`Alignment`/`pingPong` support, explicit `dispose()`, CPU compute fallback, and `tool/build_shader_bundle.dart`.
