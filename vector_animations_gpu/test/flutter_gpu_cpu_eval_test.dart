// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';
import 'package:vector_animations_gpu/vector_animations_gpu.dart';

Directory _resolveGalleryAssetsDir() {
  final Directory d =
      Directory('../vector_animations/examples/gallery/assets').existsSync()
          ? Directory('../vector_animations/examples/gallery/assets')
          : Directory('vector_animations/examples/gallery/assets');
  if (!d.existsSync()) {
    fail(
        'Required gallery assets directory not found (cwd: ${Directory.current.path}).');
  }
  return d;
}

Future<Uint8List> _renderRgba(
  FlutterGpuRenderer r,
  double frame,
  int w,
  int h,
) async {
  final ui.Image? img = await r.renderFrameAsync(frame, w, h);
  expect(img, isNotNull);
  final ByteData? bd =
      await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

double _rmsDiff(Uint8List a, Uint8List b) {
  final int n = math.min(a.length, b.length);
  if (n == 0) return 0.0;
  double s = 0.0;
  for (int i = 0; i < n; i++) {
    final double d = (a[i] - b[i]).toDouble();
    s += d * d;
  }
  return math.sqrt(s / n) / 255.0;
}

int _countOpaquePixels(Uint8List rgba) {
  int count = 0;
  for (int i = 3; i < rgba.length; i += 4) {
    if (rgba[i] > 16) count++;
  }
  return count;
}

void main() {
  testWidgets(
      'CPU fallback evaluates TRS, skew, spatial bezier, cubic/hold easing, motion path, affine matrix, visibility, solo, and timeRemap',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // Precomp (comp 1) containing an animated shape for timeRemap evaluation.
      final IrComposition precomp = IrComposition(
        name: 'sub',
        width: 64,
        height: 64,
        nodes: <IrNode>[
          IrNode(
            id: 0,
            name: 'sub_shape',
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0],
          ),
        ],
      );

      // Motion path geometry: a closed square loop whose tangents turn across +-pi.
      final IrGeometry motionGeom = IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: <int>[
          PathVerb.moveTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.lineTo,
          PathVerb.close,
        ],
        coordinates: <double>[
          20.0,
          20.0,
          100.0,
          20.0,
          100.0,
          100.0,
          20.0,
          100.0,
        ],
      );

      final IrDocument doc = IrDocument(
        width: 128,
        height: 128,
        fps: 30,
        inPoint: 0,
        outPoint: 60,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          // 0: small rect
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[0.0, 0.0, 24.0, 24.0, 2.0],
          ),
          // 1: motion path
          motionGeom,
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFEF4444), // 0: red
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF22C55E), // 1: green
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF3B82F6), // 2: blue
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              // 0: Animated TRS + skew + spatial bezier + cubic/hold easing + visibility
              IrNode(
                id: 0,
                name: 'trs_skew',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
                transform: IrTransform(
                  posX: 16,
                  posY: 16,
                  anchorX: 12,
                  anchorY: 12,
                  scaleX: 1.0,
                  scaleY: 1.0,
                  skew: 0.25,
                  skewAxis: 0.3,
                ),
              ),
              // 1: Motion path with autoOrient (wraps tangent across +-pi)
              IrNode(
                id: 1,
                name: 'motion_follower',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[1],
                motionPathGeometryId: 1,
                motionAutoOrient: true,
              ),
              // 2: Static affine matrix
              IrNode(
                id: 2,
                name: 'static_affine',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[2],
                transform: IrTransform(
                  affineMatrix: <double>[1.0, 0.15, -0.15, 1.0, 64.0, 12.0],
                ),
              ),
              // 3: Animated affine matrix
              IrNode(
                id: 3,
                name: 'anim_affine',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
                transform: IrTransform(
                  affineMatrix: <double>[1.0, 0.0, 0.0, 1.0, 10.0, 80.0],
                ),
              ),
              // 4: Solo group switching between children 5 and 6
              IrNode(
                id: 4,
                name: 'solo_group',
                kind: NodeKind.solo,
                soloActiveChild: 0,
              ),
              IrNode(
                id: 5,
                parentId: 4,
                name: 'solo_child_0',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[1],
                transform: IrTransform(posX: 90, posY: 20),
              ),
              IrNode(
                id: 6,
                parentId: 4,
                name: 'solo_child_1',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[2],
                transform: IrTransform(posX: 90, posY: 60),
              ),
              // 7: Precomp with animated timeRemap
              IrNode(
                id: 7,
                name: 'precomp_remapped',
                kind: NodeKind.precomp,
                precompIndex: 1,
                transform: IrTransform(posX: 50, posY: 90),
              ),
              // 8: Split posX/posY and scaleX/scaleY node with hold + linear-cubic easing
              IrNode(
                id: 8,
                name: 'split_trs',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[2],
                transform: IrTransform(posX: 40, posY: 40),
              ),
            ],
          ),
          precomp,
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'default',
            fps: 30,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              // Spatial bezier position with cubicBezier easing
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.position,
                valueType: KeyframeValueType.vec2,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.vec2,
                    interpolation: InterpolationMode.cubicBezier,
                    easingX1: 0.42,
                    easingY1: 0.0,
                    easingX2: 0.58,
                    easingY2: 1.0,
                    vec2X: 16,
                    vec2Y: 16,
                    hasSpatialTangents: true,
                    spatialOutX: 40,
                    spatialOutY: -10,
                    spatialInX: -20,
                    spatialInY: 30,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 80,
                    vec2Y: 80,
                  ),
                ],
              ),
              // Skew animated with linear-diagonal cubic bezier (exercises x1==y1 && x2==y2)
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.skew,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.cubicBezier,
                    easingX1: 0.5,
                    easingY1: 0.5,
                    easingX2: 0.5,
                    easingY2: 0.5,
                    scalarValue: 0.1,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.5,
                  ),
                ],
              ),
              // Visibility track toggling visible -> hidden -> visible
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.visible,
                valueType: KeyframeValueType.boolVal,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.boolVal,
                    interpolation: InterpolationMode.hold,
                    boolValue: true,
                  ),
                  IrKeyframe(
                    frame: 20,
                    valueType: KeyframeValueType.boolVal,
                    interpolation: InterpolationMode.hold,
                    boolValue: false,
                  ),
                  IrKeyframe(
                    frame: 40,
                    valueType: KeyframeValueType.boolVal,
                    interpolation: InterpolationMode.hold,
                    boolValue: true,
                  ),
                ],
              ),
              // Motion progress 0 -> 1 around closed loop
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 1,
                property: AnimatedProperty.motionPathProgress,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.0,
                  ),
                ],
              ),
              // Animated affine matrix track
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 3,
                property: AnimatedProperty.affineMatrix,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[1.0, 0.0, 0.0, 1.0, 10.0, 80.0],
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[1.2, 0.2, -0.2, 0.8, 40.0, 90.0],
                  ),
                ],
              ),
              // Solo active child switching 0 -> 1
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 4,
                property: AnimatedProperty.soloActiveChild,
                valueType: KeyframeValueType.intVal,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.intVal,
                    interpolation: InterpolationMode.hold,
                    intValue: 0,
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.intVal,
                    interpolation: InterpolationMode.hold,
                    intValue: 1,
                  ),
                ],
              ),
              // Precomp timeRemap (in seconds; emitter multiplies by subcomp fps)
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 7,
                property: AnimatedProperty.timeRemap,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 2.0,
                  ),
                ],
              ),
              // Subcomp node opacity animated so precomp timeRemap affects output
              IrTrack(
                targetKind: TrackTargetKind.node,
                compositionIndex: 1,
                targetId: 0,
                property: AnimatedProperty.opacity,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.0,
                  ),
                ],
              ),
              // Split posX/posY and scaleX/scaleY + steep cubic ease (dxt near 0)
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 8,
                property: AnimatedProperty.positionX,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.cubicBezier,
                    easingX1: 0.0,
                    easingY1: 0.0,
                    easingX2: 0.0,
                    easingY2: 1.0,
                    scalarValue: 30.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 70.0,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 8,
                property: AnimatedProperty.positionY,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 30.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 60.0,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 8,
                property: AnimatedProperty.scaleX,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.8,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.3,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 8,
                property: AnimatedProperty.scaleY,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 1.2,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.7,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        out.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer gpuR = FlutterGpuRenderer(anim);
      final FlutterGpuRenderer cpuR = FlutterGpuRenderer(
        anim,
        forceCpuComputeFallback: true,
      );

      // Evaluate across multiple frames including 0, fractional, mid, hidden, and end
      for (final double frame in const <double>[
        0.0,
        15.0,
        22.5,
        31.23,
        45.0,
        60.0,
      ]) {
        final Uint8List gpuPx = await _renderRgba(gpuR, frame, 128, 128);
        final Uint8List cpuPx = await _renderRgba(cpuR, frame, 128, 128);
        expect(_countOpaquePixels(cpuPx), greaterThan(100));
        expect(
          _rmsDiff(gpuPx, cpuPx),
          lessThan(0.025),
          reason: 'CPU fallback must match GPU compute at frame=$frame',
        );
      }

      gpuR.dispose();
      cpuR.dispose();
      anim.dispose();
    });
  });

  testWidgets(
      'CPU fallback evaluates repeaters, animated color, radial/linear gradients, dashes, trim path, and stroke caps',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      final IrDocument doc = IrDocument(
        width: 128,
        height: 128,
        fps: 30,
        inPoint: 0,
        outPoint: 60,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          // 0: small rect for repeater
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[8.0, 8.0, 16.0, 16.0, 0.0],
          ),
          // 1: rect for radial gradient
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[4.0, 48.0, 56.0, 56.0, 4.0],
          ),
          // 2: rect for linear gradient
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[68.0, 48.0, 56.0, 56.0, 4.0],
          ),
          // 3: open path for trimmed + dashed stroke (round cap)
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo],
            coordinates: <double>[12.0, 114.0, 64.0, 114.0, 116.0, 114.0],
          ),
          // 4: open path for square-cap stroke with animated stroke width -> 0
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
            coordinates: <double>[12.0, 38.0, 116.0, 38.0],
          ),
        ],
        shaders: <IrShader>[
          // 0: radial gradient with focal offset
          IrShader(
            kind: ShaderKind.radialGradient,
            startX: 32,
            startY: 76,
            endX: 56,
            endY: 76,
            radius: 24,
            focalX: 28,
            focalY: 72,
            colors: <int>[0xFFFF0000, 0xFFFFFF00],
            stops: <double>[0.0, 1.0],
          ),
          // 1: linear gradient
          IrShader(
            kind: ShaderKind.linearGradient,
            startX: 68,
            startY: 48,
            endX: 124,
            endY: 104,
            colors: <int>[0xFF0000FF, 0xFF00FFFF],
            stops: <double>[0.0, 1.0],
          ),
        ],
        paints: <IrPaint>[
          // 0: animated solid fill (used with repeater)
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000),
          // 1: radial gradient fill
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
          // 2: linear gradient fill
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 1),
          // 3: round-cap dashed + trimmed stroke
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF10B981,
            strokeWidth: 6.0,
            strokeCap: CodecStrokeCap.round,
            dashArray: <double>[8.0, 4.0],
            dashOffset: 0.0,
          ),
          // 4: square-cap stroke whose width animates down to 0.0
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFFF59E0B,
            strokeWidth: 5.0,
            strokeCap: CodecStrokeCap.square,
          ),
        ],
        effects: <IrEffect>[
          // 0: repeater (sx=0.9 != 1, sy=1.0 == 1 -> both branches of _repeaterAxisScale)
          IrEffect(
            kind: EffectKind.repeater,
            params: <double>[
              4.0, // copies
              0.0, // offset
              8.0, // anchorX
              8.0, // anchorY
              22.0, // posX
              2.0, // posY
              0.9, // scaleX (!= 1)
              1.0, // scaleY (== 1)
              0.1, // rotation
              1.0, // startOpacity
              0.4, // endOpacity
            ],
          ),
          // 1: trim path
          IrEffect(
            kind: EffectKind.trimPath,
            params: <double>[0.0, 1.0, 0.0],
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                name: 'repeated_color',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
                effectIds: <int>[0],
              ),
              IrNode(
                id: 1,
                name: 'radial_grad',
                kind: NodeKind.shape,
                geometryIds: <int>[1],
                paintIds: <int>[1],
              ),
              IrNode(
                id: 2,
                name: 'linear_grad',
                kind: NodeKind.shape,
                geometryIds: <int>[2],
                paintIds: <int>[2],
              ),
              IrNode(
                id: 3,
                name: 'trimmed_dashed_round',
                kind: NodeKind.shape,
                geometryIds: <int>[3],
                paintIds: <int>[3],
                effectIds: <int>[1],
              ),
              IrNode(
                id: 4,
                name: 'square_cap_zero_width',
                kind: NodeKind.shape,
                geometryIds: <int>[4],
                paintIds: <int>[4],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'default',
            fps: 30,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              // Repeater copies 4 -> 2 (triggers copyIdx >= copies -> visible = false)
              IrTrack(
                targetKind: TrackTargetKind.effect,
                targetId: 0,
                property: AnimatedProperty.repeaterCopies,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 4.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 2.0,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.effect,
                targetId: 0,
                property: AnimatedProperty.repeaterOffset,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.5,
                  ),
                ],
              ),
              // Animated fill color (red -> blue)
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.color,
                valueType: KeyframeValueType.color,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.color,
                    colorValue: 0xFFFF0000,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.color,
                    colorValue: 0xFF0000FF,
                  ),
                ],
              ),
              // Animated radial gradient start & end + stops
              IrTrack(
                targetKind: TrackTargetKind.shader,
                targetId: 0,
                property: AnimatedProperty.gradientStart,
                valueType: KeyframeValueType.vec2,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 32,
                    vec2Y: 76,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 36,
                    vec2Y: 72,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.shader,
                targetId: 0,
                property: AnimatedProperty.gradientEnd,
                valueType: KeyframeValueType.vec2,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 56,
                    vec2Y: 76,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 60,
                    vec2Y: 96,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.shader,
                targetId: 0,
                property: AnimatedProperty.gradientStops,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      0.0,
                      1.0,
                      0.0,
                      0.0,
                      1.0,
                      1.0,
                      1.0,
                      1.0,
                      0.0,
                      1.0,
                    ],
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      0.0,
                      0.0,
                      1.0,
                      0.0,
                      1.0,
                      1.0,
                      0.0,
                      0.0,
                      1.0,
                      1.0,
                    ],
                  ),
                ],
              ),
              // Trim path covering empty span (f=0), full span (f=20), partial unwrapped (f=40), partial wrapped (f=55)
              IrTrack(
                targetKind: TrackTargetKind.effect,
                targetId: 1,
                property: AnimatedProperty.trimStart,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.5,
                  ),
                  IrKeyframe(
                    frame: 20,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.0,
                  ),
                  IrKeyframe(
                    frame: 40,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.1,
                  ),
                  IrKeyframe(
                    frame: 50,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.2,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.effect,
                targetId: 1,
                property: AnimatedProperty.trimEnd,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.5, // span == 0
                  ),
                  IrKeyframe(
                    frame: 20,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 1.0, // span == 1
                  ),
                  IrKeyframe(
                    frame: 40,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.5, // partial, ne <= 1
                  ),
                  IrKeyframe(
                    frame: 50,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.8, // partial + offset 0.5 -> ne > 1
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.effect,
                targetId: 1,
                property: AnimatedProperty.trimOffset,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.0,
                  ),
                  IrKeyframe(
                    frame: 40,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.2,
                  ),
                  IrKeyframe(
                    frame: 50,
                    valueType: KeyframeValueType.scalar,
                    interpolation: InterpolationMode.hold,
                    scalarValue: 0.5,
                  ),
                ],
              ),
              // Animated dash offset + dash array
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 3,
                property: AnimatedProperty.dashOffset,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 24.0,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 3,
                property: AnimatedProperty.dashArray,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[8.0, 4.0],
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[12.0, 6.0],
                  ),
                ],
              ),
              // Stroke width animating 5 -> 0 (hides draw when strokeW <= 1e-4)
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 4,
                property: AnimatedProperty.strokeWidth,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 5.0,
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.scalar,
                    scalarValue: 0.0,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        out.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer gpuR = FlutterGpuRenderer(anim);
      final FlutterGpuRenderer cpuR = FlutterGpuRenderer(
        anim,
        forceCpuComputeFallback: true,
      );

      for (final double frame in const <double>[0.0, 20.0, 40.0, 55.0, 60.0]) {
        final Uint8List gpuPx = await _renderRgba(gpuR, frame, 128, 128);
        final Uint8List cpuPx = await _renderRgba(cpuR, frame, 128, 128);
        expect(_countOpaquePixels(cpuPx), greaterThan(200));
        expect(
          _rmsDiff(gpuPx, cpuPx),
          lessThan(0.025),
          reason: 'CPU instance eval must match GPU compute at frame=$frame',
        );
      }

      gpuR.dispose();
      cpuR.dispose();
      anim.dispose();
    });
  });

  testWidgets(
      'CPU fallback evaluates single-clip morph, owned-rest morph, and multi-clip morph tables',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // 1. Single-clip path morph (square -> diamond)
      final IrDocument singleMorphDoc = IrDocument(
        width: 128,
        height: 128,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.morphPath,
            verbs: <int>[
              PathVerb.moveTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.close,
            ],
            coordinates: <double>[
              24,
              24,
              104,
              24,
              104,
              104,
              24,
              104,
            ],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF8B5CF6),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                name: 'morph_shape',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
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
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.geometry,
                targetId: 0,
                property: AnimatedProperty.pathVertices,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    interpolation: InterpolationMode.cubicBezier,
                    easingX1: 0.25,
                    easingY1: 0.1,
                    easingX2: 0.25,
                    easingY2: 1.0,
                    floatListValue: <double>[
                      24,
                      24,
                      104,
                      24,
                      104,
                      104,
                      24,
                      104,
                    ],
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      64,
                      12,
                      116,
                      64,
                      64,
                      116,
                      12,
                      64,
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final FlutterGpuOutput singleOut =
          const FlutterGpuBackend().emit(singleMorphDoc);
      final FlutterGpuAnimation singleAnim =
          await FlutterGpuAnimation.fromBytes(
        singleOut.bytes,
        pipelines: pipelines,
      );
      expect(singleAnim.data.morphVertMap, isNotEmpty);
      final FlutterGpuRenderer singleGpu = FlutterGpuRenderer(singleAnim);
      final FlutterGpuRenderer singleCpu = FlutterGpuRenderer(
        singleAnim,
        forceCpuComputeFallback: true,
      );
      final Uint8List sGpuPx = await _renderRgba(singleGpu, 15.0, 128, 128);
      final Uint8List sCpuPx = await _renderRgba(singleCpu, 15.0, 128, 128);
      expect(_countOpaquePixels(sCpuPx), greaterThan(500));
      expect(_rmsDiff(sGpuPx, sCpuPx), lessThan(0.02));
      // Also test explicit owned-rest morph group (ownerClip == 1, restPoseOrClipBase == 1)
      // directly via VgpuData to exercise both single-clip rest fallback and clip mismatch skip.
      {
        final VgpuData base = singleAnim.data;
        final Uint32List ownedGroups = Uint32List.fromList(base.morphGroups);
        ownedGroups[6] = 1; // restPoseOrClipBase = pose index 1
        ownedGroups[7] = 1; // ownerClip = 1 (not 0xFFFFFFFE)
        final VgpuData ownedVgpu = VgpuData(
          width: base.width,
          height: base.height,
          fps: base.fps,
          inPoint: base.inPoint,
          outPoint: base.outPoint,
          nodeCount: base.nodeCount,
          instanceCount: base.instanceCount,
          repeaterCount: base.repeaterCount,
          morphVertCount: base.morphVertCount,
          gradLutRows: base.gradLutRows,
          clipCount: 2,
          clipTrackStride: base.clipTrackStride,
          trackHeaders: base.trackHeaders,
          keyframeFloats: base.keyframeFloats,
          motionSamples: base.motionSamples,
          nodeStatics: base.nodeStatics,
          drawDefs: base.drawDefs,
          repeaterDefs: base.repeaterDefs,
          morphGroups: ownedGroups,
          morphVertMap: base.morphVertMap,
          morphPoses: base.morphPoses,
          fillVertices: base.fillVertices,
          fillIndices: base.fillIndices,
          staticFillVertices: base.staticFillVertices,
          staticFillIndices: base.staticFillIndices,
          strokeVertices: base.strokeVertices,
          strokeIndices: base.strokeIndices,
          imageVertices: base.imageVertices,
          imageIndices: base.imageIndices,
          gradLutRgba: base.gradLutRgba,
          commands: base.commands,
          images: base.images,
        );
        final FlutterGpuAnimation ownedRestAnim =
            await FlutterGpuAnimation.fromVgpuData(
          ownedVgpu,
          pipelines: pipelines,
        );
        final FlutterGpuRenderer ownedRestCpu = FlutterGpuRenderer(
          ownedRestAnim,
          forceCpuComputeFallback: true,
        );
        // Empty active clips -> exercises ownerClip > 0 rest-pose path
        final Uint8List restPx = await _renderRgba(ownedRestCpu, 0.0, 128, 128);
        expect(_countOpaquePixels(restPx), greaterThan(500));
        // Active clips with mismatch (cid=0 != ownerClip=1) and match (cid=1)
        ownedRestCpu.setActiveClips(const <(int, double, double)>[
          (0, 5.0, 1.0),
          (1, 15.0, 0.6),
        ]);
        final Uint8List activePx =
            await _renderRgba(ownedRestCpu, 0.0, 128, 128);
        expect(_countOpaquePixels(activePx), greaterThan(500));
        ownedRestCpu.dispose();
        ownedRestAnim.dispose();
      }

      singleGpu.dispose();
      singleCpu.dispose();
      singleAnim.dispose();

      // 2. Owned-rest morph: clip 0 has NO path track, clip 1 owns the pathVertices track
      final IrDocument ownedMorphDoc = IrDocument(
        width: 128,
        height: 128,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.morphPath,
            verbs: <int>[
              PathVerb.moveTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.close,
            ],
            coordinates: <double>[
              24,
              24,
              104,
              24,
              104,
              104,
              24,
              104,
            ],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF06B6D4),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                name: 'owned_morph',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(name: 'idle', fps: 30, inPoint: 0, outPoint: 30),
          IrAnimation(
            name: 'deform',
            fps: 30,
            inPoint: 0,
            outPoint: 30,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.geometry,
                targetId: 0,
                property: AnimatedProperty.pathVertices,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      24,
                      24,
                      104,
                      24,
                      104,
                      104,
                      24,
                      104,
                    ],
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      64,
                      16,
                      112,
                      64,
                      64,
                      112,
                      16,
                      64,
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
        stateMachines: <IrStateMachine>[
          IrStateMachine(name: 'sm'),
        ],
      );

      final FlutterGpuOutput ownedOut = const FlutterGpuBackend(
        options: FlutterGpuOptions(enableStateMachine: true),
      ).emit(ownedMorphDoc);
      final FlutterGpuAnimation ownedAnim = await FlutterGpuAnimation.fromBytes(
        ownedOut.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer ownedGpu = FlutterGpuRenderer(ownedAnim);
      final FlutterGpuRenderer ownedCpu = FlutterGpuRenderer(
        ownedAnim,
        forceCpuComputeFallback: true,
      );
      // Rest pose (empty activeClips)
      final Uint8List ownedRestPx = await _renderRgba(ownedCpu, 0.0, 128, 128);
      expect(_countOpaquePixels(ownedRestPx), greaterThan(500));
      // Active clips: clip 0 (mismatch), zero-weight clip (skip), clip 1 (owner match)
      const List<(int, double, double)> ownedClips = <(int, double, double)>[
        (0, 5.0, 1.0),
        (1, 15.0, 0.0),
        (1, 20.0, 0.75),
      ];
      ownedGpu.setActiveClips(ownedClips);
      ownedCpu.setActiveClips(ownedClips);
      final Uint8List oGpuPx = await _renderRgba(ownedGpu, 0.0, 128, 128);
      final Uint8List oCpuPx = await _renderRgba(ownedCpu, 0.0, 128, 128);
      expect(_rmsDiff(oGpuPx, oCpuPx), lessThan(0.02));
      ownedGpu.dispose();
      ownedCpu.dispose();
      ownedAnim.dispose();

      // 3. Multi-clip table morph (ownerClip == 0xFFFFFFFE): rive_out_of_band_image.riv
      final Directory exAssets = _resolveGalleryAssetsDir();
      final File oobFile = File('${exAssets.path}/rive_out_of_band_image.riv');
      expect(oobFile.existsSync(), isTrue);
      final FlutterGpuCompilationResult oobCompiled =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        oobFile.readAsBytesSync(),
        format: InputAnimationFormat.rive,
        flutterGpuOptions: const FlutterGpuOptions(enableStateMachine: true),
      );
      final FlutterGpuAnimation oobAnim = await FlutterGpuAnimation.fromBytes(
        oobCompiled.bytes,
        pipelines: pipelines,
      );
      expect(oobAnim.data.morphClipEntries, isNotEmpty);
      final FlutterGpuRenderer oobGpu = FlutterGpuRenderer(oobAnim);
      final FlutterGpuRenderer oobCpu = FlutterGpuRenderer(
        oobAnim,
        forceCpuComputeFallback: true,
      );

      // First render with empty _activeClips -> exercises `else if (isMultiTable)` fallback
      final Uint8List oobNoClipPx = await _renderRgba(oobCpu, 5.0, 128, 128);
      expect(_countOpaquePixels(oobNoClipPx), greaterThan(100));

      // Then drive multi-clip blend via state machine and compare CPU vs GPU
      oobGpu.advanceStateMachine(0.02);
      oobGpu.stateMachine!.setBool('isHover', true);
      oobGpu.advanceStateMachine(0.15);

      oobCpu.advanceStateMachine(0.02);
      oobCpu.stateMachine!.setBool('isHover', true);
      oobCpu.advanceStateMachine(0.15);

      final Uint8List oobGpuPx = await _renderRgba(oobGpu, 0.0, 128, 128);
      final Uint8List oobCpuPx = await _renderRgba(oobCpu, 0.0, 128, 128);
      expect(_rmsDiff(oobGpuPx, oobCpuPx), lessThan(0.025));

      // Also test out-of-range clip id & 0-weight clip in multi-table morph
      oobCpu.setActiveClips(const <(int, double, double)>[
        (-1, 0.0, 0.5),
        (999, 0.0, 0.5),
        (0, 5.0, 0.0),
        (0, 5.0, 1.0),
      ]);
      final Uint8List oobEdgePx = await _renderRgba(oobCpu, 0.0, 128, 128);
      expect(oobEdgePx.length, equals(128 * 128 * 4));

      oobGpu.dispose();
      oobCpu.dispose();
      oobAnim.dispose();
    });
  });

  testWidgets(
      'CPU fallback evaluates 4-bone skeletal skinning (synthetic + Rive skinned asset)',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // Synthetic 2-bone hierarchy + root identity tendon + zero-weight vertex
      // Vertices of a quad (5 points -> 4 quad corners + 1 zero-weight point)
      final IrDocument skinDoc = IrDocument(
        width: 128,
        height: 128,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[
              PathVerb.moveTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.close,
            ],
            coordinates: <double>[
              20,
              40,
              64,
              40,
              108,
              40,
              108,
              88,
              20,
              88,
            ],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFEC4899),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              // 0: root bone
              IrNode(
                id: 0,
                name: 'bone0',
                kind: NodeKind.bone,
                boneLength: 40,
                transform: IrTransform(posX: 20, posY: 64),
              ),
              // 1: child bone
              IrNode(
                id: 1,
                parentId: 0,
                name: 'bone1',
                kind: NodeKind.bone,
                boneLength: 40,
                transform: IrTransform(posX: 40, posY: 0),
              ),
              // 2: skinned shape with non-identity transform (exercises shapeNodeIdx inverse)
              IrNode(
                id: 2,
                name: 'skinned_shape',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
                transform:
                    IrTransform(posX: 4, posY: 6, scaleX: 1.0, scaleY: 1.0),
              ),
            ],
          ),
        ],
        skins: <IrGeometrySkin>[
          IrGeometrySkin(
            compositionIndex: 0,
            shapeNodeIndex: 2,
            geometryId: 0,
            // Tendon 0: bone0, Tendon 1: bone1, Tendon 2: identity root (kNoResourceId -> boneNode = -1)
            tendonBoneNodeIndices: <int>[0, 1, kNoResourceId],
            tendonInvBindMatrices: <double>[
              // Tendon 0 invBind: translate(-20, -64)
              1, 0, 0, 1, -20, -64,
              // Tendon 1 invBind: translate(-60, -64)
              1, 0, 0, 1, -60, -64,
              // Tendon 2 identity
              1, 0, 0, 1, 0, 0,
            ],
            baseCoords: <double>[
              20,
              40,
              64,
              40,
              108,
              40,
              108,
              88,
              20,
              88,
            ],
            // Pack 4 uint8 bone indices: byte0=t0, byte1=t1, byte2=t2, byte3=99 (out of range skip)
            packedBoneIndices: <int>[
              0 | (2 << 8), // v0: bone0 + root tendon
              0 |
                  (1 << 8) |
                  (99 << 16), // v1: bone0 + bone1 + out-of-range bIdx
              1, // v2: bone1
              1, // v3: bone1
              0, // v4: zero weights -> exercises wSum < 1e-4 fallback!
            ],
            packedWeights: <int>[
              128 | (127 << 8),
              128 | (127 << 8) | (10 << 16),
              255,
              255,
              0, // wSum == 0 -> baseX/baseY fallback
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'bend',
            fps: 30,
            inPoint: 0,
            outPoint: 30,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.rotation,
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
                    scalarValue: 0.35,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 1,
                property: AnimatedProperty.rotation,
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
                    scalarValue: -0.6,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final FlutterGpuOutput skinOut = const FlutterGpuBackend().emit(skinDoc);
      final FlutterGpuAnimation skinAnim = await FlutterGpuAnimation.fromBytes(
        skinOut.bytes,
        pipelines: pipelines,
      );
      expect(skinAnim.data.skinVertCount, greaterThan(0));

      final FlutterGpuRenderer skinGpu = FlutterGpuRenderer(skinAnim);
      final FlutterGpuRenderer skinCpu = FlutterGpuRenderer(
        skinAnim,
        forceCpuComputeFallback: true,
      );

      for (final double frame in const <double>[0.0, 15.0, 30.0]) {
        final Uint8List gpuPx = await _renderRgba(skinGpu, frame, 128, 128);
        final Uint8List cpuPx = await _renderRgba(skinCpu, frame, 128, 128);
        expect(_countOpaquePixels(cpuPx), greaterThan(500));
        expect(
          _rmsDiff(gpuPx, cpuPx),
          lessThan(0.02),
          reason: 'CPU 4-bone skinning must match GPU at frame=$frame',
        );
      }

      // Also exercise signed shapeNodeIdx == -1 (0xFFFFFFFF) in skinGroups
      {
        final VgpuData base = skinAnim.data;
        final Uint32List noShapeGroups = Uint32List.fromList(base.skinGroups);
        noShapeGroups[0] = 0xFFFFFFFF;
        final VgpuData noShapeData = VgpuData(
          width: base.width,
          height: base.height,
          fps: base.fps,
          inPoint: base.inPoint,
          outPoint: base.outPoint,
          nodeCount: base.nodeCount,
          instanceCount: base.instanceCount,
          repeaterCount: base.repeaterCount,
          morphVertCount: base.morphVertCount,
          gradLutRows: base.gradLutRows,
          skinVertCount: base.skinVertCount,
          trackHeaders: base.trackHeaders,
          keyframeFloats: base.keyframeFloats,
          motionSamples: base.motionSamples,
          nodeStatics: base.nodeStatics,
          drawDefs: base.drawDefs,
          repeaterDefs: base.repeaterDefs,
          morphGroups: base.morphGroups,
          morphVertMap: base.morphVertMap,
          morphPoses: base.morphPoses,
          skinGroups: noShapeGroups,
          skinTendons: base.skinTendons,
          skinVertices: base.skinVertices,
          skinVertMap: base.skinVertMap,
          fillVertices: base.fillVertices,
          fillIndices: base.fillIndices,
          staticFillVertices: base.staticFillVertices,
          staticFillIndices: base.staticFillIndices,
          strokeVertices: base.strokeVertices,
          strokeIndices: base.strokeIndices,
          imageVertices: base.imageVertices,
          imageIndices: base.imageIndices,
          gradLutRgba: base.gradLutRgba,
          commands: base.commands,
          images: base.images,
        );
        final FlutterGpuAnimation noShapeAnim =
            await FlutterGpuAnimation.fromVgpuData(
          noShapeData,
          pipelines: pipelines,
        );
        final FlutterGpuRenderer noShapeCpu = FlutterGpuRenderer(
          noShapeAnim,
          forceCpuComputeFallback: true,
        );
        final Uint8List px = await _renderRgba(noShapeCpu, 15.0, 128, 128);
        expect(_countOpaquePixels(px), greaterThan(500));
        noShapeCpu.dispose();
        noShapeAnim.dispose();
      }

      skinGpu.dispose();
      skinCpu.dispose();
      skinAnim.dispose();
    });
  });

  testWidgets(
      'CPU fallback evaluates multi-clip scalar, vec2, color, and gradient LUT blending',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final FlutterGpuPipelineCache pipelines =
          await FlutterGpuPipelineCache.load();

      // Synthetic 2-clip document animating scalar, vec2, color, and radial gradientStops
      final IrDocument multiClipDoc = IrDocument(
        width: 128,
        height: 128,
        fps: 30,
        inPoint: 0,
        outPoint: 30,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[8, 8, 48, 48, 4],
          ),
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[68, 8, 48, 48, 4],
          ),
        ],
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.radialGradient,
            startX: 92,
            startY: 32,
            endX: 116,
            endY: 32,
            radius: 24,
            focalX: 88,
            focalY: 28,
            colors: <int>[0xFFFF0000, 0xFF0000FF],
            stops: <double>[0.0, 1.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000),
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 128,
            height: 128,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                name: 'solid_box',
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
              IrNode(
                id: 1,
                name: 'grad_box',
                kind: NodeKind.shape,
                geometryIds: <int>[1],
                paintIds: <int>[1],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'clipA',
            fps: 30,
            inPoint: 0,
            outPoint: 30,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.position,
                valueType: KeyframeValueType.vec2,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 0,
                    vec2Y: 0,
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 16,
                    vec2Y: 24,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.color,
                valueType: KeyframeValueType.color,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.color,
                    colorValue: 0xFFFF0000,
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.color,
                    colorValue: 0xFF00FF00,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.shader,
                targetId: 0,
                property: AnimatedProperty.gradientStops,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      0.0,
                      1.0,
                      0.0,
                      0.0,
                      1.0,
                      1.0,
                      0.0,
                      0.0,
                      1.0,
                      1.0,
                    ],
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      0.0,
                      1.0,
                      1.0,
                      0.0,
                      1.0,
                      1.0,
                      0.0,
                      1.0,
                      1.0,
                      1.0,
                    ],
                  ),
                ],
              ),
            ],
          ),
          IrAnimation(
            name: 'clipB',
            fps: 30,
            inPoint: 0,
            outPoint: 30,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.position,
                valueType: KeyframeValueType.vec2,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 10,
                    vec2Y: 40,
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.vec2,
                    vec2X: 20,
                    vec2Y: 50,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.paint,
                targetId: 0,
                property: AnimatedProperty.color,
                valueType: KeyframeValueType.color,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.color,
                    colorValue: 0xFF0000FF,
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.color,
                    colorValue: 0xFFFFFFFF,
                  ),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.shader,
                targetId: 0,
                property: AnimatedProperty.gradientStops,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      0.0,
                      0.0,
                      1.0,
                      0.0,
                      1.0,
                      1.0,
                      1.0,
                      0.0,
                      1.0,
                      1.0,
                    ],
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      0.0,
                      0.2,
                      0.2,
                      0.9,
                      1.0,
                      1.0,
                      0.9,
                      0.9,
                      0.2,
                      1.0,
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
        stateMachines: <IrStateMachine>[
          IrStateMachine(name: 'sm'),
        ],
      );

      final FlutterGpuOutput out = const FlutterGpuBackend(
        options: FlutterGpuOptions(enableStateMachine: true),
      ).emit(multiClipDoc);
      final FlutterGpuAnimation anim = await FlutterGpuAnimation.fromBytes(
        out.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer gpuR = FlutterGpuRenderer(anim);
      final FlutterGpuRenderer cpuR = FlutterGpuRenderer(
        anim,
        forceCpuComputeFallback: true,
      );

      // Blend clip 0 (w=1.0), clip 1 (w=0.5), plus zero-weight (w=0.0)
      const List<(int, double, double)> clips = <(int, double, double)>[
        (0, 15.0, 1.0),
        (1, 15.0, 0.5),
        (0, 0.0, 0.0),
      ];
      gpuR.setActiveClips(clips);
      cpuR.setActiveClips(clips);

      final Uint8List gpuPx = await _renderRgba(gpuR, 0.0, 128, 128);
      final Uint8List cpuPx = await _renderRgba(cpuR, 0.0, 128, 128);
      expect(_countOpaquePixels(cpuPx), greaterThan(500));
      expect(_rmsDiff(gpuPx, cpuPx), lessThan(0.025));

      // Verify CPU fallback gracefully ignores out-of-range clip IDs
      cpuR.setActiveClips(const <(int, double, double)>[
        (0, 15.0, 1.0),
        (99, 0.0, 0.4),
      ]);
      final Uint8List cpuSafePx = await _renderRgba(cpuR, 0.0, 128, 128);
      expect(_countOpaquePixels(cpuSafePx), greaterThan(500));

      // Also verify real multi-clip gradient asset (rive_url_event_button.riv) on CPU fallback
      final Directory exAssets = _resolveGalleryAssetsDir();
      final File btnFile = File('${exAssets.path}/rive_url_event_button.riv');
      expect(btnFile.existsSync(), isTrue);
      final FlutterGpuCompilationResult btnCompiled =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        btnFile.readAsBytesSync(),
        format: InputAnimationFormat.rive,
        flutterGpuOptions: const FlutterGpuOptions(enableStateMachine: true),
      );
      final FlutterGpuAnimation btnAnim = await FlutterGpuAnimation.fromBytes(
        btnCompiled.bytes,
        pipelines: pipelines,
      );
      final FlutterGpuRenderer btnCpu = FlutterGpuRenderer(
        btnAnim,
        forceCpuComputeFallback: true,
      );
      final FlutterGpuRenderer btnGpu = FlutterGpuRenderer(btnAnim);
      btnCpu.advanceStateMachine(0.05);
      btnGpu.advanceStateMachine(0.05);
      for (final FlutterGpuRenderer r in <FlutterGpuRenderer>[btnCpu, btnGpu]) {
        final StateMachineRunner? sm = r.stateMachine;
        if (sm != null) {
          for (final StateMachineInputData inp in sm.machine.inputs) {
            final String? name = sm.data.stringAt(inp.nameId);
            if (name == null) continue;
            if (inp.kind == StateMachineInputKind.boolean) {
              sm.setBool(name, true);
            } else if (inp.kind == StateMachineInputKind.trigger) {
              sm.fireTrigger(name);
            }
          }
        }
      }
      btnCpu.advanceStateMachine(0.25);
      btnGpu.advanceStateMachine(0.25);
      final Uint8List btnCpuPx = await _renderRgba(btnCpu, 0.0, 128, 128);
      final Uint8List btnGpuPx = await _renderRgba(btnGpu, 0.0, 128, 128);
      expect(_rmsDiff(btnGpuPx, btnCpuPx), lessThan(0.025));

      btnCpu.dispose();
      btnGpu.dispose();
      btnAnim.dispose();
      gpuR.dispose();
      cpuR.dispose();
      anim.dispose();
    });
  });
}
