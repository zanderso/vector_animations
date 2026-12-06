# vector_animations_glsl

Opt-in Flutter `ui.FragmentProgram` runtime and widget package for rendering vector animations compiled to custom GLSL `.frag` shaders via `GlslShaderBackend`.

## Highlights

- **Minimal CPU overhead**: Renders an entire compiled vector animation in a single `canvas.drawRect` draw call with 4 uniforms (`uSize.xy`, `uFrame`, `uDpr`).
- **Safe native resource management**: Caches and deterministically disposes a single `ui.FragmentShader` per painter/widget instance with async load-generation guards on asset swaps.
- **Flexible widget API**: Supports `VectorAnimationShader.asset(...)` and `.program(...)`, external `VectorAnimationController` synchronization, `BoxFit`, `Alignment`, `designSize`, `placeholderBuilder`, and `errorBuilder`.
