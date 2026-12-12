// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:vector_animations_codec/vector_animations_codec.dart';

/// Encodes a minimal [VectorAnimationData] document into the VANIM binary
/// format and decodes it back.
void main() {
  const VectorAnimationData source = VectorAnimationData(
    width: 100,
    height: 100,
    fps: 60,
    inPoint: 0,
    outPoint: 60,
    flags: 0,
    strings: <String>['main'],
    images: <ImageAssetData>[],
    geometries: <GeometryData>[],
    shaders: <ShaderData>[],
    paints: <PaintData>[],
    textConfigs: <TextConfigData>[],
    effects: <EffectData>[],
    compositions: <CompositionData>[],
    animations: <AnimationClipData>[],
    stateMachines: <StateMachineData>[],
  );

  const VectorAnimationsCodec codec = VectorAnimationsCodec();
  final Uint8List encoded = codec.encode(source);
  final VectorAnimationData decoded = codec.decode(encoded);

  // ignore: avoid_print
  print(
    'Encoded ${encoded.length} bytes -> '
    '${decoded.width}x${decoded.height} @ ${decoded.fps} fps',
  );
}
