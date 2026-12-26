// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

IrDocument _baseDoc({
  bool clipToBounds = true,
  List<IrGeometry>? geometries,
  List<IrShader>? shaders,
  List<IrPaint>? paints,
  List<IrEffect>? effects,
  List<IrNode>? nodes,
  List<IrTrack>? tracks,
  List<IrGeometrySkin>? skins,
  List<IrStateMachine>? stateMachines,
  List<IrViewModelDef>? viewModels,
  List<IrDataBind>? dataBindings,
  List<IrArtboardList>? artboardLists,
  List<IrNestedStateMachine>? nestedStateMachines,
  List<IrFollowPath>? followPaths,
  List<IrLiveConstraint>? liveConstraints,
}) {
  final List<IrGeometry> geoms = geometries ??
      <IrGeometry>[
        IrGeometry(
          kind: GeometryKind.rect,
          params: <double>[20, 20, 60, 60, 0, 0],
        ),
      ];
  final List<IrPaint> ps = paints ??
      <IrPaint>[
        IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000),
      ];
  final List<IrNode> ns = nodes ??
      <IrNode>[
        IrNode(
          id: 0,
          kind: NodeKind.shape,
          geometryIds: <int>[0],
          paintIds: <int>[0],
        ),
      ];
  return IrDocument(
    width: 100,
    height: 100,
    fps: 30,
    inPoint: 0,
    outPoint: 60,
    sourceFormat: 'test',
    geometries: geoms,
    shaders: shaders,
    paints: ps,
    effects: effects,
    skins: skins,
    stateMachines: stateMachines,
    viewModels: viewModels,
    dataBindings: dataBindings,
    artboardLists: artboardLists,
    nestedStateMachines: nestedStateMachines,
    followPaths: followPaths,
    liveConstraints: liveConstraints,
    compositions: <IrComposition>[
      IrComposition(
        width: 100,
        height: 100,
        clipToBounds: clipToBounds,
        nodes: ns,
      ),
    ],
    animations: <IrAnimation>[
      IrAnimation(
        fps: 30,
        inPoint: 0,
        outPoint: 60,
        tracks: tracks,
      ),
    ],
  );
}

void main() {
  group('GlslShaderBackend MaskMode.difference codegen', () {
    test(
        'emits symmetric-difference XOR logic instead of intersect in non-tiled mode',
        () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[
          IrGeometry(
              kind: GeometryKind.rect, params: <double>[0, 0, 100, 100, 0, 0]),
          IrGeometry(
              kind: GeometryKind.rect, params: <double>[10, 10, 50, 50, 0, 0]),
          IrGeometry(
              kind: GeometryKind.rect, params: <double>[30, 30, 50, 50, 0, 0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            masks: <IrMask>[
              IrMask(geometryId: 1, mode: MaskMode.add),
              IrMask(geometryId: 2, mode: MaskMode.difference),
            ],
          ),
        ],
      );

      final GlslShaderOutput out = const GlslShaderBackend(
        options: GlslShaderOptions(enableTileGrid: false),
      ).emit(doc);

      expect(out.glslSource, contains('float mc_'));
      expect(out.glslSource, contains('= abs(msk_'));
      // Verify the second mask did NOT emit plain intersect `msk_N *= covFill(...)`.
      final Iterable<RegExpMatch> diffMatches =
          RegExp(r'msk_\d+\s*=\s*abs\(msk_\d+\s*-\s*mc_\d+\);')
              .allMatches(out.glslSource);
      expect(diffMatches, hasLength(1));
    });

    test(
        'emits symmetric-difference XOR logic in tiled mode and honors translucent mask opacity',
        () {
      final List<IrGeometry> geoms = <IrGeometry>[
        IrGeometry(
            kind: GeometryKind.rect, params: <double>[0, 0, 10, 10, 0, 0]),
        IrGeometry(kind: GeometryKind.rect, params: <double>[0, 0, 8, 8, 0, 0]),
        IrGeometry(kind: GeometryKind.rect, params: <double>[2, 2, 8, 8, 0, 0]),
      ];
      // Create 12 tiny shapes scattered in corners to force tile-grid dispatch.
      final List<IrNode> nodes = List<IrNode>.generate(12, (int i) {
        return IrNode(
          id: i,
          kind: NodeKind.shape,
          transform: IrTransform(posX: (i % 4) * 25.0, posY: (i ~/ 4) * 30.0),
          geometryIds: <int>[0],
          paintIds: <int>[0],
          masks: i == 0
              ? <IrMask>[
                  IrMask(geometryId: 1, mode: MaskMode.add, opacity: 0.5),
                  IrMask(
                      geometryId: 2, mode: MaskMode.difference, inverted: true),
                ]
              : null,
        );
      });

      final IrDocument doc = _baseDoc(geometries: geoms, nodes: nodes);
      final GlslShaderOutput out = const GlslShaderBackend(
        options: GlslShaderOptions(enableTileGrid: true),
      ).emit(doc);

      expect(out.glslSource, contains('TILE_RANGE'));
      expect(
        RegExp(r'msk_\d+\s*=\s*abs\(msk_\d+\s*-\s*mc_\d+\);')
            .hasMatch(out.glslSource),
        isTrue,
      );
      expect(out.glslSource, contains('* 0.5'));
    });
  });

  group('GlslShaderBackend feature omission & degradation warnings', () {
    test('clean supported scene emits zero warnings', () {
      final IrDocument doc = _baseDoc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.radialGradient,
            startX: 50,
            startY: 50,
            radius: 40,
            focalX: 50,
            focalY: 50,
            focalRadius: 0,
            tileMode: CodecTileMode.clamp,
            colors: <int>[0xFFFF0000, 0xFF0000FF],
            stops: <double>[0.0, 1.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            shaderId: 0,
            strokeWidth: 2.0,
            dashArray: <double>[6.0, 4.0],
          ),
        ],
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.trimPath, params: <double>[0.0, 0.5, 0.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );

      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.warnings, isEmpty);
    });

    test('warns on doc.skins', () {
      final IrDocument doc = _baseDoc(
        skins: <IrGeometrySkin>[
          IrGeometrySkin(
            compositionIndex: 0,
            shapeNodeIndex: 0,
            geometryId: 0,
            tendonBoneNodeIndices: <int>[0],
            tendonInvBindMatrices: <double>[1, 0, 0, 1, 0, 0],
            baseCoords: <double>[0, 0],
            packedBoneIndices: <int>[0],
            packedWeights: <int>[255],
          ),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(
        out.warnings,
        contains(contains('Skeletal skinning')),
      );
    });

    test('warns on GeometryKind.uvMesh', () {
      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.uvMesh,
            coordinates: <double>[0, 0, 10, 0, 0, 10],
            params: <double>[0, 0, 1, 0, 0, 1],
            indices: <int>[0, 1, 2],
          ),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.warnings, contains(contains('GeometryKind.uvMesh')));
    });

    test('warns on NodeKind.text', () {
      final IrDocument doc = _baseDoc(
        nodes: <IrNode>[
          IrNode(id: 0, kind: NodeKind.text, textConfigId: 0),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.warnings, contains(contains('NodeKind.text')));
    });

    test(
        'emits zero warnings for supported sweepGradient, non-clamp tileMode, and radial point-focal offsets; warns on customGlsl',
        () {
      final IrDocument supportedDoc = _baseDoc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.sweepGradient,
            tileMode: CodecTileMode.mirror,
            startX: 50,
            startY: 50,
            colors: <int>[0xFFFF0000, 0xFF00FF00],
            stops: <double>[0.0, 1.0],
          ),
          IrShader(
            kind: ShaderKind.radialGradient,
            tileMode: CodecTileMode.repeated,
            startX: 50,
            startY: 50,
            radius: 40,
            focalX: 62,
            focalY: 50,
            colors: <int>[0xFFFFFFFF, 0xFF000000],
            stops: <double>[0.0, 1.0],
          ),
          IrShader(
            kind: ShaderKind.linearGradient,
            tileMode: CodecTileMode.decal,
            startX: 0,
            startY: 0,
            endX: 100,
            endY: 100,
            colors: <int>[0xFFFF0000, 0xFF0000FF],
            stops: <double>[0.0, 1.0],
          ),
        ],
      );
      final GlslShaderOutput supportedOut =
          const GlslShaderBackend().emit(supportedDoc);
      expect(supportedOut.warnings, isEmpty);

      final IrDocument customDoc = _baseDoc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.customGlsl,
            customShaderName: 'my_fx',
          ),
        ],
      );
      final GlslShaderOutput customOut =
          const GlslShaderBackend().emit(customDoc);
      expect(customOut.warnings, contains(contains('ShaderKind.customGlsl')));
    });

    test('warns on radial focalRadius > 0 even when focalX/Y match center', () {
      final IrDocument doc = _baseDoc(
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.radialGradient,
            startX: 50,
            startY: 50,
            radius: 40,
            focalX: 50,
            focalY: 50,
            focalRadius: 8.0,
            colors: <int>[0xFFFFFFFF, 0xFF000000],
            stops: <double>[0.0, 1.0],
          ),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.warnings, contains(contains('Radial gradient focal radius')));
    });

    test('warns on unsupported EffectKinds and animated roundCorners only', () {
      final IrDocument staticRoundDoc = _baseDoc(
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.roundCorners, params: <double>[6.0]),
        ],
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            effectIds: <int>[0],
          ),
        ],
      );
      expect(const GlslShaderBackend().emit(staticRoundDoc).warnings, isEmpty);

      final IrDocument doc = _baseDoc(
        effects: <IrEffect>[
          IrEffect(kind: EffectKind.gaussianBlur, params: <double>[4.0, 4.0]),
          IrEffect(
              kind: EffectKind.dropShadow, params: <double>[2.0, 2.0, 4.0]),
          IrEffect(
              kind: EffectKind.colorMatrix, params: List<double>.filled(20, 0)),
          IrEffect(kind: EffectKind.tint, params: <double>[0.5]),
          IrEffect(kind: EffectKind.fillOverlay, params: <double>[1.0]),
          IrEffect(kind: EffectKind.roundCorners, params: <double>[6.0]),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.effect,
            targetId: 5,
            property: AnimatedProperty.roundRadius,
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
                scalarValue: 12.0,
              ),
            ],
          ),
        ],
      );
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      final String fxWarn = out.warnings
          .firstWhere((String w) => w.contains('Unsupported effects'));
      for (final String name in <String>[
        'gaussianBlur',
        'dropShadow',
        'colorMatrix',
        'tint',
        'fillOverlay',
        'animated roundCorners',
      ]) {
        expect(fxWarn, contains(name));
      }
    });

    test(
        'warns on MatteMode.luma, MatteMode.lumaInverted, and non-tiled alpha mattes',
        () {
      final IrDocument lumaDoc = _baseDoc(
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            matteMode: MatteMode.luma,
            matteSourceNodeId: 1,
          ),
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            isMatteSource: true,
          ),
          IrNode(
            id: 2,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            matteMode: MatteMode.lumaInverted,
            matteSourceNodeId: 1,
          ),
        ],
      );
      final GlslShaderOutput lumaOut = const GlslShaderBackend().emit(lumaDoc);
      expect(lumaOut.warnings, contains(contains('MatteMode.luma')));

      final IrDocument alphaDoc = _baseDoc(
        nodes: <IrNode>[
          IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            matteMode: MatteMode.alpha,
            matteSourceNodeId: 1,
          ),
          IrNode(
            id: 1,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
            isMatteSource: true,
          ),
        ],
      );
      final GlslShaderOutput alphaNonTiledOut = const GlslShaderBackend(
        options: GlslShaderOptions(enableTileGrid: false),
      ).emit(alphaDoc);
      expect(
        alphaNonTiledOut.warnings,
        contains(contains('non-tiled GLSL mode')),
      );
    });

    test(
        'emits zero warnings for multi-segment static/animated dashes <= 8 entries, warns on animated > 8',
        () {
      final IrDocument staticDashDoc = _baseDoc(
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 2.0,
            dashArray: <double>[8.0, 4.0, 2.0, 4.0],
          ),
        ],
      );
      final GlslShaderOutput staticOut =
          const GlslShaderBackend().emit(staticDashDoc);
      expect(staticOut.warnings, isEmpty);

      final IrDocument animDash4Doc = _baseDoc(
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 2.0,
          ),
        ],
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
                floatListValue: <double>[6.0, 3.0, 1.0, 3.0],
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.floatList,
                floatListValue: <double>[10.0, 4.0, 2.0, 4.0],
              ),
            ],
          ),
        ],
      );
      final GlslShaderOutput anim4Out =
          const GlslShaderBackend().emit(animDash4Doc);
      expect(anim4Out.warnings, isEmpty);

      final IrDocument animDash10Doc = _baseDoc(
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFFFFFFF,
            strokeWidth: 2.0,
          ),
        ],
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
                floatListValue: <double>[
                  6.0,
                  2.0,
                  4.0,
                  2.0,
                  3.0,
                  2.0,
                  2.0,
                  2.0,
                  1.0,
                  2.0,
                ],
              ),
              IrKeyframe(
                frame: 30,
                valueType: KeyframeValueType.floatList,
                floatListValue: <double>[
                  8.0,
                  3.0,
                  5.0,
                  3.0,
                  4.0,
                  3.0,
                  3.0,
                  3.0,
                  2.0,
                  3.0,
                ],
              ),
            ],
          ),
        ],
      );
      final GlslShaderOutput anim10Out =
          const GlslShaderBackend().emit(animDash10Doc);
      expect(
        anim10Out.warnings,
        contains(contains('Animated dash arrays (> 8')),
      );
    });

    test('warns on clipToBounds == false', () {
      final IrDocument doc = _baseDoc(clipToBounds: false);
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.warnings, contains(contains('clipToBounds == false')));
    });

    test(
        'warns on Rive SM, ViewModels, DataBindings, ArtboardLists, NestedSM, FollowPaths, and LiveConstraints',
        () {
      final IrDocument doc = _baseDoc(
        stateMachines: <IrStateMachine>[
          IrStateMachine(name: 'MainSM'),
        ],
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
      );

      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.warnings, contains(contains('State machines')));
      expect(out.warnings, contains(contains('Rive ViewModels')));
      expect(out.warnings, contains(contains('Data bindings')));
      expect(out.warnings, contains(contains('Artboard lists')));
      expect(out.warnings, contains(contains('Nested state machines')));
      expect(out.warnings, contains(contains('Follow-path constraints')));
      expect(out.warnings, contains(contains('Live constraints')));
    });

    test('warns on aggressive morph RDP decimation', () {
      // Build a 40-vertex polygon morphing nonlinearly across 40 keyframes so
      // `keptIndices.length * vertsPerPose > 1024` forces progressive RDP loosening.
      const int nVerts = 40;
      const int nKfs = 40;
      final List<int> verbs = <int>[
        PathVerb.moveTo,
        for (int i = 1; i < nVerts; i++) PathVerb.lineTo,
        PathVerb.close,
      ];

      List<double> coordsForFrame(int fi) {
        final double phase = fi / nKfs * math.pi * 6.0;
        final List<double> pts = <double>[];
        for (int vi = 0; vi < nVerts; vi++) {
          final double ang = vi / nVerts * math.pi * 2.0;
          final double r = 30.0 +
              8.0 * math.sin(ang * 3.0 + phase) +
              3.0 * math.cos(phase * 1.7 + vi * 0.4);
          pts.add(50.0 + r * math.cos(ang));
          pts.add(50.0 + r * math.sin(ang));
        }
        return pts;
      }

      final IrDocument doc = _baseDoc(
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.morphPath,
            verbs: verbs,
            coordinates: coordsForFrame(0),
          ),
        ],
        tracks: <IrTrack>[
          IrTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: 0,
            property: AnimatedProperty.pathVertices,
            valueType: KeyframeValueType.floatList,
            keyframes: <IrKeyframe>[
              for (int fi = 0; fi < nKfs; fi++)
                IrKeyframe(
                  frame: fi.toDouble(),
                  valueType: KeyframeValueType.floatList,
                  floatListValue: coordsForFrame(fi),
                ),
            ],
          ),
        ],
      );

      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(
        out.warnings,
        contains(contains('aggressive RDP decimation')),
      );
    });
  });
}
