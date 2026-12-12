// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Encodes a list of integer IDs as Rive varuint path bytes.
Uint8List _vmPathBytes(List<int> ids) {
  final AnimationWriteBuffer buf = AnimationWriteBuffer();
  for (final int id in ids) {
    buf.putVarUint(id);
  }
  return buf.takeBytes();
}

/// Builds a minimal valid TrueType font binary with `head`, `hhea`, `hmtx`,
/// and `cmap` (either Format 4 BMP or Format 12 full Unicode) so `_TtfMetrics`
/// measures exact glyph advances for CJK, Korean, Cyrillic, Greek, Arabic,
/// typographic punctuation, and supplementary plane code points.
Uint8List _buildSyntheticTtf({
  required bool format12,
  required int unitsPerEm,
  required Map<int, int> codePointToAdvance,
}) {
  final List<int> sortedCps = codePointToAdvance.keys.toList()..sort();
  final int numHMetrics = sortedCps.length + 1;
  final Uint16List advances = Uint16List(numHMetrics);
  advances[0] = unitsPerEm ~/ 2;
  for (int i = 0; i < sortedCps.length; i++) {
    advances[i + 1] = codePointToAdvance[sortedCps[i]]!;
  }

  final Uint8List head = Uint8List(54);
  ByteData.sublistView(head).setUint16(18, unitsPerEm, Endian.big);

  final Uint8List hhea = Uint8List(36);
  ByteData.sublistView(hhea).setUint16(34, numHMetrics, Endian.big);

  final Uint8List hmtx = Uint8List(numHMetrics * 4);
  final ByteData hmtxBd = ByteData.sublistView(hmtx);
  for (int i = 0; i < numHMetrics; i++) {
    hmtxBd.setUint16(i * 4, advances[i], Endian.big);
  }

  late final Uint8List cmap;
  if (format12) {
    final int nGroups = sortedCps.length;
    final int subLen = 16 + nGroups * 12;
    cmap = Uint8List(12 + subLen);
    final ByteData bd = ByteData.sublistView(cmap);
    bd.setUint16(0, 0, Endian.big);
    bd.setUint16(2, 1, Endian.big);
    bd.setUint16(4, 3, Endian.big);
    bd.setUint16(6, 10, Endian.big);
    bd.setUint32(8, 12, Endian.big);
    bd.setUint16(12, 12, Endian.big);
    bd.setUint32(16, subLen, Endian.big);
    bd.setUint32(24, nGroups, Endian.big);
    for (int i = 0; i < nGroups; i++) {
      final int off = 28 + i * 12;
      bd.setUint32(off, sortedCps[i], Endian.big);
      bd.setUint32(off + 4, sortedCps[i], Endian.big);
      bd.setUint32(off + 8, i + 1, Endian.big);
    }
  } else {
    final int segCount = sortedCps.length + 1;
    final int subLen = 14 + segCount * 8 + 2;
    cmap = Uint8List(12 + subLen);
    final ByteData bd = ByteData.sublistView(cmap);
    bd.setUint16(0, 0, Endian.big);
    bd.setUint16(2, 1, Endian.big);
    bd.setUint16(4, 3, Endian.big);
    bd.setUint16(6, 1, Endian.big);
    bd.setUint32(8, 12, Endian.big);
    const int sub = 12;
    bd.setUint16(sub, 4, Endian.big);
    bd.setUint16(sub + 2, subLen, Endian.big);
    bd.setUint16(sub + 6, segCount * 2, Endian.big);
    final int endOff = sub + 14;
    final int startOff = endOff + segCount * 2 + 2;
    final int deltaOff = startOff + segCount * 2;
    final int rangeOff = deltaOff + segCount * 2;
    for (int i = 0; i < sortedCps.length; i++) {
      final int cp = sortedCps[i];
      final int gid = i + 1;
      final int delta = (gid - cp) & 0xFFFF;
      bd.setUint16(endOff + i * 2, cp, Endian.big);
      bd.setUint16(startOff + i * 2, cp, Endian.big);
      bd.setUint16(deltaOff + i * 2, delta, Endian.big);
      bd.setUint16(rangeOff + i * 2, 0, Endian.big);
    }
    final int last = segCount - 1;
    bd.setUint16(endOff + last * 2, 0xFFFF, Endian.big);
    bd.setUint16(startOff + last * 2, 0xFFFF, Endian.big);
    bd.setUint16(deltaOff + last * 2, 1, Endian.big);
    bd.setUint16(rangeOff + last * 2, 0, Endian.big);
  }

  final List<(int, Uint8List)> tables = <(int, Uint8List)>[
    (0x636D6170, cmap),
    (0x68656164, head),
    (0x68686561, hhea),
    (0x686D7478, hmtx),
  ];
  final int dirSize = 12 + tables.length * 16;
  int totalSize = dirSize;
  for (final (_, Uint8List t) in tables) {
    totalSize += (t.length + 3) & ~3;
  }
  final Uint8List out = Uint8List(totalSize);
  final ByteData bd = ByteData.sublistView(out);
  bd.setUint32(0, 0x00010000, Endian.big);
  bd.setUint16(4, tables.length, Endian.big);
  int dataOff = dirSize;
  for (int i = 0; i < tables.length; i++) {
    final (int tag, Uint8List t) = tables[i];
    final int rec = 12 + i * 16;
    bd.setUint32(rec, tag, Endian.big);
    bd.setUint32(rec + 4, 0, Endian.big);
    bd.setUint32(rec + 8, dataOff, Endian.big);
    bd.setUint32(rec + 12, t.length, Endian.big);
    out.setRange(dataOff, dataOff + t.length, t);
    dataOff += (t.length + 3) & ~3;
  }
  return out;
}

/// Finds a node in [comp] by its resolved string name.
NodeData _nodeByName(
    VectorAnimationData data, CompositionData comp, String name) {
  return comp.nodes.firstWhere(
    (NodeData n) => n.nameId >= 0 && data.stringAt(n.nameId) == name,
  );
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  VectorAnimationData compileAndDecode(Uint8List riv) {
    final CompilationResult res = compiler.compileRive(
      riv,
      optimization: OptimizationConfig.none(),
    );
    return codec.decode(res.bytes);
  }

  group('T6.4 — Rive Flexbox Layout (_resolveRiveFlexLayout)', () {
    test('supports rowReverse (flexDir=3) and columnReverse (flexDir=1)', () {
      // RowReverse: parent 200x100, children A (40x20) and B (60x20).
      // Items pack from the right edge: A at x = 160, B at x = 100.
      // ColumnReverse: parent 100x200, ColA (40x30) at y = 170, ColB (40x50) at y = 120.
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'ReverseAB',
          RivePropKey.width: 300.0,
          RivePropKey.height: 300.0,
        })
        // 1: RowReverse container
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'RowRev',
          RivePropKey.parentId: 0,
          RivePropKey.width: 200.0,
          RivePropKey.height: 100.0,
          494: 2,
        })
        // 2: RowReverse style (prop 598 = flexDirection = 3 rowReverse)
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 1,
          632: 0,
          598: 3,
        })
        // 3: RowA (40x20)
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'RowA',
          RivePropKey.parentId: 1,
          RivePropKey.width: 40.0,
          RivePropKey.height: 20.0,
        })
        // 4: RowB (60x20)
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'RowB',
          RivePropKey.parentId: 1,
          RivePropKey.width: 60.0,
          RivePropKey.height: 20.0,
        })
        // 5: ColumnReverse container (100x200)
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'ColRev',
          RivePropKey.parentId: 0,
          RivePropKey.width: 100.0,
          RivePropKey.height: 200.0,
          494: 6,
        })
        // 6: ColumnReverse style (598 = 1 columnReverse)
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 5,
          632: 0,
          598: 1,
        })
        // 7: ColA (40x30) -> y = 200 - 30 = 170
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'ColA',
          RivePropKey.parentId: 5,
          RivePropKey.width: 40.0,
          RivePropKey.height: 30.0,
        })
        // 8: ColB (40x50) -> y = 170 - 50 = 120
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'ColB',
          RivePropKey.parentId: 5,
          RivePropKey.width: 40.0,
          RivePropKey.height: 50.0,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final CompositionData comp = data.compositions.first;
      expect(
          _nodeByName(data, comp, 'RowA').transform.posX, closeTo(160.0, 0.5));
      expect(
          _nodeByName(data, comp, 'RowB').transform.posX, closeTo(100.0, 0.5));
      expect(
          _nodeByName(data, comp, 'ColA').transform.posY, closeTo(170.0, 0.5));
      expect(
          _nodeByName(data, comp, 'ColB').transform.posY, closeTo(120.0, 0.5));
    });

    test('supports flexGrow (521), flexShrink (522), and alignSelf (602)', () {
      // GrowBox (Row, 300x100):
      //   Grow1 (base 30x20, flexGrow=1, alignSelf=flexEnd(3)) -> w=110, x=0, y=80
      //   Grow2 (base 30x20, flexGrow=2, alignSelf=center(2))  -> w=190, x=110, y=40
      // ShrinkBox (Row, 100x60):
      //   Shrink1 (base 80x20, flexShrink=1) -> w=60, x=0
      //   Shrink2 (base 80x20, flexShrink=2) -> w=40, x=60
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'FlexGrowShrinkAB',
          RivePropKey.width: 400.0,
          RivePropKey.height: 300.0,
        })
        // 1: GrowBox
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'GrowBox',
          RivePropKey.parentId: 0,
          RivePropKey.width: 300.0,
          RivePropKey.height: 100.0,
          494: 2,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 1,
          632: 0,
          598: 2, // row
        })
        // 3: Grow1
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Grow1',
          RivePropKey.parentId: 1,
          RivePropKey.width: 30.0,
          RivePropKey.height: 20.0,
          494: 4,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.layoutFlexGrow: 1.0,
          RivePropKey.layoutAlignSelf: 3, // flexEnd
        })
        // 5: Grow2
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Grow2',
          RivePropKey.parentId: 1,
          RivePropKey.width: 30.0,
          RivePropKey.height: 20.0,
          494: 6,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 5,
          RivePropKey.layoutFlexGrow: 2.0,
          RivePropKey.layoutAlignSelf: 2, // center
        })
        // 7: ShrinkBox
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'ShrinkBox',
          RivePropKey.parentId: 0,
          RivePropKey.width: 100.0,
          RivePropKey.height: 60.0,
          494: 8,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 7,
          632: 0,
          598: 2, // row
        })
        // 9: Shrink1
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Shrink1',
          RivePropKey.parentId: 7,
          RivePropKey.width: 80.0,
          RivePropKey.height: 20.0,
          494: 10,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 9,
          RivePropKey.layoutFlexShrink: 1.0,
        })
        // 11: Shrink2
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Shrink2',
          RivePropKey.parentId: 7,
          RivePropKey.width: 80.0,
          RivePropKey.height: 20.0,
          494: 12,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 11,
          RivePropKey.layoutFlexShrink: 2.0,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final CompositionData comp = data.compositions.first;
      final NodeData grow1 = _nodeByName(data, comp, 'Grow1');
      final NodeData grow2 = _nodeByName(data, comp, 'Grow2');
      expect(grow1.transform.posX, closeTo(0.0, 0.5));
      expect(grow1.transform.posY, closeTo(80.0, 0.5));
      expect(grow2.transform.posX, closeTo(110.0, 0.5));
      expect(grow2.transform.posY, closeTo(40.0, 0.5));

      final NodeData shrink1 = _nodeByName(data, comp, 'Shrink1');
      final NodeData shrink2 = _nodeByName(data, comp, 'Shrink2');
      expect(shrink1.transform.posX, closeTo(0.0, 0.5));
      expect(shrink2.transform.posX, closeTo(60.0, 0.5));
    });

    test('supports spaceAround and spaceEvenly justifyContent (prop 603 & 632)',
        () {
      // Row 200x40 with two 40x20 children (free space = 120):
      // - spaceAround (justify=4): step=60 -> x0=30, x1=130
      // - spaceEvenly (alignType=15): step=40 -> x0=40, x1=120
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'SpaceAB',
          RivePropKey.width: 240.0,
          RivePropKey.height: 120.0,
        })
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'AroundBox',
          RivePropKey.parentId: 0,
          RivePropKey.width: 200.0,
          RivePropKey.height: 40.0,
          494: 2,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 1,
          598: 2, // row
          RivePropKey.layoutJustifyContent: 4, // spaceAround
        })
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Around0',
          RivePropKey.parentId: 1,
          RivePropKey.width: 40.0,
          RivePropKey.height: 20.0,
        })
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Around1',
          RivePropKey.parentId: 1,
          RivePropKey.width: 40.0,
          RivePropKey.height: 20.0,
        })
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'EvenlyBox',
          RivePropKey.parentId: 0,
          RivePropKey.width: 200.0,
          RivePropKey.height: 40.0,
          494: 6,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 5,
          598: 2, // row
          632: 15, // spaceEvenly
        })
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Evenly0',
          RivePropKey.parentId: 5,
          RivePropKey.width: 40.0,
          RivePropKey.height: 20.0,
        })
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Evenly1',
          RivePropKey.parentId: 5,
          RivePropKey.width: 40.0,
          RivePropKey.height: 20.0,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final CompositionData comp = data.compositions.first;
      expect(_nodeByName(data, comp, 'Around0').transform.posX,
          closeTo(30.0, 0.5));
      expect(_nodeByName(data, comp, 'Around1').transform.posX,
          closeTo(130.0, 0.5));
      expect(_nodeByName(data, comp, 'Evenly0').transform.posX,
          closeTo(40.0, 0.5));
      expect(_nodeByName(data, comp, 'Evenly1').transform.posX,
          closeTo(120.0, 0.5));
    });

    test('emits individual corner radii path when TR/BL/BR differ from TL', () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'CornersAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 100.0,
        })
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Card',
          RivePropKey.parentId: 0,
          RivePropKey.width: 120.0,
          RivePropKey.height: 60.0,
          494: 2,
        })
        ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.layoutCornerRadiusTL: 12.0,
          RivePropKey.layoutCornerRadiusTR: 0.0,
          RivePropKey.layoutCornerRadiusBL: 0.0,
          RivePropKey.layoutCornerRadiusBR: 20.0,
          RivePropKey.layoutCornerRadiusLinked: 0,
        })
        ..addObject(RiveTypeKey.fill, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paintIsVisible: 1,
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.colorValue: const RiveColor(0xFF3366FF),
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      expect(
        data.geometries.any(
          (GeometryData g) =>
              g.kind == GeometryKind.staticPath &&
              g.verbs != null &&
              g.verbs!.contains(PathVerb.cubicTo),
        ),
        isTrue,
      );
    });

    test(
        'honors authored NestedArtboardLeaf alignment (prop 539) inside LayoutComponent',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Main',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
        })
        ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
          RivePropKey.name: 'Box',
          RivePropKey.parentId: 0,
          RivePropKey.width: 100.0,
          RivePropKey.height: 100.0,
        })
        // NestedArtboardLeaf with fit=none(5) and alignment=bottomRight(8)
        ..addObject(RiveTypeKey.nestedArtboardLeaf, <int, Object>{
          RivePropKey.name: 'LeafBR',
          RivePropKey.parentId: 1,
          RivePropKey.nestedArtboardId: 1,
          RivePropKey.nestedLeafFit: 5, // Fit.none (1:1 scale)
          RivePropKey.nestedLeafAlignment: 8, // bottomRight (h=2, v=2)
        })
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'Icon',
          RivePropKey.width: 40.0,
          RivePropKey.height: 20.0,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final NodeData leaf =
          _nodeByName(data, data.compositions.first, 'LeafBR');
      expect(leaf.transform.posX, closeTo(60.0, 0.5));
      expect(leaf.transform.posY, closeTo(80.0, 0.5));
    });
  });

  group(
      'T6.4 — Rive Text, _TtfMetrics (BMP Format 4 & Full Format 12), BlendMode, Overflow, Multi-Fill',
      () {
    test(
        'compiles Text cleanly without embedded font (pure system font & out-of-band FontAsset)',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.fontAsset, <int, Object>{
          RivePropKey.fileAssetId: 7,
          RivePropKey.fileAssetName: 'OutOfBandInter',
        })
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'TextAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 100.0,
        })
        // 1: System text (no fontAssetId)
        ..addObject(RiveTypeKey.text, <int, Object>{
          RivePropKey.name: 'SysText',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.textStyle, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.textStyleFontSize: 20.0,
        })
        ..addObject(RiveTypeKey.fill, <int, Object>{
          RivePropKey.parentId: 2,
          RivePropKey.paintIsVisible: 1,
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.colorValue: const RiveColor(0xFFFFFFFF),
        })
        ..addObject(RiveTypeKey.textValueRun, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.textRunText: 'Hello System',
          RivePropKey.textRunStyleId: 2,
        })
        // 6: Out-of-band FontAsset text
        ..addObject(RiveTypeKey.text, <int, Object>{
          RivePropKey.name: 'OobText',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.textStyle, <int, Object>{
          RivePropKey.parentId: 6,
          RivePropKey.textStyleFontSize: 18.0,
          RivePropKey.textStyleFontAssetId: 7,
        })
        ..addObject(RiveTypeKey.fill, <int, Object>{
          RivePropKey.parentId: 7,
          RivePropKey.paintIsVisible: 1,
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 8,
          RivePropKey.colorValue: const RiveColor(0xFF00FF00),
        })
        ..addObject(RiveTypeKey.textValueRun, <int, Object>{
          RivePropKey.parentId: 6,
          RivePropKey.textRunText: 'Hello OOB',
          RivePropKey.textRunStyleId: 7,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final CompositionData comp = data.compositions.first;
      final NodeData sysNode = _nodeByName(data, comp, 'SysText');
      expect(sysNode.kind, NodeKind.text);
      expect(data.textConfigs.length, 1);
      expect(data.stringAt(data.textConfigs.first.textId), 'Hello System');
      // Out-of-band FontAsset without embedded FileAssetContents is skipped
      // (matching Canonical package:rive offline and preventing collapsed hug-box overflow).
      expect(
        comp.nodes.where((NodeData n) => data.stringAt(n.nameId) == 'OobText'),
        isEmpty,
      );
    });

    test(
        '_TtfMetrics measures CJK, Korean, Cyrillic, Greek, Arabic & punctuation in both Format 4 and Format 12',
        () {
      // unitsPerEm = 1000, fontSize = 20 -> total width = 18+17+14+15+12+20 = 96.0px!
      final Map<int, int> advances = <int, int>{
        0x4E2D: 900, // 中 (CJK)
        0xD55C: 850, // 한 (Hangul)
        0x041F: 700, // П (Cyrillic)
        0x03A9: 750, // Ω (Greek)
        0x0645: 600, // م (Arabic)
        0x2014: 1000, // — (em-dash punctuation)
      };

      for (final bool fmt12 in <bool>[false, true]) {
        final Uint8List ttf = _buildSyntheticTtf(
          format12: fmt12,
          unitsPerEm: 1000,
          codePointToAdvance: advances,
        );
        final RiveBinaryWriter w = RiveBinaryWriter()
          ..addObject(RiveTypeKey.backboard, <int, Object>{})
          ..addObject(RiveTypeKey.fontAsset, <int, Object>{
            RivePropKey.fileAssetId: 0,
            RivePropKey.fileAssetName: fmt12 ? 'Fmt12Font' : 'Fmt4Font',
          })
          ..addObject(RiveTypeKey.fileAssetContents, <int, Object>{
            RivePropKey.fileAssetBytes: ttf,
          })
          ..addObject(RiveTypeKey.artboard, <int, Object>{
            RivePropKey.name: 'MetricsAB',
            RivePropKey.width: 300.0,
            RivePropKey.height: 100.0,
          })
          // 1: Row container
          ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
            RivePropKey.name: 'Row',
            RivePropKey.parentId: 0,
            RivePropKey.width: 300.0,
            RivePropKey.height: 60.0,
            494: 2,
          })
          ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
            RivePropKey.parentId: 1,
            598: 2, // row
          })
          // 3: Hug child wrapping the multi-script Text
          ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
            RivePropKey.name: 'HugWrap',
            RivePropKey.parentId: 1,
            494: 4,
          })
          ..addObject(RiveTypeKey.layoutComponentStyle, <int, Object>{
            RivePropKey.parentId: 3,
            RivePropKey.layoutWidthScaleType: 2, // hug
            RivePropKey.layoutHeightScaleType: 2, // hug
          })
          // 5: Text with CJK+Hangul+Cyrillic+Greek+Arabic+EmDash
          ..addObject(RiveTypeKey.text, <int, Object>{
            RivePropKey.name: 'IntlText',
            RivePropKey.parentId: 3,
          })
          ..addObject(RiveTypeKey.textStyle, <int, Object>{
            RivePropKey.parentId: 5,
            RivePropKey.textStyleFontSize: 20.0,
            RivePropKey.textStyleFontAssetId: 0,
          })
          ..addObject(RiveTypeKey.fill, <int, Object>{
            RivePropKey.parentId: 6,
            RivePropKey.paintIsVisible: 1,
          })
          ..addObject(RiveTypeKey.solidColor, <int, Object>{
            RivePropKey.parentId: 7,
            RivePropKey.colorValue: const RiveColor(0xFFFFFFFF),
          })
          ..addObject(RiveTypeKey.textValueRun, <int, Object>{
            RivePropKey.parentId: 5,
            RivePropKey.textRunText: '中한ПΩم—',
            RivePropKey.textRunStyleId: 6,
          })
          // 10: Sibling immediately after HugWrap
          ..addObject(RiveTypeKey.layoutComponent, <int, Object>{
            RivePropKey.name: 'AfterText',
            RivePropKey.parentId: 1,
            RivePropKey.width: 20.0,
            RivePropKey.height: 20.0,
          });

        final VectorAnimationData data = compileAndDecode(w.toBytes());
        final NodeData after =
            _nodeByName(data, data.compositions.first, 'AfterText');
        expect(
          after.transform.posX,
          closeTo(96.0, 0.5),
          reason: 'Expected exact 96.0px multi-script width (format12=$fmt12)',
        );
      }
    });

    test(
        'wires Text blendModeValue (23), overflow (287), and multi-fill TextStyle',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'RichTextAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 100.0,
        })
        // 1: Text with blendMode=multiply(24 -> Skia BlendMode.multiply!), overflow=ellipsis(3)
        ..addObject(RiveTypeKey.text, <int, Object>{
          RivePropKey.name: 'StyledText',
          RivePropKey.parentId: 0,
          RivePropKey.blendModeValue: 24, // multiply
          RivePropKey.textSizing: 2, // fixed
          RivePropKey.textWidth: 120.0,
          RivePropKey.textHeight: 30.0,
          RivePropKey.textOverflow: 3, // ellipsis
        })
        // 2: TextStyle with TWO visible fills (second has Feather!)
        ..addObject(RiveTypeKey.textStyle, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.textStyleFontSize: 22.0,
        })
        // 3: Fill 1 (red)
        ..addObject(RiveTypeKey.fill, <int, Object>{
          RivePropKey.parentId: 2,
          RivePropKey.paintIsVisible: 1,
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.colorValue: const RiveColor(0xFFFF0000),
        })
        // 5: Fill 2 (blue glow with feather strength=10)
        ..addObject(RiveTypeKey.fill, <int, Object>{
          RivePropKey.parentId: 2,
          RivePropKey.paintIsVisible: 1,
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 5,
          RivePropKey.colorValue: const RiveColor(0xFF0000FF),
        })
        ..addObject(RiveTypeKey.feather, <int, Object>{
          RivePropKey.parentId: 5,
          RivePropKey.featherStrength: 10.0,
        })
        // 8: TextValueRun
        ..addObject(RiveTypeKey.textValueRun, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.textRunText: 'MultiFill',
          RivePropKey.textRunStyleId: 2,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final NodeData txt =
          _nodeByName(data, data.compositions.first, 'StyledText');
      expect(txt.blendMode, CodecBlendMode.multiply);
      final TextConfigData cfg = data.textConfigs[txt.textConfigId];
      expect(cfg.overflow, 3);
      expect(cfg.runs.length, 1);
      final TextRunData run = cfg.runs.first;
      expect(data.paints[run.fillPaintId].color, 0xFFFF0000);
      expect(run.extraFillPaintIds.length, 1);
      expect(data.paints[run.extraFillPaintIds.first].color, 0xFF0000FF);
      expect(run.extraFillBlurSigmas.first, closeTo(5.0, 1e-4));
    });
  });

  group(
      'T6.4 — Strokes (blendModeValue 747, Feather 533), Percentage & Animated Dashes',
      () {
    test('wires Stroke blendModeValue (747) and Feather (533) on Stroke', () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'StrokeFX',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
        })
        ..addObject(RiveTypeKey.shape, <int, Object>{
          RivePropKey.name: 'NeonShape',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.rectangle, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paramWidth: 100.0,
          RivePropKey.paramHeight: 50.0,
        })
        // 3: Stroke with blendMode=screen(14) + Feather(strength=12)
        ..addObject(RiveTypeKey.stroke, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paintIsVisible: 1,
          RivePropKey.thickness: 6.0,
          RivePropKey.paintBlendMode: 14, // screen
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.colorValue: const RiveColor(0xFF00FFFF),
        })
        ..addObject(RiveTypeKey.feather, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.featherStrength: 12.0,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final PaintData strokePaint = data.paints.firstWhere(
        (PaintData p) => p.style == CodecPaintStyle.stroke,
      );
      expect(strokePaint.blendMode, CodecBlendMode.screen);
      expect(
        data.effects.any(
          (EffectData e) =>
              e.kind == EffectKind.gaussianBlur &&
              (e.params[0] - 6.0).abs() < 1e-3,
        ),
        isTrue,
      );
      // Feathered strokes always use round cap/join (`rive_render_paint.hpp`).
      expect(strokePaint.strokeCap, CodecStrokeCap.round);
      expect(strokePaint.strokeJoin, CodecStrokeJoin.round);
    });

    test(
        'preserves authored draw order when a feathered stroke precedes a plain stroke',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'StrokeOrder',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
        })
        ..addObject(RiveTypeKey.shape, <int, Object>{
          RivePropKey.name: 'LayeredStrokes',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.rectangle, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paramWidth: 100.0,
          RivePropKey.paramHeight: 50.0,
        })
        // 3: Feathered red glow stroke authored FIRST (underneath)
        ..addObject(RiveTypeKey.stroke, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paintIsVisible: 1,
          RivePropKey.thickness: 8.0,
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.colorValue: const RiveColor(0xFFFF0000),
        })
        ..addObject(RiveTypeKey.feather, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.featherStrength: 10.0,
        })
        // 6: Plain crisp white stroke authored SECOND (on top)
        ..addObject(RiveTypeKey.stroke, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paintIsVisible: 1,
          RivePropKey.thickness: 2.0,
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 6,
          RivePropKey.colorValue: const RiveColor(0xFFFFFFFF),
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final CompositionData comp = data.compositions.first;
      final int specialIdx = comp.nodes.indexWhere(
        (NodeData n) =>
            (data.stringAt(n.nameId) ?? '').startsWith('__special_stroke_'),
      );
      final int plainIdx = comp.nodes.indexWhere(
        (NodeData n) =>
            (data.stringAt(n.nameId) ?? '').startsWith('__stroke_ordered_'),
      );
      expect(specialIdx, greaterThanOrEqualTo(0));
      expect(plainIdx, greaterThan(specialIdx));
    });

    test(
        'computes percentage Dash.length/offset against path perimeter and animates Dash.length (692)',
        () {
      // Rectangle 100x50 has perimeter = 300.0.
      // Dash length = 0.10 (10%) -> 30.0px; offset = 0.25 (25%) -> -75.0px (Rive +offset maps to -dashOffset).
      // Animated Dash.length: 0.10 (30px) at frame 0 -> 0.20 (60px) at frame 30.
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{})
        ..addObject(RiveTypeKey.artboard, <int, Object>{
          RivePropKey.name: 'DashAB',
          RivePropKey.width: 200.0,
          RivePropKey.height: 200.0,
        })
        ..addObject(RiveTypeKey.shape, <int, Object>{
          RivePropKey.name: 'DashedRect',
          RivePropKey.parentId: 0,
        })
        ..addObject(RiveTypeKey.rectangle, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paramWidth: 100.0,
          RivePropKey.paramHeight: 50.0,
        })
        ..addObject(RiveTypeKey.stroke, <int, Object>{
          RivePropKey.parentId: 1,
          RivePropKey.paintIsVisible: 1,
          RivePropKey.thickness: 4.0,
        })
        ..addObject(RiveTypeKey.solidColor, <int, Object>{
          RivePropKey.parentId: 3,
          RivePropKey.colorValue: const RiveColor(0xFFFFFFFF),
        })
        ..addObject(506, <int, Object>{
          RivePropKey.parentId: 3,
          690: 0.25,
          RivePropKey.dashOffsetIsPercentage: 1,
        })
        ..addObject(507, <int, Object>{
          RivePropKey.parentId: 5,
          692: 0.10,
          RivePropKey.dashLengthIsPercentage: 1,
        })
        ..addObject(RiveTypeKey.linearAnimation, <int, Object>{
          RivePropKey.animName: 'DashAnim',
          RivePropKey.animFps: 60,
          RivePropKey.animDuration: 60,
        })
        ..addObject(RiveTypeKey.keyedObject, <int, Object>{
          RivePropKey.keyedObjectId: 6,
        })
        ..addObject(RiveTypeKey.keyedProperty, <int, Object>{
          RivePropKey.keyedPropertyKey: 692,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 0,
          RivePropKey.kfDoubleValue: 0.10,
          RivePropKey.kfInterpolationType: 1,
        })
        ..addObject(RiveTypeKey.keyFrameDouble, <int, Object>{
          RivePropKey.kfFrame: 30,
          RivePropKey.kfDoubleValue: 0.20,
          RivePropKey.kfInterpolationType: 1,
        });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final PaintData strokePaint = data.paints.firstWhere(
        (PaintData p) => p.style == CodecPaintStyle.stroke,
      );
      expect(strokePaint.dashArray, isNotNull);
      expect(strokePaint.dashArray!.first, closeTo(30.0, 0.5));
      expect(strokePaint.dashOffset, closeTo(-75.0, 0.5));

      final TrackData dashTrack = data.animations.first.tracks.firstWhere(
        (TrackData t) => t.property == AnimatedProperty.dashArray,
      );
      expect(dashTrack.keyframes.length, 2);
      expect(dashTrack.keyframes[0].floatListValue![0], closeTo(30.0, 0.5));
      expect(dashTrack.keyframes[1].floatListValue![0], closeTo(60.0, 0.5));
    });
  });

  group(
      'T6.3 — Compiler lowering of ViewModel, Converters, Conditions, Actions & DataBind targets',
      () {
    test(
        'parses ViewModel.defaultInstanceId (567), ViewModelInstanceList (566/427), and accepts property index >= 127',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{});

      // VM 0: ItemVM (prop 0: title string tk=443)
      w.addObject(435, <int, Object>{557: 'ItemVM'});
      w.addObject(443, <int, Object>{557: 'title'});

      // VM 1: BigVM with 130 number properties (tk=431) + 1 list property (tk=434, index 130)
      // and defaultInstanceId = 1!
      w.addObject(435, <int, Object>{
        557: 'BigVM',
        RivePropKey.vmDefaultInstanceId: 1,
      });
      for (int i = 0; i < 130; i++) {
        w.addObject(431, <int, Object>{557: 'n$i'});
      }
      w.addObject(
          434, <int, Object>{557: 'items', 565: 0}); // list at index 130

      // Instances for ItemVM (tk=437, prop 566 = viewModelId; global 0, 1)
      w.addObject(437, <int, Object>{RivePropKey.name: 'I0', 566: 0});
      w.addObject(433, <int, Object>{554: 0, 561: 'First'});
      w.addObject(437, <int, Object>{RivePropKey.name: 'I1', 566: 0});
      w.addObject(433, <int, Object>{554: 0, 561: 'Second'});

      // Instances for BigVM (global 2, 3)
      w.addObject(437, <int, Object>{RivePropKey.name: 'Def0', 566: 1});
      w.addObject(437, <int, Object>{RivePropKey.name: 'Def1', 566: 1});
      w.addObject(442, <int, Object>{
        554: 127,
        575: 77.0
      }); // property index 127 (former 0x7F sentinel!)
      w.addObject(566, <int, Object>{554: 130}); // ViewModelInstanceList
      w.addObject(
          RiveTypeKey.viewModelInstanceListItem, <int, Object>{552: 0, 553: 0});
      w.addObject(
          RiveTypeKey.viewModelInstanceListItem, <int, Object>{552: 0, 553: 1});

      // Artboard bound to BigVM (1) with a Shape whose opacity binds to [1, 127]!
      w.addObject(RiveTypeKey.artboard, <int, Object>{
        RivePropKey.name: 'Main',
        RivePropKey.width: 100.0,
        RivePropKey.height: 100.0,
        583: 1,
      });
      w.addObject(RiveTypeKey.shape, <int, Object>{
        RivePropKey.name: 'S',
        RivePropKey.parentId: 0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.opacity,
        588: _vmPathBytes(<int>[1, 127]),
      });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      expect(data.viewModels[1].defaultInstanceId, 1);
      final ViewModelInstanceData def1 = data.viewModelInstances[3];
      final ViewModelInstanceValueData listVal = def1.values.firstWhere(
        (ViewModelInstanceValueData v) => v.propertyIndex == 130,
      );
      expect(listVal.listItemInstanceIndices, <int>[0, 1]);
      // Property index 127 must NOT be rejected by a 0x7F sentinel!
      expect(data.dataBindings.length, 1);
      expect(data.dataBindings.first.sourcePath, <int>[1, 127]);
    });

    test(
        'compiles live A op B, string, and color ViewModelTransitionCondition (482) and enum/color/sub/mul/copy listener actions',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{});

      // DataEnum 0: Mode (tk=438) + DataEnumValue (tk=445)
      w.addObject(438, <int, Object>{557: 'Mode'});
      w.addObject(445, <int, Object>{578: 'Off'});
      w.addObject(445, <int, Object>{578: 'On'});
      w.addObject(445, <int, Object>{578: 'Turbo'});

      // Converters for listener number sub & mul:
      // 0: Operation sub 5.0 (tk=500, prop 683=1 sub, prop 681=5.0)
      w.addObject(500, <int, Object>{683: 1, 681: 5.0});
      // 1: Operation mul 3.0 (tk=500, prop 683=2 mul, prop 681=3.0)
      w.addObject(500, <int, Object>{683: 2, 681: 3.0});

      // VM 0: 0=a(num), 1=b(num), 2=label(str), 3=tint(color), 4=mode(enum)
      w.addObject(435, <int, Object>{557: 'VM'});
      w.addObject(431, <int, Object>{557: 'a'});
      w.addObject(431, <int, Object>{557: 'b'});
      w.addObject(443, <int, Object>{557: 'label'});
      w.addObject(440, <int, Object>{557: 'tint'});
      w.addObject(439, <int, Object>{557: 'mode', 574: 0});

      // Artboard + StateMachine
      w.addObject(RiveTypeKey.artboard, <int, Object>{
        RivePropKey.name: 'CondAB',
        RivePropKey.width: 100.0,
        RivePropKey.height: 100.0,
        583: 0,
      });
      // 1: Shape target for listener
      w.addObject(RiveTypeKey.shape, <int, Object>{
        RivePropKey.name: 'Btn',
        RivePropKey.parentId: 0,
      });
      w.addObject(RiveTypeKey.rectangle, <int, Object>{
        RivePropKey.parentId: 1,
        RivePropKey.paramWidth: 50.0,
        RivePropKey.paramHeight: 50.0,
      });
      // LinearAnimation (index 0)
      w.addObject(RiveTypeKey.linearAnimation, <int, Object>{
        RivePropKey.animName: 'Idle',
        RivePropKey.animFps: 60,
        RivePropKey.animDuration: 60,
      });
      // StateMachine
      w.addObject(RiveTypeKey.stateMachine, <int, Object>{
        RivePropKey.animName: 'SM',
      });
      // Layer
      w.addObject(RiveTypeKey.stateMachineLayer, <int, Object>{
        RivePropKey.smName: 'L0',
      });
      // EntryState (0), AnimationState (1)
      w.addObject(RiveTypeKey.entryState, <int, Object>{});
      w.addObject(RiveTypeKey.animationState, <int, Object>{
        RivePropKey.stateAnimationId: 0,
      });
      // Transition from Entry -> Anim with 3 ViewModelTransitionConditions (482)
      w.addObject(RiveTypeKey.stateTransition, <int, Object>{
        RivePropKey.transitionStateToId: 1,
      });
      // Condition 0: live A > B (op=5 gt)
      w.addObject(
          RiveTypeKey.viewModelTransitionCondition, <int, Object>{650: 5});
      w.addObject(473, <int, Object>{});
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        588: _vmPathBytes(<int>[0, 0])
      });
      w.addObject(473, <int, Object>{});
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        588: _vmPathBytes(<int>[0, 1])
      });
      // Condition 1: label == 'go' (op=0 eq)
      w.addObject(
          RiveTypeKey.viewModelTransitionCondition, <int, Object>{650: 0});
      w.addObject(471, <int, Object>{});
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        588: _vmPathBytes(<int>[0, 2])
      });
      w.addObject(487, <int, Object>{654: 'go'});
      // Condition 2: tint == 0xFFFF0000 (op=0 eq)
      w.addObject(
          RiveTypeKey.viewModelTransitionCondition, <int, Object>{650: 0});
      w.addObject(475, <int, Object>{});
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        588: _vmPathBytes(<int>[0, 3])
      });
      w.addObject(488, <int, Object>{651: const RiveColor(0xFFFF0000)});

      // Listener on Btn (obj 1) with enum, color, sub, mul, and copy actions
      w.addObject(RiveTypeKey.stateMachineListener, <int, Object>{
        RivePropKey.smName: 'Tap',
        RivePropKey.listenerTargetId: 1,
        RivePropKey.listenerTypeValue: 2, // pointerDown
      });
      // Enum change: mode = 2
      w.addObject(RiveTypeKey.listenerVmEnumChange, <int, Object>{637: 2});
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        587: 1,
        588: _vmPathBytes(<int>[0, 4]),
      });
      // Color change: tint = 0xFF00FF00
      w.addObject(RiveTypeKey.listenerVmColorChange, <int, Object>{
        638: const RiveColor(0xFF00FF00),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        587: 1,
        588: _vmPathBytes(<int>[0, 3]),
      });
      // Number sub: a -= 5 (converter 0)
      w.addObject(RiveTypeKey.listenerVmNumberChange, <int, Object>{});
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        587: 1,
        588: _vmPathBytes(<int>[0, 0]),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        587: 0,
        588: _vmPathBytes(<int>[0, 0]),
        660: 0,
      });
      // Number mul: a *= 3 (converter 1)
      w.addObject(RiveTypeKey.listenerVmNumberChange, <int, Object>{});
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        587: 1,
        588: _vmPathBytes(<int>[0, 0]),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        587: 0,
        588: _vmPathBytes(<int>[0, 0]),
        660: 1,
      });
      // Copy property: a = b
      w.addObject(RiveTypeKey.listenerVmNumberChange, <int, Object>{});
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        587: 1,
        588: _vmPathBytes(<int>[0, 0]),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        587: 0,
        588: _vmPathBytes(<int>[0, 1]),
      });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      expect(data.vmTransitionConditions.length, 3);
      // Condition 0: live A > B (NOT miscompiled as numberChanged!)
      expect(
          data.vmTransitionConditions[0].kind, VmConditionKind.numberCompare);
      expect(data.vmTransitionConditions[0].op, ConditionOp.greaterThan);
      expect(data.vmTransitionConditions[0].sourcePath, <int>[0, 0]);
      expect(data.vmTransitionConditions[0].rhsSourcePath, <int>[0, 1]);
      // Condition 1: stringCompare == 'go'
      expect(
          data.vmTransitionConditions[1].kind, VmConditionKind.stringCompare);
      expect(
          data.stringAt(data.vmTransitionConditions[1].compareStringId), 'go');
      // Condition 2: colorCompare == 0xFFFF0000
      expect(data.vmTransitionConditions[2].kind, VmConditionKind.colorCompare);
      expect(data.vmTransitionConditions[2].compareInt, 0xFFFF0000);

      final List<VmListenerActionData> acts = data.vmListenerActions;
      expect(
          acts.any((VmListenerActionData a) =>
              a.op == VmActionOp.setEnum && a.intValue == 2),
          isTrue);
      expect(
          acts.any((VmListenerActionData a) =>
              a.op == VmActionOp.setColor && a.intValue == 0xFF00FF00),
          isTrue);
      expect(
          acts.any((VmListenerActionData a) =>
              a.op == VmActionOp.subNumberFromPath &&
              (a.numberValue - 5.0).abs() < 1e-4),
          isTrue);
      expect(
          acts.any((VmListenerActionData a) =>
              a.op == VmActionOp.mulNumberFromPath &&
              (a.numberValue - 3.0).abs() < 1e-4),
          isTrue);
      expect(
          acts.any((VmListenerActionData a) =>
              a.op == VmActionOp.copyProperty &&
              a.valuePath != null &&
              a.valuePath!.length == 2 &&
              a.valuePath![1] == 1),
          isTrue);
    });

    test(
        'lowers multi-step DataConverterGroup (RangeMapper + Operation + Interpolator) and all new DataBindTargetKinds',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter()
        ..addObject(RiveTypeKey.backboard, <int, Object>{});

      // Global CubicInterpolator (index 0)
      w.addObject(RiveTypeKey.cubicInterpolator, <int, Object>{
        RivePropKey.interpX1: 0.2,
        RivePropKey.interpY1: 0.0,
        RivePropKey.interpX2: 0.8,
        RivePropKey.interpY2: 1.0,
      });

      // VM 0: 0=val(num), 1=flag(bool), 2=col(color)
      w.addObject(435, <int, Object>{557: 'VM'});
      w.addObject(431, <int, Object>{557: 'val'});
      w.addObject(448, <int, Object>{557: 'flag'});
      w.addObject(440, <int, Object>{557: 'col'});

      // Converters:
      // 0: RangeMapper (519)
      w.addObject(519, <int, Object>{
        716: 0.0, // minIn
        717: 100.0, // maxIn
        718: 0.0, // minOut
        719: 1.0, // maxOut
        720: 1, // clamp
      });
      // 1: Operation (500) multiply by 2
      w.addObject(500, <int, Object>{
        683: 2, // mul
        681: 2.0,
      });
      // 2: Interpolator (534) referencing cubic interpolator 0, duration 0.5s
      w.addObject(534, <int, Object>{
        757: 0,
        756: 0.5,
      });
      // 3: Group (499) chaining 0 -> 1 -> 2
      w.addObject(499, <int, Object>{});
      w.addObject(498, <int, Object>{679: 0});
      w.addObject(498, <int, Object>{679: 1});
      w.addObject(498, <int, Object>{679: 2});

      // Artboard 0 with Shape, Stroke, TrimPath, LinearGradient, GradientStop, Solo, FollowPath, TranslationConstraint
      w.addObject(RiveTypeKey.artboard, <int, Object>{
        RivePropKey.name: 'TargetsAB',
        RivePropKey.width: 200.0,
        RivePropKey.height: 200.0,
        583: 0,
      });
      // 1: Shape (binds drawableFlags -> nodeVisible)
      w.addObject(RiveTypeKey.shape, <int, Object>{
        RivePropKey.name: 'Sh',
        RivePropKey.parentId: 0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.drawableFlags,
        588: _vmPathBytes(<int>[0, 1]),
      });
      // 2: Rectangle
      w.addObject(RiveTypeKey.rectangle, <int, Object>{
        RivePropKey.parentId: 1,
        RivePropKey.paramWidth: 80.0,
        RivePropKey.paramHeight: 40.0,
      });
      // 3: Stroke (binds thickness with converter group 3, and paint opacity)
      w.addObject(RiveTypeKey.stroke, <int, Object>{
        RivePropKey.parentId: 1,
        RivePropKey.paintIsVisible: 1,
        RivePropKey.thickness: 2.0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.thickness,
        588: _vmPathBytes(<int>[0, 0]),
        660: 3, // converter group 3!
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.paintOpacity,
        588: _vmPathBytes(<int>[0, 0]),
      });
      // 4: LinearGradient (binds startX, endX, endY)
      w.addObject(RiveTypeKey.linearGradient, <int, Object>{
        RivePropKey.parentId: 3,
        RivePropKey.gradStartX: 0.0,
        RivePropKey.gradStartY: 0.0,
        RivePropKey.gradEndX: 100.0,
        RivePropKey.gradEndY: 100.0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.gradStartX,
        588: _vmPathBytes(<int>[0, 0]),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.gradEndX,
        588: _vmPathBytes(<int>[0, 0]),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.gradEndY,
        588: _vmPathBytes(<int>[0, 0]),
      });
      // 5: GradientStop 0 (binds color & pos)
      w.addObject(RiveTypeKey.gradientStop, <int, Object>{
        RivePropKey.parentId: 4,
        RivePropKey.stopColor: const RiveColor(0xFFFF0000),
        RivePropKey.stopPosition: 0.0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.stopColor,
        588: _vmPathBytes(<int>[0, 2]),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.stopPosition,
        588: _vmPathBytes(<int>[0, 0]),
      });
      // 6: GradientStop 1
      w.addObject(RiveTypeKey.gradientStop, <int, Object>{
        RivePropKey.parentId: 4,
        RivePropKey.stopColor: const RiveColor(0xFF0000FF),
        RivePropKey.stopPosition: 1.0,
      });
      // 7: TrimPath (binds start, end, offset)
      w.addObject(RiveTypeKey.trimPath, <int, Object>{
        RivePropKey.parentId: 3,
        RivePropKey.trimStart: 0.0,
        RivePropKey.trimEnd: 1.0,
        RivePropKey.trimOffset: 0.0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.trimStart,
        588: _vmPathBytes(<int>[0, 0]),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.trimEnd,
        588: _vmPathBytes(<int>[0, 0]),
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.trimOffset,
        588: _vmPathBytes(<int>[0, 0]),
      });
      // 8: Solo (binds activeComponentId -> soloActiveChild)
      w.addObject(RiveTypeKey.solo, <int, Object>{
        RivePropKey.name: 'SoloNode',
        RivePropKey.parentId: 0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.soloActiveComponentId,
        588: _vmPathBytes(<int>[0, 0]),
      });
      // 9: FollowPathConstraint on Shape (binds distance -> followPathDistance)
      w.addObject(RiveTypeKey.followPathConstraint, <int, Object>{
        RivePropKey.parentId: 1,
        RivePropKey.constraintTargetId: 1,
        RivePropKey.followPathDistance: 0.0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.followPathDistance,
        588: _vmPathBytes(<int>[0, 0]),
      });
      // 10: TranslationConstraint on Shape (binds strength -> constraintStrength)
      w.addObject(RiveTypeKey.translationConstraint, <int, Object>{
        RivePropKey.parentId: 1,
        RivePropKey.constraintTargetId: 8,
        RivePropKey.constraintStrength: 1.0,
      });
      w.addObject(RiveTypeKey.dataBindContext, <int, Object>{
        586: RivePropKey.constraintStrength,
        588: _vmPathBytes(<int>[0, 0]),
      });

      final VectorAnimationData data = compileAndDecode(w.toBytes());
      final Set<DataBindTargetKind> kinds =
          data.dataBindings.map((DataBindData b) => b.targetKind).toSet();

      expect(
          kinds,
          containsAll(<DataBindTargetKind>{
            DataBindTargetKind.nodeVisible,
            DataBindTargetKind.strokeThickness,
            DataBindTargetKind.paintOpacity,
            DataBindTargetKind.shaderGradStartX,
            DataBindTargetKind.shaderGradEndX,
            DataBindTargetKind.shaderGradEndY,
            DataBindTargetKind.gradientStopColor,
            DataBindTargetKind.gradientStopPos,
            DataBindTargetKind.trimStart,
            DataBindTargetKind.trimEnd,
            DataBindTargetKind.trimOffset,
            DataBindTargetKind.soloActiveChild,
            DataBindTargetKind.followPathDistance,
            DataBindTargetKind.constraintStrength,
          }));

      // Verify the 3-step converterChain on strokeThickness binding
      final DataBindData thicknessBind = data.dataBindings.firstWhere(
        (DataBindData b) => b.targetKind == DataBindTargetKind.strokeThickness,
      );
      expect(thicknessBind.converterChain.length, 3);
      expect(thicknessBind.converterChain[0].kind,
          DataConverterStepKind.rangeMapper);
      expect(thicknessBind.converterChain[1].kind,
          DataConverterStepKind.operation);
      expect(thicknessBind.converterChain[2].kind,
          DataConverterStepKind.interpolate);
      expect(
        thicknessBind.converterChain[2].flags & 0x0F,
        DataConverterEasing.cubic.index,
      );
      expect(thicknessBind.converterChain[2].p0, closeTo(0.5, 1e-4));
      expect(thicknessBind.converterChain[2].p1, closeTo(0.2, 1e-4));
    });
  });
}
