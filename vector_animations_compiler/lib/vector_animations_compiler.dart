// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Compiler and optimizer translating Animated SVG, SVGA 2.0, Lottie, and Rive
/// animations into VANIM binary assets.
library;

export 'package:vector_animations_codec/vector_animations_codec.dart';

export 'src/backend/codec_emitter.dart';
export 'src/backend/flutter_gpu_backend.dart';
export 'src/backend/glsl_shader_backend.dart';
export 'src/backend_selector.dart';
export 'src/compiler.dart';
export 'src/frontends/lottie_frontend.dart';
export 'src/frontends/rive_frontend.dart';
export 'src/frontends/svg_frontend.dart';
export 'src/frontends/svga_frontend.dart';
export 'src/ir/ir.dart';
export 'src/ir/path_math.dart';
export 'src/optimizer/media_optimizer.dart';
export 'src/optimizer/optimization_config.dart';
export 'src/optimizer/optimizer.dart';
