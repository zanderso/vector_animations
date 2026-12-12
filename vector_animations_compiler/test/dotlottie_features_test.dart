// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';
import 'package:vector_animations_compiler/src/backend/codec_emitter.dart';
import 'package:vector_animations_compiler/src/frontends/lottie_frontend.dart';
import 'package:vector_animations_compiler/src/ir/ir.dart';

int _crc32(List<int> bytes) {
  int crc = 0xFFFFFFFF;
  for (final int b in bytes) {
    crc ^= b & 0xFF;
    for (int i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc >>>= 1;
      }
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// Builds a valid 45-byte PNG (8B sig + 25B IHDR + 12B IEND with CRC 0xAE426082)
/// declaring exact dimensions [width] x [height].
Uint8List _makePng(int width, int height) {
  final BytesBuilder b = BytesBuilder();
  // PNG signature (8 bytes)
  b.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  // IHDR chunk (4 len + 4 type + 13 data + 4 CRC = 25 bytes)
  final Uint8List ihdrBody = Uint8List(17);
  final ByteData bd = ByteData.sublistView(ihdrBody);
  ihdrBody[0] = 0x49; // 'I'
  ihdrBody[1] = 0x48; // 'H'
  ihdrBody[2] = 0x44; // 'D'
  ihdrBody[3] = 0x52; // 'R'
  bd.setUint32(4, width, Endian.big);
  bd.setUint32(8, height, Endian.big);
  ihdrBody[12] = 8; // bit depth
  ihdrBody[13] = 6; // RGBA
  ihdrBody[14] = 0; // compression
  ihdrBody[15] = 0; // filter
  ihdrBody[16] = 0; // interlace

  final Uint8List ihdrLen = Uint8List(4)
    ..buffer.asByteData().setUint32(0, 13, Endian.big);
  final Uint8List ihdrCrc = Uint8List(4)
    ..buffer.asByteData().setUint32(0, _crc32(ihdrBody), Endian.big);
  b
    ..add(ihdrLen)
    ..add(ihdrBody)
    ..add(ihdrCrc);

  // IEND chunk (12 bytes, CRC = 0xAE426082)
  b.add(const <int>[
    0x00, 0x00, 0x00, 0x00, // length 0
    0x49, 0x45, 0x4E, 0x44, // 'IEND'
    0xAE, 0x42, 0x60, 0x82, // CRC32
  ]);

  final Uint8List out = b.toBytes();
  assert(out.length == 45);
  return out;
}

Uint8List _zipEntries(Map<String, Object> entries) {
  final Archive archive = Archive();
  entries.forEach((String name, Object payload) {
    final List<int> bytes = switch (payload) {
      Uint8List u => u,
      List<int> l => l,
      String s => utf8.encode(s),
      Map<String, Object?> m => utf8.encode(jsonEncode(m)),
      _ => throw ArgumentError('Unsupported zip entry payload: $payload'),
    };
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Map<String, Object?> _staticProp(Object value, {String? sid}) =>
    <String, Object?>{
      'a': 0,
      'k': value,
      if (sid != null) 'sid': sid,
    };

Map<String, Object?> _defaultKs({Object? p}) => <String, Object?>{
      'a': _staticProp(<double>[0, 0, 0]),
      'p': p ?? _staticProp(<double>[100, 100, 0]),
      's': _staticProp(<double>[100, 100, 100]),
      'r': _staticProp(0),
      'o': _staticProp(100),
    };

Map<String, Object?> _simpleLottie({
  String nm = 'Anim',
  double w = 200,
  double h = 200,
  double fr = 30,
  double ip = 0,
  double op = 60,
  List<double> color = const <double>[0, 0, 1, 1],
  String? colorSid,
  String layerName = 'Box',
  Object? posProp,
  List<Object?>? extraLayers,
  List<Object?>? assets,
  Map<String, Object?>? slots,
  List<Object?>? markers,
}) =>
    <String, Object?>{
      'v': '5.10.0',
      'fr': fr,
      'ip': ip,
      'op': op,
      'w': w,
      'h': h,
      'nm': nm,
      'ddd': 0,
      'assets': assets ?? <Object?>[],
      if (slots != null) 'slots': slots,
      if (markers != null) 'markers': markers,
      'layers': <Object?>[
        <String, Object?>{
          'ddd': 0,
          'ind': 1,
          'ty': 4,
          'nm': layerName,
          'sr': 1,
          'ks': _defaultKs(p: posProp),
          'ip': ip,
          'op': op,
          'st': ip,
          'shapes': <Object?>[
            <String, Object?>{
              'ty': 'rc',
              'nm': 'Rect',
              'p': _staticProp(<double>[0, 0]),
              's': _staticProp(<double>[60, 60]),
              'r': _staticProp(0),
            },
            <String, Object?>{
              'ty': 'fl',
              'nm': 'Fill',
              'c': _staticProp(color, sid: colorSid),
              'o': _staticProp(100),
              'r': 1,
            },
          ],
        },
        ...?extraLayers,
      ],
    };

VectorAnimationData _roundTrip(IrDocument doc) {
  const CodecEmitter emitter = CodecEmitter();
  final Uint8List bytes = emitter.emitBytes(doc);
  return const VectorAnimationsCodec().decode(bytes);
}

void main() {
  const LottieFrontend frontend = LottieFrontend();

  group('T5.3: dotLottie v1 animations[] playback flags', () {
    test(
        'lowers speed, loop, direction: -1, and playMode bounce/normal into IrAnimation',
        () {
      final Uint8List zip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '1.0',
          'generator': 't5.3-test',
          'animations': <Object?>[
            <String, Object?>{
              'id': 'fast_rev',
              'speed': 2.5,
              'loop': false,
              'direction': -1,
              'playMode': 'normal',
            },
            <String, Object?>{
              'id': 'bouncer',
              'speed': 1.5,
              'loop': true,
              'direction': 1,
              'playMode': 'bounce',
            },
            <String, Object?>{
              'id': 'default_loop',
              'loop': true,
            },
            <String, Object?>{
              'id': 'rev_bounce',
              'direction': -1,
              'playMode': 'bounce',
            },
          ],
        },
        'animations/fast_rev.json': _simpleLottie(nm: 'FastRev'),
        'animations/bouncer.json': _simpleLottie(nm: 'Bouncer'),
        'animations/default_loop.json': _simpleLottie(nm: 'DefaultLoop'),
        'animations/rev_bounce.json': _simpleLottie(nm: 'RevBounce'),
      });

      final DotLottieManifest? manifest = frontend.inspectDotLottie(zip);
      expect(manifest, isNotNull);
      expect(manifest!.version, equals('1.0'));
      expect(manifest.animationConfigsById['fast_rev']!.effectiveSpeed,
          closeTo(-2.5, 1e-6));
      expect(
        manifest.animationConfigsById['fast_rev']!.effectiveLoopMode,
        equals(AnimationLoopMode.oneShot),
      );
      expect(manifest.animationConfigsById['bouncer']!.effectiveSpeed,
          closeTo(1.5, 1e-6));
      expect(
        manifest.animationConfigsById['bouncer']!.effectiveLoopMode,
        equals(AnimationLoopMode.pingPong),
      );

      final IrDocument doc = frontend.compileDotLottie(zip);
      expect(doc.animations.length, equals(4));

      final IrAnimation fastRev = doc.animations[0];
      expect(fastRev.name, equals('fast_rev'));
      expect(fastRev.speed, closeTo(-2.5, 1e-5));
      expect(fastRev.loopMode, equals(AnimationLoopMode.oneShot));

      final IrAnimation bouncer = doc.animations[1];
      expect(bouncer.name, equals('bouncer'));
      expect(bouncer.speed, closeTo(1.5, 1e-5));
      expect(bouncer.loopMode, equals(AnimationLoopMode.pingPong));

      final IrAnimation defLoop = doc.animations[2];
      expect(defLoop.name, equals('default_loop'));
      expect(defLoop.speed, closeTo(1.0, 1e-5));
      expect(defLoop.loopMode, equals(AnimationLoopMode.loop));

      final IrAnimation revBounce = doc.animations[3];
      expect(revBounce.name, equals('rev_bounce'));
      expect(revBounce.speed, closeTo(-1.0, 1e-5));
      expect(revBounce.loopMode, equals(AnimationLoopMode.pingPong));

      // Verify VANIM codec roundtrip preserves speed and loopMode
      final VectorAnimationData decoded = _roundTrip(doc);
      expect(decoded.animations.length, equals(4));
      expect(decoded.animations[0].speed, closeTo(-2.5, 1e-4));
      expect(decoded.animations[0].loopMode, equals(AnimationLoopMode.oneShot));
      expect(decoded.animations[1].speed, closeTo(1.5, 1e-4));
      expect(
          decoded.animations[1].loopMode, equals(AnimationLoopMode.pingPong));
      expect(decoded.animations[3].speed, closeTo(-1.0, 1e-4));
      expect(
          decoded.animations[3].loopMode, equals(AnimationLoopMode.pingPong));
    });
  });

  group(
      'T5.3: dotLottie v2 initial.theme, slots precedence & Gradient/Image/Text theme rules',
      () {
    test(
        'honors top-level initial.theme, per-animation themes fallback, and overrides Lottie slots',
        () {
      final Uint8List zip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '2',
          'initial': <String, Object?>{
            'animation': 'hero',
            'theme': 'brand_dark',
          },
          'animations': <Object?>[
            <String, Object?>{'id': 'hero'},
            <String, Object?>{
              'id': 'alt',
              'initialTheme': 'brand_alt',
            },
          ],
          'themes': <Object?>[
            <String, Object?>{'id': 'brand_dark'},
            <String, Object?>{'id': 'brand_alt'},
            <String, Object?>{'id': 'explicit_green'},
          ],
        },
        // Built-in Lottie slot sets primary_color to yellow [1, 1, 0],
        // while theme overrides it to red [1, 0, 0] or green [0, 1, 0].
        'a/hero.json': _simpleLottie(
          color: const <double>[0, 0, 1, 1],
          colorSid: 'primary_color',
          slots: <String, Object?>{
            'primary_color': <String, Object?>{
              'p': _staticProp(<double>[1, 1, 0, 1]),
            },
          },
        ),
        'a/alt.json': _simpleLottie(
          color: const <double>[0, 0, 1, 1],
          colorSid: 'primary_color',
        ),
        't/brand_dark.json': <String, Object?>{
          'rules': <Object?>[
            <String, Object?>{
              'id': 'primary_color',
              'type': 'Color',
              'value': <double>[1, 0, 0],
            },
          ],
        },
        't/brand_alt.json': <String, Object?>{
          'rules': <Object?>[
            <String, Object?>{
              'id': 'primary_color',
              'type': 'Color',
              'value': <double>[0, 1, 1],
            },
          ],
        },
        't/explicit_green.json': <String, Object?>{
          'rules': <Object?>[
            <String, Object?>{
              'id': 'primary_color',
              'type': 'Color',
              'value': '#00FF00',
            },
          ],
        },
      });

      final DotLottieManifest? m = frontend.inspectDotLottie(zip);
      expect(m?.initialThemeId, equals('brand_dark'));

      // Auto-selects top-level `initial.theme` ('brand_dark' -> red), overriding Lottie slot (yellow)
      final IrDocument autoDoc = frontend.compileDotLottie(zip);
      expect(autoDoc.paints.first.color, equals(0xFFFF0000));
      // Secondary animation 'alt' uses its own `initialTheme` ('brand_alt' -> cyan)
      expect(autoDoc.paints[1].color, equals(0xFF00FFFF));

      // Explicit themeId overrides `initial.theme`
      final IrDocument explicitDoc = frontend.compileDotLottie(
        zip,
        animationId: 'hero',
        themeId: 'explicit_green',
      );
      expect(explicitDoc.paints.first.color, equals(0xFF00FF00));

      // Per-animation `themes` fallback when `initial.theme` is absent
      final Uint8List fallbackZip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '2',
          'animations': <Object?>[
            <String, Object?>{
              'id': 'card',
              'themes': <String>['explicit_green'],
            },
          ],
          'themes': <Object?>[
            <String, Object?>{'id': 'explicit_green'},
          ],
        },
        'a/card.json': _simpleLottie(
          color: const <double>[0, 0, 1, 1],
          colorSid: 'primary_color',
        ),
        't/explicit_green.json': <String, Object?>{
          'rules': <Object?>[
            <String, Object?>{
              'id': 'primary_color',
              'type': 'Color',
              'value': <double>[0, 1, 0],
            },
          ],
        },
      });
      final IrDocument fallbackDoc = frontend.compileDotLottie(fallbackZip);
      expect(fallbackDoc.paints.first.color, equals(0xFF00FF00));
    });

    test(
        'applies Gradient (linear/radial static & animated), Image, and Text theme rules',
        () {
      final Uint8List origPng = _makePng(40, 40);
      final Uint8List themedArchivePng = _makePng(180, 90);
      final Uint8List themedDataUriPng = _makePng(64, 128);
      final String dataUri =
          'data:image/png;base64,${base64Encode(themedDataUriPng)}';

      final Map<String, Object?> animJson = <String, Object?>{
        'v': '5.10.0',
        'fr': 30,
        'ip': 0,
        'op': 60,
        'w': 300,
        'h': 300,
        'nm': 'ThemedShowcase',
        'assets': <Object?>[
          <String, Object?>{
            'id': 'img_banner',
            'sid': 'banner_image',
            'w': 40,
            'h': 40,
            'u': 'i/',
            'p': 'orig.png',
            'e': 0,
          },
          <String, Object?>{
            'id': 'img_avatar',
            'sid': 'avatar_image',
            'w': 40,
            'h': 40,
            'u': 'i/',
            'p': 'orig.png',
            'e': 0,
          },
        ],
        'slots': <String, Object?>{
          'headline_slot': <String, Object?>{
            'p': <String, Object?>{
              'k': <Object?>[
                <String, Object?>{
                  't': 0,
                  's': <String, Object?>{
                    't': 'Slot Default',
                    'f': 'Helvetica',
                    's': 18,
                    'fc': <double>[0, 0, 0],
                    'j': 0,
                  },
                },
              ],
            },
          },
        },
        'layers': <Object?>[
          // 1. Linear gradient shape layer (to be overridden by static 3-stop alpha gradient)
          <String, Object?>{
            'ddd': 0,
            'ind': 1,
            'ty': 4,
            'nm': 'LinearGradLayer',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            'shapes': <Object?>[
              <String, Object?>{
                'ty': 'rc',
                'p': _staticProp(<double>[0, 0]),
                's': _staticProp(<double>[100, 100]),
                'r': _staticProp(0),
              },
              <String, Object?>{
                'ty': 'gf',
                't': 1,
                's': _staticProp(<double>[0, 0]),
                'e': _staticProp(<double>[100, 0]),
                'o': _staticProp(100),
                'g': <String, Object?>{
                  'p': 2,
                  'k': _staticProp(
                    <double>[0, 0, 0, 0, 1, 1, 1, 1],
                    sid: 'bg_gradient',
                  ),
                },
              },
            ],
          },
          // 2. Radial gradient shape layer (to be overridden by animated gradient keyframes)
          <String, Object?>{
            'ddd': 0,
            'ind': 2,
            'ty': 4,
            'nm': 'RadialGradLayer',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            'shapes': <Object?>[
              <String, Object?>{
                'ty': 'el',
                'p': _staticProp(<double>[0, 0]),
                's': _staticProp(<double>[80, 80]),
              },
              <String, Object?>{
                'ty': 'gf',
                't': 2,
                's': _staticProp(<double>[0, 0]),
                'e': _staticProp(<double>[40, 0]),
                'o': _staticProp(100),
                'g': <String, Object?>{
                  'p': 2,
                  'k': _staticProp(
                    <double>[0, 0, 0, 0, 1, 1, 1, 1],
                    sid: 'glow_gradient',
                  ),
                },
              },
            ],
          },
          // 3. Image layers (archive replacement + data URI replacement)
          <String, Object?>{
            'ddd': 0,
            'ind': 3,
            'ty': 2,
            'nm': 'Banner',
            'refId': 'img_banner',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
          },
          <String, Object?>{
            'ddd': 0,
            'ind': 4,
            'ty': 2,
            'nm': 'Avatar',
            'refId': 'img_avatar',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
          },
          // 4. Text layer with `sid` on `t.d` (already has slot default, overridden by theme)
          <String, Object?>{
            'ddd': 0,
            'ind': 5,
            'ty': 5,
            'nm': 'Headline',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            't': <String, Object?>{
              'd': <String, Object?>{
                'sid': 'headline_slot',
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <String, Object?>{
                      't': 'Original',
                      'f': 'Arial',
                      's': 14,
                      'fc': <double>[0, 0, 0],
                      'j': 0,
                    },
                  },
                ],
              },
            },
          },
        ],
      };

      final Map<String, Object?> themeJson = <String, Object?>{
        'rules': <Object?>[
          // Static 3-stop linear gradient with alpha on middle stop
          <String, Object?>{
            'id': 'bg_gradient',
            'type': 'Gradient',
            'value': <Object?>[
              <String, Object?>{
                'color': <double>[1, 0, 0],
                'offset': 0.0
              },
              <String, Object?>{
                'color': <double>[0, 1, 0, 0.5],
                'offset': 0.5
              },
              <String, Object?>{
                'color': <double>[0, 0, 1],
                'offset': 1.0
              },
            ],
          },
          // Animated radial gradient keyframes
          <String, Object?>{
            'id': 'glow_gradient',
            'type': 'Gradient',
            'keyframes': <Object?>[
              <String, Object?>{
                'frame': 0,
                'value': <Object?>[
                  <String, Object?>{
                    'color': <double>[1, 0, 0],
                    'offset': 0.0
                  },
                  <String, Object?>{
                    'color': <double>[1, 1, 0],
                    'offset': 1.0
                  },
                ],
              },
              <String, Object?>{
                'frame': 60,
                'value': <Object?>[
                  <String, Object?>{
                    'color': <double>[0, 0, 1],
                    'offset': 0.0
                  },
                  <String, Object?>{
                    'color': <double>[0, 1, 1],
                    'offset': 1.0
                  },
                ],
              },
            ],
          },
          // Image override pointing to archive image ID without extension
          <String, Object?>{
            'id': 'banner_image',
            'type': 'Image',
            'value': <String, Object?>{
              'id': 'dark_banner',
            },
          },
          // Image override pointing to data URI
          <String, Object?>{
            'id': 'avatar_image',
            'type': 'Image',
            'value': <String, Object?>{
              'url': dataUri,
            },
          },
          // Text rule overriding string, font, size, fillColor, and justify
          <String, Object?>{
            'id': 'headline_slot',
            'type': 'Text',
            'value': <String, Object?>{
              'text': 'Themed Title',
              'fontName': 'Inter-Bold',
              'fontSize': 36,
              'fillColor': <double>[1, 0, 0.5],
              'justify': 'Center',
            },
          },
        ],
      };

      final Uint8List zip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '2',
          'initial': <String, Object?>{
            'animation': 'showcase',
            'theme': 'rich_theme',
          },
          'animations': <Object?>[
            <String, Object?>{'id': 'showcase'},
          ],
          'themes': <Object?>[
            <String, Object?>{'id': 'rich_theme'},
          ],
        },
        'a/showcase.json': animJson,
        't/rich_theme.json': themeJson,
        'i/orig.png': origPng,
        'i/dark_banner.png': themedArchivePng,
      });

      final IrDocument doc = frontend.compileDotLottie(zip);

      // 1. Verify static 3-stop linear gradient override with 0.5 alpha middle stop
      final IrShader linGrad = doc.shaders.firstWhere(
        (IrShader s) => s.kind == ShaderKind.linearGradient,
      );
      expect(linGrad.stops.length, equals(3));
      expect(linGrad.stops, equals(<double>[0.0, 0.5, 1.0]));
      expect(linGrad.colors[0], equals(0xFFFF0000));
      expect((linGrad.colors[1] >>> 24) & 0xFF, closeTo(128, 1));
      expect(linGrad.colors[1] & 0x00FFFFFF, equals(0x0000FF00));
      expect(linGrad.colors[2], equals(0xFF0000FF));

      // 2. Verify animated radial gradient override emitted gradientStops track
      final int radIdx = doc.shaders.indexWhere(
        (IrShader s) => s.kind == ShaderKind.radialGradient,
      );
      expect(radIdx, greaterThanOrEqualTo(0));
      expect(
        doc.animations.first.tracks.any(
          (IrTrack t) =>
              t.targetKind == TrackTargetKind.shader &&
              t.targetId == radIdx &&
              t.property == AnimatedProperty.gradientStops &&
              t.keyframes.length == 2,
        ),
        isTrue,
      );

      // 3. Verify Image theme rules replaced bytes AND auto-probed real PNG dims!
      expect(doc.images.length, equals(2));
      final IrImageAsset bannerImg = doc.images.firstWhere(
        (IrImageAsset i) => i.name == 'img_banner',
      );
      expect(bannerImg.width, equals(180));
      expect(bannerImg.height, equals(90));
      expect(bannerImg.bytes, equals(themedArchivePng));

      final IrImageAsset avatarImg = doc.images.firstWhere(
        (IrImageAsset i) => i.name == 'img_avatar',
      );
      expect(avatarImg.width, equals(64));
      expect(avatarImg.height, equals(128));
      expect(avatarImg.bytes, equals(themedDataUriPng));

      // 4. Verify Text theme rule overrode slot default with text, font, size, color, align
      expect(doc.textConfigs.length, equals(1));
      final IrTextConfig tc = doc.textConfigs.first;
      expect(tc.text, equals('Themed Title'));
      expect(tc.fontFamily, equals('Inter-Bold'));
      expect(tc.fontSize, closeTo(36.0, 1e-4));
      expect(tc.textAlign, equals(1)); // Center
      expect(tc.fillPaintId, isNotNull);
      final int textColor = doc.paints[tc.fillPaintId!].color;
      expect((textColor >> 16) & 0xFF, equals(255));
      expect((textColor >> 8) & 0xFF, equals(0));
      expect(textColor & 0xFF, closeTo(128, 1));

      _roundTrip(doc);
    });

    test(
        'supports animated Text theme keyframes, animation-scoped rules, and Scalar/Vector/Position rules',
        () {
      final Map<String, Object?> textAnim = <String, Object?>{
        'v': '5.10.0',
        'fr': 30,
        'ip': 0,
        'op': 60,
        'w': 200,
        'h': 200,
        'nm': 'AnimA',
        'layers': <Object?>[
          <String, Object?>{
            'ddd': 0,
            'ind': 1,
            'ty': 4,
            'nm': 'Mover',
            'ks': <String, Object?>{
              'a': _staticProp(<double>[0, 0, 0]),
              'p': _staticProp(<double>[10, 10, 0], sid: 'pos_slot'),
              's': _staticProp(<double>[100, 100, 100]),
              'r': _staticProp(0, sid: 'rot_slot'),
              'o': _staticProp(100),
            },
            'ip': 0,
            'op': 60,
            'shapes': <Object?>[
              <String, Object?>{
                'ty': 'rc',
                'p': _staticProp(<double>[0, 0]),
                's': _staticProp(<double>[40, 40]),
                'r': _staticProp(0),
              },
              <String, Object?>{
                'ty': 'fl',
                'c': _staticProp(<double>[0, 0, 1, 1], sid: 'scoped_color'),
                'o': _staticProp(100),
              },
            ],
          },
          <String, Object?>{
            'ddd': 0,
            'ind': 2,
            'ty': 5,
            'nm': 'Status',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 60,
            't': <String, Object?>{
              'd': <String, Object?>{
                'sid': 'status_text',
                'k': <Object?>[
                  <String, Object?>{
                    't': 0,
                    's': <String, Object?>{
                      't': 'Init',
                      'f': 'Arial',
                      's': 20,
                      'fc': <double>[0, 0, 0],
                    },
                  },
                ],
              },
            },
          },
        ],
      };

      final Uint8List zip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '2',
          'initial': <String, Object?>{'animation': 'anim_a', 'theme': 'dyn'},
          'animations': <Object?>[
            <String, Object?>{'id': 'anim_a'},
            <String, Object?>{'id': 'anim_b'},
          ],
          'themes': <Object?>[
            <String, Object?>{'id': 'dyn'},
          ],
        },
        'a/anim_a.json': textAnim,
        'a/anim_b.json': _simpleLottie(
          color: const <double>[0, 0, 1, 1],
          colorSid: 'scoped_color',
        ),
        't/dyn.json': <String, Object?>{
          'rules': <Object?>[
            <String, Object?>{
              'id': 'scoped_color',
              'type': 'Color',
              'animations': <String>['anim_a'],
              'value': <double>[1, 0, 0],
            },
            <String, Object?>{
              'id': 'rot_slot',
              'type': 'Scalar',
              'value': 90,
            },
            <String, Object?>{
              'id': 'pos_slot',
              'type': 'Position',
              'keyframes': <Object?>[
                <String, Object?>{
                  'frame': 0,
                  'value': <double>[0, 0],
                  'valueOutTangent': <double>[20, 0],
                  'valueInTangent': <double>[0, 0],
                },
                <String, Object?>{
                  'frame': 30,
                  'value': <double>[100, 50],
                  'valueOutTangent': <double>[0, 0],
                  'valueInTangent': <double>[-20, 0],
                },
              ],
            },
            <String, Object?>{
              'id': 'status_text',
              'type': 'Text',
              'keyframes': <Object?>[
                <String, Object?>{
                  'frame': 0,
                  'value': <String, Object?>{'text': 'Loading...'},
                },
                <String, Object?>{
                  'frame': 30,
                  'value': <String, Object?>{'text': 'Ready!'},
                },
              ],
            },
          ],
        },
      });

      final IrDocument doc = frontend.compileDotLottie(zip);
      // Animation-scoped rule colored anim_a red, left anim_b blue!
      final IrNode moverNode =
          doc.compositions[0].nodes.firstWhere((IrNode n) => n.name == 'Mover');
      expect(moverNode.transform.rotation, closeTo(1.5707963, 1e-4)); // 90 deg
      final IrNode animAShape = doc.compositions[0].nodes
          .firstWhere((IrNode n) => n.kind == NodeKind.shape);
      expect(doc.paints[animAShape.paintIds.first].color, equals(0xFFFF0000));
      final IrNode animBShape = doc.compositions[1].nodes
          .firstWhere((IrNode n) => n.kind == NodeKind.shape);
      expect(doc.paints[animBShape.paintIds.first].color, equals(0xFF0000FF));

      // Position keyframes with spatial tangents (`to`/`ti`) curved & subdivided
      final IrTrack posTrack = doc.animations[0].tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.position,
      );
      expect(posTrack.keyframes.length, greaterThan(2));
      expect(posTrack.keyframes.first.vec2X, closeTo(0.0, 1e-4));
      expect(posTrack.keyframes.first.vec2Y, closeTo(0.0, 1e-4));
      expect(posTrack.keyframes.last.vec2X, closeTo(100.0, 1e-4));
      expect(posTrack.keyframes.last.vec2Y, closeTo(50.0, 1e-4));

      // Animated Text theme keyframes lowered to textValue track
      final IrTrack textTrack = doc.animations[0].tracks.firstWhere(
        (IrTrack t) => t.property == AnimatedProperty.textValue,
      );
      expect(textTrack.keyframes.length, equals(2));
      expect(textTrack.keyframes[0].stringValue, equals('Loading...'));
      expect(textTrack.keyframes[1].stringValue, equals('Ready!'));

      _roundTrip(doc);
    });
  });

  group('T5.3: Multi-animation bundling & root[markers] sub-clips', () {
    test(
        'bundles all manifest animations with initial as index 0, and supports animationId selection',
        () {
      final Uint8List zip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '2',
          'initial': <String, Object?>{'animation': 'second'},
          'animations': <Object?>[
            <String, Object?>{'id': 'first', 'speed': 0.5, 'loop': false},
            <String, Object?>{'id': 'second', 'speed': 1.0, 'loop': true},
            <String, Object?>{'id': 'third', 'playMode': 'bounce'},
          ],
        },
        'a/first.json': _simpleLottie(
          w: 100,
          h: 100,
          color: const <double>[1, 0, 0, 1],
        ),
        'a/second.json': _simpleLottie(
          w: 240,
          h: 160,
          color: const <double>[0, 1, 0, 1],
        ),
        'a/third.json': _simpleLottie(
          w: 320,
          h: 240,
          color: const <double>[0, 0, 1, 1],
        ),
      });

      // Default compilation bundles all 3, keeping initial ('second') as index 0
      final IrDocument bundled = frontend.compileDotLottie(zip);
      expect(bundled.width, equals(240.0));
      expect(bundled.height, equals(160.0));
      expect(bundled.compositions.length, equals(3));
      expect(bundled.animations.length, equals(3));
      expect(bundled.animations[0].name, equals('second'));
      expect(bundled.animations[0].compositionIndex, equals(0));
      expect(bundled.animations[1].name, equals('first'));
      expect(bundled.animations[1].compositionIndex, equals(1));
      expect(bundled.animations[1].speed, closeTo(0.5, 1e-5));
      expect(bundled.animations[1].loopMode, equals(AnimationLoopMode.oneShot));
      expect(bundled.animations[2].name, equals('third'));
      expect(bundled.animations[2].compositionIndex, equals(2));
      expect(
          bundled.animations[2].loopMode, equals(AnimationLoopMode.pingPong));
      expect(bundled.paints[0].color, equals(0xFF00FF00)); // second (primary)
      expect(bundled.paints[1].color, equals(0xFFFF0000)); // first
      expect(bundled.paints[2].color, equals(0xFF0000FF)); // third

      // Single animation selection via `animationId` compiles only that animation
      final IrDocument single = frontend.compileDotLottie(
        zip,
        animationId: 'third',
      );
      expect(single.width, equals(320.0));
      expect(single.height, equals(240.0));
      expect(single.compositions.length, equals(1));
      expect(single.animations.length, equals(1));
      expect(single.animations.first.name, equals('third'));
      expect(
          single.animations.first.loopMode, equals(AnimationLoopMode.pingPong));

      // Explicit `animationId` + `bundleAllAnimations: true` keeps selected as index 0
      final IrDocument reordered = frontend.compileDotLottie(
        zip,
        animationId: 'third',
        bundleAllAnimations: true,
      );
      expect(reordered.animations.length, equals(3));
      expect(reordered.animations[0].name, equals('third'));
      expect(reordered.animations[1].name, equals('first'));
      expect(reordered.animations[2].name, equals('second'));

      final VectorAnimationData rt = _roundTrip(bundled);
      expect(rt.compositions.length, equals(3));
      expect(rt.animations.length, equals(3));
      expect(rt.stringAt(rt.animations[0].nameId), equals('second'));
      expect(rt.stringAt(rt.animations[1].nameId), equals('first'));
      expect(rt.stringAt(rt.animations[2].nameId), equals('third'));
    });

    test(
        'lowers root[markers] into clamped named IrAnimation sub-clips with bounding tracks',
        () {
      final Map<String, Object?> lottieWithMarkers = _simpleLottie(
        nm: 'MainClip',
        ip: 10,
        op: 90,
        posProp: <String, Object?>{
          'a': 1,
          'k': <Object?>[
            <String, Object?>{
              't': 10,
              's': <double>[0, 0, 0],
              'o': <String, Object?>{'x': 0.2, 'y': 0.0},
              'i': <String, Object?>{'x': 0.8, 'y': 1.0},
            },
            <String, Object?>{
              't': 40,
              's': <double>[100, 0, 0],
              'o': <String, Object?>{'x': 0.3, 'y': 0.0},
              'i': <String, Object?>{'x': 0.7, 'y': 1.0},
            },
            <String, Object?>{
              't': 70,
              's': <double>[200, 0, 0],
              'o': <String, Object?>{'x': 0.4, 'y': 0.0},
              'i': <String, Object?>{'x': 0.6, 'y': 1.0},
            },
            <String, Object?>{
              't': 90,
              's': <double>[250, 0, 0],
            },
          ],
        },
        markers: <Object?>[
          <String, Object?>{
            'cm': 'intro',
            'tm': 0,
            'dr': 30
          }, // clamped to [10, 30]
          <String, Object?>{'cm': 'middle', 'tm': 30, 'dr': 30}, // [30, 60]
          <String, Object?>{
            'cm': 'outro',
            'tm': 75,
            'dr': 40
          }, // clamped to [75, 90]
          <String, Object?>{'cm': '', 'tm': 20, 'dr': 10}, // empty -> skipped
        ],
      );

      final IrDocument doc = frontend.compileMap(lottieWithMarkers);
      expect(doc.animations.length, equals(4));
      expect(doc.animations[0].name, equals('MainClip'));
      expect(doc.animations[0].inPoint, equals(10.0));
      expect(doc.animations[0].outPoint, equals(90.0));

      final IrAnimation intro = doc.animations[1];
      expect(intro.name, equals('intro'));
      expect(intro.compositionIndex, equals(0));
      expect(intro.inPoint, equals(10.0));
      expect(intro.outPoint, equals(30.0));
      expect(intro.tracks.length, equals(1));
      // Bounding keyframes covering [10, 30] are frames 10 and 40 (preserving cubic easing!)
      expect(
        intro.tracks.first.keyframes.map((IrKeyframe k) => k.frame).toList(),
        equals(<double>[10.0, 40.0]),
      );
      expect(
        intro.tracks.first.keyframes.first.interpolation,
        equals(InterpolationMode.cubicBezier),
      );

      final IrAnimation middle = doc.animations[2];
      expect(middle.name, equals('middle'));
      expect(middle.inPoint, equals(30.0));
      expect(middle.outPoint, equals(60.0));
      expect(
        middle.tracks.first.keyframes.map((IrKeyframe k) => k.frame).toList(),
        equals(<double>[10.0, 40.0, 70.0]),
      );

      final IrAnimation outro = doc.animations[3];
      expect(outro.name, equals('outro'));
      expect(outro.inPoint, equals(75.0));
      expect(outro.outPoint, equals(90.0));
      expect(
        outro.tracks.first.keyframes.map((IrKeyframe k) => k.frame).toList(),
        equals(<double>[70.0, 90.0]),
      );

      // VANIM roundtrip preserves named marker sub-clips for selectAnimationByName
      final VectorAnimationData rt = _roundTrip(doc);
      final List<String?> clipNames = rt.animations
          .map((AnimationClipData c) => rt.stringAt(c.nameId))
          .toList();
      expect(
          clipNames, equals(<String>['MainClip', 'intro', 'middle', 'outro']));
    });
  });

  group('T5.3: dotLottie v2 s/ and states/ state machines', () {
    test(
        'lowers inputs (Boolean/Numeric/String/Event), PlaybackState/GlobalState/FinalState, guards, pointer events & VANIM roundtrips',
        () {
      final Map<String, Object?> smMain = <String, Object?>{
        'initial': 'idle_state',
        'inputs': <Object?>[
          <String, Object?>{
            'type': 'Boolean',
            'name': 'is_hovered',
            'value': false
          },
          <String, Object?>{'type': 'Numeric', 'name': 'level', 'value': 1},
          <String, Object?>{'type': 'String', 'name': 'mode', 'value': 'light'},
          <String, Object?>{'type': 'Event', 'name': 'burst'},
        ],
        'listeners': <Object?>[
          <String, Object?>{
            'type': 'OnPointerEnter',
            'target': 'HitButton',
            'actions': <Object?>[
              <String, Object?>{
                'type': 'SetBoolean',
                'inputName': 'is_hovered',
                'value': true
              },
            ],
          },
          <String, Object?>{
            'type': 'OnPointerExit',
            'target': 'HitButton',
            'actions': <Object?>[
              <String, Object?>{
                'type': 'SetBoolean',
                'inputName': 'is_hovered',
                'value': false
              },
            ],
          },
          <String, Object?>{
            'type': 'OnPointerDown',
            'target': 'HitButton',
            'actions': <Object?>[
              <String, Object?>{'type': 'Fire', 'inputName': 'burst'},
              <String, Object?>{
                'type': 'FireCustomEvent',
                'value': 'button_pressed'
              },
            ],
          },
          <String, Object?>{
            'type': 'OnPointerUp',
            'target': 'HitButton',
            'actions': <Object?>[
              <String, Object?>{
                'type': 'SetNumeric',
                'inputName': 'level',
                'value': 5
              },
            ],
          },
          <String, Object?>{
            'type': 'OnPointerMove',
            'target': 'HitButton',
            'actions': <Object?>[
              <String, Object?>{
                'type': 'SetString',
                'inputName': 'mode',
                'value': 'dark'
              },
            ],
          },
        ],
        'states': <Object?>[
          <String, Object?>{
            'name': 'idle_state',
            'type': 'PlaybackState',
            'animation': 'idle',
            'loop': true,
            'speed': 1.0,
            'transitions': <Object?>[
              <String, Object?>{
                'type': 'Tweened',
                'toState': 'hover_state',
                'duration': 0.25,
                'easing': <double>[0.42, 0.0, 0.58, 1.0],
                'guards': <Object?>[
                  <String, Object?>{
                    'type': 'Boolean',
                    'inputName': 'is_hovered',
                    'conditionType': 'Equal',
                    'compareTo': true,
                  },
                ],
              },
            ],
          },
          <String, Object?>{
            'name': 'hover_state',
            'type': 'PlaybackState',
            'animation': 'active',
            'marker': 'burst_seg',
            'loop': false,
            'mode': 'Reverse',
            'speed': 2.0,
            'transitions': <Object?>[
              <String, Object?>{
                'type': 'Transition',
                'toState': 'idle_state',
                'guards': <Object?>[
                  <String, Object?>{
                    'type': 'Event',
                    'inputName': 'OnComplete',
                  },
                ],
              },
              <String, Object?>{
                'type': 'Transition',
                'toState': 'done_state',
                'guards': <Object?>[
                  <String, Object?>{
                    'type': 'Numeric',
                    'inputName': 'level',
                    'conditionType': 'GreaterThanOrEqual',
                    'compareTo': 5,
                  },
                  <String, Object?>{
                    'type': 'String',
                    'inputName': 'mode',
                    'conditionType': 'Equal',
                    'compareTo': 'dark',
                  },
                ],
              },
            ],
          },
          <String, Object?>{
            'name': 'global_override',
            'type': 'GlobalState',
            'transitions': <Object?>[
              <String, Object?>{
                'type': 'Transition',
                'toState': 'hover_state',
                'guards': <Object?>[
                  <String, Object?>{
                    'type': 'Event',
                    'inputName': 'burst',
                  },
                ],
              },
            ],
          },
          <String, Object?>{
            'name': 'done_state',
            'type': 'FinalState',
          },
        ],
      };

      // Secondary state machine stored in `states/` directory
      final Map<String, Object?> smSecondary = <String, Object?>{
        'initial': 'start',
        'states': <Object?>[
          <String, Object?>{
            'name': 'start',
            'type': 'PlaybackState',
            'animation': 'idle',
            'transitions': <Object?>[
              <String, Object?>{
                'type': 'OnPointerDown',
                'toState': 'end',
              },
            ],
          },
          <String, Object?>{
            'name': 'end',
            'type': 'FinalState',
          },
        ],
      };

      final Uint8List zip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '2',
          'initial': <String, Object?>{
            'animation': 'idle',
            'stateMachine': 'sm_main',
          },
          'animations': <Object?>[
            <String, Object?>{'id': 'idle'},
            <String, Object?>{'id': 'active'},
          ],
          'stateMachines': <Object?>[
            <String, Object?>{'id': 'sm_main'},
            <String, Object?>{'id': 'sm_alt'},
          ],
        },
        'a/idle.json': _simpleLottie(layerName: 'HitButton'),
        'a/active.json': _simpleLottie(
          layerName: 'BurstShape',
          markers: <Object?>[
            <String, Object?>{'cm': 'burst_seg', 'tm': 10, 'dr': 25},
          ],
        ),
        's/sm_main.json': smMain,
        'states/sm_alt.json': smSecondary,
      });

      final DotLottieManifest? manifest = frontend.inspectDotLottie(zip);
      expect(manifest?.initialStateMachineId, equals('sm_main'));
      expect(manifest?.stateMachineIds, equals(<String>['sm_main', 'sm_alt']));

      final IrDocument doc = frontend.compileDotLottie(zip);
      expect(doc.stateMachines.length, equals(2));

      final IrStateMachine sm = doc.stateMachines.first;
      expect(sm.name, equals('sm_main'));
      expect(sm.inputs.length, equals(4));
      expect(sm.inputs[0].kind, equals(StateMachineInputKind.boolean));
      expect(sm.inputs[0].name, equals('is_hovered'));
      expect(sm.inputs[1].kind, equals(StateMachineInputKind.number));
      expect(sm.inputs[1].defaultNumber, closeTo(1.0, 1e-6));
      expect(
          sm.inputs[2].kind,
          equals(
              StateMachineInputKind.number)); // String mapped to numeric code
      expect(sm.inputs[2].name, equals('mode'));
      expect(sm.inputs[2].defaultNumber, equals(0.0)); // 'light' -> 0
      expect(sm.inputs[3].kind, equals(StateMachineInputKind.trigger));
      expect(sm.inputs[3].name, equals('burst'));

      final IrStateMachineLayer layer = sm.layers.single;
      // States: Entry(0), idle_state(1), hover_state(2), global_override(3), done_state(4)
      expect(layer.states.length, equals(5));
      expect(layer.states[0].kind, equals(StateKind.entry));
      expect(layer.states[1].kind, equals(StateKind.animation));
      expect(layer.states[1].name, equals('idle_state'));
      expect(layer.states[2].kind, equals(StateKind.animation));
      expect(layer.states[2].speed, closeTo(-2.0, 1e-5)); // Reverse * 2.0
      final IrAnimation hoverClip =
          doc.animations[layer.states[2].animationIndex!];
      expect(hoverClip.inPoint, equals(10.0));
      expect(hoverClip.outPoint, equals(35.0));
      expect(hoverClip.loopMode, equals(AnimationLoopMode.oneShot));
      expect(layer.states[3].kind, equals(StateKind.any));
      expect(layer.states[4].kind, equals(StateKind.exit));

      // Entry -> idle_state
      expect(
        layer.transitions.any(
          (IrStateTransition t) => t.fromStateIndex == 0 && t.toStateIndex == 1,
        ),
        isTrue,
      );
      // Tweened idle_state -> hover_state with Boolean guard + cubic easing
      final IrStateTransition idleToHover = layer.transitions.firstWhere(
        (IrStateTransition t) => t.fromStateIndex == 1 && t.toStateIndex == 2,
      );
      expect(idleToHover.durationSeconds, closeTo(0.25, 1e-5));
      expect(idleToHover.hasCubicEasing, isTrue);
      expect(idleToHover.easingX1, closeTo(0.42, 1e-5));
      expect(idleToHover.conditions.single.inputIndex, equals(0));
      expect(idleToHover.conditions.single.boolValue, isTrue);

      // OnComplete hover_state -> idle_state has exitTime = 1.0
      final IrStateTransition onCompleteTr = layer.transitions.firstWhere(
        (IrStateTransition t) => t.fromStateIndex == 2 && t.toStateIndex == 1,
      );
      expect(onCompleteTr.hasExitTime, isTrue);
      expect(onCompleteTr.exitTimeNormalized, closeTo(1.0, 1e-5));

      // Numeric + String guard hover_state -> done_state
      final IrStateTransition toDone = layer.transitions.firstWhere(
        (IrStateTransition t) => t.fromStateIndex == 2 && t.toStateIndex == 4,
      );
      expect(toDone.conditions.length, equals(2));
      expect(toDone.conditions[0].op, equals(ConditionOp.greaterThanOrEqual));
      expect(toDone.conditions[0].numberValue, closeTo(5.0, 1e-5));
      expect(toDone.conditions[1].inputIndex, equals(2)); // 'mode'
      expect(toDone.conditions[1].numberValue, equals(1.0)); // 'dark' -> 1.0

      // GlobalState -> hover_state on trigger 'burst'
      final IrStateTransition globalTr = layer.transitions.firstWhere(
        (IrStateTransition t) => t.fromStateIndex == 3 && t.toStateIndex == 2,
      );
      expect(globalTr.conditions.single.inputIndex, equals(3));

      // Pointer listeners (Enter, Exit, Down+Fire, Down+CustomEvent, Up, Move)
      expect(sm.listeners.length, equals(6));
      expect(
        sm.listeners.map((IrStateMachineListener l) => l.event).toSet(),
        containsAll(<PointerListenerEvent>[
          PointerListenerEvent.pointerEnter,
          PointerListenerEvent.pointerExit,
          PointerListenerEvent.pointerDown,
          PointerListenerEvent.pointerUp,
          PointerListenerEvent.pointerMove,
        ]),
      );
      final IrStateMachineListener customEvListener = sm.listeners.firstWhere(
        (IrStateMachineListener l) => l.fireEventName == 'button_pressed',
      );
      expect(customEvListener.event, equals(PointerListenerEvent.pointerDown));

      // Secondary state machine from `states/sm_alt.json` wired OnPointerDown trigger + listener
      final IrStateMachine smAlt = doc.stateMachines[1];
      expect(smAlt.name, equals('sm_alt'));
      expect(smAlt.listeners.single.event,
          equals(PointerListenerEvent.pointerDown));

      // Full VANIM codec roundtrip!
      final VectorAnimationData decoded = _roundTrip(doc);
      expect((decoded.flags & CodecFlags.hasStateMachines) != 0, isTrue);
      expect(decoded.stateMachines.length, equals(2));
      final StateMachineData rtSm = decoded.stateMachines.first;
      expect(decoded.stringAt(rtSm.nameId), equals('sm_main'));
      expect(rtSm.inputs.length, equals(4));
      expect(rtSm.layers.single.states.length, equals(5));
      expect(rtSm.layers.single.transitions.length, equals(5));
      expect(rtSm.listeners.length, equals(6));
      expect(
        rtSm.listeners.any(
          (StateMachineListenerData l) =>
              decoded.stringAt(l.fireEventNameId) == 'button_pressed',
        ),
        isTrue,
      );
    });
  });

  group('T5.3: Omitted image w/h probed via inspectEncodedImage', () {
    test(
        'probes true PNG dimensions for inline data URI and dotLottie archive images when w/h omitted',
        () {
      final Uint8List png320x180 = _makePng(320, 180);
      final Uint8List png48x96 = _makePng(48, 96);
      expect(png320x180.length, equals(45));
      expect(png48x96.length, equals(45));

      final Map<String, Object?> lottie = <String, Object?>{
        'v': '5.10.0',
        'fr': 30,
        'ip': 0,
        'op': 30,
        'w': 400,
        'h': 400,
        'nm': 'ImageProbeTest',
        'assets': <Object?>[
          // External archive image with both w and h omitted
          <String, Object?>{
            'id': 'img_ext',
            'u': 'i/',
            'p': 'photo.png',
            'e': 0,
          },
          // Inline data URI PNG with both w and h omitted
          <String, Object?>{
            'id': 'img_inline',
            'u': '',
            'p': 'data:image/png;base64,${base64Encode(png48x96)}',
            'e': 1,
          },
          // Explicit w/h still honored when provided
          <String, Object?>{
            'id': 'img_explicit',
            'w': 100,
            'h': 50,
            'u': 'i/',
            'p': 'photo.png',
            'e': 0,
          },
        ],
        'layers': <Object?>[
          <String, Object?>{
            'ddd': 0,
            'ind': 1,
            'ty': 2,
            'nm': 'ExtPhoto',
            'refId': 'img_ext',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 30,
          },
          <String, Object?>{
            'ddd': 0,
            'ind': 2,
            'ty': 2,
            'nm': 'InlinePhoto',
            'refId': 'img_inline',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 30,
          },
          <String, Object?>{
            'ddd': 0,
            'ind': 3,
            'ty': 2,
            'nm': 'ExplicitPhoto',
            'refId': 'img_explicit',
            'ks': _defaultKs(),
            'ip': 0,
            'op': 30,
          },
        ],
      };

      final Uint8List zip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '2',
          'animations': <Object?>[
            <String, Object?>{'id': 'probe'},
          ],
        },
        'a/probe.json': lottie,
        'i/photo.png': png320x180,
      });

      final IrDocument doc = frontend.compileDotLottie(zip);
      expect(doc.images.length, equals(3));

      final IrImageAsset ext = doc.images[0];
      expect(ext.format, equals(CodecImageFormat.png));
      expect(ext.width, equals(320));
      expect(ext.height, equals(180));

      final IrImageAsset inline = doc.images[1];
      expect(inline.format, equals(CodecImageFormat.png));
      expect(inline.width, equals(48));
      expect(inline.height, equals(96));

      final IrImageAsset explicit = doc.images[2];
      expect(explicit.width, equals(100));
      expect(explicit.height, equals(50));

      // Verify image nodes inherit probed dimensions (not hardcoded 64x64)
      final IrNode extNode = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'ExtPhoto');
      expect(extNode.imageWidth, equals(320.0));
      expect(extNode.imageHeight, equals(180.0));

      final IrNode inlineNode = doc.compositions.first.nodes
          .firstWhere((IrNode n) => n.name == 'InlinePhoto');
      expect(inlineNode.imageWidth, equals(48.0));
      expect(inlineNode.imageHeight, equals(96.0));
    });
  });

  group('T5.3: Corrupt ZIP and corrupt TGS error handling', () {
    test('throws FormatException on corrupt or truncated .lottie ZIP archives',
        () {
      // 1. Empty / random non-ZIP bytes
      expect(
        () => frontend.compileDotLottie(Uint8List(0)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () =>
            frontend.inspectDotLottie(Uint8List.fromList(<int>[1, 2, 3, 4, 5])),
        throwsA(isA<FormatException>()),
      );

      // 2. Valid ZIP local-file magic (PK\x03\x04) followed by truncated garbage
      final Uint8List truncatedZip = Uint8List.fromList(<int>[
        0x50,
        0x4B,
        0x03,
        0x04,
        0x14,
        0x00,
        0x00,
        0x00,
        0x08,
        0x00,
        0xFF,
      ]);
      expect(
        () => frontend.compileDotLottie(truncatedZip),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => frontend.inspectDotLottie(truncatedZip),
        throwsA(isA<FormatException>()),
      );

      // 3. Valid ZIP structure with corrupted JSON inside animation entry
      final Uint8List badJsonZip = _zipEntries(<String, Object>{
        'manifest.json': <String, Object?>{
          'version': '2',
          'animations': <Object?>[
            <String, Object?>{'id': 'broken'},
          ],
        },
        'a/broken.json': '{not valid json!!!',
      });
      expect(
        () => frontend.compileDotLottie(badJsonZip),
        throwsA(isA<FormatException>()),
      );

      // 4. Valid ZIP containing no animation JSON
      final Uint8List noAnimZip = _zipEntries(<String, Object>{
        'i/pic.png': _makePng(16, 16),
      });
      expect(
        () => frontend.compileDotLottie(noAnimZip),
        throwsA(isA<FormatException>()),
      );

      // 5. ZIP with corrupted deflate stream in compressed animation entry
      final Uint8List validZip = _zipEntries(<String, Object>{
        'a/big.json': jsonEncode(_simpleLottie(nm: 'A' * 512)),
      });
      final Uint8List corruptedDeflate = Uint8List.fromList(validZip);
      // Corrupt bytes inside the compressed local file payload (past 30B header + 10B filename)
      if (corruptedDeflate.length > 60) {
        for (int i = 45; i < 60; i++) {
          corruptedDeflate[i] ^= 0xFF;
        }
      }
      expect(
        () => frontend.compileDotLottie(corruptedDeflate),
        throwsA(isA<FormatException>()),
      );
    });

    test('throws FormatException on corrupt or truncated .tgs gzip payloads',
        () {
      // 1. Empty / missing gzip magic
      expect(
        () => frontend.compileTgs(Uint8List(0)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => frontend.compileTgs(Uint8List.fromList(utf8.encode('not gzip'))),
        throwsA(isA<FormatException>()),
      );

      // 2. Valid gzip magic (0x1F 0x8B) with truncated/corrupt deflate stream
      final Uint8List corruptGzip = Uint8List.fromList(<int>[
        0x1F,
        0x8B,
        0x08,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x03,
        0xFF,
        0xFE,
        0xFD,
      ]);
      expect(
        () => frontend.compileTgs(corruptGzip),
        throwsA(isA<FormatException>()),
      );

      // 3. Valid gzip containing invalid UTF-8 / non-JSON / JSON array
      final Uint8List gzipBadJson = Uint8List.fromList(
        GZipEncoder().encode(utf8.encode('[1, 2, 3]')),
      );
      expect(
        () => frontend.compileTgs(gzipBadJson),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
