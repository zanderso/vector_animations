// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Common binary codec for animated vector graphics (VANIM format).
///
/// Provides the `VectorAnimationsCodec`, low-level binary buffers, IEEE 754
/// fp16 quantization, and the immutable `VectorAnimationData` scene, timeline,
/// and state-machine model shared between `vector_animations_compiler` and
/// `vector_animations`.
library;

export 'src/buffer.dart';
export 'src/codec.dart';
export 'src/constants.dart';
export 'src/fp16.dart';
export 'src/model.dart';
export 'src/vgpu_format.dart';
export 'src/view_model_model.dart';
