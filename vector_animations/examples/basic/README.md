# `vector_animations` Basic Example (Flutter Asset Transformer)

Minimal Flutter app demonstrating the recommended end-user setup: raw `.svg`, `.json` (Lottie), `.lottie` (dotLottie), `.svga`, and `.riv` (Rive) source files are compiled automatically at build time into `.vanim` (and `.vgpu`) binaries via `vector_animations_compiler` configured under `dev_dependencies` and `flutter: assets: transformers:`.

Because `vector_animations_compiler` is only a `dev_dependency`, zero compiler or parser code is linked into release builds.

## Running & Testing

```sh
cd vector_animations/examples/basic
flutter pub get
flutter test --enable-impeller
```
