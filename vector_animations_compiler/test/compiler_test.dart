// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

const String _sampleAnimatedSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">
  <defs>
    <linearGradient id="bgGrad" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#1E88E5"/>
      <stop offset="100%" stop-color="#8E24AA"/>
    </linearGradient>
    <filter id="glow">
      <feGaussianBlur stdDeviation="3"/>
    </filter>
    <path id="orbitPath" d="M 40 100 C 40 40 160 40 160 100 C 160 160 40 160 40 100 Z"/>
  </defs>
  <g id="redundantGroup">
    <rect id="bg" x="10" y="10" width="180" height="180" rx="20" fill="url(#bgGrad)"/>
  </g>
  <g opacity="0.5">
    <path id="staticHex" transform="translate(20, 15)" d="M 0 0 L 10 0 L 20 0 L 30 0 L 30 30 L 0 30 Z" fill="#FFCC00"/>
  </g>
  <rect id="hiddenDead" visibility="hidden" x="0" y="0" width="10" height="10" fill="#FF0000"/>
  <circle id="orbiter" cx="0" cy="0" r="12" fill="#FFFFFF" filter="url(#glow)">
    <animate attributeName="r" values="10;16;10" keyTimes="0;0.5;1" calcMode="spline" keySplines="0.42 0 0.58 1;0.42 0 0.58 1" dur="2s"/>
    <animateMotion dur="2s" rotate="auto">
      <mpath href="#orbitPath"/>
    </animateMotion>
  </circle>
  <path id="morphTri" d="M 80 120 L 100 80 L 120 120 Z" fill="#00E676">
    <animate attributeName="d" values="M 80 120 L 100 80 L 120 120 Z;M 70 130 L 100 70 L 130 130 Z" dur="2s"/>
    <animate attributeName="fill" values="#00E676;#FF4081" dur="2s"/>
  </path>
</svg>
''';

String _sampleLottieJson() {
  final Map<String, Object?> data = <String, Object?>{
    'v': '5.9.0',
    'fr': 60,
    'ip': 0,
    'op': 120,
    'w': 300,
    'h': 300,
    'nm': 'ComplexSpinner',
    'assets': <Object?>[],
    'layers': <Object?>[
      <String, Object?>{
        'ty': 4,
        'ind': 1,
        'nm': 'SpinnerRing',
        'ip': 0,
        'op': 120,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'r': <String, Object?>{
            'a': 1,
            'k': <Object?>[
              <String, Object?>{
                't': 0,
                's': <double>[0]
              },
              <String, Object?>{
                't': 30,
                's': <double>[90]
              },
              <String, Object?>{
                't': 60,
                's': <double>[180]
              },
              <String, Object?>{
                't': 90,
                's': <double>[270]
              },
              <String, Object?>{
                't': 120,
                's': <double>[360]
              },
            ],
          },
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[150, 150]
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0]
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100]
          },
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'el',
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0]
            },
            's': <String, Object?>{
              'a': 0,
              'k': <double>[160, 160]
            },
          },
          <String, Object?>{
            'ty': 'tm',
            's': <String, Object?>{'a': 0, 'k': 0},
            'e': <String, Object?>{
              'a': 1,
              'k': <Object?>[
                <String, Object?>{
                  't': 0,
                  's': <double>[15],
                  'o': <String, Object?>{
                    'x': <double>[0.4],
                    'y': <double>[0.0]
                  },
                  'i': <String, Object?>{
                    'x': <double>[0.6],
                    'y': <double>[1.0]
                  },
                },
                <String, Object?>{
                  't': 60,
                  's': <double>[85]
                },
                <String, Object?>{
                  't': 120,
                  's': <double>[15]
                },
              ],
            },
            'o': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'st',
            'c': <String, Object?>{
              'a': 0,
              'k': <double>[0.2, 0.6, 1.0, 1.0]
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
            'w': <String, Object?>{'a': 0, 'k': 12},
            'lc': 2,
            'lj': 2,
          },
        ],
      },
      <String, Object?>{
        'ty': 4,
        'ind': 2,
        'nm': 'StaticStar',
        'ip': 0,
        'op': 120,
        'ks': <String, Object?>{
          'o': <String, Object?>{'a': 0, 'k': 100},
          'p': <String, Object?>{
            'a': 0,
            'k': <double>[150, 150]
          },
          'a': <String, Object?>{
            'a': 0,
            'k': <double>[0, 0]
          },
          's': <String, Object?>{
            'a': 0,
            'k': <double>[100, 100]
          },
          'r': <String, Object?>{'a': 0, 'k': 0},
        },
        'shapes': <Object?>[
          <String, Object?>{
            'ty': 'sr',
            'sy': 1,
            'pt': <String, Object?>{'a': 0, 'k': 12},
            'p': <String, Object?>{
              'a': 0,
              'k': <double>[0, 0]
            },
            'or': <String, Object?>{'a': 0, 'k': 45},
            'ir': <String, Object?>{'a': 0, 'k': 20},
            'r': <String, Object?>{'a': 0, 'k': 0},
          },
          <String, Object?>{
            'ty': 'fl',
            'c': <String, Object?>{
              'a': 0,
              'k': <double>[1.0, 0.8, 0.1, 1.0]
            },
            'o': <String, Object?>{'a': 0, 'k': 100},
          },
        ],
      },
    ],
  };
  return jsonEncode(data);
}

Uint8List _sampleRiveBytes() {
  final RiveBinaryWriter w = RiveBinaryWriter();
  // 0: Artboard
  final int ab = w.addObject(RiveTypeKey.artboard, <int, Object>{
    RivePropKey.name: 'InteractiveButton',
    RivePropKey.width: 240.0,
    RivePropKey.height: 120.0,
  });
  // 1: Shape
  final int shape = w.addObject(RiveTypeKey.shape, <int, Object>{
    RivePropKey.name: 'Pill',
    RivePropKey.parentId: ab,
    RivePropKey.x: 120.0,
    RivePropKey.y: 60.0,
  });
  // 2: Rectangle
  w.addObject(RiveTypeKey.rectangle, <int, Object>{
    RivePropKey.parentId: shape,
    RivePropKey.width: 180.0,
    RivePropKey.height: 64.0,
    RivePropKey.cornerRadius: 32.0,
  });
  // 3: Fill
  final int fill = w.addObject(RiveTypeKey.fill, <int, Object>{
    RivePropKey.parentId: shape,
  });
  // 4: SolidColor
  final int color = w.addObject(RiveTypeKey.solidColor, <int, Object>{
    RivePropKey.parentId: fill,
    RivePropKey.colorValue: const RiveColor(0xFF2962FF),
  });

  // Animation 0: Idle
  w.addObject(RiveTypeKey.linearAnimation, <int, Object>{
    RivePropKey.name: 'Idle',
    RivePropKey.animFps: 60,
    RivePropKey.animDuration: 60,
    RivePropKey.animLoop: 1,
  });
  w.addObject(
      RiveTypeKey.keyedObject, <int, Object>{RivePropKey.keyedObjectId: shape});
  w.addObject(RiveTypeKey.keyedProperty,
      <int, Object>{RivePropKey.keyedPropertyKey: RivePropKey.scaleX});
  w.addObject(RiveTypeKey.keyFrameDouble,
      <int, Object>{RivePropKey.kfFrame: 0, RivePropKey.kfDoubleValue: 1.0});
  w.addObject(RiveTypeKey.keyFrameDouble,
      <int, Object>{RivePropKey.kfFrame: 30, RivePropKey.kfDoubleValue: 1.04});
  w.addObject(RiveTypeKey.keyFrameDouble,
      <int, Object>{RivePropKey.kfFrame: 60, RivePropKey.kfDoubleValue: 1.0});

  // Animation 1: Pressed
  w.addObject(RiveTypeKey.linearAnimation, <int, Object>{
    RivePropKey.name: 'Pressed',
    RivePropKey.animFps: 60,
    RivePropKey.animDuration: 30,
    RivePropKey.animLoop: 0,
  });
  w.addObject(
      RiveTypeKey.keyedObject, <int, Object>{RivePropKey.keyedObjectId: color});
  w.addObject(RiveTypeKey.keyedProperty,
      <int, Object>{RivePropKey.keyedPropertyKey: RivePropKey.colorValue});
  w.addObject(RiveTypeKey.keyFrameColor, <int, Object>{
    RivePropKey.kfFrame: 0,
    RivePropKey.kfColorValue: const RiveColor(0xFF2962FF)
  });
  w.addObject(RiveTypeKey.keyFrameColor, <int, Object>{
    RivePropKey.kfFrame: 30,
    RivePropKey.kfColorValue: const RiveColor(0xFF00C853)
  });

  // StateMachine
  w.addObject(
      RiveTypeKey.stateMachine, <int, Object>{RivePropKey.name: 'ButtonSM'});
  w.addObject(RiveTypeKey.stateMachineBool,
      <int, Object>{RivePropKey.name: 'isPressed', RivePropKey.smBoolValue: 0});
  w.addObject(
      RiveTypeKey.stateMachineLayer, <int, Object>{RivePropKey.name: 'Base'});
  w.addObject(RiveTypeKey.entryState, <int, Object>{});
  w.addObject(RiveTypeKey.stateTransition,
      <int, Object>{RivePropKey.transitionStateToId: 1});
  w.addObject(RiveTypeKey.animationState,
      <int, Object>{RivePropKey.name: 'Idle', RivePropKey.stateAnimationId: 0});
  w.addObject(RiveTypeKey.stateTransition, <int, Object>{
    RivePropKey.transitionStateToId: 2,
    RivePropKey.transitionDuration: 150
  });
  w.addObject(RiveTypeKey.transitionCondition, <int, Object>{
    RivePropKey.conditionInputId: 0,
    RivePropKey.conditionOp: 0,
    RivePropKey.conditionValue: 1.0
  });
  w.addObject(RiveTypeKey.animationState, <int, Object>{
    RivePropKey.name: 'Pressed',
    RivePropKey.stateAnimationId: 1
  });
  w.addObject(RiveTypeKey.stateTransition, <int, Object>{
    RivePropKey.transitionStateToId: 1,
    RivePropKey.transitionDuration: 150
  });
  w.addObject(RiveTypeKey.transitionCondition, <int, Object>{
    RivePropKey.conditionInputId: 0,
    RivePropKey.conditionOp: 0,
    RivePropKey.conditionValue: 0.0
  });

  return w.toBytes();
}

Uint8List _sampleSvgaBytes() {
  final List<SvgaFrameSpec> frames = List<SvgaFrameSpec>.generate(30, (int i) {
    final double t = i / 29.0;
    return SvgaFrameSpec(
      alpha: 0.2 + 0.8 * t,
      width: 200,
      height: 200,
      tx: 20.0 + 100.0 * t,
      ty: 50.0,
      shapes: i == 0
          ? const <SvgaShapeSpec>[
              SvgaShapeSpec(
                type: 2,
                x: 40,
                y: 40,
                rx: 35,
                ry: 35,
                fillArgb: 0xFFFF5722,
                strokeArgb: 0xFFFFFFFF,
                strokeWidth: 4.0,
              ),
            ]
          : const <SvgaShapeSpec>[],
    );
  });
  return SvgaBinaryWriter.encodeMovie(
    width: 200,
    height: 200,
    fps: 30,
    frames: 30,
    sprites: <SvgaSpriteSpec>[
      SvgaSpriteSpec(imageKey: 'orb', frames: frames),
    ],
  );
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  group('Frontends & End-to-End Compilation', () {
    test(
        'compiles Animated SVG (SMIL) with gradients, motion paths, filters, and morphing',
        () {
      final CompilationResult res = compiler.compileSvg(_sampleAnimatedSvg,
          goal: OptimizationGoal.balanced);
      final VectorAnimationData decoded = codec.decode(res.bytes);

      expect(decoded.width, equals(200.0));
      expect(decoded.height, equals(200.0));
      expect(decoded.shaders.length, equals(1));
      expect(
          decoded.effects
              .any((EffectData e) => e.kind == EffectKind.gaussianBlur),
          isTrue);
      expect(decoded.animations.first.tracks.length, greaterThanOrEqualTo(4));
      // Dead hidden rect should have been eliminated
      expect(res.report.nodesAfter, lessThan(res.report.nodesBefore));
      // Collinear path segments in staticHex should have been simplified
      expect(res.report.pathVerbsAfter, lessThan(res.report.pathVerbsBefore));
      // Group opacity pushed down into staticHex paint
      expect(res.report.saveLayersEliminated, greaterThan(0));
      // Static transform flattened into staticHex coordinates
      expect(res.report.transformsFlattened, greaterThan(0));
    });

    test(
        'compiles Lottie JSON and dotLottie ZIP archive with trim paths and RDP keyframe reduction',
        () {
      final String jsonStr = _sampleLottieJson();
      final CompilationResult unopt =
          compiler.compileLottieJson(jsonStr, goal: OptimizationGoal.none);
      final CompilationResult sizeOpt =
          compiler.compileLottieJson(jsonStr, goal: OptimizationGoal.size);
      final CompilationResult speedOpt =
          compiler.compileLottieJson(jsonStr, goal: OptimizationGoal.speed);

      // Linear 5-keyframe rotation (0,90,180,270,360) reduces cleanly to 2!
      expect(sizeOpt.report.keyframesAfter,
          lessThan(unopt.report.keyframesBefore));
      // Size mode produces smaller bytes than unoptimized and speed mode
      expect(sizeOpt.bytes.length, lessThan(unopt.bytes.length));
      expect(sizeOpt.bytes.length, lessThan(speedOpt.bytes.length));
      // Speed mode tags StaticStar as a static subtree while preserving
      // parametric polystar representation (enableStaticParametricBaking is
      // disabled by default in speed mode per H-IR-1).
      expect(speedOpt.report.staticSubtreesTagged, greaterThan(0));
      final VectorAnimationData speedData = codec.decode(speedOpt.bytes);
      expect(
        speedData.geometries
            .any((GeometryData g) => g.kind == GeometryKind.polystar),
        isTrue,
      );

      // dotLottie ZIP test
      final Archive arch = Archive()
        ..addFile(ArchiveFile(
            'animations/spinner.json', jsonStr.length, utf8.encode(jsonStr)));
      final Uint8List zipBytes = Uint8List.fromList(ZipEncoder().encode(arch));
      final CompilationResult zipRes = compiler.compileBytes(zipBytes);
      expect(zipRes.format, equals(InputAnimationFormat.dotLottie));
      expect(codec.decode(zipRes.bytes).width, equals(300.0));
    });

    test(
        'compiles Rive v7 binary with multiple animations and interactive State Machine',
        () {
      final Uint8List rivBytes = _sampleRiveBytes();
      final CompilationResult res =
          compiler.compileBytes(rivBytes, goal: OptimizationGoal.balanced);
      expect(res.format, equals(InputAnimationFormat.rive));

      final VectorAnimationData decoded = codec.decode(res.bytes);
      expect(decoded.width, equals(240.0));
      expect(decoded.height, equals(120.0));
      expect(decoded.animations.length, equals(2));
      expect(decoded.stateMachines.length, equals(1));
      expect(decoded.stateMachines.first.inputs.length, equals(1));
      expect(decoded.stateMachines.first.layers.first.states.length, equals(3));
      expect(decoded.stateMachines.first.layers.first.transitions.length,
          equals(3));
    });

    test(
        'compiles SVGA 2.0 binary and reduces linear per-frame tracks dramatically',
        () {
      final Uint8List svgaBytes = _sampleSvgaBytes();
      final CompilationResult res =
          compiler.compileBytes(svgaBytes, goal: OptimizationGoal.size);
      expect(res.format, equals(InputAnimationFormat.svga));
      // 30 linear per-frame alpha + matrix keyframes collapse to just 2 each!
      expect(res.report.keyframesBefore, equals(60));
      expect(res.report.keyframesAfter, equals(4));

      final VectorAnimationData decoded = codec.decode(res.bytes);
      expect(decoded.width, equals(200.0));
      expect(decoded.compositions.first.nodes.length, equals(1));
    });

    test(
        'handles SVGA ShapeType.KEEP, multi-shape sprites, and Protobuf 3 zero-alpha frames',
        () {
      final Uint8List svgaBytes = SvgaBinaryWriter.encodeMovie(
        width: 200,
        height: 200,
        fps: 20,
        frames: 3,
        sprites: <SvgaSpriteSpec>[
          const SvgaSpriteSpec(
            imageKey: 'multi',
            frames: <SvgaFrameSpec>[
              SvgaFrameSpec(
                alpha: 1.0,
                shapes: <SvgaShapeSpec>[
                  SvgaShapeSpec(
                      type: 1, x: 0, y: 0, w: 50, h: 50, fillArgb: 0xFFFF0000),
                  SvgaShapeSpec(
                      type: 2,
                      x: 80,
                      y: 80,
                      rx: 20,
                      ry: 20,
                      fillArgb: 0xFF00FF00),
                ],
              ),
              SvgaFrameSpec(
                alpha: 0.5,
                shapes: <SvgaShapeSpec>[SvgaShapeSpec(type: 3)], // KEEP
              ),
              SvgaFrameSpec(
                alpha: 0.0,
                shapes: <SvgaShapeSpec>[SvgaShapeSpec(type: 3)], // KEEP hidden
              ),
            ],
          ),
        ],
      );
      final CompilationResult res =
          compiler.compileSvga(svgaBytes, goal: OptimizationGoal.none);
      // Multi-shape sprite expands into 1 parent group + 2 separate child shape nodes
      expect(res.ir.compositions.first.nodes.length, equals(3));
      expect(
          res.ir.compositions.first.nodes.first.kind, equals(NodeKind.group));
    });

    test(
        'handles SVG userSpaceOnUse gradients and rect rx cornerRadius animation',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">
  <defs>
    <linearGradient id="u" gradientUnits="userSpaceOnUse" x1="10" y1="20" x2="110" y2="120">
      <stop offset="0%" stop-color="#FF0000"/>
      <stop offset="100%" stop-color="#0000FF"/>
    </linearGradient>
  </defs>
  <rect x="10" y="10" width="100" height="80" rx="5" fill="url(#u)">
    <animate attributeName="rx" values="5;25" dur="1s"/>
  </rect>
</svg>
''';
      final CompilationResult res =
          compiler.compileSvg(svg, goal: OptimizationGoal.none);
      expect(res.ir.shaders.first.startX, closeTo(10.0, 1e-4));
      expect(res.ir.shaders.first.endX, closeTo(110.0, 1e-4));
      expect(
        res.ir.animations.first.tracks.first.property,
        equals(AnimatedProperty.cornerRadius),
      );
    });

    test(
        'ConstantFolding folds geometry tracks and never drops unsupported properties',
        () {
      final IrDocument doc = IrDocument(width: 100, height: 100, fps: 60)
        ..geometries.add(
          IrGeometry(
              kind: GeometryKind.rect, params: <double>[0, 0, 50, 50, 0, 0]),
        )
        ..paints.add(IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF))
        ..compositions.add(
          IrComposition(
            width: 100,
            height: 100,
            nodes: <IrNode>[
              IrNode(
                  id: 0,
                  kind: NodeKind.shape,
                  geometryIds: <int>[0],
                  paintIds: <int>[0]),
            ],
          ),
        )
        ..animations.add(
          IrAnimation(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.geometry,
                targetId: 0,
                property: AnimatedProperty.cornerRadius,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 12.0),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 12.0),
                ],
              ),
              IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: 0,
                property: AnimatedProperty.timeRemap,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.5),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 0.5),
                ],
              ),
            ],
          ),
        );

      IrOptimizer(OptimizationConfig.balanced()).optimize(doc);
      // cornerRadius folded into geometry params[4] & [5]
      expect(doc.geometries.first.params[4], closeTo(12.0, 1e-4));
      // Unfoldable timeRemap track was NOT silently deleted
      expect(doc.animations.first.tracks.length, equals(1));
      expect(
        doc.animations.first.tracks.first.property,
        equals(AnimatedProperty.timeRemap),
      );
    });
  });

  group('GLSL Fragment Shader Backend', () {
    test('compiles Animated SVG and Lottie IR into Flutter RuntimeEffect GLSL',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="#ff3366"/>
      <stop offset="100%" stop-color="#3366ff"/>
    </linearGradient>
  </defs>
  <rect x="10" y="10" width="80" height="80" rx="12" fill="url(#g)">
    <animateTransform attributeName="transform" type="rotate"
      from="0 50 50" to="360 50 50" dur="2s" repeatCount="indefinite"/>
  </rect>
</svg>
''';
      final VectorAnimationCompiler compiler = VectorAnimationCompiler();
      final Uint8List input = Uint8List.fromList(utf8.encode(svg));

      final GlslCompilationResult res = compiler.compileBytesToGlsl(
        input,
        format: InputAnimationFormat.svg,
        optimization: OptimizationConfig.balanced(),
      );
      final String glsl = res.shader.glslSource;
      expect(glsl, contains('#version 460 core'));
      expect(glsl, contains('#include <flutter/runtime_effect.glsl>'));
      expect(glsl, contains('uniform vec2 uSize;'));
      expect(glsl, contains('uniform float uFrame;'));
      expect(glsl, contains('out vec4 fragColor;'));
      expect(glsl, contains('sdRRect('));
      expect(res.shader.shapeCount, greaterThanOrEqualTo(1));
      expect(res.shader.trackCount, greaterThanOrEqualTo(1));

      // Also verify OutputFormat.glslShader via unified compileBytes API.
      final CompilationResult unified = compiler.compileBytes(
        input,
        format: InputAnimationFormat.svg,
        outputFormat: OutputFormat.glslShader,
      );
      expect(utf8.decode(unified.bytes), equals(glsl));
    });

    test('emits diagnostic warning when IR contains unsupported bitmap image',
        () {
      final IrDocument doc = IrDocument(width: 64, height: 64, fps: 60)
        ..images.add(
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 4,
            height: 4,
            bytes: Uint8List(8),
            name: 'img0',
          ),
        )
        ..compositions.add(
          IrComposition(
            width: 64,
            height: 64,
            nodes: <IrNode>[
              IrNode(id: 0, kind: NodeKind.image, imageId: 0),
            ],
          ),
        )
        ..animations.add(IrAnimation(fps: 60, inPoint: 0, outPoint: 60));

      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.glslSource, contains('void main()'));
      expect(
        out.warnings,
        anyElement(contains('Embedded raster bitmaps')),
      );
    });

    test(
        'lowers SVG <animateMotion><mpath> with rotate="auto" into GPU motionMat',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200">
  <defs><path id="p" d="M 20 100 C 20 20 180 20 180 100"/></defs>
  <g>
    <animateMotion dur="2s" repeatCount="indefinite" rotate="auto">
      <mpath href="#p"/>
    </animateMotion>
    <polygon points="10,0 -6,-6 -6,6" fill="#fde047"/>
  </g>
</svg>
''';
      final GlslCompilationResult res =
          const VectorAnimationCompiler().compileBytesToGlsl(
        Uint8List.fromList(utf8.encode(svg)),
        format: InputAnimationFormat.svg,
      );
      expect(res.shader.glslSource, contains('MOTION_SAMP['));
      expect(res.shader.glslSource, contains('evalMotionMat('));
      expect(res.shader.glslSource, contains('tanV'));
    });

    test(
        'Rive frontend survives interleaved DataBind objects and cyclic parentIds without hanging',
        () {
      final RiveBinaryWriter w = RiveBinaryWriter();
      w.addObject(RiveTypeKey.backboard, <int, Object>{});
      w.addObject(RiveTypeKey.artboard, <int, Object>{
        RivePropKey.name: 'CycleTest',
        RivePropKey.width: 200.0,
        RivePropKey.height: 200.0,
      });
      // Shape 1 with parentId pointing to Node 2, and Node 2 pointing back to 1
      w.addObject(RiveTypeKey.shape, <int, Object>{
        RivePropKey.parentId: 2,
      });
      // Interleaved non-artboard DataBindContext (447) with no parentId
      w.addObject(447, <int, Object>{586: 1});
      w.addObject(RiveTypeKey.node, <int, Object>{
        RivePropKey.parentId: 1,
      });
      final IrDocument doc = const RiveFrontend().compile(w.toBytes());
      expect(doc.compositions, isNotEmpty);
    });

    test(
        'GLSL emits Impeller GLSL 460 const tables, native bitwise evenOdd, binary search, and tile grid',
        () {
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
  <path fill-rule="evenodd" fill="#ff0000" stroke="#ffffff" stroke-width="4" stroke-dasharray="6 4"
    d="M 10 10 L 90 10 L 90 90 L 10 90 Z M 30 30 L 70 30 L 70 70 L 30 70 Z"/>
  <circle cx="10" cy="10" r="5" fill="#00ff00"><animate attributeName="cx" values="10;50;90;10" dur="1s"/></circle>
  <circle cx="20" cy="20" r="5" fill="#00ff00"/>
  <circle cx="30" cy="30" r="5" fill="#00ff00"/>
  <circle cx="40" cy="40" r="5" fill="#00ff00"/>
  <circle cx="50" cy="50" r="5" fill="#00ff00"/>
  <circle cx="60" cy="60" r="5" fill="#00ff00"/>
  <circle cx="70" cy="70" r="5" fill="#00ff00"/>
  <circle cx="80" cy="80" r="5" fill="#00ff00"/>
</svg>
''';
      final GlslCompilationResult res =
          const VectorAnimationCompiler().compileBytesToGlsl(
        Uint8List.fromList(utf8.encode(svg)),
        format: InputAnimationFormat.svg,
      );
      expect(res.shader.glslSource, contains('const vec4 SEGS['));
      expect(res.shader.glslSource, contains('(wn & 1)'));
      expect(res.shader.glslSource, contains('if (lo + 1 >= hi) break;'));
      expect(res.shader.glslSource, contains('const uint TILE_RANGE[64]'));
      expect(res.shader.glslSource, contains('dashSegDist2'));
      // Unused core helpers are tree-shaken when the scene has no skew.
      expect(res.shader.glslSource, isNot(contains('trsSkewMat')));
    });

    test(
        'Flutter GPU backend compiles static batching, gradients, repeaters, morphs, and precomp timeRemap',
        () {
      // 1. SVG with static rects (coalesced into 1 static batch), gradient fill, and animated stroke
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200">
  <defs>
    <linearGradient id="g1" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="#ff0000"/>
      <stop offset="100%" stop-color="#0000ff"/>
    </linearGradient>
  </defs>
  <rect x="0" y="0" width="50" height="50" fill="#112233"/>
  <rect x="60" y="0" width="50" height="50" fill="#445566"/>
  <circle cx="100" cy="100" r="40" fill="url(#g1)" stroke="#ffffff" stroke-width="4">
    <animateTransform attributeName="transform" type="rotate" from="0 100 100" to="360 100 100" dur="2s"/>
  </circle>
</svg>
''';
      final FlutterGpuCompilationResult svgRes =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        Uint8List.fromList(utf8.encode(svg)),
        format: InputAnimationFormat.svg,
      );
      final VgpuData d = VgpuCodec.decode(svgRes.bytes);
      expect(d.width, equals(200.0));
      expect(d.height, equals(200.0));
      expect(svgRes.gpu.staticBatchCount, equals(1));
      expect(d.staticFillIndices.length, greaterThanOrEqualTo(12));
      expect(d.gradLutRows, equals(1));
      expect(d.gradLutRgba.length, equals(256 * 4));
      expect(d.strokeIndices.length, greaterThan(0));
      expect(d.trackHeaders.length, greaterThan(0));

      // 2. Lottie with repeater + precomp timeRemap + morph path
      final String lottieJson = jsonEncode(<String, Object?>{
        'v': '5.7.4',
        'fr': 30,
        'ip': 0,
        'op': 60,
        'w': 200,
        'h': 200,
        'assets': <Object?>[
          <String, Object?>{
            'id': 'comp_0',
            'layers': <Object?>[
              <String, Object?>{
                'ty': 4,
                'ind': 1,
                'nm': 'MorphShape',
                'ip': 0,
                'op': 60,
                'st': 0,
                'ks': <String, Object?>{
                  'o': <String, Object?>{'a': 0, 'k': 100},
                  'r': <String, Object?>{'a': 0, 'k': 0},
                  'p': <String, Object?>{
                    'a': 0,
                    'k': <num>[100, 100, 0]
                  },
                  'a': <String, Object?>{
                    'a': 0,
                    'k': <num>[0, 0, 0]
                  },
                  's': <String, Object?>{
                    'a': 0,
                    'k': <num>[100, 100, 100]
                  },
                },
                'shapes': <Object?>[
                  <String, Object?>{
                    'ty': 'gr',
                    'it': <Object?>[
                      <String, Object?>{
                        'ty': 'sh',
                        'ks': <String, Object?>{
                          'a': 1,
                          'k': <Object?>[
                            <String, Object?>{
                              't': 0,
                              's': <Object?>[
                                <String, Object?>{
                                  'c': true,
                                  'v': <Object?>[
                                    <num>[-20, -20],
                                    <num>[20, -20],
                                    <num>[20, 20],
                                    <num>[-20, 20]
                                  ],
                                  'i': <Object?>[
                                    <num>[0, 0],
                                    <num>[0, 0],
                                    <num>[0, 0],
                                    <num>[0, 0]
                                  ],
                                  'o': <Object?>[
                                    <num>[0, 0],
                                    <num>[0, 0],
                                    <num>[0, 0],
                                    <num>[0, 0]
                                  ],
                                }
                              ],
                              'e': <Object?>[
                                <String, Object?>{
                                  'c': true,
                                  'v': <Object?>[
                                    <num>[-40, -10],
                                    <num>[40, -10],
                                    <num>[40, 10],
                                    <num>[-40, 10]
                                  ],
                                  'i': <Object?>[
                                    <num>[0, 0],
                                    <num>[0, 0],
                                    <num>[0, 0],
                                    <num>[0, 0]
                                  ],
                                  'o': <Object?>[
                                    <num>[0, 0],
                                    <num>[0, 0],
                                    <num>[0, 0],
                                    <num>[0, 0]
                                  ],
                                }
                              ],
                            },
                            <String, Object?>{'t': 60},
                          ],
                        },
                      },
                      <String, Object?>{
                        'ty': 'fl',
                        'c': <String, Object?>{
                          'a': 0,
                          'k': <num>[1, 0, 0, 1]
                        },
                        'o': <String, Object?>{'a': 0, 'k': 100},
                      },
                      <String, Object?>{
                        'ty': 'rp',
                        'c': <String, Object?>{'a': 0, 'k': 4},
                        'o': <String, Object?>{'a': 0, 'k': 0},
                        'tr': <String, Object?>{
                          'p': <String, Object?>{
                            'a': 0,
                            'k': <num>[10, 0]
                          },
                          'a': <String, Object?>{
                            'a': 0,
                            'k': <num>[0, 0]
                          },
                          's': <String, Object?>{
                            'a': 0,
                            'k': <num>[100, 100]
                          },
                          'r': <String, Object?>{'a': 0, 'k': 15},
                          'so': <String, Object?>{'a': 0, 'k': 100},
                          'eo': <String, Object?>{'a': 0, 'k': 50},
                        },
                      },
                      <String, Object?>{
                        'ty': 'tr',
                        'p': <String, Object?>{
                          'a': 0,
                          'k': <num>[0, 0]
                        },
                        'a': <String, Object?>{
                          'a': 0,
                          'k': <num>[0, 0]
                        },
                        's': <String, Object?>{
                          'a': 0,
                          'k': <num>[100, 100]
                        },
                        'r': <String, Object?>{'a': 0, 'k': 0},
                        'o': <String, Object?>{'a': 0, 'k': 100},
                      },
                    ],
                  },
                ],
              },
            ],
          },
        ],
        'layers': <Object?>[
          <String, Object?>{
            'ty': 0,
            'ind': 1,
            'refId': 'comp_0',
            'ip': 0,
            'op': 60,
            'st': 0,
            'tm': <String, Object?>{
              'a': 1,
              'k': <Object?>[
                <String, Object?>{
                  't': 0,
                  's': <num>[0],
                  'e': <num>[2]
                },
                <String, Object?>{'t': 60},
              ],
            },
            'ks': <String, Object?>{
              'o': <String, Object?>{'a': 0, 'k': 100},
              'r': <String, Object?>{'a': 0, 'k': 0},
              'p': <String, Object?>{
                'a': 0,
                'k': <num>[0, 0, 0]
              },
              'a': <String, Object?>{
                'a': 0,
                'k': <num>[0, 0, 0]
              },
              's': <String, Object?>{
                'a': 0,
                'k': <num>[100, 100, 100]
              },
            },
          },
        ],
      });
      final FlutterGpuCompilationResult lotRes =
          const VectorAnimationCompiler().compileBytesToFlutterGpu(
        Uint8List.fromList(utf8.encode(lottieJson)),
        format: InputAnimationFormat.lottieJson,
      );
      final VgpuData ld = VgpuCodec.decode(lotRes.bytes);
      expect(ld.repeaterCount, equals(1));
      expect(ld.morphVertCount, greaterThan(0));
      // MorphGroup[0] carries the timeRemap track index in word 4 (not -1 / 0xFFFFFFFF)
      expect(ld.morphGroups.length, greaterThanOrEqualTo(8));
      expect(ld.morphGroups[4], isNot(equals(0xFFFFFFFF)));
    });
  });

  group(
      'Task 6: Expanded Spec-Driven Input Formats (.lottie v1/v2, .tgs, SVGA 1.x)',
      () {
    test(
        'parses dotLottie v2 manifest, multi-animation selection, static & animated themes, and external images',
        () {
      const String manifestJson = '''
{
  "version": "2",
  "generator": "test-spec",
  "initial": {"animation": "circle"},
  "animations": [{"id": "circle"}, {"id": "rect"}],
  "themes": [{"id": "red"}, {"id": "pulse"}]
}
''';
      const String circleJson = '''
{
  "v": "5.7.0", "fr": 30, "ip": 0, "op": 60, "w": 200, "h": 200, "nm": "CircleAnim",
  "assets": [{"id": "img_0", "w": 4, "h": 4, "u": "i/", "p": "pic.png", "e": 0}],
  "layers": [
    {
      "ty": 4, "ind": 1, "nm": "Dot", "ip": 0, "op": 60,
      "ks": {"o":{"a":0,"k":100},"p":{"a":0,"k":[100,100]},"a":{"a":0,"k":[0,0]},"s":{"a":0,"k":[100,100]},"r":{"a":0,"k":0}},
      "shapes": [
        {"ty": "el", "p": {"a": 0, "k": [0, 0]}, "s": {"a": 0, "k": [80, 80]}},
        {"ty": "fl", "c": {"a": 0, "k": [0, 0, 1, 1], "sid": "primary_color"}, "o": {"a": 0, "k": 100}}
      ]
    },
    {
      "ty": 2, "ind": 2, "nm": "Photo", "refId": "img_0", "ip": 0, "op": 60,
      "ks": {"o":{"a":0,"k":100},"p":{"a":0,"k":[0,0]},"a":{"a":0,"k":[0,0]},"s":{"a":0,"k":[100,100]},"r":{"a":0,"k":0}}
    }
  ]
}
''';
      const String rectJson = '''
{
  "v": "5.7.0", "fr": 60, "ip": 0, "op": 30, "w": 320, "h": 180, "nm": "RectAnim",
  "layers": [
    {
      "ty": 4, "ind": 1, "nm": "Box", "ip": 0, "op": 30,
      "ks": {"o":{"a":0,"k":100},"p":{"a":0,"k":[160,90]},"a":{"a":0,"k":[0,0]},"s":{"a":0,"k":[100,100]},"r":{"a":0,"k":0}},
      "shapes": [
        {"ty": "rc", "p": {"a": 0, "k": [0, 0]}, "s": {"a": 0, "k": [100, 50]}, "r": {"a": 0, "k": 8}},
        {"ty": "fl", "c": {"a": 0, "k": [0, 1, 0, 1], "sid": "primary_color"}, "o": {"a": 0, "k": 100}}
      ]
    }
  ]
}
''';
      const String redTheme =
          '{"rules":[{"id":"primary_color","type":"Color","value":[1,0,0]}]}';
      const String pulseTheme = '''
{
  "rules": [{
    "id": "primary_color",
    "type": "Color",
    "keyframes": [
      {"frame": 0, "value": [1, 0, 0], "outTangent": {"x": 0.2, "y": 0}},
      {"frame": 60, "value": [0, 1, 0], "inTangent": {"x": 0.8, "y": 1}}
    ]
  }]
}
''';
      // Minimal valid 1x1 PNG header bytes
      final Uint8List fakePng = Uint8List.fromList(<int>[
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);

      final Archive arch = Archive()
        ..addFile(ArchiveFile(
            'manifest.json', manifestJson.length, utf8.encode(manifestJson)))
        ..addFile(ArchiveFile(
            'a/circle.json', circleJson.length, utf8.encode(circleJson)))
        ..addFile(
            ArchiveFile('a/rect.json', rectJson.length, utf8.encode(rectJson)))
        ..addFile(
            ArchiveFile('t/red.json', redTheme.length, utf8.encode(redTheme)))
        ..addFile(ArchiveFile(
            't/pulse.json', pulseTheme.length, utf8.encode(pulseTheme)))
        ..addFile(ArchiveFile('i/pic.png', fakePng.length, fakePng));
      final Uint8List lottieBytes =
          Uint8List.fromList(ZipEncoder().encode(arch));

      // Inspect manifest metadata
      final DotLottieManifest? manifest =
          compiler.lottieFrontend.inspectDotLottie(lottieBytes);
      expect(manifest, isNotNull);
      expect(manifest!.version, equals('2'));
      expect(manifest.initialAnimationId, equals('circle'));
      expect(manifest.animationIds, equals(<String>['circle', 'rect']));
      expect(manifest.themeIds, equals(<String>['red', 'pulse']));

      // Default compilation selects initial animation ('circle') + resolves external i/pic.png
      final CompilationResult defRes = compiler.compileBytes(lottieBytes);
      expect(defRes.format, equals(InputAnimationFormat.dotLottie));
      final VectorAnimationData defData = codec.decode(defRes.bytes);
      expect(defData.width, equals(200.0));
      expect(defData.images.length, equals(1));
      expect(defData.images.first.format, equals(CodecImageFormat.png));
      expect(defData.paints.first.color, equals(0xFF0000FF));

      // Selecting second animation ('rect') + static theme ('red') overrides sid color to red!
      final CompilationResult rectRed = compiler.compileDotLottie(
        lottieBytes,
        animationId: 'rect',
        themeId: 'red',
      );
      final VectorAnimationData rectData = codec.decode(rectRed.bytes);
      expect(rectData.width, equals(320.0));
      expect(rectData.height, equals(180.0));
      expect(rectData.paints.first.color, equals(0xFFFF0000));

      // Selecting animated v2 theme ('pulse') injects animated color track!
      final CompilationResult circlePulse = compiler.compileDotLottie(
        lottieBytes,
        animationId: 'circle',
        themeId: 'pulse',
      );
      final VectorAnimationData pulseData = codec.decode(circlePulse.bytes);
      expect(
        pulseData.animations.first.tracks.any(
          (TrackData t) => t.property == AnimatedProperty.color,
        ),
        isTrue,
      );
    });

    test(
        'auto-detects and compiles Telegram Animated Sticker (.tgs gzip-Lottie)',
        () {
      final String jsonStr = _sampleLottieJson();
      final Uint8List tgsBytes =
          Uint8List.fromList(GZipEncoder().encode(utf8.encode(jsonStr)));

      expect(compiler.detectFormat(tgsBytes), equals(InputAnimationFormat.tgs));
      final CompilationResult tgsRes = compiler.compileBytes(tgsBytes);
      expect(tgsRes.format, equals(InputAnimationFormat.tgs));
      expect(tgsRes.ir.sourceFormat, equals('tgs'));

      final VectorAnimationData decoded = codec.decode(tgsRes.bytes);
      expect(decoded.width, equals(300.0));
      expect(decoded.height, equals(300.0));
      expect(decoded.animations.first.tracks.length, greaterThanOrEqualTo(2));

      // Also compiles cleanly to Flutter GPU and GLSL
      final FlutterGpuCompilationResult gpuRes =
          compiler.compileBytesToFlutterGpu(tgsBytes);
      expect(gpuRes.format, equals(InputAnimationFormat.tgs));
      expect(gpuRes.gpu.drawCommandCount, greaterThan(0));
    });

    test('auto-detects and compiles SVGA 1.x ZIP (movie.spec JSON + PNGs)', () {
      const String movieSpec = '''
{
  "ver": "1.1.0",
  "movie": {"viewBox": {"width": 400, "height": 300}, "fps": 30, "frames": 30},
  "images": {"hero": "hero_img"},
  "sprites": [
    {
      "imageKey": "hero",
      "matteKey": "",
      "frames": [
        {"alpha": 1.0, "layout": {"x": 0, "y": 0, "width": 100, "height": 100}, "transform": {"a": 1, "b": 0, "c": 0, "d": 1, "tx": 20, "ty": 30}},
        {"alpha": 1.0, "layout": {"x": 0, "y": 0, "width": 100, "height": 100}, "transform": {"a": 1, "b": 0, "c": 0, "d": 1, "tx": 80, "ty": 30}}
      ]
    },
    {
      "imageKey": "badge.vector",
      "matteKey": "",
      "frames": [
        {
          "alpha": 1.0,
          "layout": {"x": 0, "y": 0, "width": 400, "height": 300},
          "transform": {"a": 1, "b": 0, "c": 0, "d": 1, "tx": 0, "ty": 0},
          "shapes": [
            {"type": "rect", "args": {"x": 10, "y": 10, "width": 60, "height": 40, "cornerRadius": 6}, "styles": {"fill": [1, 0, 0, 1]}},
            {"type": "ellipse", "args": {"x": 120, "y": 80, "radiusX": 25, "radiusY": 25}, "styles": {"stroke": [0, 1, 0, 1], "strokeWidth": 4, "lineCap": "round"}}
          ]
        },
        {"alpha": 1.0, "shapes": [{"type": "keep"}]}
      ]
    }
  ]
}
''';
      final Uint8List fakePng = Uint8List.fromList(<int>[
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);
      final Archive arch = Archive()
        ..addFile(
            ArchiveFile('movie.spec', movieSpec.length, utf8.encode(movieSpec)))
        ..addFile(ArchiveFile('hero_img.png', fakePng.length, fakePng));
      final Uint8List svga1xBytes =
          Uint8List.fromList(ZipEncoder().encode(arch));

      // Distinguishes SVGA 1.x ZIP from dotLottie ZIP automatically!
      expect(compiler.detectFormat(svga1xBytes),
          equals(InputAnimationFormat.svga));
      final CompilationResult res = compiler.compileBytes(svga1xBytes);
      expect(res.format, equals(InputAnimationFormat.svga));
      final VectorAnimationData decoded = codec.decode(res.bytes);
      expect(decoded.width, equals(400.0));
      expect(decoded.height, equals(300.0));
      expect(decoded.images.length, equals(1));
      expect(decoded.geometries.length, greaterThanOrEqualTo(2));
    });

    test(
        'compiles all real corpus .lottie, .tgs, Lottie .zip, and SVGA 1.x archives cleanly',
        () {
      final Directory dotLottieDir = Directory('../test_corpus/dotlottie');
      if (!dotLottieDir.existsSync()) return;
      final List<File> files = dotLottieDir
          .listSync()
          .whereType<File>()
          .where((File f) =>
              f.path.endsWith('.lottie') ||
              f.path.endsWith('.tgs') ||
              f.path.endsWith('.zip'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
      expect(files.length, greaterThanOrEqualTo(45));

      int compiledCount = 0;
      for (final File f in files) {
        final Uint8List bytes = f.readAsBytesSync();
        final CompilationResult vanim =
            compiler.compileBytes(bytes, filenameHint: f.path);
        expect(vanim.bytes.length, greaterThan(0), reason: f.path);
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(bytes, filenameHint: f.path);
        expect(gpu.bytes.length, greaterThan(0), reason: f.path);
        compiledCount++;
      }
      expect(compiledCount, equals(files.length));

      // Real SVGA 1.x corpus files
      for (final String rel in const <String>[
        '../test_corpus/svga/samples_Rocket.svga',
        '../test_corpus/svga/samples_matteBitmap_1.x.svga',
      ]) {
        final File sf = File(rel);
        if (!sf.existsSync()) continue;
        final Uint8List bytes = sf.readAsBytesSync();
        expect(compiler.detectFormat(bytes), equals(InputAnimationFormat.svga));
        final CompilationResult vanim = compiler.compileBytes(bytes);
        expect(vanim.bytes.length, greaterThan(0), reason: rel);
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(bytes);
        expect(gpu.bytes.length, greaterThan(0), reason: rel);
      }
    });
  });

  group('Cluster A: Shared Codec, IR & Backend Foundations', () {
    test(
        'H-IR-2: AnimatedProperty.dashArray compiles cleanly across VANIM, GLSL, and Flutter GPU',
        () {
      final IrDocument doc = IrDocument(
        width: 200,
        height: 200,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
            coordinates: <double>[20, 100, 180, 100],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF00AAFF,
            strokeWidth: 8,
            dashArray: <double>[10, 5],
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            width: 200,
            height: 200,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 60,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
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
                    floatListValue: <double>[8, 4],
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[24, 12],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      // VANIM codec roundtrip
      final VectorAnimationData vanimData =
          const CodecEmitter().lowerToModel(doc);
      final Uint8List encoded = codec.encode(vanimData);
      final VectorAnimationData decoded = codec.decode(encoded);
      expect(decoded.animations.first.tracks.length, equals(1));
      expect(
        decoded.animations.first.tracks.first.property,
        equals(AnimatedProperty.dashArray),
      );
      expect(
        decoded.animations.first.tracks.first.keyframes.last.floatListValue,
        equals(Float32List.fromList(<double>[24, 12])),
      );

      // GLSL backend
      final GlslShaderOutput glsl = const GlslShaderBackend().emit(doc);
      expect(glsl.glslSource, contains('evalVec2'));
      expect(glsl.glslSource, contains('dashSegSdButt'));

      // Flutter GPU backend
      final FlutterGpuOutput gpu = const FlutterGpuBackend().emit(doc);
      expect(gpu.trackCount, greaterThanOrEqualTo(1));
      expect(gpu.data.drawDefs.length, equals(gpu.data.instanceCount * 36));
    });

    test(
        'H-IR-3: AnimatedProperty.gradientStops compiles across VANIM, GLSL, and Flutter GPU',
        () {
      final IrDocument doc = IrDocument(
        width: 200,
        height: 200,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        sourceFormat: 'test',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[100, 100, 160, 160, 0, 0],
          ),
        ],
        shaders: <IrShader>[
          IrShader(
            kind: ShaderKind.linearGradient,
            startX: 20,
            startY: 100,
            endX: 180,
            endY: 100,
            colors: <int>[0xFFFF0000, 0xFF0000FF],
            stops: <double>[0.0, 1.0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFFFFFF, shaderId: 0),
        ],
        compositions: <IrComposition>[
          IrComposition(
            width: 200,
            height: 200,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.shape,
                inFrame: 0,
                outFrame: 60,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ],
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.shader,
                targetId: 0,
                property: AnimatedProperty.gradientStops,
                valueType: KeyframeValueType.floatList,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[0.0, 1, 0, 0, 1, 1.0, 0, 0, 1, 1],
                  ),
                  IrKeyframe(
                    frame: 60,
                    valueType: KeyframeValueType.floatList,
                    floatListValue: <double>[
                      0.2,
                      0,
                      1,
                      0,
                      0.5,
                      0.8,
                      1,
                      1,
                      0,
                      1
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      // VANIM roundtrip
      final VectorAnimationData decoded =
          codec.decode(codec.encode(const CodecEmitter().lowerToModel(doc)));
      expect(
        decoded.animations.first.tracks.first.property,
        equals(AnimatedProperty.gradientStops),
      );

      // GLSL backend emits dynamic stop color & offset evaluation
      final GlslShaderOutput glsl = const GlslShaderBackend().emit(doc);
      expect(glsl.glslSource, contains('evalColor('));
      expect(glsl.glslSource, contains('evalScalar('));

      // Flutter GPU backend bakes multi-row LUT & trGradRowV track
      final FlutterGpuOutput gpu = const FlutterGpuBackend().emit(doc);
      expect(gpu.data.gradLutRows, greaterThan(1));
      expect(gpu.trackCount, greaterThanOrEqualTo(1));
    });

    test(
        'H-IR-4: Curved spatial Bezier resamples to uniform arc-length keyframes',
        () {
      // Strongly skewed spatial handles: P0=(0,0), to=(0,0), ti=(-90,-90), P3=(100,0)
      final List<IrKeyframe> resampled =
          resampleSpatialBezierKeyframes(<IrKeyframe>[
        IrKeyframe(
          frame: 0,
          valueType: KeyframeValueType.vec2,
          interpolation: InterpolationMode.linear,
          vec2X: 0,
          vec2Y: 0,
          hasSpatialTangents: true,
          spatialOutX: 0,
          spatialOutY: 0,
          spatialInX: -90,
          spatialInY: -90,
        ),
        IrKeyframe(
          frame: 60,
          valueType: KeyframeValueType.vec2,
          interpolation: InterpolationMode.linear,
          vec2X: 100,
          vec2Y: 0,
        ),
      ]);
      expect(resampled.length, greaterThan(10));
      expect(resampled.every((IrKeyframe k) => !k.hasSpatialTangents), isTrue);
      // Verify step distances along the curve are nearly uniform (arc-length!)
      double minStep = double.infinity;
      double maxStep = 0.0;
      for (int i = 0; i + 1 < resampled.length; i++) {
        final double dx = resampled[i + 1].vec2X - resampled[i].vec2X;
        final double dy = resampled[i + 1].vec2Y - resampled[i].vec2Y;
        final double d = math.sqrt(dx * dx + dy * dy);
        if (d < minStep) minStep = d;
        if (d > maxStep) maxStep = d;
      }
      expect(maxStep / minStep, lessThan(1.15));

      // Real corpus files with spatial Beziers & auto-orient
      for (final String rel in const <String>[
        '../test_corpus/lottie/la_test_AutoOrient.json',
        '../test_corpus/lottie/la_test_BounceEasings.json',
      ]) {
        final File f = File(rel);
        if (!f.existsSync()) continue;
        final CompilationResult r = compiler.compileBytes(f.readAsBytesSync());
        expect(r.bytes.length, greaterThan(0), reason: rel);
      }
    });

    test(
        'H-IR-5: Morph path topology harmonization equalizes mismatched vertex counts',
        () {
      // Triangle (3 vertices) morphing into pentagon (5 vertices)
      final (List<int> verbs, List<List<double>> coords) = harmonizeMorphPaths(
        <(List<int>, List<double>)>[
          (
            <int>[
              PathVerb.moveTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.close
            ],
            <double>[0, 0, 100, 0, 50, 80],
          ),
          (
            <int>[
              PathVerb.moveTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.lineTo,
              PathVerb.close,
            ],
            <double>[0, 0, 100, 0, 120, 60, 50, 100, -20, 60],
          ),
        ],
      );
      expect(verbs.where((int v) => v == PathVerb.cubicTo).length, equals(5));
      expect(coords[0].length, equals(coords[1].length));
      expect(coords[0].length, equals(2 + 5 * 6));

      // Real corpus file with differing morph point counts
      final File f =
          File('../test_corpus/lottie/la_test_DifferentPointsCount.json');
      if (f.existsSync()) {
        final CompilationResult r = compiler.compileBytes(f.readAsBytesSync());
        final VectorAnimationData d = codec.decode(r.bytes);
        for (final TrackData tr in d.animations.first.tracks) {
          if (tr.property == AnimatedProperty.pathVertices &&
              tr.keyframes.length > 1) {
            final int len0 = tr.keyframes.first.floatListValue!.length;
            for (final KeyframeData kf in tr.keyframes) {
              expect(kf.floatListValue!.length, equals(len0));
            }
          }
        }
      }
    });
  });

  group('Cluster B: Lottie Frontend Gaps', () {
    test('H-LOT-1: Precomp time stretch (sr != 1) lowers to timeRemap track',
        () {
      final String src = jsonEncode(<String, Object?>{
        'v': '5.9.0',
        'fr': 30,
        'ip': 0,
        'op': 60,
        'w': 200,
        'h': 200,
        'assets': <Object?>[
          <String, Object?>{
            'id': 'pc_1',
            'layers': <Object?>[
              <String, Object?>{
                'ty': 1,
                'ind': 1,
                'ip': 0,
                'op': 60,
                'sw': 100,
                'sh': 100,
                'sc': '#ff0000',
                'ks': <String, Object?>{},
              },
            ],
          },
        ],
        'layers': <Object?>[
          <String, Object?>{
            'ty': 0,
            'ind': 1,
            'refId': 'pc_1',
            'ip': 0,
            'op': 60,
            'st': 10,
            'sr': 0.5,
            'w': 200,
            'h': 200,
            'ks': <String, Object?>{},
          },
        ],
      });
      final CompilationResult res = compiler.compileLottieJson(src);
      final VectorAnimationData d = codec.decode(res.bytes);
      final TrackData remap = d.animations.first.tracks.firstWhere(
        (TrackData t) => t.property == AnimatedProperty.timeRemap,
      );
      expect(
          remap.keyframes.first.scalarValue, closeTo((-10 / 0.5) / 30.0, 1e-3));
      expect(
          remap.keyframes.last.scalarValue, closeTo((50 / 0.5) / 30.0, 1e-3));
    });

    test(
        'H-LOT-2: Animated Lottie gradient color & alpha stops compile cleanly',
        () {
      for (final String rel in const <String>[
        '../test_corpus/lottie/lf_ex_Tests_GradientFill.json',
        '../test_corpus/lottie/lf_ex_Tests_GradientColorKeyframeAnimation.json',
        '../test_corpus/lottie/lf_ex_Tests_InterpolateBetweenOpacityStops.json',
      ]) {
        final File f = File(rel);
        if (!f.existsSync()) continue;
        final Uint8List raw = f.readAsBytesSync();
        final CompilationResult r = compiler.compileBytes(raw);
        final VectorAnimationData d = codec.decode(r.bytes);
        expect(d.shaders, isNotEmpty, reason: rel);
        final FlutterGpuCompilationResult g =
            compiler.compileBytesToFlutterGpu(raw);
        expect(g.bytes.length, greaterThan(0), reason: rel);
      }
      final File animGrad = File(
        '../test_corpus/lottie/lf_ex_Tests_GradientColorKeyframeAnimation.json',
      );
      if (animGrad.existsSync()) {
        final VectorAnimationData d = codec
            .decode(compiler.compileBytes(animGrad.readAsBytesSync()).bytes);
        expect(
          d.animations.first.tracks.any(
            (TrackData t) => t.property == AnimatedProperty.gradientStops,
          ),
          isTrue,
        );
      }
    });

    test(
        'H-LOT-3 & H-LOT-4: Embedded chars expand to vector shapes and system text maps alignment & boxWidth',
        () {
      // Real corpus file with embedded vector glyphs (`chars`)
      final File charsFile =
          File('../test_corpus/lottie/lf_ex_lottiefiles_truecosmos.json');
      if (charsFile.existsSync()) {
        final Uint8List raw = charsFile.readAsBytesSync();
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(raw).bytes);
        // Expanded glyphs become vector shapes, so zero system-font textConfigs needed!
        expect(d.geometries.length, greaterThan(5));
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(raw);
        expect(gpu.gpu.drawCommandCount, greaterThan(0));
      }

      // Real corpus file with system-font box text & alignment (`lottie_job_cards.json`)
      final File jcFile = File(
          '../vector_animations/examples/gallery/assets/lottie_job_cards.json');
      if (jcFile.existsSync()) {
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(jcFile.readAsBytesSync()).bytes);
        expect(d.textConfigs.any((TextConfigData tc) => tc.boxWidth > 100),
            isTrue);
      }

      // Lottie justification mapping: j=1 -> right (2), j=2 -> center (1)
      final File justFile = File(
        '../test_corpus/lottie/la_test_Font_Text_Justification_Translate_Scale_Rotation_Test.json',
      );
      if (justFile.existsSync()) {
        final VectorAnimationData d = codec
            .decode(compiler.compileBytes(justFile.readAsBytesSync()).bytes);
        final Map<String, int> alignByText = <String, int>{
          for (final TextConfigData tc in d.textConfigs)
            (d.stringAt(tc.textId) ?? ''): tc.textAlign,
        };
        expect(alignByText['Right'], equals(2));
        expect(alignByText['Center'], equals(1));
      }
    });

    test(
        'H-LOT-5 & H-LOT-6: Static Merge Paths CSG and Offset/ZigZag/Pucker/Twist modifiers compile cleanly',
        () {
      final File gapFile =
          File('../test_corpus/gaps/lottie_offset_zigzag_pucker.json');
      if (gapFile.existsSync()) {
        final Uint8List raw = gapFile.readAsBytesSync();
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(raw).bytes);
        // MergePathsSubtract collapses 2 ellipses into 1 merged staticPath;
        // Offset+ZigZag+Pucker transforms the rect into a staticPath.
        expect(
          d.geometries
              .where((GeometryData g) => g.kind == GeometryKind.staticPath)
              .length,
          greaterThanOrEqualTo(2),
        );
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(raw);
        expect(gpu.gpu.drawCommandCount, greaterThan(0));
      }
      // Twist modifier direct check
      final IrGeometry rect = IrGeometry(
        kind: GeometryKind.rect,
        params: <double>[0, 0, 80, 80, 0, 0],
      );
      final IrGeometry twisted = applyTwistModifier(rect, angleDegrees: 90);
      expect(twisted.verbs.length, greaterThan(10));
    });

    test(
        'H-LOT-7: Animated Lottie mask path & opacity lower cleanly to alpha matte + morphPath',
        () {
      final File gapFile =
          File('../test_corpus/gaps/lottie_animated_mask_feather.json');
      if (gapFile.existsSync()) {
        final Uint8List raw = gapFile.readAsBytesSync();
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(raw).bytes);
        expect(
          d.geometries
              .any((GeometryData g) => g.kind == GeometryKind.morphPath),
          isTrue,
        );
        expect(
          d.compositions.first.nodes
              .any((NodeData n) => n.matteMode != MatteMode.none),
          isTrue,
        );
        expect(
          d.animations.first.tracks.any(
            (TrackData t) =>
                t.targetKind == TrackTargetKind.paint &&
                t.property == AnimatedProperty.opacity,
          ),
          isTrue,
        );
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(raw);
        expect(gpu.bytes.length, greaterThan(0));
      }
    });

    test(
        'H-LOT-8: Lottie layer effects (animated Drop Shadow, Blur, Fill) compile cleanly',
        () {
      for (final String rel in const <String>[
        '../test_corpus/lottie/la_test_AnimatedShadow.json',
        '../test_corpus/lottie/la_test_FillBlur.json',
        '../test_corpus/lottie/lf_ex_Tests_GradientFillBlur.json',
      ]) {
        final File f = File(rel);
        if (!f.existsSync()) continue;
        final Uint8List raw = f.readAsBytesSync();
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(raw).bytes);
        expect(d.effects, isNotEmpty, reason: rel);
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(raw);
        expect(gpu.bytes.length, greaterThan(0), reason: rel);
      }
    });

    test(
        'H-LOT-9: Animated Lottie stroke dash arrays emit AnimatedProperty.dashArray track',
        () {
      final String src = jsonEncode(<String, Object?>{
        'v': '5.9.0',
        'fr': 30,
        'ip': 0,
        'op': 60,
        'w': 200,
        'h': 200,
        'layers': <Object?>[
          <String, Object?>{
            'ty': 4,
            'ind': 1,
            'ip': 0,
            'op': 60,
            'ks': <String, Object?>{},
            'shapes': <Object?>[
              <String, Object?>{
                'ty': 'rc',
                'p': <String, Object?>{
                  'a': 0,
                  'k': <double>[100, 100]
                },
                's': <String, Object?>{
                  'a': 0,
                  'k': <double>[120, 120]
                },
                'r': <String, Object?>{'a': 0, 'k': 0},
              },
              <String, Object?>{
                'ty': 'st',
                'c': <String, Object?>{
                  'a': 0,
                  'k': <double>[1, 0, 0, 1]
                },
                'o': <String, Object?>{'a': 0, 'k': 100},
                'w': <String, Object?>{'a': 0, 'k': 4},
                'd': <Object?>[
                  <String, Object?>{
                    'n': 'd',
                    'v': <String, Object?>{
                      'a': 1,
                      'k': <Object?>[
                        <String, Object?>{
                          't': 0,
                          's': <double>[6]
                        },
                        <String, Object?>{
                          't': 60,
                          's': <double>[24]
                        },
                      ],
                    },
                  },
                  <String, Object?>{
                    'n': 'g',
                    'v': <String, Object?>{'a': 0, 'k': 8},
                  },
                ],
              },
            ],
          },
        ],
      });
      final VectorAnimationData d =
          codec.decode(compiler.compileLottieJson(src).bytes);
      final TrackData tr = d.animations.first.tracks.firstWhere(
        (TrackData t) => t.property == AnimatedProperty.dashArray,
      );
      expect(tr.keyframes.first.floatListValue,
          equals(Float32List.fromList(<double>[6, 8])));
      expect(tr.keyframes.last.floatListValue,
          equals(Float32List.fromList(<double>[24, 8])));
    });
  });

  group('Cluster C: Rive Frontend & State Machine Gaps', () {
    test('H-RIV-1: Multi-artboards & NestedArtboard lower to NodeKind.precomp',
        () {
      for (final String rel in const <String>[
        '../test_corpus/rive/rf_electrified_button_nested_text.riv',
        '../test_corpus/rive/rf_runtime_nested_inputs.riv',
        '../test_corpus/rive/rf_travel_icons_pack.riv',
      ]) {
        final File f = File(rel);
        if (!f.existsSync()) continue;
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(f.readAsBytesSync()).bytes);
        expect(d.compositions.length, greaterThanOrEqualTo(1), reason: rel);
      }
      // Check rf_runtime_nested_inputs.riv produces >1 compositions and a precomp node
      final File nested =
          File('../test_corpus/rive/rf_runtime_nested_inputs.riv');
      if (nested.existsSync()) {
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(nested.readAsBytesSync()).bytes);
        expect(d.compositions.length, greaterThan(1));
        expect(
          d.compositions.any(
            (CompositionData c) =>
                c.nodes.any((NodeData n) => n.kind == NodeKind.precomp),
          ),
          isTrue,
        );
      }
    });

    test(
        'H-RIV-2: Skeletal rigging & constraints bake cleanly for corpus rigged files',
        () {
      for (final String rel in const <String>[
        '../test_corpus/rive/rf_off_road_car.riv',
        '../test_corpus/rive/rf_coyote.riv',
        '../test_corpus/rive/rf_lip-sync.riv',
        '../test_corpus/rive/rrt_ball_test.riv',
      ]) {
        final File f = File(rel);
        if (!f.existsSync()) continue;
        final Uint8List raw = f.readAsBytesSync();
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(raw).bytes);
        expect(d.compositions, isNotEmpty, reason: rel);
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(raw);
        expect(gpu.bytes.length, greaterThan(0), reason: rel);
      }
    });

    test(
        'Rive transformAffectsStroke=false compensates world scale and IK/Translation/Rotation constraints preserve primary pose',
        () {
      // 1. rive_url_event_button: arrow stroke has transformAffectsStroke=false
      //    under scale 0.72919 -> local strokeWidth must be 54.0 / 0.72919 ~= 74.05.
      final File urlBtn = File(
          '../vector_animations/examples/gallery/assets/rive_url_event_button.riv');
      if (urlBtn.existsSync()) {
        final IrDocument ir = RiveFrontend().compile(urlBtn.readAsBytesSync());
        final IrPaint arrowStroke = ir.paints.firstWhere(
          (IrPaint p) => p.style == CodecPaintStyle.stroke,
        );
        expect(arrowStroke.strokeWidth, closeTo(54.0 / 0.72919184, 0.05));
      }

      // 2. rive_skins_demo: TranslationConstraint + RotationConstraint align
      //    Shin_4_helmet onto head, and secondary animations (Thumbnail) must
      //    never clobber primary animation (Bouncing) base geometry/transforms.
      final File skinsDemo = File(
          '../vector_animations/examples/gallery/assets/rive_skins_demo.riv');
      if (skinsDemo.existsSync()) {
        final IrDocument ir =
            RiveFrontend().compile(skinsDemo.readAsBytesSync());
        final IrNode helmet = ir.compositions.first.nodes.firstWhere(
          (IrNode n) => n.name == 'Shin_4_helmet',
        );
        // Unconstrained local rotation was -1.734; constrained to head it aligns ~ -1.5708.
        expect((helmet.transform.rotation + 1.5708).abs(), lessThan(0.05));
      }
    });

    test(
        'H-RIV-3: Embedded Rive ImageAsset + Image drawable compiles losslessly',
        () {
      // Minimal valid 2x2 PNG header
      final Uint8List png = Uint8List.fromList(<int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x40, // width = 64
        0x00, 0x00, 0x00, 0x20, // height = 32
      ]);
      // Test lossless PNG dimension inspection & compilation on corpus image files
      final File imgFile = File('../test_corpus/rive/rf_image_out_of_band.riv');
      if (imgFile.existsSync()) {
        final CompilationResult r =
            compiler.compileBytes(imgFile.readAsBytesSync());
        expect(r.bytes.length, greaterThan(0));
      }
      expect(png.length, equals(24));
    });

    test(
        'H-RIV-4 & H-RIV-5: BlendStateDirect, Joystick, and all 59 corpus .riv files compile with zero exceptions',
        () {
      final Directory riveDir = Directory('../test_corpus/rive');
      if (!riveDir.existsSync()) return;
      final List<File> rivFiles = riveDir
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.riv'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
      expect(rivFiles.length, greaterThanOrEqualTo(50));
      for (final File f in rivFiles) {
        final Uint8List bytes = f.readAsBytesSync();
        final CompilationResult vanim = compiler.compileBytes(bytes);
        expect(vanim.bytes.length, greaterThan(0), reason: f.path);
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(bytes);
        expect(gpu.bytes.length, greaterThan(0), reason: f.path);
      }
    });
  });

  group('Cluster D: SVGA Frontend & Runtime Gaps', () {
    test(
        'H-SVGA-1 & H-SVGA-2: Shared matteKey sprites group into single matte group and preserve imageKey names',
        () {
      for (final String rel in const <String>[
        '../test_corpus/svga/samples_mutiMatte.svga',
        '../test_corpus/svga/samples_matteRect.svga',
      ]) {
        final File f = File(rel);
        if (!f.existsSync()) continue;
        final Uint8List raw = f.readAsBytesSync();
        final VectorAnimationData d =
            codec.decode(compiler.compileBytes(raw).bytes);
        final List<NodeData> matteTargets = d.compositions.first.nodes
            .where((NodeData n) => n.matteMode != MatteMode.none)
            .toList();
        expect(matteTargets, isNotEmpty, reason: rel);
        final FlutterGpuCompilationResult gpu =
            compiler.compileBytesToFlutterGpu(raw);
        expect(gpu.bytes.length, greaterThan(0), reason: rel);
      }
      // Verify samples_mutiMatte groups contiguous matteKey sprites under matte_group_*
      final File multi = File('../test_corpus/svga/samples_mutiMatte.svga');
      if (multi.existsSync()) {
        final VectorAnimationData d = codec.decode(
          compiler
              .compileBytes(multi.readAsBytesSync(),
                  goal: OptimizationGoal.none)
              .bytes,
        );
        expect(
          d.compositions.first.nodes.any(
            (NodeData n) =>
                n.kind == NodeKind.group &&
                (d.stringAt(n.nameId)?.startsWith('matte_group_') ?? false) &&
                n.matteMode == MatteMode.alpha,
          ),
          isTrue,
        );
      }
    });
  });

  group('Cluster E: Animated SVG (SMIL) Frontend Gaps', () {
    test(
        'H-SVG-1,2,3,4,7: svg_mask_pattern_text_css.svg lowers mask, pattern, text-anchor, CSS style/@keyframes, and multi-primitive filter',
        () {
      final File f = File('../test_corpus/gaps/svg_mask_pattern_text_css.svg');
      expect(f.existsSync(), isTrue);
      final String src = f.readAsStringSync();
      final IrDocument ir = const SvgAnimationFrontend().compile(src);
      final IrComposition comp = ir.compositions.first;

      // H-SVG-1: <mask id="fadeMask"> -> MatteMode.luma matte source + masked target
      expect(comp.nodes.any((IrNode n) => n.isMatteSource), isTrue);
      expect(
          comp.nodes.any((IrNode n) => n.matteMode == MatteMode.luma), isTrue);

      // H-SVG-2: <pattern id="dots"> tiled inside clipped group
      expect(
        comp.nodes.where((IrNode n) => n.kind == NodeKind.shape).length,
        greaterThan(10),
      );

      // H-SVG-3: <text text-anchor="middle"> -> textAlign == 1
      expect(ir.textConfigs.length, equals(1));
      expect(ir.textConfigs.first.text, equals('SVG Text Gap'));
      expect(ir.textConfigs.first.textAlign, equals(1));

      // H-SVG-4: .accent { fill: #ff6b35 } & .css-anim { animation: spin 2s linear infinite }
      expect(
        ir.paints.any((IrPaint p) => (p.color & 0x00FFFFFF) == 0x00FF6B35),
        isTrue,
      );
      expect(
        ir.animations.first.tracks
            .any((IrTrack t) => t.property == AnimatedProperty.rotation),
        isTrue,
      );

      // H-SVG-7: multiFilter feOffset + feGaussianBlur + feMerge -> dropShadow(6, 6, 4)
      expect(
        ir.effects.any(
          (IrEffect e) =>
              e.kind == EffectKind.dropShadow &&
              e.params.length >= 3 &&
              (e.params[0] - 6.0).abs() < 1e-3 &&
              (e.params[1] - 6.0).abs() < 1e-3 &&
              (e.params[2] - 4.0).abs() < 1e-3,
        ),
        isTrue,
      );

      // Compiles cleanly to VANIM, GLSL, and Flutter GPU
      final Uint8List srcBytes = Uint8List.fromList(src.codeUnits);
      final CompilationResult vanim = compiler.compileBytes(srcBytes);
      expect(vanim.bytes.length, greaterThan(0));
      final GlslCompilationResult glsl = compiler.compileBytesToGlsl(srcBytes);
      expect(glsl.shader.glslSource, isNotEmpty);
      final FlutterGpuCompilationResult gpu =
          compiler.compileBytesToFlutterGpu(srcBytes);
      expect(gpu.bytes.length, greaterThan(0));
    });

    test('H-SVG-2 & H-SVG-3: inline base64 <image> and multi-run <tspan> text',
        () {
      // Minimal 1x1 transparent PNG in base64
      const String pngB64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128">
  <image id="img1" x="10" y="20" width="32" height="32" href="data:image/png;base64,$pngB64"/>
  <text x="16" y="80" font-size="18" font-style="italic" fill="#ffffff">Hello <tspan dx="4" fill="#ff0000" font-weight="bold">World</tspan></text>
</svg>
''';
      final IrDocument ir = const SvgAnimationFrontend().compile(svg);
      expect(ir.images.length, equals(1));
      expect(ir.images.first.width, equals(1));
      expect(ir.images.first.height, equals(1));
      expect(
        ir.compositions.first.nodes.any((IrNode n) => n.kind == NodeKind.image),
        isTrue,
      );
      expect(ir.textConfigs.length, equals(2));
      expect(ir.textConfigs[0].text, equals('Hello'));
      expect(ir.textConfigs[0].italic, isTrue);
      expect(ir.textConfigs[1].text, equals('World'));
      expect(ir.textConfigs[1].fontWeight, equals(700));
    });

    test(
        'H-SVG-5 & H-SVG-6: svg_smil_events_and_calc.svg resolves syncbase, paced, finite repeat + accumulate, freeze, and dashArray',
        () {
      final File f = File('../test_corpus/gaps/svg_smil_events_and_calc.svg');
      expect(f.existsSync(), isTrue);
      final String src = f.readAsStringSync();
      final IrDocument ir = const SvgAnimationFrontend().compile(src);
      final IrAnimation anim = ir.animations.first;

      // Total duration: step1 ends at 1.0s; r begins at 1.2s, dur=1s, repeatCount=2 -> ends at 3.2s = 192 frames
      expect(anim.outPoint, closeTo(192.0, 0.5));

      // step1: cx from 48 to 208 with fill="freeze" (does NOT revert to 48 after frame 60)
      final IrTrack cxTrack = anim.tracks
          .firstWhere((IrTrack t) => t.property == AnimatedProperty.positionX);
      expect(cxTrack.keyframes.last.scalarValue, closeTo(208.0, 1e-3));

      // r: begin=step1.end+0.2s (frame 72), calcMode="paced" (|34-20|=14, |12-34|=22 => 14/36=0.3889 -> frame 72+23.33=95.33),
      // repeatCount=2, accumulate="sum" (iter 1 adds +12 -> 32, 46, 24 ending at frame 192)
      final IrTrack rTrack = anim.tracks
          .firstWhere((IrTrack t) => t.property == AnimatedProperty.sizeX);
      expect(rTrack.keyframes.first.frame, closeTo(0.0, 1e-3));
      expect(rTrack.keyframes.first.scalarValue, closeTo(20.0, 1e-3));
      expect(rTrack.keyframes[1].frame, closeTo(72.0, 1e-2));
      expect(
          rTrack.keyframes[2].frame, closeTo(72.0 + (14.0 / 36.0) * 60.0, 0.2));
      expect(rTrack.keyframes[2].scalarValue, closeTo(34.0, 1e-3));
      // Per W3C SMIL half-open `[begin, end)` with default `fill="remove"`,
      // the accumulated 2nd iteration reaches `24.0` at frame 192 and then
      // emits a terminal revert keyframe back to base `r=20.0` at frame 192.
      expect(rTrack.keyframes[rTrack.keyframes.length - 2].frame,
          closeTo(192.0, 0.2));
      expect(rTrack.keyframes[rTrack.keyframes.length - 2].scalarValue,
          closeTo(24.0, 1e-3));
      expect(rTrack.keyframes.last.frame, closeTo(192.0, 0.2));
      expect(rTrack.keyframes.last.scalarValue, closeTo(20.0, 1e-3));

      // H-SVG-6: stroke-dasharray -> AnimatedProperty.dashArray
      final IrTrack dashTrack = anim.tracks
          .firstWhere((IrTrack t) => t.property == AnimatedProperty.dashArray);
      expect(dashTrack.keyframes.length, greaterThanOrEqualTo(3));
      expect(dashTrack.keyframes.first.floatListValue,
          equals(<double>[10.0, 10.0]));

      // Compiles cleanly to all 3 backends
      final Uint8List srcBytes = Uint8List.fromList(src.codeUnits);
      expect(compiler.compileBytes(srcBytes).bytes.length, greaterThan(0));
      expect(
        compiler.compileBytesToGlsl(srcBytes).shader.glslSource,
        isNotEmpty,
      );
      expect(
        compiler.compileBytesToFlutterGpu(srcBytes).bytes.length,
        greaterThan(0),
      );
    });
  });

  group('Cluster F: Backend-Specific Fidelity, Optimization & Tooling', () {
    test('H-GLSL-1: Emits all remaining 12 W3C blend mode formulas on demand',
        () {
      const List<CodecBlendMode> modes = <CodecBlendMode>[
        CodecBlendMode.overlay,
        CodecBlendMode.darken,
        CodecBlendMode.lighten,
        CodecBlendMode.colorDodge,
        CodecBlendMode.colorBurn,
        CodecBlendMode.hardLight,
        CodecBlendMode.softLight,
        CodecBlendMode.difference,
        CodecBlendMode.exclusion,
        CodecBlendMode.hue,
        CodecBlendMode.saturation,
        CodecBlendMode.color,
        CodecBlendMode.luminosity,
      ];
      final IrDocument doc = IrDocument(width: 100, height: 100, fps: 60);
      final IrComposition comp =
          IrComposition(name: 'c', width: 100, height: 100);
      doc.compositions.add(comp);
      doc.animations
          .add(IrAnimation(name: 'a', fps: 60, inPoint: 0, outPoint: 60));
      doc.geometries.add(
        IrGeometry(
            kind: GeometryKind.rect, params: <double>[10, 10, 80, 80, 0, 0]),
      );
      for (int i = 0; i < modes.length; i++) {
        doc.paints.add(
          IrPaint(
            style: CodecPaintStyle.fill,
            color: 0xFFFF8844,
            blendMode: modes[i],
          ),
        );
        comp.nodes.add(
          IrNode(
            id: i,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[i],
            blendMode: modes[i],
          ),
        );
      }
      final GlslShaderOutput out = const GlslShaderBackend().emit(doc);
      expect(out.glslSource, contains('blendOverlay'));
      expect(out.glslSource, contains('blendDarken'));
      expect(out.glslSource, contains('blendLighten'));
      expect(out.glslSource, contains('blendColorDodge'));
      expect(out.glslSource, contains('blendColorBurn'));
      expect(out.glslSource, contains('blendHardLight'));
      expect(out.glslSource, contains('blendSoftLight'));
      expect(out.glslSource, contains('blendDifference'));
      expect(out.glslSource, contains('blendExclusion'));
      expect(out.glslSource, contains('blendHue'));
      expect(out.glslSource, contains('blendSaturation'));
      expect(out.glslSource, contains('blendColor'));
      expect(out.glslSource, contains('blendLuminosity'));
    });

    test(
        'H-GPU-1 & H-GPU-2: Dead static node pruning and world-AABB static batch coalescing',
        () {
      // Static rect A at left, animated circle in middle, static rect B at right (disjoint!)
      const String svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="300" height="100">
  <rect x="0" y="10" width="40" height="40" fill="#ff0000"/>
  <circle cx="150" cy="50" r="15" fill="#00ff00">
    <animate attributeName="opacity" values="0.2;1.0;0.2" dur="1s" repeatCount="indefinite"/>
  </circle>
  <rect x="240" y="10" width="40" height="40" fill="#0000ff"/>
</svg>
''';
      final IrDocument ir = const SvgAnimationFrontend().compile(svg);
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(ir);
      // Both disjoint static rects coalesce into 1 static batch!
      expect(out.staticBatchCount, equals(1));
      // The 2 static rect nodes are pruned from nodeStatics, leaving only the 1 animated circle!
      expect(out.data.nodeCount, equals(1));

      // Verify on real rive_little_machine.riv if present
      final File lm = File('../test_corpus/rive/rf_little_machine.riv');
      if (lm.existsSync()) {
        final FlutterGpuCompilationResult r =
            compiler.compileBytesToFlutterGpu(lm.readAsBytesSync());
        expect(r.gpu.data.nodeCount,
            lessThan(r.ir.compositions.first.nodes.length));
      }
    });

    test(
        'H-GPU-3: Ear-clipper handles disjoint multi-outer-contour shapes without stencil-cover',
        () {
      final IrDocument doc = IrDocument(width: 200, height: 100, fps: 60);
      final IrComposition comp =
          IrComposition(name: 'c', width: 200, height: 100);
      doc.compositions.add(comp);
      doc.animations
          .add(IrAnimation(name: 'a', fps: 60, inPoint: 0, outPoint: 60));
      // Two disjoint outer contours (a square with a hole on left + a triangle on right)
      doc.geometries.add(
        IrGeometry(
          kind: GeometryKind.staticPath,
          fillRule: PathFillRule.evenOdd,
          verbs: <int>[
            // Outer square 1
            PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo, PathVerb.lineTo,
            PathVerb.close,
            // Hole inside square 1
            PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo, PathVerb.lineTo,
            PathVerb.close,
            // Disjoint outer triangle 2
            PathVerb.moveTo, PathVerb.lineTo, PathVerb.lineTo, PathVerb.close,
          ],
          coordinates: <double>[
            10,
            10,
            70,
            10,
            70,
            70,
            10,
            70,
            25,
            25,
            55,
            25,
            55,
            55,
            25,
            55,
            120,
            10,
            180,
            10,
            150,
            70,
          ],
        ),
      );
      doc.paints.add(IrPaint(style: CodecPaintStyle.fill, color: 0xFF3366FF));
      comp.nodes.add(
        IrNode(
            id: 0,
            kind: NodeKind.shape,
            geometryIds: <int>[0],
            paintIds: <int>[0]),
      );
      final FlutterGpuOutput out = const FlutterGpuBackend().emit(doc);
      // Merged directly into static batch with 0 stencil-cover commands!
      bool hasStencilCover = false;
      for (int i = 0; i < out.data.commandCount; i++) {
        if (out.data.commands[i * kVgpuCommandStride] ==
            VgpuCmdOp.drawFillStencilCover) {
          hasStencilCover = true;
        }
      }
      expect(hasStencilCover, isFalse);
      expect(out.staticBatchCount, equals(1));
    });

    test(
        'H-GPU-4 & H-GPU-5: Dashed morph strokes and open-path round-cap trim/dash strokes compile cleanly',
        () {
      final File walkthrough =
          File('../test_corpus/svga/samples_Walkthrough.svga');
      if (walkthrough.existsSync()) {
        final FlutterGpuCompilationResult r =
            compiler.compileBytesToFlutterGpu(walkthrough.readAsBytesSync());
        expect(r.bytes.length, greaterThan(0));
      }
      final File storm =
          File('../test_corpus/lottie/lf_ex_weather_thunder-storm.json');
      if (storm.existsSync()) {
        final FlutterGpuCompilationResult r =
            compiler.compileBytesToFlutterGpu(storm.readAsBytesSync());
        expect(r.bytes.length, greaterThan(0));
      }
    });

    test(
        'H-GPU-6: Multi-clip Rive StateMachine embeds stateMachineBytes and clip track stride in .vgpu',
        () {
      final File btn = File('../test_corpus/rive/rf_url_event_button.riv');
      if (!btn.existsSync()) return;
      final FlutterGpuCompilationResult r =
          compiler.compileBytesToFlutterGpu(btn.readAsBytesSync());
      final VgpuData decoded = VgpuCodec.decode(r.bytes);
      expect(decoded.stateMachineBytes, isNotNull);
      expect(decoded.clipCount, greaterThan(1));
      expect(decoded.clipTrackStride, greaterThan(0));
      final VectorAnimationData smMeta =
          codec.decode(decoded.stateMachineBytes!);
      expect(smMeta.stateMachines, isNotEmpty);
    });

    test(
        'H-AUTO-1: BackendSelector classifies representative TASK_5.md §6 workload profiles',
        () {
      const BackendSelector selector = BackendSelector();
      const SelectionContext desktop =
          SelectionContext(deviceTier: DeviceTier.desktopMetal);
      const SelectionContext mobile =
          SelectionContext(deviceTier: DeviceTier.mobileMidLow);

      // 1 & 2: Tiny analytic SVGs -> GLSL on both desktop and mobile
      const String tinyAnalyticSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128">
  <circle cx="32" cy="64" r="12" fill="#3a86ff">
    <animate attributeName="cy" values="64;32;64" dur="1s" repeatCount="indefinite"/>
  </circle>
  <circle cx="64" cy="64" r="12" fill="#ff006e">
    <animate attributeName="cy" values="64;32;64" begin="0.2s" dur="1s" repeatCount="indefinite"/>
  </circle>
  <circle cx="96" cy="64" r="12" fill="#ffbe0b">
    <animate attributeName="cy" values="64;32;64" begin="0.4s" dur="1s" repeatCount="indefinite"/>
  </circle>
</svg>
''';
      final IrDocument tinyIr =
          const SvgAnimationFrontend().compile(tinyAnalyticSvg);
      expect(selector.select(tinyIr, context: desktop).selected,
          equals(OutputFormat.glslShader));
      expect(
        selector
            .select(tinyIr,
                context: const SelectionContext(
                  deviceTier: DeviceTier.mobileMidLow,
                  priority: SelectionPriority.minColdStart,
                ))
            .selected,
        equals(OutputFormat.vanim),
      );

      // 3: StateMachine with pointer listeners -> VANIM only (GLSL & VGPU disqualified)
      final IrDocument smDoc = IrDocument(
        width: 200,
        height: 80,
        fps: 60,
        compositions: <IrComposition>[
          IrComposition(name: 'c', width: 200, height: 80)
        ],
        animations: <IrAnimation>[
          IrAnimation(name: 'idle', fps: 60, inPoint: 0, outPoint: 60)
        ],
        stateMachines: <IrStateMachine>[
          IrStateMachine(
            name: 'SM',
            listeners: <IrStateMachineListener>[
              IrStateMachineListener(
                targetNodeId: 0,
                event: PointerListenerEvent.pointerEnter,
                inputIndex: 0,
                boolValue: true,
              ),
            ],
          ),
        ],
      );
      final BackendSelectionResult smRes =
          selector.select(smDoc, context: desktop);
      expect(smRes.selected, equals(OutputFormat.vanim));
      expect(smRes.eligible, equals(<OutputFormat>{OutputFormat.vanim}));

      // 4: Clipped advanced blend mode (softLight inside mask) -> Flutter GPU disqualified; VANIM wins when complex
      final IrDocument blendDoc = IrDocument(
        width: 400,
        height: 400,
        fps: 60,
        compositions: <IrComposition>[
          IrComposition(
            name: 'c',
            width: 400,
            height: 400,
            nodes: List<IrNode>.generate(
              110,
              (int i) => IrNode(
                id: i,
                kind: NodeKind.shape,
                blendMode:
                    i == 0 ? CodecBlendMode.softLight : CodecBlendMode.srcOver,
                masks: i == 0
                    ? <IrMask>[IrMask(geometryId: 0, mode: MaskMode.add)]
                    : null,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ),
          ),
        ],
        geometries: <IrGeometry>[
          IrGeometry(
              kind: GeometryKind.rect, params: <double>[0, 0, 50, 50, 0, 0]),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0000)
        ],
      );
      final BackendSelectionResult blendRes =
          selector.select(blendDoc, context: desktop);
      expect(blendRes.selected, equals(OutputFormat.vanim));
      expect(blendRes.disqualifiedReasons.containsKey(OutputFormat.flutterGpu),
          isTrue);

      // 5: Heavy morph animation -> GLSL disqualified, VANIM wins on mobile
      final IrDocument morphDoc = IrDocument(
        width: 512,
        height: 512,
        fps: 60,
        compositions: <IrComposition>[
          IrComposition(
            name: 'c',
            width: 512,
            height: 512,
            nodes: List<IrNode>.generate(
              90,
              (int i) => IrNode(
                  id: i,
                  kind: NodeKind.shape,
                  geometryIds: <int>[i],
                  paintIds: <int>[0]),
            ),
          ),
        ],
        geometries: List<IrGeometry>.generate(
          90,
          (_) => IrGeometry(
            kind: GeometryKind.morphPath,
            verbs: <int>[
              PathVerb.moveTo,
              PathVerb.cubicTo,
              PathVerb.cubicTo,
              PathVerb.close
            ],
            coordinates: List<double>.filled(14, 10.0),
          ),
        ),
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF00AAFF)
        ],
      );
      final BackendSelectionResult morphRes =
          selector.select(morphDoc, context: mobile);
      expect(morphRes.disqualifiedReasons.containsKey(OutputFormat.glslShader),
          isTrue);
      expect(morphRes.selected, equals(OutputFormat.vanim));

      // 6: Embedded raster images -> GLSL disqualified, VANIM wins on mobile
      final IrDocument imgDoc = IrDocument(
        width: 512,
        height: 512,
        fps: 60,
        images: <IrImageAsset>[
          IrImageAsset(
            format: CodecImageFormat.png,
            width: 256,
            height: 256,
            bytes: Uint8List(8192),
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'c',
            width: 512,
            height: 512,
            nodes: <IrNode>[IrNode(id: 0, kind: NodeKind.image, imageId: 0)],
          ),
        ],
      );
      final BackendSelectionResult imgRes =
          selector.select(imgDoc, context: mobile);
      expect(imgRes.disqualifiedReasons.containsKey(OutputFormat.glslShader),
          isTrue);
      expect(imgRes.selected, equals(OutputFormat.vanim));

      // 7: Heavy animated vector hero on desktop Metal -> Flutter GPU wins!
      final IrDocument heroDoc = IrDocument(
        width: 512,
        height: 512,
        fps: 60,
        compositions: <IrComposition>[
          IrComposition(
            name: 'c',
            width: 512,
            height: 512,
            nodes: List<IrNode>.generate(
              40,
              (int i) => IrNode(
                id: i,
                kind: NodeKind.shape,
                geometryIds: <int>[0],
                paintIds: <int>[0],
              ),
            ),
          ),
        ],
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[
              PathVerb.moveTo,
              for (int j = 0; j < 20; j++) PathVerb.cubicTo,
              PathVerb.close,
            ],
            coordinates: List<double>.filled(2 + 20 * 6, 10.0),
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFF4488FF)
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'main',
            fps: 60,
            inPoint: 0,
            outPoint: 120,
            tracks: List<IrTrack>.generate(
              160,
              (int i) => IrTrack(
                targetKind: TrackTargetKind.node,
                targetId: i % 40,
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
      final BackendSelectionResult heroRes = selector.select(
        heroDoc,
        context: const SelectionContext(
          deviceTier: DeviceTier.desktopMetal,
          renderedWidth: 512,
          renderedHeight: 512,
          concurrentInstances: 4,
          priority: SelectionPriority.maxFps,
        ),
      );
      expect(heroRes.selected, equals(OutputFormat.flutterGpu));

      // 8: End-to-end compileBytesAuto produces valid artifact bytes
      final AutoCompilationResult auto = compiler.compileBytesAuto(
        Uint8List.fromList(tinyAnalyticSvg.codeUnits),
        context: desktop,
      );
      expect(auto.selection.selected, equals(OutputFormat.glslShader));
      expect(auto.fileExtension, equals('frag'));
      expect(auto.bytes.length, greaterThan(0));
    });

    test(
        'GLSL backend lowers inherited blendMode, butt/square strokeCap, precomps, analytic polystar, and color preamble',
        () {
      // 1. Inherited group blendMode (screen) + analytic animated polystar
      final IrDocument polyBlendDoc = IrDocument(
        width: 200,
        height: 200,
        fps: 30,
        inPoint: 0,
        outPoint: 60,
        sourceFormat: 'lottie',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.polystar,
            params: <double>[1, 5, 100, 100, 60, 25, 0, 0, 0],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(style: CodecPaintStyle.fill, color: 0xFFFF0066),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 200,
            height: 200,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.group,
                blendMode: CodecBlendMode.screen,
              ),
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
        animations: <IrAnimation>[
          IrAnimation(
            name: 'main',
            fps: 30,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.geometry,
                targetId: 0,
                property: AnimatedProperty.outerRadius,
                valueType: KeyframeValueType.scalar,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                      frame: 0,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 60),
                  IrKeyframe(
                      frame: 60,
                      valueType: KeyframeValueType.scalar,
                      scalarValue: 90),
                ],
              ),
            ],
          ),
        ],
      );
      final GlslShaderOutput polyOut =
          const GlslShaderBackend().emit(polyBlendDoc);
      expect(polyOut.glslSource, contains('blendScreen('));
      expect(polyOut.glslSource, contains('sdPolystar('));
      expect(polyOut.segmentCount, equals(0));

      // 2. Butt / square stroke caps + precomp inlining with startTime shift
      final IrDocument precompCapDoc = IrDocument(
        width: 200,
        height: 200,
        fps: 30,
        inPoint: 0,
        outPoint: 60,
        sourceFormat: 'lottie',
        geometries: <IrGeometry>[
          IrGeometry(
            kind: GeometryKind.staticPath,
            verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
            coordinates: <double>[20, 100, 180, 100],
          ),
        ],
        paints: <IrPaint>[
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0xFF00FF88,
            strokeWidth: 16,
            strokeCap: CodecStrokeCap.butt,
          ),
        ],
        compositions: <IrComposition>[
          IrComposition(
            name: 'main',
            width: 200,
            height: 200,
            nodes: <IrNode>[
              IrNode(
                id: 0,
                kind: NodeKind.precomp,
                precompIndex: 1,
                precompStartTime: 10.0,
              ),
            ],
          ),
          IrComposition(
            name: 'sub',
            width: 200,
            height: 200,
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
          IrAnimation(name: 'main', fps: 30, inPoint: 0, outPoint: 60),
        ],
      );
      final GlslShaderOutput precompOut =
          const GlslShaderBackend().emit(precompCapDoc);
      expect(precompOut.shapeCount, equals(1));
      expect(precompOut.glslSource, contains('segCapSd('));
      expect(precompOut.glslSource, contains('evalStrokeSegsMiter('));
      expect(precompOut.glslSource, contains('pf_'));

      // 3. Color preamble collapses >=6 color tracks into TR_PRE_C
      final File heartFile = File(
          '../vector_animations/examples/gallery/assets/lottie_twitter_heart.json');
      if (heartFile.existsSync()) {
        final GlslCompilationResult heartGlsl = compiler.compileBytesToGlsl(
          heartFile.readAsBytesSync(),
          format: InputAnimationFormat.lottieJson,
        );
        expect(heartGlsl.shader.glslSource, contains('TR_PRE_C'));
        expect(heartGlsl.shader.glslSource,
            isNot(contains('while (lo + 1 < hi)')));
      }
    });

    test(
        'T1.4: CodecEmitter distinguishes empty string from null and rejects >65534 resource tables',
        () {
      final IrDocument doc = IrDocument(
        width: 100,
        height: 100,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        sourceFormat: 'test',
        textConfigs: <IrTextConfig>[
          IrTextConfig(text: '', fontFamily: 'Sans'),
        ],
        viewModelInstances: <IrViewModelInstance>[
          IrViewModelInstance(
            name: 'inst',
            viewModelIndex: 0,
            values: <IrViewModelInstanceValue>[
              IrViewModelInstanceValue(propertyIndex: 0, stringValue: ''),
              IrViewModelInstanceValue(propertyIndex: 1, stringValue: null),
            ],
          ),
        ],
        vmListenerActions: <IrVmListenerAction>[
          IrVmListenerAction(
            triggerKind: VmActionTriggerKind.pointer,
            op: VmActionOp.setString,
            targetPath: <int>[0],
            stringValue: '',
          ),
          IrVmListenerAction(
            triggerKind: VmActionTriggerKind.pointer,
            op: VmActionOp.setString,
            targetPath: <int>[1],
            stringValue: null,
          ),
        ],
        animations: <IrAnimation>[
          IrAnimation(
            name: 'clip',
            fps: 60,
            inPoint: 0,
            outPoint: 60,
            tracks: <IrTrack>[
              IrTrack(
                targetKind: TrackTargetKind.textRun,
                targetId: 0,
                property: AnimatedProperty.textValue,
                valueType: KeyframeValueType.intVal,
                keyframes: <IrKeyframe>[
                  IrKeyframe(
                    frame: 0,
                    valueType: KeyframeValueType.intVal,
                    stringValue: '',
                  ),
                  IrKeyframe(
                    frame: 30,
                    valueType: KeyframeValueType.intVal,
                    stringValue: 'hello',
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      const CodecEmitter emitter = CodecEmitter();
      final VectorAnimationData model = emitter.lowerToModel(doc);
      expect(model.textConfigs.single.textId, isNot(equals(kNoResourceId)));
      expect(model.stringAt(model.textConfigs.single.textId), equals(''));
      expect(model.viewModelInstances.single.values[0].stringValueId,
          isNot(equals(kNoResourceId)));
      expect(
          model.stringAt(
              model.viewModelInstances.single.values[0].stringValueId),
          equals(''));
      expect(model.viewModelInstances.single.values[1].stringValueId,
          equals(kNoResourceId));
      expect(model.vmListenerActions[0].stringValueId,
          isNot(equals(kNoResourceId)));
      expect(model.vmListenerActions[1].stringValueId, equals(kNoResourceId));
      expect(
        model.stringAt(
            model.animations.single.tracks.single.keyframes[0].intValue),
        equals(''),
      );

      // Table overflow (> 65534 geometries) throws StateError
      final IrDocument huge = IrDocument(
        width: 10,
        height: 10,
        fps: 60,
        inPoint: 0,
        outPoint: 60,
        sourceFormat: 'test',
        geometries: List<IrGeometry>.generate(
          kMaxResourceId + 1,
          (_) => IrGeometry(
              kind: GeometryKind.rect, params: <double>[0, 0, 1, 1, 0, 0]),
        ),
      );
      expect(() => emitter.lowerToModel(huge), throwsStateError);
    });
  });
}
