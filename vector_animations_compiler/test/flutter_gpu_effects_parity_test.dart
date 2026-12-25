// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

IrDocument _effectDoc({
  required List<IrEffect> effects,
  List<IrNode>? nodes,
  List<IrTrack>? tracks,
}) =>
    IrDocument(
      width: 128,
      height: 128,
      fps: 30,
      inPoint: 0,
      outPoint: 30,
      sourceFormat: 'test',
      geometries: <IrGeometry>[
        IrGeometry(
          kind: GeometryKind.rect,
          params: <double>[0.0, 0.0, 64.0, 64.0, 0.0],
        ),
      ],
      paints: <IrPaint>[
        IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000),
      ],
      effects: effects,
      compositions: <IrComposition>[
        IrComposition(
          name: 'main',
          width: 128,
          height: 128,
          nodes: nodes ??
              <IrNode>[
                IrNode(
                  id: 0,
                  name: 'target',
                  kind: NodeKind.shape,
                  geometryIds: <int>[0],
                  paintIds: <int>[0],
                  effectIds: <int>[0],
                ),
              ],
        ),
      ],
      animations: <IrAnimation>[
        IrAnimation(
          name: 'default',
          fps: 30,
          inPoint: 0,
          outPoint: 30,
          tracks: tracks,
        ),
      ],
    );

List<int> _findCompositeCmd(VgpuData data, int blitMode) {
  for (int i = 0; i < data.commandCount; i++) {
    final int off = i * kVgpuCommandStride;
    if (data.commands[off] == VgpuCmdOp.compositeOffscreen &&
        data.commands[off + 3] == blitMode) {
      return data.commands.sublist(off, off + kVgpuCommandStride);
    }
  }
  return const <int>[];
}

double _i2f(int bits) {
  final ByteData bd = ByteData(4)..setInt32(0, bits, Endian.little);
  return bd.getFloat32(0, Endian.little);
}

void main() {
  group('FlutterGpuBackend effects parity encoding', () {
    test('colorMatrix (grayscale, invert, sepia) emits blitMode 10 & 20 floats',
        () {
      const Map<String, List<double>> matrices = <String, List<double>>{
        'grayscale': <double>[
          0.2126, 0.7152, 0.0722, 0, 0, //
          0.2126, 0.7152, 0.0722, 0, 0, //
          0.2126, 0.7152, 0.0722, 0, 0, //
          0, 0, 0, 1, 0, //
        ],
        'invert': <double>[
          -1, 0, 0, 0, 255, //
          0, -1, 0, 0, 255, //
          0, 0, -1, 0, 255, //
          0, 0, 0, 1, 0, //
        ],
        'sepia': <double>[
          0.393, 0.769, 0.189, 0, 10, //
          0.349, 0.686, 0.168, 0, -5, //
          0.272, 0.534, 0.131, 0, 0, //
          0, 0, 0, 1, 12.75, //
        ],
      };

      for (final MapEntry<String, List<double>> entry in matrices.entries) {
        final IrDocument doc = _effectDoc(
          effects: <IrEffect>[
            IrEffect(kind: EffectKind.colorMatrix, params: entry.value),
          ],
        );
        final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
        expect(out.warnings, isEmpty, reason: entry.key);

        final VgpuData decoded = VgpuCodec.decode(out.bytes);
        final List<int> cmd = _findCompositeCmd(decoded, 10);
        expect(cmd, isNotEmpty, reason: '${entry.key} should emit blitMode 10');

        final int matOff = cmd[8];
        expect(cmd[9], equals(20));
        expect(matOff, greaterThanOrEqualTo(0));
        expect(matOff + 20, lessThanOrEqualTo(decoded.keyframeFloats.length));

        for (int row = 0; row < 4; row++) {
          for (int col = 0; col < 5; col++) {
            final int idx = row * 5 + col;
            final double expected =
                col == 4 ? entry.value[idx] / 255.0 : entry.value[idx];
            expect(
              decoded.keyframeFloats[matOff + idx],
              closeTo(expected, 1e-5),
              reason: '${entry.key}[$idx]',
            );
          }
        }
      }
    });

    test(
        'anisotropic gaussianBlur encodes sigmaY and blurSigmaY track in arg11',
        () {
      // Static horizontal-only blur: sigmaX=8, sigmaY=0
      final FlutterGpuOutput hOnly = const FlutterGpuBackend().emit(
        _effectDoc(
          effects: <IrEffect>[
            IrEffect(kind: EffectKind.gaussianBlur, params: <double>[8.0, 0.0]),
          ],
        ),
      );
      expect(hOnly.warnings, isEmpty);
      final VgpuData hDecoded = VgpuCodec.decode(hOnly.bytes);
      final List<int> hCmd = _findCompositeCmd(hDecoded, 5);
      expect(_i2f(hCmd[7]), closeTo(8.0, 1e-5));
      expect(hCmd[11], greaterThan(0));
      expect(hDecoded.keyframeFloats[hCmd[11] - 1], closeTo(0.0, 1e-5));
      expect(hDecoded.keyframeFloats[hCmd[11]], closeTo(0.0, 1e-5));

      // Static anisotropic blur: sigmaX=2, sigmaY=10
      final FlutterGpuOutput aniso = const FlutterGpuBackend().emit(
        _effectDoc(
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.gaussianBlur,
              params: <double>[2.0, 10.0],
            ),
          ],
        ),
      );
      expect(aniso.warnings, isEmpty);
      final VgpuData aDecoded = VgpuCodec.decode(aniso.bytes);
      final List<int> aCmd = _findCompositeCmd(aDecoded, 5);
      expect(_i2f(aCmd[7]), closeTo(2.0, 1e-5));
      expect(aCmd[11], greaterThan(0));
      expect(aDecoded.keyframeFloats[aCmd[11] - 1], closeTo(10.0, 1e-5));
      expect(aDecoded.keyframeFloats[aCmd[11]], closeTo(0.0, 1e-5));

      // Isotropic blur stays compact (arg11 == 0)
      final FlutterGpuOutput iso = const FlutterGpuBackend().emit(
        _effectDoc(
          effects: <IrEffect>[
            IrEffect(kind: EffectKind.gaussianBlur, params: <double>[4.0, 4.0]),
          ],
        ),
      );
      expect(iso.warnings, isEmpty);
      final List<int> isoCmd = _findCompositeCmd(iso.data, 5);
      expect(isoCmd[11], equals(0));

      // Animated blurSigmaY even when static sigmaX == sigmaY
      final FlutterGpuOutput animY = const FlutterGpuBackend().emit(
        _effectDoc(
          effects: <IrEffect>[
            IrEffect(kind: EffectKind.gaussianBlur, params: <double>[4.0, 4.0]),
          ],
          tracks: <IrTrack>[
            IrTrack(
              targetKind: TrackTargetKind.effect,
              targetId: 0,
              property: AnimatedProperty.blurSigmaY,
              valueType: KeyframeValueType.scalar,
              keyframes: <IrKeyframe>[
                IrKeyframe(
                  frame: 0,
                  valueType: KeyframeValueType.scalar,
                  scalarValue: 0.0,
                ),
                IrKeyframe(
                  frame: 30,
                  valueType: KeyframeValueType.scalar,
                  scalarValue: 12.0,
                ),
              ],
            ),
          ],
        ),
      );
      expect(animY.warnings, isEmpty);
      final VgpuData ayDecoded = VgpuCodec.decode(animY.bytes);
      final List<int> ayCmd = _findCompositeCmd(ayDecoded, 5);
      expect(ayCmd[11], greaterThan(0));
      expect(ayDecoded.keyframeFloats[ayCmd[11] - 1], closeTo(4.0, 1e-5));
      final int trSigYPlus1 = ayDecoded.keyframeFloats[ayCmd[11]].round();
      expect(trSigYPlus1, greaterThan(0));
      expect(trSigYPlus1 - 1, lessThan(ayDecoded.trackHeaders.length ~/ 4));
    });

    test('dropShadow >= 1023 track index uses negative keyframeFloats sentinel',
        () {
      final List<IrNode> nodes = <IrNode>[];
      final List<IrTrack> tracks = <IrTrack>[];
      for (int i = 0; i < 1024; i++) {
        nodes.add(IrNode(id: i, name: 'n$i', kind: NodeKind.group));
        tracks.add(
          IrTrack(
            targetKind: TrackTargetKind.node,
            compositionIndex: 0,
            targetId: i,
            property: AnimatedProperty.opacity,
            valueType: KeyframeValueType.scalar,
            keyframes: <IrKeyframe>[
              IrKeyframe(
                frame: 0,
                valueType: KeyframeValueType.scalar,
                scalarValue: 1.0,
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.scalar,
                scalarValue: 0.5,
              ),
            ],
          ),
        );
      }
      nodes.add(
        IrNode(
          id: 1024,
          name: 'shadowed',
          kind: NodeKind.shape,
          geometryIds: <int>[0],
          paintIds: <int>[0],
          effectIds: <int>[0],
        ),
      );
      tracks.add(
        IrTrack(
          targetKind: TrackTargetKind.effect,
          targetId: 0,
          property: AnimatedProperty.blurSigmaX,
          valueType: KeyframeValueType.scalar,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.scalar,
              scalarValue: 2.0,
            ),
            IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.scalar,
              scalarValue: 10.0,
            ),
          ],
        ),
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(
        _effectDoc(
          effects: <IrEffect>[
            IrEffect(
              kind: EffectKind.dropShadow,
              params: <double>[4.0, 4.0, 2.0],
              intParams: <int>[0xFF000000],
            ),
          ],
          nodes: nodes,
          tracks: tracks,
        ),
      );
      expect(out.warnings, isEmpty);

      final VgpuData decoded = VgpuCodec.decode(out.bytes);
      final List<int> cmd = _findCompositeCmd(decoded, 7);
      expect(cmd, isNotEmpty);
      final int packed = cmd[10];
      expect(packed, lessThan(0));
      final int extOff = -1 - packed;
      expect(extOff + 2, lessThan(decoded.keyframeFloats.length));
      // trPos absent (-1), trCol absent (-1), trSig >= 1023
      expect(decoded.keyframeFloats[extOff].round(), equals(-1));
      expect(decoded.keyframeFloats[extOff + 1].round(), equals(-1));
      expect(
        decoded.keyframeFloats[extOff + 2].round(),
        greaterThanOrEqualTo(1023),
      );
    });
  });
}
