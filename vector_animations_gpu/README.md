# vector_animations_gpu

Opt-in Flutter GPU (`package:flutter_gpu`) runtime and widget package for rendering ahead-of-time tessellated `.vgpu` vector animations with GPU compute evaluation and 4× MSAA rasterization.

## Highlights

- **Shared multi-backend shader bundle**: Ships `assets/vector_gpu.shaderbundle` (Metal, Vulkan, OpenGL ES, OpenGL Desktop) plus `tool/build_shader_bundle.dart` for rebuilding shaders across host platforms.
- **Build-time asset transformation**: Configure `vector_animations_compiler` in `dev_dependencies` with `args: ['--output-format=flutter_gpu']` to compile source `.svg`, `.json`, `.lottie`, `.svga`, and `.riv` files into `.vgpu` binaries automatically at build time.
- **Widget & controller parity**: `FlutterGpuAnimationWidget.asset(...)` and `.memory(...)` supporting `BoxFit`, `Alignment`, `AnimationLoopMode.pingPong`, `placeholderBuilder`, `errorBuilder`, `onRendererReady`, and `onStateMachineReady`.
- **Deterministic lifecycle & fallback**: Explicit `dispose()` on `FlutterGpuAnimation`, `FlutterGpuRenderer`, and `FlutterGpuPipelineCache`, plus CPU host-buffer evaluation fallback when GPU compute shaders are unavailable.

## Quick Start

```yaml
dependencies:
  flutter:
    sdk: flutter
  vector_animations_gpu: ^0.1.0

dev_dependencies:
  vector_animations_compiler: ^0.1.0

flutter:
  assets:
    - path: assets/animations/
      transformers:
        - package: vector_animations_compiler
          args: ['--output-format=flutter_gpu']
```

```dart
FlutterGpuAnimationWidget.asset(
  'assets/animations/hero.json',
  autoplay: true,
  loop: true,
  fit: BoxFit.contain,
)
```
