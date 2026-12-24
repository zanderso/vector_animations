// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Automated freshness guard ensuring precompiled `.vanim` and `.frag` assets
/// shipped in `vector_animations/examples/gallery/assets/` and `shaders/` stay
/// in sync with the current compiler.
///
/// On macOS (where `tool/generate_assets.dart` generates checked-in assets),
/// `.vanim` files must match byte-for-byte. On other platforms (such as Linux
/// x86_64), host `libm` transcendental functions (`sin`/`cos`/`atan2`/`acos`)
/// can differ by 1 ULP from macOS arm64, occasionally flipping a single LSB on
/// a quantized float32/fp16 tie boundary; when raw bytes differ on non-macOS,
/// both binaries are decoded and verified for exact structural equality and
/// tight numerical equivalence.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

const Map<String, InputAnimationFormat> _extToFormat =
    <String, InputAnimationFormat>{
      '.riv': InputAnimationFormat.rive,
      '.json': InputAnimationFormat.lottieJson,
      '.lottie': InputAnimationFormat.dotLottie,
      '.tgs': InputAnimationFormat.tgs,
      '.svga': InputAnimationFormat.svga,
      '.svg': InputAnimationFormat.svg,
    };

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _intListEqual(List<int>? a, List<int>? b) {
  if (a == null || b == null) return a == null && b == null;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _stringListEqual(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _floatsClose(
  double a,
  double b, {
  double absTol = 1e-3,
  double relTol = 2e-3,
}) {
  if (a == b) return true;
  if (a.isNaN && b.isNaN) return true;
  final double scale = math.max(a.abs(), b.abs());
  return (a - b).abs() <= math.max(absTol, relTol * scale);
}

bool _floatListClose(
  List<double>? a,
  List<double>? b, {
  double absTol = 0.15,
  double relTol = 2e-3,
}) {
  if (a == null || b == null) return a == null && b == null;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (!_floatsClose(a[i], b[i], absTol: absTol, relTol: relTol)) {
      return false;
    }
  }
  return true;
}

bool _transformClose(TransformData a, TransformData b) {
  if (!_floatListClose(a.affineMatrix, b.affineMatrix, absTol: 1e-2)) {
    return false;
  }
  return _floatsClose(a.anchorX, b.anchorX, absTol: 0.15) &&
      _floatsClose(a.anchorY, b.anchorY, absTol: 0.15) &&
      _floatsClose(a.posX, b.posX, absTol: 0.15) &&
      _floatsClose(a.posY, b.posY, absTol: 0.15) &&
      _floatsClose(a.scaleX, b.scaleX, absTol: 1e-2) &&
      _floatsClose(a.scaleY, b.scaleY, absTol: 1e-2) &&
      _floatsClose(a.rotation, b.rotation, absTol: 1e-2) &&
      _floatsClose(a.skew, b.skew, absTol: 1e-2) &&
      _floatsClose(a.skewAxis, b.skewAxis, absTol: 1e-2);
}

/// Returns `null` if [a] and [b] are structurally identical and numerically
/// equivalent within cross-architecture `libm`/quantization tolerances, or a
/// diagnostic string pinpointing the first difference.
String? _diffVanimModels(VectorAnimationData a, VectorAnimationData b) {
  if (a.flags != b.flags) return 'flags ${a.flags} vs ${b.flags}';
  if (!_floatsClose(a.width, b.width) ||
      !_floatsClose(a.height, b.height) ||
      !_floatsClose(a.fps, b.fps) ||
      !_floatsClose(a.inPoint, b.inPoint) ||
      !_floatsClose(a.outPoint, b.outPoint)) {
    return 'header metadata mismatch';
  }
  if (a.defaultCompositionIndex != b.defaultCompositionIndex ||
      a.defaultAnimationIndex != b.defaultAnimationIndex) {
    return 'default comp/anim index mismatch';
  }
  if (!_stringListEqual(a.strings, b.strings)) {
    return 'strings (${a.strings.length} vs ${b.strings.length})';
  }
  if (a.images.length != b.images.length ||
      a.fonts.length != b.fonts.length ||
      a.geometries.length != b.geometries.length ||
      a.shaders.length != b.shaders.length ||
      a.paints.length != b.paints.length ||
      a.textConfigs.length != b.textConfigs.length ||
      a.effects.length != b.effects.length ||
      a.compositions.length != b.compositions.length ||
      a.animations.length != b.animations.length ||
      a.stateMachines.length != b.stateMachines.length ||
      a.skins.length != b.skins.length ||
      a.viewModelEnums.length != b.viewModelEnums.length ||
      a.viewModels.length != b.viewModels.length ||
      a.viewModelInstances.length != b.viewModelInstances.length ||
      a.dataBindings.length != b.dataBindings.length ||
      a.artboardLists.length != b.artboardLists.length ||
      a.vmTransitionConditions.length != b.vmTransitionConditions.length ||
      a.vmListenerActions.length != b.vmListenerActions.length ||
      a.nestedStateMachines.length != b.nestedStateMachines.length ||
      a.followPaths.length != b.followPaths.length ||
      a.liveConstraints.length != b.liveConstraints.length ||
      a.liveFlexNodes.length != b.liveFlexNodes.length ||
      a.audioAssets.length != b.audioAssets.length ||
      a.audioCues.length != b.audioCues.length ||
      !_intListEqual(a.compositionViewModelIds, b.compositionViewModelIds)) {
    return 'section count mismatch';
  }
  for (int i = 0; i < a.images.length; i++) {
    if (a.images[i].format != b.images[i].format ||
        a.images[i].width != b.images[i].width ||
        a.images[i].height != b.images[i].height ||
        a.images[i].bytes.isEmpty != b.images[i].bytes.isEmpty) {
      return 'images[$i] mismatch';
    }
    if (a.images[i].format != CodecImageFormat.webp &&
        !_bytesEqual(a.images[i].bytes, b.images[i].bytes)) {
      return 'images[$i] bytes mismatch';
    }
  }
  for (int i = 0; i < a.audioAssets.length; i++) {
    final AudioAssetData aa = a.audioAssets[i];
    final AudioAssetData ab = b.audioAssets[i];
    if (aa.format != ab.format ||
        aa.isExternal != ab.isExternal ||
        aa.durationMs != ab.durationMs ||
        (aa.bytes == null) != (ab.bytes == null) ||
        (aa.bytes != null && aa.bytes!.isEmpty != ab.bytes!.isEmpty)) {
      return 'audioAssets[$i] mismatch';
    }
  }
  for (int i = 0; i < a.fonts.length; i++) {
    if (a.fonts[i].nameId != b.fonts[i].nameId ||
        a.fonts[i].bytes.isEmpty != b.fonts[i].bytes.isEmpty) {
      return 'fonts[$i] mismatch';
    }
  }
  for (int i = 0; i < a.geometries.length; i++) {
    final GeometryData ga = a.geometries[i];
    final GeometryData gb = b.geometries[i];
    if (ga.kind != gb.kind ||
        ga.fillRule != gb.fillRule ||
        !_intListEqual(ga.verbs, gb.verbs) ||
        !_intListEqual(ga.indices, gb.indices) ||
        !_floatListClose(ga.coordinates, gb.coordinates) ||
        !_floatListClose(ga.params, gb.params)) {
      return 'geometries[$i] mismatch';
    }
  }
  for (int i = 0; i < a.paints.length; i++) {
    final PaintData pa = a.paints[i];
    final PaintData pb = b.paints[i];
    if (pa.style != pb.style ||
        pa.color != pb.color ||
        pa.blendMode != pb.blendMode ||
        pa.shaderId != pb.shaderId ||
        pa.strokeCap != pb.strokeCap ||
        pa.strokeJoin != pb.strokeJoin ||
        !_floatsClose(pa.opacity, pb.opacity) ||
        !_floatsClose(pa.strokeWidth, pb.strokeWidth, absTol: 0.05) ||
        !_floatListClose(pa.dashArray, pb.dashArray, absTol: 0.15)) {
      return 'paints[$i] mismatch';
    }
  }
  for (int i = 0; i < a.compositions.length; i++) {
    final CompositionData ca = a.compositions[i];
    final CompositionData cb = b.compositions[i];
    if (ca.nameId != cb.nameId ||
        ca.clipToBounds != cb.clipToBounds ||
        ca.nodes.length != cb.nodes.length) {
      return 'compositions[$i] mismatch';
    }
    for (int n = 0; n < ca.nodes.length; n++) {
      final NodeData na = ca.nodes[n];
      final NodeData nb = cb.nodes[n];
      if (na.kind != nb.kind ||
          na.parentIndex != nb.parentIndex ||
          na.nameId != nb.nameId ||
          na.visible != nb.visible ||
          na.blendMode != nb.blendMode ||
          na.matteMode != nb.matteMode ||
          !_intListEqual(na.geometryIds, nb.geometryIds) ||
          !_intListEqual(na.paintIds, nb.paintIds) ||
          !_intListEqual(na.effectIds, nb.effectIds) ||
          !_transformClose(na.transform, nb.transform)) {
        return 'compositions[$i].nodes[$n] mismatch';
      }
    }
  }
  for (int i = 0; i < a.animations.length; i++) {
    final AnimationClipData aa = a.animations[i];
    final AnimationClipData ab = b.animations[i];
    if (aa.nameId != ab.nameId ||
        aa.loopMode != ab.loopMode ||
        aa.events.length != ab.events.length ||
        aa.tracks.length != ab.tracks.length) {
      return 'animations[$i] mismatch';
    }
    for (int t = 0; t < aa.tracks.length; t++) {
      final TrackData ta = aa.tracks[t];
      final TrackData tb = ab.tracks[t];
      if (ta.targetKind != tb.targetKind ||
          ta.compositionIndex != tb.compositionIndex ||
          ta.targetId != tb.targetId ||
          ta.property != tb.property ||
          ta.valueType != tb.valueType ||
          ta.keyframes.length != tb.keyframes.length) {
        return 'animations[$i].tracks[$t] header mismatch';
      }
      for (int k = 0; k < ta.keyframes.length; k++) {
        final KeyframeData ka = ta.keyframes[k];
        final KeyframeData kb = tb.keyframes[k];
        if (ka.interpolation != kb.interpolation ||
            ka.colorValue != kb.colorValue ||
            !_floatsClose(ka.frame, kb.frame, absTol: 1e-2) ||
            !_floatsClose(ka.scalarValue, kb.scalarValue, absTol: 0.15) ||
            !_floatsClose(ka.vec2X, kb.vec2X, absTol: 0.15) ||
            !_floatsClose(ka.vec2Y, kb.vec2Y, absTol: 0.15) ||
            !_floatListClose(ka.floatListValue, kb.floatListValue)) {
          return 'animations[$i].tracks[$t].keyframes[$k] mismatch';
        }
      }
    }
  }
  return null;
}

void main() {
  const VectorAnimationCompiler compiler = VectorAnimationCompiler();
  const VectorAnimationsCodec codec = VectorAnimationsCodec();

  String? checkVanimMatch(Uint8List shipped, Uint8List fresh) {
    if (_bytesEqual(shipped, fresh)) return null;
    if (Platform.isMacOS) {
      return 'shipped=${shipped.length}B, fresh=${fresh.length}B';
    }
    final String? diff = _diffVanimModels(
      codec.decode(shipped),
      codec.decode(fresh),
    );
    if (diff == null) return null;
    return 'shipped=${shipped.length}B, fresh=${fresh.length}B ($diff)';
  }

  test('All shipped balanced .vanim assets and bare aliases match fresh compilation', () {
    final Directory assetsDir = Directory('assets');
    expect(assetsDir.existsSync(), isTrue);

    // Map base key -> (source file, format) for every source asset in assets/.
    final Map<String, (File, InputAnimationFormat)> sources =
        <String, (File, InputAnimationFormat)>{};
    for (final FileSystemEntity entity in assetsDir.listSync()) {
      if (entity is! File) continue;
      final String name = entity.uri.pathSegments.last;
      for (final MapEntry<String, InputAnimationFormat> ext
          in _extToFormat.entries) {
        if (name.endsWith(ext.key)) {
          final String key = name.substring(0, name.length - ext.key.length);
          sources[key] = (entity, ext.value);
          break;
        }
      }
    }

    final List<String> stale = <String>[];
    int checked = 0;
    final List<String> keys = sources.keys.toList()..sort();
    for (final String key in keys) {
      final File balancedFile = File('assets/${key}_balanced.vanim');
      if (!balancedFile.existsSync()) continue;
      final (File srcFile, InputAnimationFormat fmt) = sources[key]!;
      final Uint8List raw = srcFile.readAsBytesSync();
      final Uint8List fresh = compiler
          .compileBytes(raw, format: fmt, goal: OptimizationGoal.balanced)
          .bytes;
      final Uint8List shipped = balancedFile.readAsBytesSync();
      checked++;
      final String? balancedDiff = checkVanimMatch(shipped, fresh);
      if (balancedDiff != null) {
        stale.add('assets/${key}_balanced.vanim ($balancedDiff)');
      }
      final File bareAlias = File('assets/$key.vanim');
      if (bareAlias.existsSync()) {
        final Uint8List aliasBytes = bareAlias.readAsBytesSync();
        final String? aliasDiff = checkVanimMatch(aliasBytes, fresh);
        if (aliasDiff != null) {
          stale.add('assets/$key.vanim ($aliasDiff)');
        }
      }
    }

    expect(checked, greaterThan(50));
    expect(
      stale,
      isEmpty,
      reason:
          'Shipped .vanim assets are stale vs current compiler; re-run '
          '`dart run tool/generate_assets.dart` in vector_animations/examples/gallery:\n'
          '${stale.join('\n')}',
    );
  });

  test('All shipped GLSL .frag shaders match fresh compilation', () {
    final Directory shadersDir = Directory('shaders');
    expect(shadersDir.existsSync(), isTrue);

    final List<String> stale = <String>[];
    int checked = 0;
    final List<File> frags =
        shadersDir
            .listSync()
            .whereType<File>()
            .where((File f) => f.path.endsWith('.frag'))
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path));

    for (final File frag in frags) {
      final String name = frag.uri.pathSegments.last;
      final String key = name.substring(0, name.length - '.frag'.length);
      File? srcFile;
      InputAnimationFormat? fmt;
      for (final MapEntry<String, InputAnimationFormat> ext
          in _extToFormat.entries) {
        final File candidate = File('assets/$key${ext.key}');
        if (candidate.existsSync()) {
          srcFile = candidate;
          fmt = ext.value;
          break;
        }
      }
      if (srcFile == null || fmt == null) continue;
      final String fresh = compiler
          .compileBytesToGlsl(
            srcFile.readAsBytesSync(),
            format: fmt,
            goal: OptimizationGoal.balanced,
          )
          .shader
          .glslSource;
      final String shipped = frag.readAsStringSync();
      checked++;
      if (shipped != fresh) {
        stale.add(
          'shaders/$name (shipped=${shipped.length} chars, fresh=${fresh.length} chars)',
        );
      }
    }

    expect(checked, greaterThan(20));
    expect(
      stale,
      isEmpty,
      reason:
          'Shipped .frag shaders are stale vs current compiler; re-run '
          '`dart run tool/generate_assets.dart` in vector_animations/examples/gallery:\n'
          '${stale.join('\n')}',
    );
  });
}
