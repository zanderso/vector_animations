// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Builds a minimal single-shape analytic [IrDocument] that is eligible for
/// VANIM, GLSL, and Flutter GPU by default.
IrDocument _minimalEligibleDoc({
  List<IrGeometry>? extraGeometries,
  List<IrShader>? shaders,
  List<IrPaint>? extraPaints,
  List<IrEffect>? effects,
  List<IrComposition>? compositions,
  List<IrAnimation>? animations,
  List<IrStateMachine>? stateMachines,
  List<IrGeometrySkin>? skins,
  List<IrViewModelDef>? viewModels,
  List<IrDataBind>? dataBindings,
  List<IrArtboardList>? artboardLists,
  List<IrVmTransitionCondition>? vmTransitionConditions,
  List<IrVmListenerAction>? vmListenerActions,
  List<IrNestedStateMachine>? nestedStateMachines,
  List<IrFollowPath>? followPaths,
  List<IrLiveConstraint>? liveConstraints,
}) {
  return IrDocument(
    width: 128,
    height: 128,
    fps: 60,
    geometries: <IrGeometry>[
      IrGeometry(kind: GeometryKind.ellipse, params: <double>[64, 64, 24, 24]),
      ...?extraGeometries,
    ],
    shaders: shaders,
    paints: <IrPaint>[
      IrPaint(style: CodecPaintStyle.fill, color: 0xFF3A86FF),
      ...?extraPaints,
    ],
    effects: effects,
    compositions: compositions ??
        <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
    animations: animations ??
        <IrAnimation>[
          IrAnimation(name: 'main', fps: 60, inPoint: 0, outPoint: 60),
        ],
    stateMachines: stateMachines,
    skins: skins,
    viewModels: viewModels,
    dataBindings: dataBindings,
    artboardLists: artboardLists,
    vmTransitionConditions: vmTransitionConditions,
    vmListenerActions: vmListenerActions,
    nestedStateMachines: nestedStateMachines,
    followPaths: followPaths,
    liveConstraints: liveConstraints,
  );
}

Uint8List _makeDotLottieZip({
  required Map<String, Object?> manifest,
  required Map<String, String> files,
}) {
  final Archive archive = Archive();
  final List<int> manifestBytes = utf8.encode(jsonEncode(manifest));
  archive.addFile(
      ArchiveFile('manifest.json', manifestBytes.length, manifestBytes));
  for (final MapEntry<String, String> e in files.entries) {
    final List<int> bytes = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

String _minimalLottieJson({
  int w = 100,
  int h = 100,
  String? slotId,
  List<double> color = const <double>[1, 0, 0, 1],
}) {
  final Map<String, Object?> colorProp = <String, Object?>{
    'a': 0,
    'k': color,
    if (slotId != null) 'sid': slotId,
  };
  return jsonEncode(<String, Object?>{
    'v': '5.7.4',
    'fr': 30,
    'ip': 0,
    'op': 30,
    'w': w,
    'h': h,
    'nm': 'box',
    'layers': <Object?>[
      <String, Object?>{
        'ty': 4,
        'nm': 'rect',
        'ip': 0,
        'op': 30,
        'st': 0,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'r': <String, Object?>{'a': 0, 'k': 0},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[50, 50, 0]
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0, 0]
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100, 100]
          },
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'rc',
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0]
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[40, 40]
            },
            'r': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'fl',
            'c': colorProp,
            'o': <String, Object?>{'a': 0, 'k': 100},
          },
        ],
      },
    ],
  });
}

void main() {
  const BackendSelector selector = BackendSelector();
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const SelectionContext desktop = SelectionContext(
    deviceTier: DeviceTier.desktopMetal,
  );

  group('BackendSelector modern Rive/VGPU/GLSL fidelity gates', () {
    test('baseline minimal doc is eligible for all three backends', () {
      final BackendSelectionResult res = selector.select(
        _minimalEligibleDoc(),
        context: desktop,
      );
      expect(
        res.eligible,
        equals(<OutputFormat>{
          OutputFormat.vanim,
          OutputFormat.glslShader,
          OutputFormat.flutterGpu,
        }),
      );
    });

    test('doc.skins disqualifies GLSL while keeping Flutter GPU eligible', () {
      final IrDocument doc = _minimalEligibleDoc(
        skins: <IrGeometrySkin>[
          IrGeometrySkin(
            geometryId: 0,
            compositionIndex: 0,
            shapeNodeIndex: 0,
            tendonBoneNodeIndices: <int>[0],
            tendonInvBindMatrices: <double>[1, 0, 0, 1, 0, 0],
            baseCoords: <double>[0, 0],
            packedBoneIndices: <int>[0],
            packedWeights: <int>[255],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasSkins, isTrue);
      expect(res.disqualifiedReasons, contains(OutputFormat.glslShader));
      expect(res.eligible, contains(OutputFormat.flutterGpu));
      expect(res.eligible, contains(OutputFormat.vanim));
    });

    test(
        'GeometryKind.uvMesh disqualifies GLSL while keeping Flutter GPU eligible',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        extraGeometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.uvMesh,
            coordinates: <double>[0, 0, 10, 0, 0, 10],
            params: <double>[0, 0, 1, 0, 0, 1],
            indices: <int>[0, 1, 2],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasUvMesh, isTrue);
      expect(res.disqualifiedReasons, contains(OutputFormat.glslShader));
      expect(res.eligible, contains(OutputFormat.flutterGpu));
    });

    test('NodeKind.solo disqualifies GLSL while keeping Flutter GPU eligible',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(id: 0, kind: NodeKind.solo),
              IrNode(
                id: 1,
                parentId: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasSolo, isTrue);
      expect(res.disqualifiedReasons, contains(OutputFormat.glslShader));
      expect(res.eligible, contains(OutputFormat.flutterGpu));
    });

    test('NodeKind.bone disqualifies GLSL while keeping Flutter GPU eligible',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(id: 0, kind: NodeKind.bone),
              IrNode(
                id: 1,
                parentId: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasBones, isTrue);
      expect(res.disqualifiedReasons, contains(OutputFormat.glslShader));
      expect(res.eligible, contains(OutputFormat.flutterGpu));
    });

    test('doc.viewModels disqualifies both GLSL and Flutter GPU', () {
      final IrDocument doc = _minimalEligibleDoc(
        viewModels: <IrViewModelDef>[IrViewModelDef(name: 'MainVM')],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasViewModels, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
      expect(res.selected, equals(OutputFormat.vanim));
    });

    test('doc.dataBindings disqualifies both GLSL and Flutter GPU', () {
      final IrDocument doc = _minimalEligibleDoc(
        dataBindings: <IrDataBind>[
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.nodeOpacity,
            targetId: 0,
            sourcePath: <int>[0, 0],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasDataBindings, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
    });

    test('doc.artboardLists disqualifies both GLSL and Flutter GPU', () {
      final IrDocument doc = _minimalEligibleDoc(
        artboardLists: <IrArtboardList>[
          IrArtboardList(
            compositionIndex: 0,
            hostNodeId: 0,
            itemCompositionIndex: 0,
            sourcePath: <int>[0, 0],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasArtboardLists, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
    });

    test('doc.vmTransitionConditions disqualifies both GLSL and Flutter GPU',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        vmTransitionConditions: <IrVmTransitionCondition>[
          IrVmTransitionCondition(
            stateMachineIndex: 0,
            layerIndex: 0,
            transitionIndex: 0,
            sourcePath: <int>[0, 0],
            kind: VmConditionKind.boolCompare,
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasVmTransitionConditions, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
    });

    test(
        'doc.vmListenerActions (non-pointer & pointer) disqualifies GLSL and Flutter GPU',
        () {
      final IrDocument eventDoc = _minimalEligibleDoc(
        vmListenerActions: <IrVmListenerAction>[
          IrVmListenerAction(
            triggerKind: VmActionTriggerKind.animationEvent,
            op: VmActionOp.setBool,
            targetPath: <int>[0, 0],
            intValue: 1,
          ),
        ],
      );
      final BackendSelectionResult eventRes =
          selector.select(eventDoc, context: desktop);
      expect(eventRes.metrics.hasVmListenerActions, isTrue);
      expect(eventRes.metrics.hasPointerListeners, isFalse);
      expect(eventRes.eligible, equals(<OutputFormat>{OutputFormat.vanim}));

      final IrDocument pointerDoc = _minimalEligibleDoc(
        vmListenerActions: <IrVmListenerAction>[
          IrVmListenerAction(
            triggerKind: VmActionTriggerKind.pointer,
            op: VmActionOp.toggleBool,
            targetPath: <int>[0, 0],
            targetNodeId: 0,
            pointerEvent: PointerListenerEvent.pointerDown,
          ),
        ],
      );
      final BackendSelectionResult pointerRes =
          selector.select(pointerDoc, context: desktop);
      expect(pointerRes.metrics.hasVmListenerActions, isTrue);
      expect(pointerRes.metrics.hasPointerListeners, isTrue);
      expect(pointerRes.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
    });

    test('doc.nestedStateMachines disqualifies both GLSL and Flutter GPU', () {
      final IrDocument doc = _minimalEligibleDoc(
        nestedStateMachines: <IrNestedStateMachine>[
          IrNestedStateMachine(
            compositionIndex: 0,
            precompNodeId: 0,
            targetStateMachineIndex: 0,
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasNestedStateMachines, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
    });

    test('doc.followPaths disqualifies both GLSL and Flutter GPU', () {
      final IrDocument doc = _minimalEligibleDoc(
        followPaths: <IrFollowPath>[
          IrFollowPath(
            compositionIndex: 0,
            ownerNodeId: 0,
            pathGeometryId: 0,
            pathShapeNodeId: 0,
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasFollowPaths, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
    });

    test('doc.liveConstraints disqualifies both GLSL and Flutter GPU', () {
      final IrDocument doc = _minimalEligibleDoc(
        liveConstraints: <IrLiveConstraint>[
          IrLiveConstraint(
            kind: LiveConstraintKind.distance,
            compositionIndex: 0,
            ownerNodeId: 0,
            targetNodeId: 0,
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasLiveConstraints, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
    });
  });

  group('BackendSelector Flutter GPU blend gate', () {
    test('allows top-level unclipped W3C programmable blend on shape and paint',
        () {
      final IrDocument nodeBlendDoc = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                blendMode: CodecBlendMode.softLight,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult res1 =
          selector.select(nodeBlendDoc, context: desktop);
      expect(res1.metrics.hasAdvancedBlends, isTrue);
      expect(res1.metrics.hasUnsupportedGpuBlends, isFalse);
      expect(res1.eligible, contains(OutputFormat.flutterGpu));

      final IrDocument paintBlendDoc = _minimalEligibleDoc(
        extraPaints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.fill,
            color: 0xFFFF0066,
            blendMode: CodecBlendMode.overlay,
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[1],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult res2 =
          selector.select(paintBlendDoc, context: desktop);
      expect(res2.metrics.hasAdvancedBlends, isTrue);
      expect(res2.metrics.hasUnsupportedGpuBlends, isFalse);
      expect(res2.eligible, contains(OutputFormat.flutterGpu));
    });

    test('disqualifies clipped W3C programmable blend on Flutter GPU', () {
      final IrDocument clippedSelf = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                blendMode: CodecBlendMode.overlay,
                masks: <IrMask>[
                  IrMask(mode: MaskMode.intersect, geometryId: 0)
                ],
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult resSelf =
          selector.select(clippedSelf, context: desktop);
      expect(resSelf.metrics.hasAdvancedBlends, isTrue);
      expect(resSelf.metrics.hasUnsupportedGpuBlends, isTrue);
      expect(resSelf.disqualifiedReasons, contains(OutputFormat.flutterGpu));

      final IrDocument clippedAncestor = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.group,
                masks: <IrMask>[
                  IrMask(mode: MaskMode.intersect, geometryId: 0)
                ],
              ),
              IrNode(
                id: 1,
                parentId: 0,
                kind: NodeKind.shape,
                blendMode: CodecBlendMode.hardLight,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult resAnc =
          selector.select(clippedAncestor, context: desktop);
      expect(resAnc.metrics.hasUnsupportedGpuBlends, isTrue);
      expect(resAnc.disqualifiedReasons, contains(OutputFormat.flutterGpu));
    });

    test('disqualifies nested offscreen W3C programmable blend on Flutter GPU',
        () {
      final IrDocument nestedOpacityGroup = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(id: 0, kind: NodeKind.group, opacity: 0.5),
              IrNode(
                id: 1,
                parentId: 0,
                kind: NodeKind.shape,
                blendMode: CodecBlendMode.softLight,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
              IrNode(
                id: 2,
                parentId: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult resNested =
          selector.select(nestedOpacityGroup, context: desktop);
      expect(resNested.metrics.hasUnsupportedGpuBlends, isTrue);
      expect(resNested.disqualifiedReasons, contains(OutputFormat.flutterGpu));

      final IrDocument nestedInClippedPrecomp = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(id: 0, kind: NodeKind.precomp, precompIndex: 1),
            ],
          ),
          IrComposition(
            name: 'child',
            width: 128,
            height: 128,
            clipToBounds: true,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                blendMode: CodecBlendMode.difference,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult resPrecomp =
          selector.select(nestedInClippedPrecomp, context: desktop);
      expect(resPrecomp.metrics.hasUnsupportedGpuBlends, isTrue);
      expect(resPrecomp.disqualifiedReasons, contains(OutputFormat.flutterGpu));
    });

    test('disqualifies non-W3C Porter-Duff blends (srcIn/clear) on Flutter GPU',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                blendMode: CodecBlendMode.srcIn,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasAdvancedBlends, isTrue);
      expect(res.metrics.hasUnsupportedGpuBlends, isTrue);
      expect(res.disqualifiedReasons, contains(OutputFormat.flutterGpu));
    });
  });

  group('BackendSelector multi-composition isolation & all-clips inspection',
      () {
    test('keys animatedNodes by (compositionIndex, nodeId)', () {
      final IrDocument doc = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'comp0',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
          IrComposition(
            name: 'comp1',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'anim',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: 1,
                targetId: 0,
                property: AnimatedProperty.rotation,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 3.14),
                ],
              ),
            ],
          ),
        ],
      );
      final IrMetrics m = selector.extractMetrics(doc);
      expect(m.shapeCount, equals(2));
      // Only comp1's node 0 is animated; comp0's node 0 remains static.
      expect(m.staticShapeCount, equals(1));
    });

    test('inspects all clips, not only primaryClip', () {
      final IrDocument doc = _minimalEligibleDoc(
        animations: <IrAnimation>[
          IrAnimation(name: 'idle', fps: 60, inPoint: 0, outPoint: 60),
          IrAnimation(
            name: 'secondary',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: 0,
                targetId: 0,
                property: AnimatedProperty.timeRemap,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 1),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.effect,
                compositionIndex: 0,
                targetId: 0,
                property: AnimatedProperty.roundRadius,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 2),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 12),
                ],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.trackCount, equals(2));
      expect(res.metrics.keyframeCount, equals(4));
      expect(res.metrics.hasTimeRemap, isTrue);
      expect(res.metrics.hasAnimatedRoundOrRepeater, isTrue);
      expect(res.metrics.staticShapeCount, equals(0));
      expect(res.disqualifiedReasons, contains(OutputFormat.glslShader));
    });
  });

  group('VectorAnimationCompiler.detectFormat edge cases', () {
    test('does not misdetect ASCII text starting with x as SVGA', () {
      final Uint8List xmlText =
          Uint8List.fromList(utf8.encode('xml version="1.0"'));
      expect(
        () => compiler.detectFormat(xmlText),
        throwsA(isA<FormatException>()),
      );
      // 'x ' has 0x78 0x20: (0x7820 % 31 == 0) but FDICT bit (0x20) is set.
      final Uint8List xSpace = Uint8List.fromList(utf8.encode('x <svg/>'));
      expect(
        () => compiler.detectFormat(xSpace),
        throwsA(isA<FormatException>()),
      );
      // With an explicit filename hint, 'x...' still resolves by extension.
      expect(
        compiler.detectFormat(xmlText, filenameHint: 'bad.svg'),
        equals(InputAnimationFormat.svg),
      );
    });

    test('detects valid RFC 1950 zlib headers as SVGA', () {
      for (final List<int> hdr in const <List<int>>[
        <int>[0x78, 0x01, 0x00],
        <int>[0x78, 0x5E, 0x00],
        <int>[0x78, 0x9C, 0x00],
        <int>[0x78, 0xDA, 0x00],
      ]) {
        expect(
          compiler.detectFormat(Uint8List.fromList(hdr)),
          equals(InputAnimationFormat.svga),
        );
      }
    });

    test('handles UTF-8 BOM for SVG and Lottie JSON detection and compilation',
        () {
      const String svg =
          '<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><circle cx="32" cy="32" r="10" fill="#ff0000"/></svg>';
      final Uint8List svgBom = Uint8List.fromList(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(svg),
      ]);
      expect(compiler.detectFormat(svgBom), equals(InputAnimationFormat.svg));
      final CompilationResult svgRes = compiler.compileBytes(svgBom);
      expect(svgRes.bytes, isNotEmpty);

      final Uint8List jsonBom = Uint8List.fromList(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(_minimalLottieJson()),
      ]);
      expect(
        compiler.detectFormat(jsonBom),
        equals(InputAnimationFormat.lottieJson),
      );
      final CompilationResult jsonRes = compiler.compileBytes(jsonBom);
      expect(jsonRes.bytes, isNotEmpty);
    });

    test(
        'distinguishes ZIP SVGA 1.x vs dotLottie and rejects corrupt payloads on compile',
        () {
      final Archive svgaZip = Archive()
        ..addFile(ArchiveFile('movie.spec', 2, utf8.encode('{}')));
      final Uint8List svgaZipBytes =
          Uint8List.fromList(ZipEncoder().encode(svgaZip));
      expect(
        compiler.detectFormat(svgaZipBytes),
        equals(InputAnimationFormat.svga),
      );

      final Uint8List dotLottieBytes = _makeDotLottieZip(
        manifest: <String, Object?>{
          'version': '2.0',
          'animations': <Object?>[
            <String, Object?>{'id': 'a1'},
          ],
        },
        files: <String, String>{'a/a1.json': _minimalLottieJson()},
      );
      expect(
        compiler.detectFormat(dotLottieBytes),
        equals(InputAnimationFormat.dotLottie),
      );

      // Corrupt ZIP / gzip / RIV / SVG payloads
      final Uint8List corruptZip =
          Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04, 0xFF, 0xFF]);
      expect(
        compiler.detectFormat(corruptZip),
        equals(InputAnimationFormat.dotLottie),
      );
      expect(() => compiler.compileBytes(corruptZip), throwsA(anything));

      final Uint8List corruptGzip =
          Uint8List.fromList(<int>[0x1F, 0x8B, 0x08, 0xFF, 0x00]);
      expect(
        compiler.detectFormat(corruptGzip),
        equals(InputAnimationFormat.tgs),
      );
      expect(() => compiler.compileBytes(corruptGzip), throwsA(anything));

      final Uint8List corruptRiv =
          Uint8List.fromList(<int>[0x52, 0x49, 0x56, 0x45, 0xFF, 0xFF]);
      expect(
        compiler.detectFormat(corruptRiv),
        equals(InputAnimationFormat.rive),
      );
      expect(() => compiler.compileBytes(corruptRiv), throwsA(anything));

      final Uint8List corruptSvg =
          Uint8List.fromList(utf8.encode('<svg><rect'));
      expect(
        compiler.detectFormat(corruptSvg),
        equals(InputAnimationFormat.svg),
      );
      expect(() => compiler.compileBytes(corruptSvg), throwsA(anything));
    });
  });

  group(
      'VectorAnimationCompiler single-parse auto, injected backends & WebP warnings',
      () {
    test('selectBackend & compileBytesAuto evaluate post-optimization IR', () {
      // Dead invisible <text opacity="0"> is eliminated by DCE under balanced
      // optimization, allowing GLSL to win; under OptimizationGoal.none it
      // survives and forces VANIM.
      const String svgWithDeadText = '''
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128">
  <text x="10" y="20" opacity="0">Dead Text</text>
  <circle cx="64" cy="64" r="20" fill="#3a86ff">
    <animate attributeName="r" values="20;30;20" dur="1s" repeatCount="indefinite"/>
  </circle>
</svg>
''';
      final Uint8List bytes = Uint8List.fromList(utf8.encode(svgWithDeadText));

      final BackendSelectionResult unoptSel = compiler.selectBackend(
        bytes,
        goal: OptimizationGoal.none,
        context: desktop,
      );
      expect(unoptSel.metrics.hasText, isTrue);
      expect(unoptSel.selected, equals(OutputFormat.vanim));

      final BackendSelectionResult optSel = compiler.selectBackend(
        bytes,
        goal: OptimizationGoal.balanced,
        context: desktop,
      );
      expect(optSel.metrics.hasText, isFalse);
      expect(optSel.selected, equals(OutputFormat.glslShader));

      final AutoCompilationResult autoRes = compiler.compileBytesAuto(
        bytes,
        goal: OptimizationGoal.balanced,
        context: desktop,
      );
      expect(autoRes.selection.selected, equals(OutputFormat.glslShader));
      expect(autoRes.fileExtension, equals('frag'));
      expect(autoRes.glsl, isNotNull);
      expect(
        autoRes.ir.compositions.first.nodes
            .any((IrNode n) => n.kind == NodeKind.text),
        isFalse,
      );
    });

    test('uses injected glslBackend and flutterGpuBackend when options omitted',
        () {
      // 10 circles triggers GLSL tile grid when enableTileGrid=true, omitted when false.
      final StringBuffer sb = StringBuffer(
        '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">',
      );
      for (int i = 0; i < 10; i++) {
        sb.write('<circle cx="${20 + i * 16}" cy="100" r="6" fill="#ff006e"/>');
      }
      sb.write('</svg>');
      final Uint8List svgBytes = Uint8List.fromList(utf8.encode(sb.toString()));

      const VectorAnimationCompiler customCompiler = VectorAnimationCompiler(
        glslBackend: GlslShaderBackend(
          options: GlslShaderOptions(enableTileGrid: false),
        ),
        flutterGpuBackend: FlutterGpuBackend(
          options: FlutterGpuOptions(compress: false),
        ),
      );

      final GlslCompilationResult glslNoGrid =
          customCompiler.compileBytesToGlsl(svgBytes);
      expect(glslNoGrid.shader.glslSource, isNot(contains('TILE_RANGE')));

      // Explicit per-call override takes precedence over injected backend.
      final GlslCompilationResult glslWithGrid =
          customCompiler.compileBytesToGlsl(
        svgBytes,
        glslOptions: const GlslShaderOptions(enableTileGrid: true),
      );
      expect(glslWithGrid.shader.glslSource, contains('TILE_RANGE'));

      final FlutterGpuCompilationResult gpuUncompressed =
          customCompiler.compileBytesToFlutterGpu(svgBytes);
      // VGPU header byte 6..7 is flags (little-endian uint16), bit 0 = compressed.
      final int uncompFlags =
          gpuUncompressed.bytes[6] | (gpuUncompressed.bytes[7] << 8);
      expect(uncompFlags & 1, equals(0));

      final FlutterGpuCompilationResult gpuCompressed =
          customCompiler.compileBytesToFlutterGpu(
        svgBytes,
        flutterGpuOptions: const FlutterGpuOptions(compress: true),
      );
      final int compFlags =
          gpuCompressed.bytes[6] | (gpuCompressed.bytes[7] << 8);
      expect(compFlags & 1, equals(1));
    });

    test('compileBytesAuto forwards dotLottieAnimationId and dotLottieThemeId',
        () {
      final Uint8List zipBytes = _makeDotLottieZip(
        manifest: <String, Object?>{
          'version': '2.0',
          'animations': <Object?>[
            <String, Object?>{'id': 'first'},
            <String, Object?>{'id': 'second'},
          ],
          'themes': <Object?>[
            <String, Object?>{'id': 'dark'},
          ],
        },
        files: <String, String>{
          'a/first.json': _minimalLottieJson(w: 100, h: 100),
          'a/second.json': _minimalLottieJson(
            w: 240,
            h: 180,
            slotId: 'fill_color',
            color: const <double>[1, 0, 0, 1],
          ),
          't/dark.json': jsonEncode(<String, Object?>{
            'rules': <Object?>[
              <String, Object?>{
                'id': 'fill_color',
                'type': 'Color',
                'value': <double>[0, 1, 0, 1],
              },
            ],
          }),
        },
      );

      final AutoCompilationResult auto = compiler.compileBytesAuto(
        zipBytes,
        dotLottieAnimationId: 'second',
        dotLottieThemeId: 'dark',
        context: const SelectionContext(
          deviceTier: DeviceTier.mobileMidLow,
          priority: SelectionPriority.minColdStart,
        ),
      );
      expect(auto.ir.width, equals(240.0));
      expect(auto.ir.height, equals(180.0));
      expect(auto.ir.paints.first.color, equals(0xFF00FF00));
    });

    test(
        'skips WebP re-encoding for GLSL and warns when cwebp/magick are missing',
        () {
      final IrDocument docWithPng = _minimalEligibleDoc();
      docWithPng.images.add(
        IrImageAsset(
          format: CodecImageFormat.png,
          width: 8,
          height: 8,
          bytes: Uint8List(128),
        ),
      );
      final List<String> warnings = <String>[];
      VectorAnimationCompiler.reencodeEmbeddedImagesToWebp(
        docWithPng,
        quality: 80,
        warnings: warnings,
        cwebpExecutable: '__nonexistent_cwebp_binary__',
        magickExecutable: '__nonexistent_magick_binary__',
      );
      expect(warnings, hasLength(1));
      expect(warnings.first, contains('WebP'));
      expect(docWithPng.images.first.format, equals(CodecImageFormat.png));

      // GLSL compile with WebP optimization skips WebP conversion cleanly.
      const String svg =
          '<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><circle cx="32" cy="32" r="10" fill="#ff0000"/></svg>';
      final CompilationResult glslRes = compiler.compileBytes(
        Uint8List.fromList(utf8.encode(svg)),
        outputFormat: OutputFormat.glslShader,
        optimization: OptimizationConfig.balanced().copyWith(
          embeddedImageFormat: EmbeddedImageFormat.webp,
        ),
      );
      expect(glslRes.bytes, isNotEmpty);
    });
  });

  group('BackendSelector Wave 1-4 GLSL & VGPU capability gates', () {
    test(
        'keeps GLSL & VGPU eligible for sweepGradient, non-clamp tileModes, point-focal radial, static roundCorners, and multi-segment dashes <= 8',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.sweepGradient,
            tileMode: CodecTileMode.mirror,
            startX: 64,
            startY: 64,
            colors: <int>[0xFFFF0000, 0xFF00FF00],
            stops: <double>[0.0, 1.0],
          ),
          IrShader(
            kind: ShaderKind.radialGradient,
            tileMode: CodecTileMode.repeated,
            startX: 64,
            startY: 64,
            radius: 40,
            focalX: 76,
            focalY: 64,
            focalRadius: 0.0,
            colors: <int>[0xFFFFFFFF, 0xFF000000],
            stops: <double>[0.0, 1.0],
          ),
          IrShader(
            kind: ShaderKind.linearGradient,
            tileMode: CodecTileMode.decal,
            startX: 0,
            startY: 0,
            endX: 128,
            endY: 128,
            colors: <int>[0xFF0000FF, 0xFFFFFF00],
            stops: <double>[0.0, 1.0],
          ),
        ],
        extraPaints: <IrPaint>[
          // Static multi-segment dashArray (> 8 entries) is supported in GLSL.
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF112233,
            strokeWidth: 3.0,
            dashArray: <double>[8, 2, 6, 2, 4, 2, 3, 2, 2, 2],
          ),
          // Animated dashArray with 3 odd entries -> 6 normalized entries (<= 8).
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF334455,
            strokeWidth: 2.0,
          ),
        ],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.roundCorners, params: <double>[6.0]),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0, 1, 2],
                effectIds: <int>[0],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'main',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              // Single-keyframe roundRadius is static and remains GLSL-eligible.
              IrTrack(
                targetKind: TrackTargetKind.effect,
                targetId: 0,
                property: AnimatedProperty.roundRadius,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 6.0,
                  ),
                ],
              ),
              // Animated multi-segment dashArray with <= 8 normalized entries.
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 2,
                property: AnimatedProperty.dashArray,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[6.0, 3.0, 2.0],
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      8.0,
                      4.0,
                      2.0,
                      4.0,
                      1.0,
                      4.0,
                      1.0,
                      4.0
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasCustomGlslShader, isFalse);
      expect(res.metrics.hasRadialFocalRadius, isFalse);
      expect(res.metrics.hasAnimatedRoundOrRepeater, isFalse);
      expect(res.metrics.hasOverlongAnimatedDash, isFalse);
      expect(
        res.eligible,
        equals(<OutputFormat>{
          OutputFormat.vanim,
          OutputFormat.glslShader,
          OutputFormat.flutterGpu,
        }),
      );
    });

    test('disqualifies GLSL and Flutter GPU on ShaderKind.customGlsl', () {
      final IrDocument doc = _minimalEligibleDoc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.customGlsl,
            customShaderName: 'custom_fx',
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasCustomGlslShader, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
      expect(res.selected, equals(OutputFormat.vanim));
      expect(
        res.disqualifiedReasons[OutputFormat.glslShader],
        contains(contains('customGlsl')),
      );
      expect(
        res.disqualifiedReasons[OutputFormat.flutterGpu],
        contains(contains('customGlsl')),
      );
    });

    test('disqualifies GLSL and Flutter GPU on radial gradient focalRadius > 0',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.radialGradient,
            startX: 64,
            startY: 64,
            radius: 40,
            focalX: 64,
            focalY: 64,
            focalRadius: 8.0,
            colors: <int>[0xFFFFFFFF, 0xFF000000],
            stops: <double>[0.0, 1.0],
          ),
        ],
      );
      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasRadialFocalRadius, isTrue);
      expect(res.eligible, equals(<OutputFormat>{OutputFormat.vanim}));
      expect(res.selected, equals(OutputFormat.vanim));
    });

    test(
        'disqualifies GLSL on animated dashArray > 8 normalized entries (even & doubled odd) while keeping VGPU eligible',
        () {
      // 5 odd entries normalize to 10 entries (> 8).
      final IrDocument oddDoc = _minimalEligibleDoc(
        animations: <IrAnimation>[
          IrAnimation(
            name: 'main',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.dashArray,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[5, 2, 4, 2, 3],
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[6, 3, 5, 3, 4],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult oddRes =
          selector.select(oddDoc, context: desktop);
      expect(oddRes.metrics.hasOverlongAnimatedDash, isTrue);
      expect(oddRes.disqualifiedReasons, contains(OutputFormat.glslShader));
      expect(oddRes.eligible, contains(OutputFormat.flutterGpu));
      expect(oddRes.eligible, contains(OutputFormat.vanim));

      // Zero/empty dash entries do not count as overlong.
      final IrDocument zeroDashDoc = _minimalEligibleDoc(
        animations: <IrAnimation>[
          IrAnimation(
            name: 'main',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.dashArray,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult zeroRes =
          selector.select(zeroDashDoc, context: desktop);
      expect(zeroRes.metrics.hasOverlongAnimatedDash, isFalse);
      expect(zeroRes.eligible, contains(OutputFormat.glslShader));
    });

    test(
        'keeps Flutter GPU eligible for Wave 4 full 4x5 colorMatrix, anisotropic gaussianBlur, and extended dropShadow',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        effects: <IrEffect>[
          IrEffect(
            kind: EffectKind.colorMatrix,
            params: <double>[
              0.393,
              0.769,
              0.189,
              0,
              0,
              0.349,
              0.686,
              0.168,
              0,
              0,
              0.272,
              0.534,
              0.131,
              0,
              0,
              0,
              0,
              0,
              1,
              0,
            ],
          ),
          IrEffect(
            kind: EffectKind.gaussianBlur,
            params: <double>[8.0, 2.0],
          ),
          IrEffect(
            kind: EffectKind.dropShadow,
            params: <double>[4.0, 6.0, 3.0],
            intParams: <int>[0x80000000],
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
                effectIds: <int>[0, 1, 2],
              ),
            ],
          ),
        ],
      );

      final BackendSelectionResult res = selector.select(doc, context: desktop);
      expect(res.metrics.hasPostEffects, isTrue);
      expect(res.disqualifiedReasons, contains(OutputFormat.glslShader));
      expect(
        res.eligible,
        equals(<OutputFormat>{OutputFormat.vanim, OutputFormat.flutterGpu}),
      );
    });
  });

  group('BackendSelector calibrated cost model & crossover points (L-ENG-9)',
      () {
    test(
        'produces strictly monotonic desktopMetal < mixed < mobileMidLow cost curves and IPLR size scaling',
        () {
      final IrDocument doc = _minimalEligibleDoc(
        extraGeometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[
              PathVerb.moveTo,
              for (int i = 0; i < 12; i++) PathVerb.cubicTo,
              PathVerb.close,
            ],
            coordinates: List<double>.filled(2 + 12 * 6, 16.0),
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 256,
            height: 256,
            nodes: List<IrNode>.generate(
              10,
              (int i) => IrNode(
                id: i,
                kind: NodeKind.shape,
                geometryIds: <int>[i.isEven ? 0 : 1],
                paintIds: <int>[0],
              ),
            ),
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'main',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: List<IrTrack>.generate(
              10,
              (int i) => IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: i,
                property: AnimatedProperty.rotation,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 3.14),
                ],
              ),
            ),
          ),
        ],
      );

      final BackendSelectionResult deskRes = selector.select(
        doc,
        context: const SelectionContext(deviceTier: DeviceTier.desktopMetal),
      );
      final BackendSelectionResult mixRes = selector.select(
        doc,
        context: const SelectionContext(deviceTier: DeviceTier.mixed),
      );
      final BackendSelectionResult mobRes = selector.select(
        doc,
        context: const SelectionContext(deviceTier: DeviceTier.mobileMidLow),
      );

      for (final OutputFormat fmt in <OutputFormat>[
        OutputFormat.vanim,
        OutputFormat.glslShader,
        OutputFormat.flutterGpu,
      ]) {
        final BackendCostEstimate d = deskRes.estimates[fmt]!;
        final BackendCostEstimate x = mixRes.estimates[fmt]!;
        final BackendCostEstimate m = mobRes.estimates[fmt]!;
        expect(d.cpuUsPerFrame, lessThan(x.cpuUsPerFrame));
        expect(x.cpuUsPerFrame, lessThan(m.cpuUsPerFrame));
        expect(d.gpuUsPerFrame, lessThan(x.gpuUsPerFrame));
        expect(x.gpuUsPerFrame, lessThan(m.gpuUsPerFrame));
        expect(d.coldStartMs, lessThan(x.coldStartMs));
        expect(x.coldStartMs, lessThan(m.coldStartMs));
      }

      // GLSL compiled IPLR bundle scales from Metal-only (1.0x) to Android
      // SPIR-V + GLES (2.5x).
      expect(
        deskRes.estimates[OutputFormat.glslShader]!.estimatedBytes,
        lessThan(mixRes.estimates[OutputFormat.glslShader]!.estimatedBytes),
      );
      expect(
        mixRes.estimates[OutputFormat.glslShader]!.estimatedBytes,
        lessThan(mobRes.estimates[OutputFormat.glslShader]!.estimatedBytes),
      );
    });

    test(
        'reflects Wave 1 GLSL zero-rebuild O(1) CPU and flips to GLSL at high concurrentInstances',
        () {
      // Small 8-circle animated analytic badge (all analytic, 16 tracks).
      final IrDocument badgeDoc = _minimalEligibleDoc(
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 64,
            height: 64,
            nodes: List<IrNode>.generate(
              8,
              (int i) => IrNode(
                id: i,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ),
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'spin',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: List<IrTrack>.generate(
              16,
              (int i) => IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: i % 8,
                property: i < 8
                    ? AnimatedProperty.rotation
                    : AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 1),
                ],
              ),
            ),
          ),
        ],
      );

      final BackendSelectionResult singleDesk = selector.select(
        badgeDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          renderedWidth: 64,
          renderedHeight: 64,
          concurrentInstances: 1,
        ),
      );
      final BackendSelectionResult multiDesk = selector.select(
        badgeDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          renderedWidth: 64,
          renderedHeight: 64,
          concurrentInstances: 24,
        ),
      );
      // Wave 1 zero-rebuild painter keeps GLSL CPU <= 5 us/instance on desktop,
      // and Wave 4 FragmentProgram caching amortizes cold start across K.
      expect(
        singleDesk.estimates[OutputFormat.glslShader]!.cpuUsPerFrame,
        lessThanOrEqualTo(5.0),
      );
      expect(
        multiDesk.estimates[OutputFormat.glslShader]!.coldStartMs,
        equals(singleDesk.estimates[OutputFormat.glslShader]!.coldStartMs),
      );
      expect(multiDesk.selected, equals(OutputFormat.glslShader));

      // On mobile: minColdStart at K=1 picks VANIM, while 24 concurrent
      // 64x64@2x badges under balanced priority flip to GLSL.
      final BackendSelectionResult mobileCold1 = selector.select(
        badgeDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.mobileMidLow,
          renderedWidth: 64,
          renderedHeight: 64,
          concurrentInstances: 1,
          priority: SelectionPriority.minColdStart,
        ),
      );
      expect(mobileCold1.selected, equals(OutputFormat.vanim));

      final BackendSelectionResult mobileMulti = selector.select(
        badgeDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.mobileMidLow,
          renderedWidth: 64,
          renderedHeight: 64,
          concurrentInstances: 24,
          priority: SelectionPriority.balanced,
        ),
      );
      expect(mobileMulti.selected, equals(OutputFormat.glslShader));
    });

    test(
        'scales GLSL fragment cost with renderedPixels so full-screen scenes avoid GLSL',
        () {
      // Medium 12-shape polyline scene (~144 segments).
      final IrDocument midDoc = _minimalEligibleDoc(
        extraGeometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[
              PathVerb.moveTo,
              for (int i = 0; i < 4; i++) PathVerb.cubicTo,
              PathVerb.close,
            ],
            coordinates: List<double>.filled(2 + 4 * 6, 12.0),
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 300,
            height: 300,
            nodes: List<IrNode>.generate(
              12,
              (int i) => IrNode(
                id: i,
                kind: NodeKind.shape,
                geometryIds: <int>[1],
                paintIds: <int>[0],
              ),
            ),
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'loop',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: List<IrTrack>.generate(
              12,
              (int i) => IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: i,
                property: AnimatedProperty.rotation,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 6.28),
                ],
              ),
            ),
          ),
        ],
      );

      final BackendSelectionResult iconRes = selector.select(
        midDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          renderedWidth: 64,
          renderedHeight: 64,
          devicePixelRatio: 2.0,
        ),
      );
      final BackendSelectionResult fullScreenRes = selector.select(
        midDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          renderedWidth: 1080,
          renderedHeight: 1920,
          devicePixelRatio: 2.0,
        ),
      );
      expect(
        fullScreenRes.estimates[OutputFormat.glslShader]!.gpuUsPerFrame,
        greaterThan(
          iconRes.estimates[OutputFormat.glslShader]!.gpuUsPerFrame * 10,
        ),
      );
      expect(fullScreenRes.selected, isNot(equals(OutputFormat.glslShader)));
    });

    test(
        'amortizes mobile VGPU compute PSO cost when isAppUsingFlutterGpu is true',
        () {
      // Heavy animated scene with compact VGPU command count (20 shapes, 160 tracks,
      // 4 opacity-isolated groups -> high VANIM saveLayer & tessellation cost).
      final List<IrNode> nodes = <IrNode>[];
      for (int g = 0; g < 4; g++) {
        nodes.add(IrNode(id: g, kind: NodeKind.group, opacity: 0.8));
        for (int s = 0; s < 5; s++) {
          nodes.add(
            IrNode(
              id: 4 + g * 5 + s,
              parentId: g,
              kind: NodeKind.shape,
              geometryIds: <int>[1],
              paintIds: <int>[0],
            ),
          );
        }
      }
      final IrDocument heavyCompactDoc = _minimalEligibleDoc(
        extraGeometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[
              PathVerb.moveTo,
              for (int i = 0; i < 16; i++) PathVerb.cubicTo,
              PathVerb.close,
            ],
            coordinates: List<double>.filled(2 + 16 * 6, 10.0),
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(name: 'root', width: 512, height: 512, nodes: nodes),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'main',
            fps: 60,
            inPoint: 0,
            outPoint: 120,
            tracks: List<IrTrack>.generate(
              140,
              (int i) => IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 4 + (i % 20),
                property: AnimatedProperty.rotation,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  IrKeyframe(
                      frame: 120,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 6.28),
                ],
              ),
            ),
          ),
        ],
      );

      final BackendSelectionResult coldMob = selector.select(
        heavyCompactDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.mobileMidLow,
          isAppUsingFlutterGpu: false,
          priority: SelectionPriority.balanced,
        ),
      );
      final BackendSelectionResult warmMob = selector.select(
        heavyCompactDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.mobileMidLow,
          isAppUsingFlutterGpu: true,
          priority: SelectionPriority.balanced,
        ),
      );

      expect(
        coldMob.estimates[OutputFormat.flutterGpu]!.coldStartMs,
        greaterThan(1000.0),
      );
      expect(
        warmMob.estimates[OutputFormat.flutterGpu]!.coldStartMs,
        lessThan(50.0),
      );
      expect(warmMob.selected, equals(OutputFormat.flutterGpu));
      expect(
        warmMob.estimates[OutputFormat.flutterGpu]!.totalScore,
        lessThan(coldMob.estimates[OutputFormat.flutterGpu]!.totalScore),
      );
    });

    test(
        'models Wave 2 fp16 morph size & minBundleSize flattenTolerance scaling and prefers VANIM for minBundleSize',
        () {
      final IrDocument morphDoc = _minimalEligibleDoc(
        extraGeometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.morphPath,
            verbs: <int>[
              PathVerb.moveTo,
              for (int i = 0; i < 30; i++) PathVerb.cubicTo,
              PathVerb.close,
            ],
            coordinates: List<double>.filled(2 + 30 * 6, 8.0),
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'root',
            width: 256,
            height: 256,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                geometryIds: <int>[1],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
      );

      final BackendSelectionResult balancedRes = selector.select(
        morphDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          priority: SelectionPriority.balanced,
        ),
      );
      final BackendSelectionResult sizeRes = selector.select(
        morphDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          priority: SelectionPriority.minBundleSize,
        ),
      );

      // Wave 2 goal-aware flattenTolerance (0.30 in size mode) reduces
      // estimated .vgpu geometry/morph payload under minBundleSize.
      expect(
        sizeRes.estimates[OutputFormat.flutterGpu]!.estimatedBytes,
        lessThan(
          balancedRes.estimates[OutputFormat.flutterGpu]!.estimatedBytes,
        ),
      );
      expect(sizeRes.selected, equals(OutputFormat.vanim));
    });

    test(
        'accounts for native GPU SkinEval vs VANIM CPU skinning on heavily skinned Rive rigs',
        () {
      const int vertsPerSkin = 120;
      final List<IrGeometry> extraGeoms = List<IrGeometry>.generate(
        8,
        (_) => IrGeometry(
          kind: GeometryKind.staticPath,
          verbs: <int>[
            PathVerb.moveTo,
            for (int i = 0; i < 20; i++) PathVerb.cubicTo,
            PathVerb.close,
          ],
          coordinates: List<double>.filled(2 + 20 * 6, 10.0),
        ),
      );
      final List<IrGeometrySkin> skins = List<IrGeometrySkin>.generate(
        8,
        (int i) => IrGeometrySkin(
          geometryId: i + 1,
          compositionIndex: 0,
          shapeNodeIndex: i,
          tendonBoneNodeIndices: <int>[0],
          tendonInvBindMatrices: <double>[1, 0, 0, 1, 0, 0],
          baseCoords: List<double>.filled(vertsPerSkin * 2, 0.0),
          packedBoneIndices: List<int>.filled(vertsPerSkin, 0),
          packedWeights: List<int>.filled(vertsPerSkin, 255),
        ),
      );
      final IrDocument skinnedRig = _minimalEligibleDoc(
        extraGeometries: extraGeoms,
        skins: skins,
        compositions: <IrComposition>[
          IrComposition(
            name: 'rig',
            width: 512,
            height: 512,
            nodes: List<IrNode>.generate(
              8,
              (int i) => IrNode(
                id: i,
                kind: NodeKind.shape,
                geometryIds: <int>[i + 1],
                paintIds: <int>[0],
              ),
            ),
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'walk',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: List<IrTrack>.generate(
              40,
              (int i) => IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: i % 8,
                property: AnimatedProperty.rotation,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 1.5),
                ],
              ),
            ),
          ),
        ],
      );

      final BackendSelectionResult deskRes = selector.select(
        skinnedRig,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          priority: SelectionPriority.maxFps,
        ),
      );
      expect(deskRes.metrics.hasSkins, isTrue);
      expect(deskRes.metrics.skinVerts, equals(8 * vertsPerSkin));
      expect(deskRes.metrics.staticShapeCount, equals(0));
      expect(deskRes.metrics.estimatedVgpuStencils, equals(8));
      expect(deskRes.disqualifiedReasons, contains(OutputFormat.glslShader));
      expect(deskRes.selected, equals(OutputFormat.flutterGpu));

      // On Skia/Web without Flutter GPU compute, falls back cleanly to VANIM.
      final BackendSelectionResult webRes = selector.select(
        skinnedRig,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          priority: SelectionPriority.maxFps,
          platform: TargetPlatformCapability.skiaOrWeb,
        ),
      );
      expect(webRes.disqualifiedReasons, contains(OutputFormat.flutterGpu));
      expect(webRes.selected, equals(OutputFormat.vanim));
    });
  });
}
