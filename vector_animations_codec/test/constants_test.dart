// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:test/test.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

void main() {
  group('PathVerb.coordinateCount', () {
    test('returns expected coordinate count for every valid verb', () {
      expect(PathVerb.coordinateCount(PathVerb.moveTo), 2);
      expect(PathVerb.coordinateCount(PathVerb.lineTo), 2);
      expect(PathVerb.coordinateCount(PathVerb.quadTo), 4);
      expect(PathVerb.coordinateCount(PathVerb.cubicTo), 6);
      expect(PathVerb.coordinateCount(PathVerb.close), 0);
    });

    test('throws FormatException for unknown path verbs', () {
      expect(
        () => PathVerb.coordinateCount(-1),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => PathVerb.coordinateCount(99),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('CodecAudioFormat metadata', () {
    test('returns canonical extension for every CodecAudioFormat value', () {
      expect(CodecAudioFormat.mp3.extension, 'mp3');
      expect(CodecAudioFormat.wav.extension, 'wav');
      expect(CodecAudioFormat.ogg.extension, 'ogg');
      expect(CodecAudioFormat.flac.extension, 'flac');
      expect(CodecAudioFormat.m4a.extension, 'm4a');
      expect(CodecAudioFormat.unknown.extension, 'bin');
    });

    test('returns canonical IANA MIME type for every CodecAudioFormat value',
        () {
      expect(CodecAudioFormat.mp3.mimeType, 'audio/mpeg');
      expect(CodecAudioFormat.wav.mimeType, 'audio/wav');
      expect(CodecAudioFormat.ogg.mimeType, 'audio/ogg');
      expect(CodecAudioFormat.flac.mimeType, 'audio/flac');
      expect(CodecAudioFormat.m4a.mimeType, 'audio/mp4');
      expect(CodecAudioFormat.unknown.mimeType, 'application/octet-stream');
    });
  });
}
