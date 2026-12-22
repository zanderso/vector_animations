## 0.1.1

 - Graduate package to a stable release. See pre-releases prior to this version for changelog entries.

## 0.1.1-dev.0

 - **FEAT**(svg): emit shared precompositions for repeated <use> elements and add Qwen-SVG Lilac example ([#12](https://github.com/zanderso/vector_animations/issues/12)). ([32d1e6ed](https://github.com/zanderso/vector_animations/commit/32d1e6edb6bd8747091fcb90fe95ef1845451d31))
 - **FEAT**(text): support SVG paint-order on text and add Qwen-SVG Spring Dawn example ([#11](https://github.com/zanderso/vector_animations/issues/11)). ([1c67aa1b](https://github.com/zanderso/vector_animations/commit/1c67aa1b4b1eb1ffc9731800fd6c82787f0c474e))
 - **FEAT**(svg): support CSS d: path() animations and add Qwen-SVG examples ([#10](https://github.com/zanderso/vector_animations/issues/10)). ([c3c5b485](https://github.com/zanderso/vector_animations/commit/c3c5b485e8402372295c62a3860a6ba1a6990439))

## 0.1.0

- Initial release of `vector_animations` unified VANIM Flutter runtime, `VectorAnimation` widget, `VectorAnimationController`, `VectorAnimationControls`, `AnimationEvaluator`, `AnimationRenderer`, and `ViewModelRuntime`.
- Added Flutter Web portability (conditional zlib and file loader imports), ref-counted `CompiledAnimation` sharing, deterministic native resource disposal, GLSL local-space matte/tint shaders, and hot-path evaluation/save-elision/trim-cache optimizations.
