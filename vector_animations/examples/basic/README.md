# `vector_animations` Basic Example (Flutter Asset Transformer)

This minimal Flutter app demonstrates the recommended setup for end users. At build time, `vector_animations_compiler` compiles raw `.svg`, `.json` (Lottie), `.lottie` (dotLottie), `.svga`, and `.riv` (Rive) source files into `.vanim` (and `.vgpu`) binaries. The app configures `vector_animations_compiler` under `dev_dependencies` and `flutter: assets: transformers:`.

Because `vector_animations_compiler` is only a `dev_dependency`, the build links zero compiler or parser code into release builds.

## Run and Test

```sh
cd vector_animations/examples/basic
flutter pub get
flutter test --enable-impeller
```
