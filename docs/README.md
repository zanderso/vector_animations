# Architecture & Specification Docs

This directory contains technical documentation for the `vector_animations` compiler pipeline, binary formats, optimization passes, and GPU/GLSL lowering backends.

| Document | Contents |
| :--- | :--- |
| [`IR.md`](IR.md) | Common Intermediate Representation (`IrDocument`), scene graph, tracks, interactive state machines, ViewModels, live constraints, live Flexbox layout, frontend lowering summary, and `BackendSelector`. |
| [`CODEC.md`](CODEC.md) | Binary specifications for VANIM (`.vanim`, sections `0x01`–`0x16`, header flags, bitmask compression, trailers) and VGPU (`.vgpu`) in `vector_animations_codec`. |
| [`OPTIMIZATIONS.md`](OPTIMIZATIONS.md) | All 12 compiler optimization passes (`IrOptimizer`), `MediaOptimizer` (images, audio, fonts), `size` / `balanced` / `speed` / `none` trade-off matrix, and encoding configuration. |
| [`GPU.md`](GPU.md) | AOT lowering from `IrDocument` to `.vgpu` (`FlutterGpuBackend`), pre-tessellation, GPU compute pipelines (`NodeEval`, `InstanceEval`, `MorphEval`, `SkinEval`), 4× MSAA command tape execution, and CPU fallback in `vector_animations_gpu`. |
| [`GLSL.md`](GLSL.md) | AOT lowering from `IrDocument` to standalone Flutter Impeller GLSL 460 `.frag` shaders (`GlslShaderBackend`), global `const` tables, 8×8 spatial tile grid culling, preamble-hoisted tracks, and `vector_animations_glsl` runtime integration. |
