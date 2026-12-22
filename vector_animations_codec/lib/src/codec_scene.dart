// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'codec.dart';

void _writeCompositionsSection(
  AnimationWriteBuffer out,
  List<CompositionData> compositions,
) {
  if (compositions.isEmpty) return;
  out
    ..putUint8(SectionTag.compositions)
    ..putVarUint(compositions.length);
  for (final CompositionData comp in compositions) {
    out
      ..putUint16(comp.nameId)
      ..putFloat32(comp.width)
      ..putFloat32(comp.height)
      ..putVarUint(comp.nodes.length);
    for (final NodeData node in comp.nodes) {
      _writeNode(out, node);
    }
  }
  if (compositions.any((CompositionData c) => !c.clipToBounds)) {
    out
      ..putUint8(SectionTag.compositionFlags)
      ..putVarUint(compositions.length);
    for (final CompositionData comp in compositions) {
      out.putUint8(comp.clipToBounds ? 1 : 0);
    }
  }
}

List<CompositionData> _readCompositionsSection(AnimationReadBuffer buf) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 11);
  return List<CompositionData>.generate(count, (_) {
    final int nameId = buf.getUint16();
    final double cw = buf.getFloat32();
    final double ch = buf.getFloat32();
    final int nodeCount = buf.getVarUint();
    buf.requireCount(nodeCount, minBytesPerItem: 4);
    final List<NodeData> nodes =
        List<NodeData>.generate(nodeCount, (int idx) => _readNode(buf, idx));
    return CompositionData(
      nameId: nameId,
      width: cw,
      height: ch,
      nodes: nodes,
    );
  });
}

List<CompositionData> _readCompositionFlagsSection(
  AnimationReadBuffer buf,
  List<CompositionData> compositions,
) {
  final int count = buf.getVarUint();
  buf.requireCount(count, minBytesPerItem: 1);
  final List<bool> clipFlags =
      List<bool>.generate(count, (_) => (buf.getUint8() & 1) != 0);
  if (compositions.isEmpty) return compositions;
  return List<CompositionData>.generate(compositions.length, (int i) {
    final CompositionData c = compositions[i];
    return CompositionData(
      nameId: c.nameId,
      width: c.width,
      height: c.height,
      clipToBounds: i < clipFlags.length ? clipFlags[i] : true,
      nodes: c.nodes,
    );
  });
}

int _computeNodeMask(NodeData node) {
  // Bitmask packing optional fields to keep common nodes ultra-compact.
  final List<bool> flags = <bool>[
    node.nameId != kNoResourceId, // bit 0
    node.inFrame != 0.0 || !node.outFrame.isInfinite, // bit 1
    !node.visible, // bit 2
    node.opacity != 1.0, // bit 3
    node.blendMode != CodecBlendMode.srcOver, // bit 4
    !node.transform.isIdentity, // bit 5
    node.matteMode != MatteMode.none || node.isMatteSource, // bit 6
    node.masks.isNotEmpty, // bit 7
    node.effectIds.isNotEmpty, // bit 8
    node.isStaticSubtree, // bit 9
    node.motionPathGeometryId != kNoResourceId, // bit 10
    node.skinBinding != null, // bit 11
    node.kind == NodeKind.image && node.geometryIds.isNotEmpty, // bit 12
    node.kind == NodeKind.precomp &&
        node.precompAnimationIndex != kNoResourceId, // bit 13
  ];
  int mask = 0;
  for (int i = 0; i < flags.length; i++) {
    if (flags[i]) mask |= 1 << i;
  }
  return mask;
}

void _writeNode(AnimationWriteBuffer out, NodeData node) {
  final int mask = _computeNodeMask(node);
  out
    ..putUint8(node.kind.index)
    ..putVarInt(node.parentIndex)
    ..putUint16(mask);

  if ((mask & (1 << 0)) != 0) out.putUint16(node.nameId);
  if ((mask & (1 << 1)) != 0) {
    out
      ..putFloat32(node.inFrame)
      ..putFloat32(node.outFrame);
  }
  if ((mask & (1 << 3)) != 0) out.putFloat32(node.opacity);
  if ((mask & (1 << 4)) != 0) out.putUint8(node.blendMode.index);
  if ((mask & (1 << 5)) != 0) _writeTransform(out, node.transform);
  if ((mask & (1 << 6)) != 0) {
    out
      ..putUint8(node.matteMode.index)
      ..putVarInt(node.matteSourceNodeIndex)
      ..putBool(node.isMatteSource);
  }
  if ((mask & (1 << 7)) != 0) {
    out.putVarUint(node.masks.length);
    for (final MaskData m in node.masks) {
      out
        ..putUint16(m.geometryId)
        ..putUint8(m.mode.index)
        ..putBool(m.inverted)
        ..putFloat32(m.opacity);
    }
  }
  if ((mask & (1 << 8)) != 0) _writeUint16IntList(out, node.effectIds);
  if ((mask & (1 << 10)) != 0) {
    out
      ..putUint16(node.motionPathGeometryId)
      ..putBool(node.motionAutoOrient);
  }
  if ((mask & (1 << 11)) != 0) {
    final SkinBindingData skin = node.skinBinding!;
    _writeUint16List(out, skin.boneNodeIndices);
    out
      ..putFloatList(skin.weights)
      ..putFloatList(skin.bindMatrices);
  }

  _writeNodeKindPayload(out, node, mask);
}

void _writeNodeKindPayload(AnimationWriteBuffer out, NodeData node, int mask) {
  switch (node.kind) {
    case NodeKind.shape:
      _writeUint16IntList(out, node.geometryIds);
      _writeUint16IntList(out, node.paintIds);
    case NodeKind.image:
      out
        ..putUint16(node.imageId)
        ..putFloat32(node.imageWidth)
        ..putFloat32(node.imageHeight);
      if ((mask & (1 << 12)) != 0) {
        _writeUint16IntList(out, node.geometryIds);
      }
    case NodeKind.text:
      out.putUint16(node.textConfigId);
    case NodeKind.precomp:
      out
        ..putUint16(node.precompIndex)
        ..putFloat32(node.precompStartTime);
      if ((mask & (1 << 13)) != 0) {
        out.putUint16(node.precompAnimationIndex);
      }
    case NodeKind.bone:
      out.putFloat32(node.boneLength);
    case NodeKind.solo:
      out.putVarUint(node.soloActiveChild);
    case NodeKind.group:
    case NodeKind.nullNode:
      break;
  }
}

NodeData _readNode(AnimationReadBuffer buf, int id) {
  final NodeKind kind = _readEnum(buf, NodeKind.values, 'NodeKind');
  final int parentIndex = buf.getVarInt();
  final int mask = buf.getUint16();

  final int nameId = (mask & (1 << 0)) != 0 ? buf.getUint16() : kNoResourceId;
  double inFrame = 0.0;
  double outFrame = double.infinity;
  if ((mask & (1 << 1)) != 0) {
    inFrame = buf.getFloat32();
    outFrame = buf.getFloat32();
  }
  final bool visible = (mask & (1 << 2)) == 0;
  final double opacity = (mask & (1 << 3)) != 0 ? buf.getFloat32() : 1.0;
  final CodecBlendMode blendMode = (mask & (1 << 4)) != 0
      ? _readEnum(buf, CodecBlendMode.values, 'CodecBlendMode')
      : CodecBlendMode.srcOver;
  final TransformData transform =
      (mask & (1 << 5)) != 0 ? _readTransform(buf) : TransformData.identity;

  MatteMode matteMode = MatteMode.none;
  int matteSource = -1;
  bool isMatteSource = false;
  if ((mask & (1 << 6)) != 0) {
    matteMode = _readEnum(buf, MatteMode.values, 'MatteMode');
    matteSource = buf.getVarInt();
    isMatteSource = buf.getBool();
  }

  List<MaskData> masks = const <MaskData>[];
  if ((mask & (1 << 7)) != 0) {
    final int mc = buf.getVarUint();
    buf.requireCount(mc, minBytesPerItem: 8);
    masks = List<MaskData>.generate(
      mc,
      (_) => MaskData(
        geometryId: buf.getUint16(),
        mode: _readEnum(buf, MaskMode.values, 'MaskMode'),
        inverted: buf.getBool(),
        opacity: buf.getFloat32(),
      ),
    );
  }

  final List<int> effectIds =
      (mask & (1 << 8)) != 0 ? _readUint16IntList(buf) : const <int>[];
  final bool isStaticSubtree = (mask & (1 << 9)) != 0;

  int motionPathGeom = kNoResourceId;
  bool motionAutoOrient = false;
  if ((mask & (1 << 10)) != 0) {
    motionPathGeom = buf.getUint16();
    motionAutoOrient = buf.getBool();
  }

  final SkinBindingData? skin = (mask & (1 << 11)) != 0
      ? SkinBindingData(
          boneNodeIndices: _readUint16List(buf),
          weights: buf.getFloatList(),
          bindMatrices: buf.getFloatList(),
        )
      : null;

  List<int> geometryIds = const <int>[];
  List<int> paintIds = const <int>[];
  int imageId = kNoResourceId;
  double imageWidth = 0.0;
  double imageHeight = 0.0;
  int textConfigId = kNoResourceId;
  int precompIndex = kNoResourceId;
  double precompStartTime = 0.0;
  int precompAnimationIndex = kNoResourceId;
  double boneLength = 0.0;
  int soloActiveChild = 0;

  switch (kind) {
    case NodeKind.shape:
      geometryIds = _readUint16IntList(buf);
      paintIds = _readUint16IntList(buf);
    case NodeKind.image:
      imageId = buf.getUint16();
      imageWidth = buf.getFloat32();
      imageHeight = buf.getFloat32();
      if ((mask & (1 << 12)) != 0) {
        geometryIds = _readUint16IntList(buf);
      }
    case NodeKind.text:
      textConfigId = buf.getUint16();
    case NodeKind.precomp:
      precompIndex = buf.getUint16();
      precompStartTime = buf.getFloat32();
      if ((mask & (1 << 13)) != 0) {
        precompAnimationIndex = buf.getUint16();
      }
    case NodeKind.bone:
      boneLength = buf.getFloat32();
    case NodeKind.solo:
      soloActiveChild = buf.getVarUint();
    case NodeKind.group:
    case NodeKind.nullNode:
      break;
  }

  return NodeData(
    id: id,
    kind: kind,
    parentIndex: parentIndex,
    nameId: nameId,
    inFrame: inFrame,
    outFrame: outFrame,
    visible: visible,
    opacity: opacity,
    blendMode: blendMode,
    transform: transform,
    matteMode: matteMode,
    matteSourceNodeIndex: matteSource,
    isMatteSource: isMatteSource,
    masks: masks,
    effectIds: effectIds,
    isStaticSubtree: isStaticSubtree,
    geometryIds: geometryIds,
    paintIds: paintIds,
    imageId: imageId,
    imageWidth: imageWidth,
    imageHeight: imageHeight,
    textConfigId: textConfigId,
    precompIndex: precompIndex,
    precompStartTime: precompStartTime,
    precompAnimationIndex: precompAnimationIndex,
    boneLength: boneLength,
    motionPathGeometryId: motionPathGeom,
    motionAutoOrient: motionAutoOrient,
    soloActiveChild: soloActiveChild,
    skinBinding: skin,
  );
}

void _writeTransform(AnimationWriteBuffer out, TransformData t) {
  final Float32List? affine = t.affineMatrix;
  if (affine != null && affine.length == 6) {
    out.putUint8(0x80); // Affine matrix bit
    for (int i = 0; i < 6; i++) {
      out.putFloat32(affine[i]);
    }
    return;
  }
  final List<double> values = <double>[];
  int mask = 0;
  if (t.anchorX != 0.0 || t.anchorY != 0.0) {
    mask |= 1 << 0;
    values
      ..add(t.anchorX)
      ..add(t.anchorY);
  }
  if (t.posX != 0.0 || t.posY != 0.0) {
    mask |= 1 << 1;
    values
      ..add(t.posX)
      ..add(t.posY);
  }
  if (t.scaleX != 1.0 || t.scaleY != 1.0) {
    mask |= 1 << 2;
    values
      ..add(t.scaleX)
      ..add(t.scaleY);
  }
  if (t.rotation != 0.0) {
    mask |= 1 << 3;
    values.add(t.rotation);
  }
  if (t.skew != 0.0 || t.skewAxis != 0.0) {
    mask |= 1 << 4;
    values
      ..add(t.skew)
      ..add(t.skewAxis);
  }
  out.putUint8(mask);
  for (int i = 0; i < values.length; i++) {
    out.putFloat32(values[i]);
  }
}

TransformData _readTransform(AnimationReadBuffer buf) {
  final int mask = buf.getUint8();
  if ((mask & 0x80) != 0) {
    final Float32List m = Float32List(6);
    for (int i = 0; i < 6; i++) {
      m[i] = buf.getFloat32();
    }
    return TransformData(affineMatrix: m);
  }
  double ax = 0.0, ay = 0.0;
  double px = 0.0, py = 0.0;
  double sx = 1.0, sy = 1.0;
  double rot = 0.0;
  double skew = 0.0, skewAxis = 0.0;
  if ((mask & (1 << 0)) != 0) {
    ax = buf.getFloat32();
    ay = buf.getFloat32();
  }
  if ((mask & (1 << 1)) != 0) {
    px = buf.getFloat32();
    py = buf.getFloat32();
  }
  if ((mask & (1 << 2)) != 0) {
    sx = buf.getFloat32();
    sy = buf.getFloat32();
  }
  if ((mask & (1 << 3)) != 0) {
    rot = buf.getFloat32();
  }
  if ((mask & (1 << 4)) != 0) {
    skew = buf.getFloat32();
    skewAxis = buf.getFloat32();
  }
  return TransformData(
    anchorX: ax,
    anchorY: ay,
    posX: px,
    posY: py,
    scaleX: sx,
    scaleY: sy,
    rotation: rot,
    skew: skew,
    skewAxis: skewAxis,
  );
}
