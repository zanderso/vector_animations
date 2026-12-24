// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';

final class _MinimalBytesLoader extends AnimationBytesLoader {
  const _MinimalBytesLoader(this.bytes);

  final Uint8List bytes;

  @override
  Future<Uint8List> loadBytes(BuildContext? context) async => bytes;
}

final class _FakeAssetBundle extends CachingAssetBundle {
  _FakeAssetBundle(this.assets);

  final Map<String, Uint8List> assets;
  final List<String> requestedKeys = <String>[];

  @override
  Future<ByteData> load(String key) async {
    requestedKeys.add(key);
    final Uint8List? bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Unable to load asset: "$key".');
    }
    return ByteData.sublistView(bytes);
  }
}

void main() {
  group('AnimationBytesLoader base class', () {
    test('default cacheKey returns this', () async {
      final Uint8List data = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final _MinimalBytesLoader loader = _MinimalBytesLoader(data);
      expect(loader.cacheKey(null), same(loader));
      expect(await loader.loadBytes(null), equals(data));
    });
  });

  group('FileAnimationLoader', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('vanim_loader_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('loads bytes via File constructor and fromPath factory', () async {
      final Uint8List expected = Uint8List.fromList(<int>[86, 65, 78, 77, 42]);
      final File file = File('${tempDir.path}/sample.vanim')
        ..writeAsBytesSync(expected);

      final FileAnimationLoader byFile = FileAnimationLoader(file);
      final FileAnimationLoader byPath =
          FileAnimationLoader.fromPath(file.path);

      expect(await byFile.loadBytes(null), equals(expected));
      expect(await byPath.loadBytes(null), equals(expected));
      expect(byFile.cacheKey(null), equals(file.path));
      expect(byPath.cacheKey(null), equals(file.path));
    });

    test('throws FileSystemException for missing file', () async {
      final File missing = File('${tempDir.path}/does_not_exist.vanim');
      final FileAnimationLoader loader = FileAnimationLoader(missing);
      await expectLater(
        loader.loadBytes(null),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('equality and hashCode compare file paths', () {
      final File f1 = File('${tempDir.path}/a.vanim');
      final File f2 = File('${tempDir.path}/a.vanim');
      final File f3 = File('${tempDir.path}/b.vanim');

      final FileAnimationLoader a1 = FileAnimationLoader(f1);
      final FileAnimationLoader a2 = FileAnimationLoader.fromPath(f2.path);
      final FileAnimationLoader b = FileAnimationLoader(f3);

      expect(a1, equals(a2));
      expect(a1.hashCode, equals(a2.hashCode));
      expect(a1, isNot(equals(b)));
      expect(a1 == Object(), isFalse);
    });
  });

  group('AssetAnimationLoader', () {
    test('loads bytes from explicit AssetBundle and resolves packageName',
        () async {
      final Uint8List plainBytes = Uint8List.fromList(<int>[10, 20, 30]);
      final Uint8List pkgBytes = Uint8List.fromList(<int>[40, 50, 60]);
      final _FakeAssetBundle bundle = _FakeAssetBundle(<String, Uint8List>{
        'assets/hero.vanim': plainBytes,
        'packages/my_pkg/assets/icon.vanim': pkgBytes,
      });

      final AssetAnimationLoader plainLoader = AssetAnimationLoader(
        'assets/hero.vanim',
        assetBundle: bundle,
      );
      final AssetAnimationLoader pkgLoader = AssetAnimationLoader(
        'assets/icon.vanim',
        packageName: 'my_pkg',
        assetBundle: bundle,
      );

      expect(plainLoader.cacheKey(null), equals((bundle, 'assets/hero.vanim')));
      expect(
        pkgLoader.cacheKey(null),
        equals((bundle, 'packages/my_pkg/assets/icon.vanim')),
      );
      expect(await plainLoader.loadBytes(null), equals(plainBytes));
      expect(await pkgLoader.loadBytes(null), equals(pkgBytes));
      expect(
        bundle.requestedKeys,
        equals(<String>[
          'assets/hero.vanim',
          'packages/my_pkg/assets/icon.vanim',
        ]),
      );
    });

    testWidgets('uses DefaultAssetBundle.of(context) when assetBundle is null',
        (WidgetTester tester) async {
      final Uint8List expected = Uint8List.fromList(<int>[7, 8, 9, 10]);
      final _FakeAssetBundle bundle = _FakeAssetBundle(<String, Uint8List>{
        'assets/contextual.vanim': expected,
      });
      late BuildContext capturedContext;

      await tester.pumpWidget(
        DefaultAssetBundle(
          bundle: bundle,
          child: Builder(
            builder: (BuildContext context) {
              capturedContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      const AssetAnimationLoader loader =
          AssetAnimationLoader('assets/contextual.vanim');
      final Uint8List loaded = await loader.loadBytes(capturedContext);
      expect(loaded, equals(expected));
      expect(bundle.requestedKeys, equals(<String>['assets/contextual.vanim']));
    });

    test('falls back to rootBundle when both context and assetBundle are null',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const AssetAnimationLoader missing =
          AssetAnimationLoader('assets/definitely_missing_12345.vanim');
      await expectLater(
        missing.loadBytes(null),
        throwsA(isA<FlutterError>()),
      );
    });

    test('equality and hashCode cover assetName, packageName, and assetBundle',
        () {
      final _FakeAssetBundle bundle1 =
          _FakeAssetBundle(const <String, Uint8List>{});
      final _FakeAssetBundle bundle2 =
          _FakeAssetBundle(const <String, Uint8List>{});

      final AssetAnimationLoader a = AssetAnimationLoader(
        'assets/a.vanim',
        packageName: 'pkg1',
        assetBundle: bundle1,
      );
      final AssetAnimationLoader aCopy = AssetAnimationLoader(
        'assets/a.vanim',
        packageName: 'pkg1',
        assetBundle: bundle1,
      );
      final AssetAnimationLoader diffName = AssetAnimationLoader(
        'assets/b.vanim',
        packageName: 'pkg1',
        assetBundle: bundle1,
      );
      final AssetAnimationLoader diffPkg = AssetAnimationLoader(
        'assets/a.vanim',
        packageName: 'pkg2',
        assetBundle: bundle1,
      );
      final AssetAnimationLoader diffBundle = AssetAnimationLoader(
        'assets/a.vanim',
        packageName: 'pkg1',
        assetBundle: bundle2,
      );

      expect(a, equals(aCopy));
      expect(a.hashCode, equals(aCopy.hashCode));
      expect(a, isNot(equals(diffName)));
      expect(a, isNot(equals(diffPkg)));
      expect(a, isNot(equals(diffBundle)));
      expect(a == Object(), isFalse);
    });

    testWidgets(
        'cacheKey differs for distinct AssetBundles and matches for identical bundle+path',
        (WidgetTester tester) async {
      final _FakeAssetBundle bundle1 =
          _FakeAssetBundle(const <String, Uint8List>{});
      final _FakeAssetBundle bundle2 =
          _FakeAssetBundle(const <String, Uint8List>{});

      final AssetAnimationLoader explicit1a =
          AssetAnimationLoader('assets/same.vanim', assetBundle: bundle1);
      final AssetAnimationLoader explicit1b =
          AssetAnimationLoader('assets/same.vanim', assetBundle: bundle1);
      final AssetAnimationLoader explicit2 =
          AssetAnimationLoader('assets/same.vanim', assetBundle: bundle2);

      expect(explicit1a.cacheKey(null), equals(explicit1b.cacheKey(null)));
      expect(
        explicit1a.cacheKey(null).hashCode,
        equals(explicit1b.cacheKey(null).hashCode),
      );
      expect(
          explicit1a.cacheKey(null), isNot(equals(explicit2.cacheKey(null))));

      late BuildContext ctx1;
      late BuildContext ctx2;
      await tester.pumpWidget(
        Column(
          children: <Widget>[
            DefaultAssetBundle(
              bundle: bundle1,
              child: Builder(
                builder: (BuildContext context) {
                  ctx1 = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
            DefaultAssetBundle(
              bundle: bundle2,
              child: Builder(
                builder: (BuildContext context) {
                  ctx2 = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ],
        ),
      );

      const AssetAnimationLoader contextual =
          AssetAnimationLoader('assets/same.vanim');
      expect(contextual.cacheKey(ctx1), equals(explicit1a.cacheKey(null)));
      expect(
          contextual.cacheKey(ctx1), isNot(equals(contextual.cacheKey(ctx2))));
      expect(
        contextual.cacheKey(null),
        equals((rootBundle, 'assets/same.vanim')),
      );
    });
  });

  group('MemoryAnimationLoader', () {
    test('loads bytes, computes cacheKey, and implements equality & hashCode',
        () async {
      final Uint8List bytes1 = Uint8List.fromList(<int>[1, 2, 3]);
      final Uint8List bytes2 = Uint8List.fromList(<int>[1, 2, 3]);

      final MemoryAnimationLoader noKeyA = MemoryAnimationLoader(bytes1);
      final MemoryAnimationLoader noKeyASame = MemoryAnimationLoader(bytes1);
      final MemoryAnimationLoader noKeyB = MemoryAnimationLoader(bytes2);

      expect(await noKeyA.loadBytes(null), same(bytes1));
      expect(noKeyA.cacheKey(null), same(noKeyA));
      expect(noKeyA.cacheKey(null), equals(noKeyASame.cacheKey(null)));
      expect(
        noKeyA.cacheKey(null).hashCode,
        equals(noKeyASame.cacheKey(null).hashCode),
      );
      expect(noKeyA.cacheKey(null), isNot(equals(noKeyB.cacheKey(null))));
      expect(noKeyA, equals(noKeyASame));
      expect(noKeyA.hashCode, equals(noKeyASame.hashCode));
      expect(noKeyA, isNot(equals(noKeyB)));
      expect(noKeyA == Object(), isFalse);

      // Unkeyed loader cacheKey must never collide with an explicit int key,
      // even when the int equals identityHashCode(bytes).
      final MemoryAnimationLoader explicitIntKey =
          MemoryAnimationLoader(bytes1, key: identityHashCode(bytes1));
      expect(
          noKeyA.cacheKey(null), isNot(equals(explicitIntKey.cacheKey(null))));
      expect(noKeyA, isNot(equals(explicitIntKey)));
      expect(explicitIntKey, isNot(equals(noKeyA)));

      final Map<Object, String> cache = <Object, String>{
        noKeyA.cacheKey(null): 'unkeyed',
        explicitIntKey.cacheKey(null): 'explicit-int',
      };
      expect(cache, hasLength(2));
      expect(cache[noKeyASame.cacheKey(null)], equals('unkeyed'));
      expect(cache[identityHashCode(bytes1)], equals('explicit-int'));

      final MemoryAnimationLoader keyedA =
          MemoryAnimationLoader(bytes1, key: 'cache-id-1');
      final MemoryAnimationLoader keyedASameKey =
          MemoryAnimationLoader(bytes2, key: 'cache-id-1');
      final MemoryAnimationLoader keyedB =
          MemoryAnimationLoader(bytes1, key: 'cache-id-2');

      expect(keyedA.cacheKey(null), equals('cache-id-1'));
      expect(keyedA, equals(keyedASameKey));
      expect(keyedA.hashCode, equals(keyedASameKey.hashCode));
      expect(keyedA, isNot(equals(keyedB)));
    });
  });
}
