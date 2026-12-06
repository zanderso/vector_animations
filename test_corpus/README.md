# Multi-Format Test Corpus

Conformance and stress-testing source assets organized by format and feature family, consumed by compiler, runtime, and pixel-parity test suites:

- **`dotlottie/`**: dotLottie v1 and v2 `.lottie` / `.tgs` archives (multi-animation manifests, themes, embedded rasters, state machines).
- **`gaps/`**: Targeted edge-case reproducers covering historical feature gaps across formats.
- **`lottie/`**: Real-world and synthetic Lottie JSON animations.
- **`lottie_test_files/`**: Lottie specification conformance test cases (`data/`) and helper utilities (`tools/`).
- **`rive/`**: Rive v7 `.riv` files testing state machines, bones/skins, constraints, text, meshes, and multi-artboard files.
- **`svg/`**: General animated and static SVG assets.
- **`svg_css/`**: CSS `@keyframes`, `var()`, pseudo-class, and filter conformance SVGs (plus browser reference snapshots).
- **`svg_smil/`**: SMIL `<animate>`, `<animateTransform>`, `<animateMotion>`, and `<set>` conformance SVGs (plus Chrome reference snapshots).
- **`svga/`**: SVGA 1.x and 2.0 `.svga` animations (hybrid bitmap/vector sprites, dynamic masks, matte keys, shapes).
