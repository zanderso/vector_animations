// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

IrGeometry _rectGeom([double w = 64.0, double h = 64.0]) => IrGeometry(
      kind: GeometryKind.rect,
      params: <double>[0.0, 0.0, w, h, 0.0],
    );

IrPaint _solidFill([
  int color = 0xFF2563EB,
  CodecBlendMode blendMode = CodecBlendMode.srcOver,
]) =>
    IrPaint(
      style: CodecPaintStyle.fill,
      color: color,
      blendMode: blendMode,
    );

IrDocument _baseDoc({
  List<IrNode>? nodes,
  List<IrGeometry>? geometries,
  List<IrPaint>? paints,
  List<IrShader>? shaders,
  List<IrEffect>? effects,
  List<IrImageAsset>? images,
  List<IrComposition>? extraComps,
  List<IrAnimation>? animations,
  List<IrStateMachine>? stateMachines,
  List<IrViewModelDef>? viewModels,
  List<IrDataBind>? dataBindings,
  List<IrArtboardList>? artboardLists,
  List<IrVmListenerAction>? vmListenerActions,
  List<IrNestedStateMachine>? nestedStateMachines,
  List<IrFollowPath>? followPaths,
  List<IrLiveConstraint>? liveConstraints,
}) =>
    IrDocument(
      width: 128,
      height: 128,
      fps: 30,
      inPoint: 0,
      outPoint: 30,
      sourceFormat: 'test',
      geometries: geometries ?? <IrGeometry>[_rectGeom()],
      paints: paints ?? <IrPaint>[_solidFill()],
      shaders: shaders,
      effects: effects,
      images: images,
      compositions: <IrComposition>[
        IrComposition(
          name: 'main',
          width: 128,
          height: 128,
          nodes: nodes ??
              <IrNode>[
                IrNode(
                  id: 0,
                  name: 'rect',
                  kind: NodeKind.shape,
                  geometryIds: <int>[0],
                  paintIds: <int>[0],
                ),
              ],
        ),
        ...?extraComps,
      ],
      animations: animations ??
          <IrAnimation>[
            IrAnimation(name: 'default', fps: 30, inPoint: 0, outPoint: 30),
          ],
      stateMachines: stateMachines,
      viewModels: viewModels,
      dataBindings: dataBindings,
      artboardLists: artboardLists,
      vmListenerActions: vmListenerActions,
      nestedStateMachines: nestedStateMachines,
      followPaths: followPaths,
      liveConstraints: liveConstraints,
    );

void main() {
  group('FlutterGpuBackend compiler warnings & guards (T4.2)', () {
    test('warns when NodeKind.text is omitted', () {
      final IrDocument doc = _baseDoc(
        nodes: <IrNode>[
          IrNode(id: 0, name: 'title_label', kind: NodeKind.text),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      expect(
        out.warnings,
        contains(contains('Text node "title_label" omitted in VGPU')),
      );
    });

    test(
        'warns for unsupported Rive VM/DataBind/ArtboardList/NestedSM/FollowPath/LiveConstraints/Listeners',
        () {
      final IrDocument doc = _baseDoc(
        viewModels: <IrViewModelDef>[
          IrViewModelDef(name: 'HeroVM'),
        ],
        dataBindings: <IrDataBind>[
          IrDataBind(
            compositionIndex: 0,
            targetKind: DataBindTargetKind.nodeOpacity,
            targetId: 0,
            sourcePath: <int>[0, 0],
          ),
        ],
        artboardLists: <IrArtboardList>[
          IrArtboardList(
            compositionIndex: 0,
            hostNodeId: 0,
            itemCompositionIndex: 0,
            sourcePath: <int>[0, 0],
          ),
        ],
        nestedStateMachines: <IrNestedStateMachine>[
          IrNestedStateMachine(
            compositionIndex: 0,
            precompNodeId: 0,
            targetStateMachineIndex: 0,
          ),
        ],
        followPaths: <IrFollowPath>[
          IrFollowPath(
            compositionIndex: 0,
            ownerNodeId: 0,
            pathGeometryId: 0,
            pathShapeNodeId: 0,
          ),
        ],
        liveConstraints: <IrLiveConstraint>[
          IrLiveConstraint(
            kind: LiveConstraintKind.distance,
            compositionIndex: 0,
            ownerNodeId: 0,
            targetNodeId: 0,
          ),
        ],
        vmListenerActions: <IrVmListenerAction>[
          IrVmListenerAction(
            triggerKind: VmActionTriggerKind.pointer,
            op: VmActionOp.setBool,
            targetPath: <int>[0, 0],
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      expect(out.warnings, contains(contains('DataBind')));
      expect(out.warnings, contains(contains('ArtboardList')));
      expect(out.warnings, contains(contains('NestedStateMachine')));
      expect(out.warnings, contains(contains('FollowPathConstraint')));
      expect(out.warnings, contains(contains('LiveConstraint')));
      expect(out.warnings, contains(contains('ViewModel')));
      expect(out.warnings, contains(contains('pointer listeners')));
    });

    test('warns when packMultiClipSm auto-disables on > 64 root nodes', () {
      final List<IrNode> manyNodes = List<IrNode>.generate(
        70,
        (int i) => IrNode(
          id: i,
          name: 'n$i',
          kind: NodeKind.shape,
          geometryIds: <int>[0],
          paintIds: <int>[0],
        ),
      );
      final IrDocument doc = _baseDoc(
        nodes: manyNodes,
        animations: <IrAnimation>[
          IrAnimation(name: 'idle', fps: 30, inPoint: 0, outPoint: 30),
          IrAnimation(name: 'active', fps: 30, inPoint: 0, outPoint: 30),
        ],
        stateMachines: <IrStateMachine>[
          IrStateMachine(name: 'SM'),
        ],
      );

      final FlutterGpuOutput autoOut = const FlutterGpuBackend().emit(doc);
      expect(
        autoOut.warnings,
        contains(contains('Multi-clip StateMachine packing auto-disabled')),
      );
      expect(autoOut.data.clipCount, equals(1));

      final FlutterGpuOutput forcedOut = const FlutterGpuBackend(
        options: FlutterGpuOptions(enableStateMachine: true),
      ).emit(doc);
      expect(
        forcedOut.warnings,
        isNot(contains(
            contains('Multi-clip StateMachine packing auto-disabled'))),
      );
      expect(forcedOut.data.clipCount, equals(2));
    });

    test('warns when StateMachine exceeds 8-slot active clip blend cap', () {
      final IrDocument doc = _baseDoc(
        animations: <IrAnimation>[
          IrAnimation(name: 'c0', fps: 30, inPoint: 0, outPoint: 30),
          IrAnimation(name: 'c1', fps: 30, inPoint: 0, outPoint: 30),
        ],
        stateMachines: <IrStateMachine>[
          IrStateMachine(
            name: 'HeavySM',
            layers: List<IrStateMachineLayer>.generate(
              9,
              (int i) => IrStateMachineLayer(
                name: 'L$i',
                states: <IrState>[
                  IrState(kind: StateKind.animation, animationIndex: 0),
                ],
              ),
            ),
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend(
        options: FlutterGpuOptions(enableStateMachine: true),
      ).emit(doc);
      expect(out.warnings, contains(contains('8-slot active clip blend cap')));
    });

    test('warns on ShaderKind.customGlsl', () {
      final IrDocument doc = _baseDoc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.customGlsl,
            customShaderName: 'my_custom_fx',
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      expect(out.warnings, contains(contains('ShaderKind.customGlsl')));
      expect(out.warnings, contains(contains('my_custom_fx')));
    });

    test('warns on post-effects inside _offscreenDepth > 0', () {
      final IrDocument doc = _baseDoc(
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.gaussianBlur, params: <double>[4.0, 4.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'matte_src',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            isMatteSource: true,
          ),
          IrNode(
            id: 1,
            name: 'matted_group',
            kind: NodeKind.group,
            matteMode: MatteMode.alpha,
            matteSourceNodeId: 0,
          ),
          IrNode(
            id: 2,
            parentId: 1,
            name: 'inner_blurred',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      expect(
        out.warnings,
        contains(contains('Post-effects on node "inner_blurred" skipped')),
      );
    });

    test(
        'warns when offscreen depth reaches cap (2) for matte and group opacity',
        () {
      final IrDocument doc = _baseDoc(
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'matte0',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            isMatteSource: true,
          ),
          IrNode(
            id: 1,
            name: 'matte1',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            isMatteSource: true,
          ),
          IrNode(
            id: 2,
            name: 'matte2',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            isMatteSource: true,
          ),
          IrNode(
            id: 10,
            name: 'lvl1',
            kind: NodeKind.group,
            matteMode: MatteMode.alpha,
            matteSourceNodeId: 0,
          ),
          IrNode(
            id: 11,
            parentId: 10,
            name: 'lvl2',
            kind: NodeKind.group,
            matteMode: MatteMode.alpha,
            matteSourceNodeId: 1,
          ),
          IrNode(
            id: 12,
            parentId: 11,
            name: 'lvl3_matte',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            matteMode: MatteMode.alpha,
            matteSourceNodeId: 2,
          ),
          IrNode(
            id: 13,
            parentId: 11,
            name: 'lvl3_op_group',
            kind: NodeKind.group,
            opacity: 0.5,
          ),
          IrNode(
            id: 14,
            parentId: 13,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 15,
            parentId: 13,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      expect(
        out.warnings,
        contains(contains('Track matte (alpha) on node "lvl3_matte" skipped')),
      );
      expect(
        out.warnings,
        contains(contains(
            'Group opacity isolation on node "lvl3_op_group" degraded')),
      );
    });

    test(
        'warns when clip depth reaches cap (2) for masks and precomp clipToBounds',
        () {
      final IrDocument doc = _baseDoc(
        extraComps: <IrComposition>[
          IrComposition(
            name: 'sub',
            width: 64,
            height: 64,
            clipToBounds: true,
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
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'clip1',
            kind: NodeKind.group,
            masks: <IrMask>[IrMask(geometryId: 0, mode: MaskMode.add)],
          ),
          IrNode(
            id: 1,
            parentId: 0,
            name: 'clip2',
            kind: NodeKind.group,
            masks: <IrMask>[IrMask(geometryId: 0, mode: MaskMode.add)],
          ),
          IrNode(
            id: 2,
            parentId: 1,
            name: 'clip3_mask',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            masks: <IrMask>[IrMask(geometryId: 0, mode: MaskMode.add)],
          ),
          IrNode(
            id: 3,
            parentId: 1,
            name: 'clip3_precomp',
            kind: NodeKind.precomp,
            precompIndex: 1,
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      expect(
        out.warnings,
        contains(contains('Vector mask(s) on node "clip3_mask" skipped')),
      );
      expect(
        out.warnings,
        contains(
            contains('Precomp clipToBounds on node "clip3_precomp" skipped')),
      );
    });

    test('warns when hierarchy depth exceeds 24 levels', () {
      final List<IrNode> chain = <IrNode>[];
      for (int i = 0; i < 26; i++) {
        chain.add(
          IrNode(
            id: i,
            parentId: i == 0 ? -1 : i - 1,
            name: 'depth_$i',
            kind: i == 25 ? NodeKind.shape : NodeKind.group,
            geometryIds: i == 25 ? <int>[0] : null,
            paintIds: i == 25 ? <int>[0] : null,
          ),
        );
      }
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(
        _baseDoc(nodes: chain),
      );
      expect(
        out.warnings,
        contains(
            contains('exceeds the VGPU 24-level parent transform chain cap')),
      );
    });

    test(
        'warns on nested/clipped/image programmable blends but not top-level unclipped',
        () {
      // Top-level unclipped programmable blend -> supported, zero warnings
      final IrDocument topLevel = _baseDoc(
        paints: <IrPaint>[_solidFill(0xFFEF4444, CodecBlendMode.overlay)],
      );
      final FlutterGpuOutput topOut = const FlutterGpuBackend().emit(topLevel);
      expect(topOut.warnings, isEmpty);

      // Clipped programmable blend + image programmable blend -> warnings
      final IrDocument nested = _baseDoc(
        paints: <IrPaint>[_solidFill(0xFFEF4444, CodecBlendMode.overlay)],
        images: <IrImageAsset>[
          IrImageAsset(
            name: 'img0',
            width: 2,
            height: 2,
            format: CodecImageFormat.rgba8888,
            bytes: Uint8List(16),
          ),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'clipped_parent',
            kind: NodeKind.group,
            masks: <IrMask>[IrMask(geometryId: 0, mode: MaskMode.add)],
          ),
          IrNode(
            id: 1,
            parentId: 0,
            name: 'nested_overlay',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
          IrNode(
            id: 2,
            name: 'blended_img',
            kind: NodeKind.image,
            imageId: 0,
            blendMode: CodecBlendMode.difference,
          ),
        ],
      );
      final FlutterGpuOutput nestedOut = const FlutterGpuBackend().emit(nested);
      expect(
        nestedOut.warnings,
        contains(contains(
            'Programmable blend mode "overlay" on node "nested_overlay"')),
      );
      expect(
        nestedOut.warnings,
        contains(contains(
            'Programmable blend mode "difference" on image node "blended_img"')),
      );
    });

    test(
        'supports up to 8-segment dynamic dashArray cleanly and warns above 8 segments',
        () {
      // 4-segment dash-dot animated dashArray: supported natively, zero warnings.
      final IrDocument supportedDoc = _baseDoc(
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 4.0,
            dashArray: <double>[10.0, 4.0, 2.0, 4.0],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'default',
            fps: 30,
            inPoint: 0,
            outPoint: 30,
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
                    floatListValue: <double>[10.0, 4.0, 2.0, 4.0],
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[12.0, 6.0, 3.0, 6.0],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      expect(const FlutterGpuBackend().emit(supportedDoc).warnings, isEmpty);

      // 10-segment dynamic dashArray exceeds the 8-segment GPU limit and warns.
      final IrDocument overflowDoc = _baseDoc(
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 4.0,
            dashArray: <double>[10, 4, 2, 4, 2, 4, 2, 4, 2, 4],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'default',
            fps: 30,
            inPoint: 0,
            outPoint: 30,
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
                    floatListValue: <double>[10, 4, 2, 4, 2, 4, 2, 4, 2, 4],
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[12, 6, 3, 6, 3, 6, 3, 6, 3, 6],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(overflowDoc);
      expect(
        out.warnings,
        contains(
          contains('Animated dashArray track on paint #0 normalizes to 10'),
        ),
      );
      expect(
        out.warnings,
        contains(contains('Multi-segment dashArray (10 normalized segments)')),
      );
    });

    test('encodes dropShadow track indices >= 1023 via keyframeFloats overflow',
        () {
      // Create 1025 animated nodes emitted BEFORE the dropShadow node so
      // the dropShadow's tracks get GPU track indices >= 1023.
      final List<IrNode> nodes = <IrNode>[];
      final List<IrTrack> tracks = <IrTrack>[];
      for (int i = 0; i < 1025; i++) {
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
          id: 1025,
          name: 'shadowed',
          kind: NodeKind.shape,
          geometryIds: <int>[0],
          paintIds: <int>[0],
          effectIds: <int>[0],
        ),
      );
      tracks.addAll(<IrTrack>[
        IrTrack(
          targetKind: TrackTargetKind.effect,
          targetId: 0,
          property: AnimatedProperty.position,
          valueType: KeyframeValueType.vec2,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.vec2,
              vec2X: 2.0,
              vec2Y: 2.0,
            ),
            IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.vec2,
              vec2X: 8.0,
              vec2Y: 8.0,
            ),
          ],
        ),
        IrTrack(
          targetKind: TrackTargetKind.effect,
          targetId: 0,
          property: AnimatedProperty.color,
          valueType: KeyframeValueType.color,
          keyframes: <IrKeyframe>[
            IrKeyframe(
              frame: 0,
              valueType: KeyframeValueType.color,
              colorValue: 0x80000000,
            ),
            IrKeyframe(
              frame: 30,
              valueType: KeyframeValueType.color,
              colorValue: 0xFF000000,
            ),
          ],
        ),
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
              scalarValue: 6.0,
            ),
          ],
        ),
      ]);

      final IrDocument doc = _baseDoc(
        nodes: nodes,
        effects: <IrEffect>[
          IrEffect(
            kind: EffectKind.dropShadow,
            params: <double>[2.0, 2.0, 2.0],
            intParams: <int>[0x80000000],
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

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      expect(out.warnings, isEmpty);

      // Verify packedTracks slot (arg 10 of blitMode == 7 compositeOffscreen)
      // uses the negative sentinel (-1 - extOff) pointing into keyframeFloats.
      bool foundShadowCmd = false;
      for (int i = 0; i < out.data.commandCount; i++) {
        final int off = i * kVgpuCommandStride;
        if (out.data.commands[off] == VgpuCmdOp.compositeOffscreen &&
            out.data.commands[off + 3] == 7) {
          foundShadowCmd = true;
          final int packed = out.data.commands[off + 10];
          expect(packed, lessThan(0));
          final int extOff = -1 - packed;
          expect(out.data.keyframeFloats[extOff].round(),
              greaterThanOrEqualTo(1023));
          expect(out.data.keyframeFloats[extOff + 1].round(),
              greaterThanOrEqualTo(1023));
          expect(out.data.keyframeFloats[extOff + 2].round(),
              greaterThanOrEqualTo(1023));
        }
      }
      expect(foundShadowCmd, isTrue);
    });

    test('supports anisotropic gaussianBlur (sx != sy) with zero warnings', () {
      final IrDocument isoDoc = _baseDoc(
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.gaussianBlur, params: <double>[5.0, 5.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'iso_blur',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );
      expect(const FlutterGpuBackend().emit(isoDoc).warnings, isEmpty);

      final IrDocument anisoDoc = _baseDoc(
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.gaussianBlur, params: <double>[8.0, 2.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'aniso_blur',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(anisoDoc);
      expect(out.warnings, isEmpty);
    });

    test('supports full 4x5 colorMatrix with zero approximation warnings', () {
      final IrDocument cleanDoc = _baseDoc(
        effects: <IrEffect>[
          IrEffect(
            kind: EffectKind.colorMatrix,
            params: <double>[
              0.5,
              0,
              0,
              0,
              10,
              0,
              0.8,
              0,
              0,
              20,
              0,
              0,
              1.0,
              0,
              0,
              0,
              0,
              0,
              0.9,
              0,
            ],
          ),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'clean_cm',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );
      expect(const FlutterGpuBackend().emit(cleanDoc).warnings, isEmpty);

      // Off-diagonal + gain > 1 + negative/alpha bias -> full 4x5 shader parity, 0 warnings
      final IrDocument complexDoc = _baseDoc(
        effects: <IrEffect>[
          IrEffect(
            kind: EffectKind.colorMatrix,
            params: <double>[
              1.5,
              0.3,
              0,
              0,
              -20,
              0.2,
              0.8,
              0,
              0,
              0,
              0,
              0,
              1.0,
              0,
              0,
              0,
              0,
              0,
              1.0,
              10,
            ],
          ),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'complex_cm',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(complexDoc);
      expect(out.warnings, isEmpty);
    });
  });
}
