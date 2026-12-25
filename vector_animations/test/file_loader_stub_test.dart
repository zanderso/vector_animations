// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/src/widgets/file_loader_stub.dart';

void main() {
  group('FileAnimationLoader (web stub)', () {
    test('const and runtime constructors store file and cacheKey', () {
      const String constHandle = 'const_handle.vanim';
      const FileAnimationLoader constLoader = FileAnimationLoader(constHandle);
      expect(constLoader.file, equals(constHandle));
      expect(constLoader.cacheKey(null), equals(constHandle));
      expect(
        identical(constLoader, const FileAnimationLoader(constHandle)),
        isTrue,
      );

      const FileAnimationLoader constFromPath =
          FileAnimationLoader.fromPath('/tmp/demo.vanim');
      expect(constFromPath.file, equals('/tmp/demo.vanim'));
      expect(constFromPath.cacheKey(null), equals('/tmp/demo.vanim'));
      expect(
        identical(
          constFromPath,
          const FileAnimationLoader.fromPath('/tmp/demo.vanim'),
        ),
        isTrue,
      );

      final Object handle = Object();
      final FileAnimationLoader runtimeLoader = FileAnimationLoader(handle);
      expect(runtimeLoader.file, same(handle));
      expect(runtimeLoader.cacheKey(null), same(handle));

      final String runtimePath = Uri(path: '/tmp/demo.vanim').path;
      final FileAnimationLoader runtimeFromPath =
          FileAnimationLoader.fromPath(runtimePath);
      expect(runtimeFromPath.file, equals('/tmp/demo.vanim'));
      expect(runtimeFromPath.cacheKey(null), equals('/tmp/demo.vanim'));
    });

    test('loadBytes throws UnsupportedError mentioning dart:io', () async {
      const FileAnimationLoader loader =
          FileAnimationLoader.fromPath('/tmp/demo.vanim');
      await expectLater(
        loader.loadBytes(null),
        throwsA(
          isA<UnsupportedError>().having(
            (UnsupportedError e) => e.message,
            'message',
            contains('dart:io'),
          ),
        ),
      );
    });

    test('equality and hashCode compare underlying file', () {
      const FileAnimationLoader constFromHandle =
          FileAnimationLoader('a.vanim');
      const FileAnimationLoader constFromPath =
          FileAnimationLoader.fromPath('a.vanim');
      expect(constFromHandle, equals(constFromPath));
      expect(constFromHandle.hashCode, equals(constFromPath.hashCode));

      final String pathA = Uri(path: 'a.vanim').path;
      final String pathB = Uri(path: 'b.vanim').path;

      final FileAnimationLoader fromHandle = FileAnimationLoader(pathA);
      final FileAnimationLoader fromPath = FileAnimationLoader.fromPath(pathA);
      final FileAnimationLoader different = FileAnimationLoader(pathB);

      expect(fromHandle, equals(fromPath));
      expect(fromHandle.hashCode, equals(fromPath.hashCode));
      expect(fromHandle, isNot(equals(different)));
      expect(fromHandle == Object(), isFalse);
      expect(fromHandle, isNot(equals(pathA)));
    });
  });
}
