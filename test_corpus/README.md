# Multi-Format Test Corpus

This directory stores conformance and stress-test source assets by format and feature family. The compiler, runtime, and pixel-parity test suites use these assets:

- **`dotlottie/`**: dotLottie v1 and v2 `.lottie` and `.tgs` archives with multi-animation manifests, themes, embedded rasters, and state machines.
- **`gaps/`**: Edge-case reproducers for historical feature gaps across formats.
- **`lottie/`**: Real-world and synthetic Lottie JSON animations.
- **`lottie_test_files/`**: Conformance test cases for the Lottie specification (`data/`) and helper tools (`tools/`).
- **`rive/`**: Rive v7 `.riv` files that test state machines, bones and skins, constraints, text, meshes, and multiple artboards.
- **`svg/`**: General animated and static SVG assets.
- **`svg_css/`**: Conformance SVGs for CSS `@keyframes`, `var()`, pseudo-classes, and filters, with browser reference snapshots.
- **`svg_smil/`**: Conformance SVGs for SMIL `<animate>`, `<animateTransform>`, `<animateMotion>`, and `<set>`, with Chrome reference snapshots.
- **`svga/`**: SVGA 1.x and 2.0 `.svga` animations with hybrid bitmap/vector sprites, dynamic masks, matte keys, and shapes.
