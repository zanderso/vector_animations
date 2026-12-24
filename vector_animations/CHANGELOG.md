## 0.1.2

 - **FEAT**(compiler): optimize embedded images, audio, and fonts ([#23](https://github.com/zanderso/vector_animations/issues/23)). ([cd427fe6](https://github.com/zanderso/vector_animations/commit/cd427fe6ed1d506cdddfcdd053bc345136bd1165))
 - **FEAT**: package and synchronize VANIM audio with pluggable delegate ([#20](https://github.com/zanderso/vector_animations/issues/20)). ([86342d14](https://github.com/zanderso/vector_animations/commit/86342d1483c0469decbe9eadd4ee2931c3785a3e))
 - **DOCS**: tighten README 'When to Use' sections into executive summaries ([#26](https://github.com/zanderso/vector_animations/issues/26)). ([ad4bf8c0](https://github.com/zanderso/vector_animations/commit/ad4bf8c0c750ccbd896902963b8b9831496d493a))
 - **DOCS**: rewrite READMEs and documentation in ASD-STE100 style ([#22](https://github.com/zanderso/vector_animations/issues/22)). ([c6de462c](https://github.com/zanderso/vector_animations/commit/c6de462c78adc23b5aabfeacae34094caf014447))

## 0.1.1

 - Graduate package to a stable release. See pre-releases prior to this version for changelog entries.

## 0.1.1-dev.0

 - **FEAT**(svg): emit shared precompositions for repeated <use> elements and add Qwen-SVG Lilac example ([#12](https://github.com/zanderso/vector_animations/issues/12)). ([32d1e6ed](https://github.com/zanderso/vector_animations/commit/32d1e6edb6bd8747091fcb90fe95ef1845451d31))
 - **FEAT**(text): support SVG paint-order on text and add Qwen-SVG Spring Dawn example ([#11](https://github.com/zanderso/vector_animations/issues/11)). ([1c67aa1b](https://github.com/zanderso/vector_animations/commit/1c67aa1b4b1eb1ffc9731800fd6c82787f0c474e))
 - **FEAT**(svg): support CSS d: path() animations and add Qwen-SVG examples ([#10](https://github.com/zanderso/vector_animations/issues/10)). ([c3c5b485](https://github.com/zanderso/vector_animations/commit/c3c5b485e8402372295c62a3860a6ba1a6990439))

## 0.1.0

- Initial release of `vector_animations` unified VANIM Flutter runtime, `VectorAnimation` widget, `VectorAnimationController`, `VectorAnimationControls`, `AnimationEvaluator`, `AnimationRenderer`, and `ViewModelRuntime`.
- Added Flutter Web portability (conditional zlib and file loader imports), ref-counted `CompiledAnimation` sharing, deterministic native resource disposal, GLSL local-space matte/tint shaders, and hot-path evaluation/save-elision/trim-cache optimizations.
