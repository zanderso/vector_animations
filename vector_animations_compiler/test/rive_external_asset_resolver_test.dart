// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

const int _kPropCdnUuid = 359;
const int _kPropCdnBaseUrl = 362;

String _repoPath(String relative) {
  final String candidate = '../$relative';
  if (File(candidate).existsSync()) return candidate;
  return relative;
}

/// Builds a valid minimal PNG byte buffer with exact [width] and [height] in
/// its IHDR chunk plus the trailing IEND chunk so `image_size_getter` extracts
/// format and dimensions accurately.
Uint8List _minimalPng(int width, int height) {
  final Uint8List png = Uint8List(45);
  // PNG magic signature (8 bytes)
  png.setRange(0, 8, const <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  ]);
  final ByteData bd = ByteData.sublistView(png);
  // IHDR chunk: length(4) + type(4) + data(13) + crc(4) = 25 bytes (8..32)
  bd.setUint32(8, 13, Endian.big);
  png.setRange(12, 16, const <int>[0x49, 0x48, 0x44, 0x52]); // "IHDR"
  bd.setUint32(16, width, Endian.big);
  bd.setUint32(20, height, Endian.big);
  png[24] = 8; // bit depth
  png[25] = 6; // RGBA color type
  // IEND chunk: length(4) + "IEND"(4) + CRC(4) = 12 bytes (33..44)
  png.setRange(33, 45, const <int>[
    0x00, 0x00, 0x00, 0x00, // length = 0
    0x49, 0x45, 0x4E, 0x44, // "IEND"
    0xAE, 0x42, 0x60, 0x82, // CRC
  ]);
  return png;
}

/// Builds a minimal valid TrueType font (cmap format 4) so `_TtfMetrics`
/// parses glyph advances deterministically.
Uint8List _minimalTtf({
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

  final int segCount = sortedCps.length + 1;
  final int subLen = 14 + segCount * 8 + 2;
  final Uint8List cmap = Uint8List(12 + subLen);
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
  final ByteData outBd = ByteData.sublistView(out);
  outBd.setUint32(0, 0x00010000, Endian.big);
  outBd.setUint16(4, tables.length, Endian.big);
  int dataOff = dirSize;
  for (int i = 0; i < tables.length; i++) {
    final (int tag, Uint8List t) = tables[i];
    final int rec = 12 + i * 16;
    outBd.setUint32(rec, tag, Endian.big);
    outBd.setUint32(rec + 4, 0, Endian.big);
    outBd.setUint32(rec + 8, dataOff, Endian.big);
    outBd.setUint32(rec + 12, t.length, Endian.big);
    out.setRange(dataOff, dataOff + t.length, t);
    dataOff += (t.length + 3) & ~3;
  }
  return out;
}

Uint8List _minimalWav() => Uint8List.fromList(<int>[
      0x52, 0x49, 0x46, 0x46, // RIFF
      0x24, 0x00, 0x00, 0x00,
      0x57, 0x41, 0x56, 0x45, // WAVE
      0x66, 0x6D, 0x74, 0x20,
    ]);

Uint8List _minimalMp3() => Uint8List.fromList(<int>[
      0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // ID3v2
    ]);

Uint8List _minimalOgg() => Uint8List.fromList(<int>[
      0x4F, 0x67, 0x67, 0x53, 0x00, 0x02, 0x00, 0x00, // OggS
    ]);

Uint8List _minimalFlac() => Uint8List.fromList(<int>[
      0x66, 0x4C, 0x61, 0x43, 0x00, 0x00, 0x00, 0x22, // fLaC
    ]);

Uint8List _minimalM4a() => Uint8List.fromList(<int>[
      0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, // ....ftyp
      0x4D, 0x34, 0x41, 0x20,
    ]);

void main() {
  const RiveFrontend frontend = RiveFrontend();
  const CodecEmitter emitter = CodecEmitter();

  group('RiveFrontend externalAssetResolver', () {
    test(
      'resolves real corpus fixture rf_image_out_of_band.riv and preserves placeholder without resolver',
      () {
        final File fixture = File(
          _repoPath('test_corpus/rive/rf_image_out_of_band.riv'),
        );
        expect(fixture.existsSync(), isTrue);
        final Uint8List rivBytes = fixture.readAsBytesSync();

        // Without resolver: compiles cleanly with 1x1 4-byte placeholder image.
        final IrDocument unresolved = frontend.compile(rivBytes);
        expect(unresolved.images, hasLength(1));
        expect(unresolved.images.first.format, CodecImageFormat.rgba8888);
        expect(unresolved.images.first.width, 1);
        expect(unresolved.images.first.height, 1);
        expect(unresolved.images.first.bytes.length, 4);

        // With resolver returning null or empty bytes: keeps placeholder.
        final IrDocument nullResolved = frontend.compile(
          rivBytes,
          externalAssetResolver: (_) => null,
        );
        expect(nullResolved.images.first.bytes.length, 4);

        final IrDocument emptyResolved = frontend.compile(
          rivBytes,
          externalAssetResolver: (_) => Uint8List(0),
        );
        expect(emptyResolved.images.first.bytes.length, 4);

        // With resolver returning a real minimal PNG: populates exact format,
        // dimensions, and bytes.
        final Uint8List png = _minimalPng(64, 32);
        final List<RiveExternalAssetRequest> captured =
            <RiveExternalAssetRequest>[];
        final IrDocument resolved = frontend.compile(
          rivBytes,
          externalAssetResolver: (RiveExternalAssetRequest req) {
            captured.add(req);
            return png;
          },
        );

        expect(captured, hasLength(1));
        expect(captured.first.kind, RiveExternalAssetKind.image);
        expect(captured.first.name, isNotEmpty);
        expect(captured.first.name, '133-500x500.jpg');
        expect(captured.first.assetId, greaterThan(0));
        expect(captured.first.fileExtension, 'jpg');

        expect(resolved.images, hasLength(1));
        expect(resolved.images.first.format, CodecImageFormat.png);
        expect(resolved.images.first.width, 64);
        expect(resolved.images.first.height, 32);
        expect(resolved.images.first.bytes, orderedEquals(png));
        expect(resolved.images.first.name, '133-500x500.jpg');
      },
    );

    test(
      'formats 16-byte raw cdnUuid, string cdnUuid, cdnBaseUrl, and fileExtension',
      () {
        final Uint8List rawUuid16 = Uint8List.fromList(<int>[
          0x55, 0x0e, 0x84, 0x00, //
          0xe2, 0x9b,
          0x41, 0xd4,
          0xa7, 0x16,
          0x44, 0x66, 0x55, 0x44, 0x00, 0x00,
        ]);
        final RiveBinaryWriter w = RiveBinaryWriter()
          ..addObject(RiveTypeKey.backboard, <int, Object>{})
          ..addObject(RiveTypeKey.imageAsset, <int, Object>{
            RivePropKey.fileAssetId: 101,
            RivePropKey.fileAssetName: 'HeroBanner.PNG',
            _kPropCdnUuid: rawUuid16,
            _kPropCdnBaseUrl: 'https://cdn.example.com/rive',
          })
          ..addObject(RiveTypeKey.imageAsset, <int, Object>{
            RivePropKey.fileAssetId: 102,
            RivePropKey.fileAssetName: 'v1.0 final',
            _kPropCdnUuid: '11111111-2222-3333-4444-555555555555',
            _kPropCdnBaseUrl: '',
          })
          ..addObject(RiveTypeKey.imageAsset, <int, Object>{
            RivePropKey.fileAssetId: 103,
            RivePropKey.fileAssetName: '.hidden',
            _kPropCdnUuid: Uint8List(0),
          })
          ..addObject(RiveTypeKey.artboard, <int, Object>{
            RivePropKey.name: 'AB',
            RivePropKey.width: 100.0,
            RivePropKey.height: 100.0,
          });

        final List<RiveExternalAssetRequest> requests =
            <RiveExternalAssetRequest>[];
        final Uint8List png = _minimalPng(16, 12);
        final IrDocument doc = frontend.compile(
          w.toBytes(),
          externalAssetResolver: (RiveExternalAssetRequest req) {
            requests.add(req);
            return req.assetId == 101 ? png : null;
          },
        );

        expect(requests, hasLength(3));
        expect(requests[0].kind, RiveExternalAssetKind.image);
        expect(requests[0].assetId, 101);
        expect(requests[0].name, 'HeroBanner.PNG');
        expect(requests[0].cdnUuid, '550e8400-e29b-41d4-a716-446655440000');
        expect(requests[0].cdnBaseUrl, 'https://cdn.example.com/rive');
        expect(requests[0].fileExtension, 'png');

        expect(requests[1].assetId, 102);
        expect(requests[1].cdnUuid, '11111111-2222-3333-4444-555555555555');
        expect(requests[1].cdnBaseUrl, isNull);
        expect(requests[1].fileExtension, isNull);

        expect(requests[2].assetId, 103);
        expect(requests[2].cdnUuid, isNull);
        expect(requests[2].fileExtension, isNull);

        expect(doc.images, hasLength(3));
        expect(doc.images[0].format, CodecImageFormat.png);
        expect(doc.images[0].width, 16);
        expect(doc.images[0].height, 12);
        expect(doc.images[1].bytes.length, 4);
        expect(doc.images[2].bytes.length, 4);
      },
    );

    test(
      'resolves synthetic out-of-band FontAsset into doc.fonts with TTF metrics',
      () {
        final Uint8List ttf = _minimalTtf(
          unitsPerEm: 1000,
          codePointToAdvance: const <int, int>{
            0x41: 800, // 'A'
            0x42: 700, // 'B'
          },
        );
        final RiveBinaryWriter w = RiveBinaryWriter()
          ..addObject(RiveTypeKey.backboard, <int, Object>{})
          ..addObject(RiveTypeKey.fontAsset, <int, Object>{
            RivePropKey.fileAssetId: 7,
            RivePropKey.fileAssetName: 'OutOfBandInter.ttf',
            _kPropCdnBaseUrl: 'https://fonts.example.com',
          })
          ..addObject(RiveTypeKey.artboard, <int, Object>{
            RivePropKey.name: 'FontAB',
            RivePropKey.width: 200.0,
            RivePropKey.height: 100.0,
          })
          // 1: Text referencing out-of-band font asset 7
          ..addObject(RiveTypeKey.text, <int, Object>{
            RivePropKey.name: 'OobText',
            RivePropKey.parentId: 0,
          })
          // 2: TextStyle
          ..addObject(RiveTypeKey.textStyle, <int, Object>{
            RivePropKey.parentId: 1,
            RivePropKey.textStyleFontSize: 20.0,
            RivePropKey.textStyleFontAssetId: 7,
          })
          // 3: Fill
          ..addObject(RiveTypeKey.fill, <int, Object>{
            RivePropKey.parentId: 2,
            RivePropKey.paintIsVisible: 1,
          })
          // 4: SolidColor
          ..addObject(RiveTypeKey.solidColor, <int, Object>{
            RivePropKey.parentId: 3,
            RivePropKey.colorValue: const RiveColor(0xFFFFFFFF),
          })
          // 5: TextValueRun
          ..addObject(RiveTypeKey.textValueRun, <int, Object>{
            RivePropKey.parentId: 1,
            RivePropKey.textRunText: 'AB',
            RivePropKey.textRunStyleId: 2,
          });
        final Uint8List rivBytes = w.toBytes();

        // Returning null leaves font unresolved (existing fallback skips OOB text).
        final IrDocument unresolved = frontend.compile(
          rivBytes,
          externalAssetResolver: (_) => null,
        );
        expect(unresolved.fonts, isEmpty);
        expect(unresolved.textConfigs, isEmpty);

        // Returning TTF embeds font and enables rendering + TTF metric sizing.
        final List<RiveExternalAssetRequest> requests =
            <RiveExternalAssetRequest>[];
        final IrDocument resolved = frontend.compile(
          rivBytes,
          externalAssetResolver: (RiveExternalAssetRequest req) {
            requests.add(req);
            return ttf;
          },
        );
        expect(requests, hasLength(1));
        expect(requests.first.kind, RiveExternalAssetKind.font);
        expect(requests.first.assetId, 7);
        expect(requests.first.name, 'OutOfBandInter.ttf');
        expect(requests.first.fileExtension, 'ttf');
        expect(requests.first.cdnBaseUrl, 'https://fonts.example.com');

        expect(resolved.fonts, hasLength(1));
        expect(resolved.fonts.first.name, 'OutOfBandInter.ttf');
        expect(resolved.fonts.first.bytes, orderedEquals(ttf));
        expect(resolved.textConfigs, hasLength(1));
        expect(resolved.textConfigs.first.fontFamily, 'OutOfBandInter.ttf');
        expect(resolved.textConfigs.first.text, 'AB');
      },
    );

    test(
      'resolves synthetic out-of-band AudioAsset across formats and respects includeAudio: false',
      () {
        final Map<String, (Uint8List bytes, CodecAudioFormat fmt)> payloads =
            <String, (Uint8List, CodecAudioFormat)>{
          'clip.mp3': (_minimalMp3(), CodecAudioFormat.mp3),
          'clip.wav': (_minimalWav(), CodecAudioFormat.wav),
          'clip.ogg': (_minimalOgg(), CodecAudioFormat.ogg),
          'clip.flac': (_minimalFlac(), CodecAudioFormat.flac),
          'clip.m4a': (_minimalM4a(), CodecAudioFormat.m4a),
        };
        final RiveBinaryWriter w = RiveBinaryWriter()
          ..addObject(RiveTypeKey.backboard, <int, Object>{});
        int id = 10;
        for (final String name in payloads.keys) {
          w.addObject(RiveTypeKey.audioAsset, <int, Object>{
            RivePropKey.fileAssetId: id++,
            RivePropKey.fileAssetName: name,
          });
        }
        w
          ..addObject(RiveTypeKey.artboard, <int, Object>{
            RivePropKey.name: 'AudioAB',
            RivePropKey.width: 100.0,
            RivePropKey.height: 100.0,
          })
          ..addObject(RiveTypeKey.audioEvent, <int, Object>{
            RivePropKey.name: 'PlayMp3',
            RivePropKey.parentId: 0,
            RivePropKey.audioEventAssetId: 10,
          });
        final Uint8List rivBytes = w.toBytes();

        // includeAudio: false skips audio assets and never calls resolver.
        int callsWhenDisabled = 0;
        final IrDocument stripped = frontend.compile(
          rivBytes,
          includeAudio: false,
          externalAssetResolver: (_) {
            callsWhenDisabled++;
            return _minimalMp3();
          },
        );
        expect(callsWhenDisabled, 0);
        expect(stripped.audioAssets, isEmpty);
        expect(stripped.audioCues, isEmpty);

        // Returning null keeps external stubs (bytes == null, isExternal == true).
        final IrDocument unresolved = frontend.compile(
          rivBytes,
          externalAssetResolver: (_) => null,
        );
        expect(unresolved.audioAssets, hasLength(payloads.length));
        final VectorAnimationData unresolvedModel =
            emitter.lowerToModel(unresolved);
        for (final AudioAssetData a in unresolvedModel.audioAssets) {
          expect(a.isExternal, isTrue);
          expect(a.bytes, isNull);
        }

        // Returning audio bytes embeds all 5 formats with isExternal == false.
        final List<RiveExternalAssetRequest> requests =
            <RiveExternalAssetRequest>[];
        final IrDocument resolved = frontend.compile(
          rivBytes,
          externalAssetResolver: (RiveExternalAssetRequest req) {
            requests.add(req);
            return payloads[req.name]?.$1;
          },
        );
        expect(requests, hasLength(payloads.length));
        for (final RiveExternalAssetRequest req in requests) {
          expect(req.kind, RiveExternalAssetKind.audio);
        }

        final VectorAnimationData model = emitter.lowerToModel(resolved);
        expect(model.audioAssets, hasLength(payloads.length));
        final List<MapEntry<String, (Uint8List, CodecAudioFormat)>> entries =
            payloads.entries.toList();
        for (int i = 0; i < entries.length; i++) {
          final AudioAssetData a = model.audioAssets[i];
          expect(a.isExternal, isFalse);
          expect(a.format, entries[i].value.$2);
          expect(a.bytes, orderedEquals(entries[i].value.$1));
        }
        expect(resolved.audioCues, hasLength(1));
      },
    );

    test(
      'does not invoke externalAssetResolver for embedded assets, but does for empty FileAssetContents',
      () {
        final Uint8List embeddedPng = _minimalPng(8, 8);
        final Uint8List embeddedTtf = _minimalTtf(
          unitsPerEm: 1000,
          codePointToAdvance: const <int, int>{0x41: 600},
        );
        final Uint8List embeddedWav = _minimalWav();
        final Uint8List fallbackPng = _minimalPng(24, 16);

        final RiveBinaryWriter w = RiveBinaryWriter()
          ..addObject(RiveTypeKey.backboard, <int, Object>{})
          // Embedded image
          ..addObject(RiveTypeKey.imageAsset, <int, Object>{
            RivePropKey.fileAssetId: 1,
            RivePropKey.fileAssetName: 'embedded.png',
          })
          ..addObject(RiveTypeKey.fileAssetContents, <int, Object>{
            RivePropKey.fileAssetBytes: embeddedPng,
          })
          // Embedded font
          ..addObject(RiveTypeKey.fontAsset, <int, Object>{
            RivePropKey.fileAssetId: 2,
            RivePropKey.fileAssetName: 'embedded.ttf',
          })
          ..addObject(RiveTypeKey.fileAssetContents, <int, Object>{
            RivePropKey.fileAssetBytes: embeddedTtf,
          })
          // Embedded audio
          ..addObject(RiveTypeKey.audioAsset, <int, Object>{
            RivePropKey.fileAssetId: 3,
            RivePropKey.fileAssetName: 'embedded.wav',
          })
          ..addObject(RiveTypeKey.fileAssetContents, <int, Object>{
            RivePropKey.fileAssetBytes: embeddedWav,
          })
          // Image followed by empty FileAssetContents -> MUST invoke resolver
          ..addObject(RiveTypeKey.imageAsset, <int, Object>{
            RivePropKey.fileAssetId: 4,
            RivePropKey.fileAssetName: 'empty_contents.png',
          })
          ..addObject(RiveTypeKey.fileAssetContents, <int, Object>{
            RivePropKey.fileAssetBytes: Uint8List(0),
          })
          ..addObject(RiveTypeKey.artboard, <int, Object>{
            RivePropKey.name: 'MixedAB',
            RivePropKey.width: 100.0,
            RivePropKey.height: 100.0,
          });

        final List<RiveExternalAssetRequest> requests =
            <RiveExternalAssetRequest>[];
        final IrDocument doc = frontend.compile(
          w.toBytes(),
          externalAssetResolver: (RiveExternalAssetRequest req) {
            requests.add(req);
            return fallbackPng;
          },
        );

        expect(requests, hasLength(1));
        expect(requests.first.assetId, 4);
        expect(requests.first.name, 'empty_contents.png');

        expect(doc.images, hasLength(2));
        expect(doc.images[0].width, 8);
        expect(doc.images[0].height, 8);
        expect(doc.images[1].width, 24);
        expect(doc.images[1].height, 16);
        expect(doc.fonts, hasLength(1));
        expect(doc.audioAssets, hasLength(1));
        expect(doc.audioAssets.first.bytes, orderedEquals(embeddedWav));
      },
    );

    test(
      'flushes pending external assets before global DataBinding objects and at EOF',
      () {
        final Uint8List pngA = _minimalPng(10, 10);
        final Uint8List pngB = _minimalPng(20, 20);

        // Case 1: Out-of-band image followed by a global ViewModel before Artboard.
        final RiveBinaryWriter withVm = RiveBinaryWriter()
          ..addObject(RiveTypeKey.backboard, <int, Object>{})
          ..addObject(RiveTypeKey.imageAsset, <int, Object>{
            RivePropKey.fileAssetId: 1,
            RivePropKey.fileAssetName: 'before_vm.png',
          })
          ..addObject(435, <int, Object>{557: 'MyVM'})
          ..addObject(RiveTypeKey.artboard, <int, Object>{
            RivePropKey.name: 'AB',
            RivePropKey.width: 50.0,
            RivePropKey.height: 50.0,
          });
        final IrDocument docVm = frontend.compile(
          withVm.toBytes(),
          externalAssetResolver: (_) => pngA,
        );
        expect(docVm.images, hasLength(1));
        expect(docVm.images.first.width, 10);
        expect(docVm.viewModels, hasLength(1));

        // Case 2: Out-of-band image at EOF (no artboard).
        final RiveBinaryWriter eofOnly = RiveBinaryWriter()
          ..addObject(RiveTypeKey.backboard, <int, Object>{})
          ..addObject(RiveTypeKey.imageAsset, <int, Object>{
            RivePropKey.fileAssetId: 2,
            RivePropKey.fileAssetName: 'at_eof.png',
          });
        final IrDocument docEof = frontend.compile(
          eofOnly.toBytes(),
          externalAssetResolver: (_) => pngB,
        );
        expect(docEof.images, hasLength(1));
        expect(docEof.images.first.width, 20);
      },
    );

    test(
      'resolves only out-of-band audio entries in real corpus rf_ping_pong_audio_demo.riv',
      () {
        final File fixture = File(
          _repoPath('test_corpus/rive/rf_ping_pong_audio_demo.riv'),
        );
        if (!fixture.existsSync()) return;

        final List<RiveExternalAssetRequest> requests =
            <RiveExternalAssetRequest>[];
        final IrDocument doc = frontend.compile(
          fixture.readAsBytesSync(),
          externalAssetResolver: (RiveExternalAssetRequest req) {
            requests.add(req);
            return _minimalMp3();
          },
        );

        // Fixture has 1 embedded WAV + 2 out-of-band AudioAssets.
        expect(requests, hasLength(2));
        for (final RiveExternalAssetRequest req in requests) {
          expect(req.kind, RiveExternalAssetKind.audio);
          expect(req.name, isNotEmpty);
        }
        final VectorAnimationData model = emitter.lowerToModel(doc);
        expect(model.audioAssets, hasLength(3));
        for (final AudioAssetData a in model.audioAssets) {
          expect(a.isExternal, isFalse);
          expect(a.bytes, isNotNull);
        }
      },
    );
  });
}
