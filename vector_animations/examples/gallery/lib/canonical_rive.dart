// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// ignore_for_file: deprecated_member_use

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:rive/rive.dart' as rive;

/// Initializes Rive's native C++ runtime (`rive_native`).
Future<void> initCanonicalRive() async {
  await rive.RiveNative.init();
}

/// Returns [rive.Factory.rive] in live app runs (full hardware Rive Renderer
/// with Vector Feathering, Layouts, N-Slicing, and Data Binding) and falls back
/// automatically to [rive.Factory.flutter] in headless `flutter test` where
/// no native GPU render texture context is attached.
rive.Factory canonicalRiveFactory({bool preferRiveRenderer = true}) {
  if (preferRiveRenderer && rive.Factory.rive.isSupported) {
    return rive.Factory.rive;
  }
  return rive.Factory.flutter;
}

/// Returns true if [bytes] is a Rive v7 file containing at least one
/// handle-less `Joystick` (`typeKey = 148`, missing `prop 313`).
bool hasUnboundCanonicalJoystick(Uint8List bytes) =>
    !identical(_injectVirtualJoystickHandles(bytes), bytes);

/// Decodes a `.riv` file using `rive 0.14+` (`rive_native`), optionally
/// supplying an out-of-band image buffer for referenced `ImageAsset`s while
/// letting the C++ runtime decode embedded assets natively.
///
/// When [injectVirtualJoystickHandles] is true, any `Joystick`
/// (`typeKey = 148`) without an authored `handleSourceId` (`prop 313`) receives
/// a zero-overhead virtual handle `Node` (`__va_joy_handle_<n>`) so
/// [setCanonicalJoystickPosition] can steer it natively through C++
/// `Joystick::update()` + `Joystick::apply()` on both `Factory.rive` and
/// `Factory.flutter`.
Future<rive.File?> decodeCanonicalRiveFile(
  Uint8List bytes, {
  required rive.Factory factory,
  Uint8List? outOfBandImageBytes,
  Uint8List? outOfBandFontBytes,
  bool injectVirtualJoystickHandles = false,
}) async {
  await initCanonicalRive();
  final Uint8List effectiveBytes = injectVirtualJoystickHandles
      ? _injectVirtualJoystickHandles(bytes)
      : bytes;
  rive.RenderImage? oobImage;
  if (outOfBandImageBytes != null && outOfBandImageBytes.isNotEmpty) {
    oobImage = await factory.decodeImage(outOfBandImageBytes);
  }
  rive.Font? oobFont;
  if (outOfBandFontBytes != null && outOfBandFontBytes.isNotEmpty) {
    oobFont = await factory.decodeFont(outOfBandFontBytes);
  }
  return rive.File.decode(
    effectiveBytes,
    riveFactory: factory,
    assetLoader: (rive.FileAsset asset, Uint8List? embeddedBytes) =>
        _tryLoadCanonicalAsset(asset, embeddedBytes, oobImage, oobFont),
  );
}

bool _tryLoadCanonicalAsset(
  rive.FileAsset asset,
  Uint8List? embeddedBytes,
  rive.RenderImage? oobImage,
  rive.Font? oobFont,
) {
  // Suppress audio playback in Canonical Rive previews: the gallery plays
  // embedded audio exclusively for VANIM animations via `flutter_soloud`.
  if (asset is rive.AudioAsset) return true;
  if (embeddedBytes != null && embeddedBytes.isNotEmpty) return false;
  if (oobImage != null && asset is rive.ImageAsset) {
    return asset.renderImage(oobImage);
  }
  if (oobFont != null && asset is rive.FontAsset) {
    return asset.font(oobFont);
  }
  return false;
}

/// Instantiates the default [rive.ViewModelInstance] for [artboard] (if the
/// artboard uses Data Binding) and binds it to both [artboard] and [sm].
rive.ViewModelInstance? bindDefaultViewModel(
  rive.File file,
  rive.Artboard artboard, {
  rive.StateMachine? sm,
}) {
  final rive.ViewModel? vm = file.defaultArtboardViewModel(artboard);
  if (vm == null) return null;
  final rive.ViewModelInstance? vmi = vm.createDefaultInstance();
  vm.dispose();
  if (vmi != null) {
    artboard.bindViewModelInstance(vmi);
    sm?.bindViewModelInstance(vmi);
  }
  return vmi;
}

T? _findViewModelProperty<T>(
  rive.ViewModelInstance? vmi,
  String name,
  ({rive.DataType type, T? Function(rive.ViewModelInstance, String) read})
  spec, {
  int depth = 0,
}) {
  if (vmi == null || depth > 3) return null;
  final T? direct = spec.read(vmi, name);
  if (direct != null) return direct;
  final String lower = name.toLowerCase();
  for (final rive.ViewModelProperty prop in vmi.properties) {
    if (prop.type == spec.type && prop.name.toLowerCase() == lower) {
      return spec.read(vmi, prop.name);
    }
    if (prop.type == rive.DataType.viewModel) {
      final T? nested = _findViewModelProperty<T>(
        vmi.viewModel(prop.name),
        name,
        spec,
        depth: depth + 1,
      );
      if (nested != null) return nested;
    }
  }
  return null;
}

/// Recursively locates a ViewModel trigger property matching [name] (exact or
/// case-insensitive).
rive.ViewModelInstanceTrigger? findViewModelTrigger(
  rive.ViewModelInstance? vmi,
  String name, {
  int depth = 0,
}) => _findViewModelProperty<rive.ViewModelInstanceTrigger>(vmi, name, (
  type: rive.DataType.trigger,
  read: (rive.ViewModelInstance inst, String key) => inst.trigger(key),
), depth: depth);

/// Recursively locates a ViewModel boolean property matching [name].
rive.ViewModelInstanceBoolean? findViewModelBoolean(
  rive.ViewModelInstance? vmi,
  String name, {
  int depth = 0,
}) => _findViewModelProperty<rive.ViewModelInstanceBoolean>(vmi, name, (
  type: rive.DataType.boolean,
  read: (rive.ViewModelInstance inst, String key) => inst.boolean(key),
), depth: depth);

/// Recursively locates a ViewModel number property matching [name].
rive.ViewModelInstanceNumber? findViewModelNumber(
  rive.ViewModelInstance? vmi,
  String name, {
  int depth = 0,
}) => _findViewModelProperty<rive.ViewModelInstanceNumber>(vmi, name, (
  type: rive.DataType.number,
  read: (rive.ViewModelInstance inst, String key) => inst.number(key),
), depth: depth);

/// Descriptor for a discoverable property on a canonical Rive
/// [rive.ViewModelInstance] (including nested child ViewModels).
final class CanonicalViewModelProp {
  const CanonicalViewModelProp({
    required this.path,
    required this.name,
    required this.type,
    required this.instance,
    this.enumValues = const <String>[],
  });

  /// Slash-delimited path (e.g. `Button/Pressed` or `Item_Selection`).
  final String path;

  /// Leaf property name on [instance].
  final String name;

  /// Rive [rive.DataType] of this property.
  final rive.DataType type;

  /// Owning [rive.ViewModelInstance] on which [name] lives.
  final rive.ViewModelInstance instance;

  /// Available enum values when [type] is [rive.DataType.enumType].
  final List<String> enumValues;
}

/// Collects interactive ViewModel properties (triggers, enums, booleans,
/// numbers) from [vmi] and its nested ViewModels up to [maxDepth].
List<CanonicalViewModelProp> collectViewModelProperties(
  rive.File file,
  rive.ViewModelInstance? vmi, {
  int maxDepth = 2,
}) {
  if (vmi == null) return const <CanonicalViewModelProp>[];
  final Map<String, List<String>> enumsByName = <String, List<String>>{
    for (final rive.DataEnum e in file.enums) e.name: e.values,
  };
  return _collectViewModelPropsRecursive(vmi, '', maxDepth, enumsByName);
}

List<CanonicalViewModelProp> _collectViewModelPropsRecursive(
  rive.ViewModelInstance cur,
  String prefix,
  int remainingDepth,
  Map<String, List<String>> enumsByName,
) {
  final List<CanonicalViewModelProp> out = <CanonicalViewModelProp>[];
  for (final rive.ViewModelProperty prop in cur.properties) {
    final String fullPath = prefix.isEmpty ? prop.name : '$prefix/${prop.name}';
    switch (prop.type) {
      case rive.DataType.trigger:
      case rive.DataType.boolean:
      case rive.DataType.number:
        out.add(
          CanonicalViewModelProp(
            path: fullPath,
            name: prop.name,
            type: prop.type,
            instance: cur,
          ),
        );
      case rive.DataType.enumType:
        final rive.ViewModelInstanceEnum? eProp = cur.enumerator(prop.name);
        final List<String> opts = eProp != null
            ? (enumsByName[eProp.enumType] ?? const <String>[])
            : const <String>[];
        out.add(
          CanonicalViewModelProp(
            path: fullPath,
            name: prop.name,
            type: prop.type,
            instance: cur,
            enumValues: opts,
          ),
        );
      case rive.DataType.viewModel:
        if (remainingDepth <= 0) break;
        final rive.ViewModelInstance? child = cur.viewModel(prop.name);
        if (child != null) {
          out.addAll(
            _collectViewModelPropsRecursive(
              child,
              fullPath,
              remainingDepth - 1,
              enumsByName,
            ),
          );
        }
      default:
        break;
    }
  }
  return out;
}

/// Advances [artboard] by [seconds] and runs its layout/component update pass
/// (`Artboard.updatePass`), which `rive_native`'s `Artboard.advance` does not
/// invoke automatically.
void advanceCanonicalArtboard(rive.Artboard artboard, [double seconds = 0.0]) {
  artboard.advance(seconds);
  // ignore: invalid_use_of_internal_member
  artboard.updatePass();
}

/// Steers the [joystickIndex]-th virtual joystick handle injected by
/// [decodeCanonicalRiveFile] to normalized `([-1, 1], [-1, 1])` coordinates and
/// triggers `Artboard.updatePass()`, causing C++ `Joystick::update()` +
/// `Joystick::apply()` to evaluate the rigged joystick natively.
bool setCanonicalJoystickPosition(
  rive.Artboard artboard,
  int joystickIndex,
  double x,
  double y,
) {
  final rive.Component? handle = artboard.component(
    '__va_joy_handle_$joystickIndex',
  );
  if (handle == null) return false;
  final double cx = x.clamp(-1.0, 1.0);
  final double cy = y.clamp(-1.0, 1.0);
  // Toggle by a tiny epsilon before assigning the exact target so C++
  // `Node::x`/`y` always marks `ComponentDirt::Transform` dirty even when the
  // user holds a steady position while a background animation runs.
  handle.x = cx + (cx >= 0.0 ? -1e-5 : 1e-5);
  handle.x = cx;
  handle.y = cy + (cy >= 0.0 ? -1e-5 : 1e-5);
  handle.y = cy;
  advanceCanonicalArtboard(artboard, 0.0);
  return true;
}

typedef _JoystickPatch = ({
  int objStart,
  int objEnd,
  int insertOffset,
  int handleObjIdx,
  int joyIdx,
  List<int> preservedPropBytes,
});

typedef _PendingJoystick = ({
  int objStart,
  int objEnd,
  int joyIdx,
  List<int> preservedPropBytes,
});

const Set<int> _kOverriddenJoystickProps = <int>{
  303,
  304,
  305,
  306,
  307,
  308,
  313,
};

({int value, int nextPos}) _readRivVarUint(Uint8List bytes, int startPos) {
  int pos = startPos;
  int res = 0;
  int shift = 0;
  while (pos < bytes.length) {
    final int b = bytes[pos++];
    res |= (b & 0x7F) << shift;
    if ((b & 0x80) == 0) break;
    shift += 7;
  }
  return (value: res, nextPos: pos);
}

void _writeRivVarUint(BytesBuilder out, int value) {
  int n = value;
  while (true) {
    int byte = n & 0x7F;
    n >>= 7;
    if (n != 0) byte |= 0x80;
    out.addByte(byte);
    if (n == 0) break;
  }
}

void _writeRivFloat32(BytesBuilder out, double value) {
  final ByteData bd = ByteData(4)..setFloat32(0, value, Endian.little);
  out.add(bd.buffer.asUint8List());
}

({int pos, Map<int, int> tocTypes})? _parseRivHeaderAndToc(Uint8List bytes) {
  if (bytes.length < 8 ||
      bytes[0] != 0x52 ||
      bytes[1] != 0x49 ||
      bytes[2] != 0x56 ||
      bytes[3] != 0x45) {
    return null;
  }

  final ({int value, int nextPos}) major = _readRivVarUint(bytes, 4);
  final ({int value, int nextPos}) minor = _readRivVarUint(
    bytes,
    major.nextPos,
  );
  int pos = _readRivVarUint(bytes, minor.nextPos).nextPos;
  if (major.value != 7) return null;

  final List<int> tocKeys = <int>[];
  while (pos < bytes.length) {
    final ({int value, int nextPos}) k = _readRivVarUint(bytes, pos);
    pos = k.nextPos;
    if (k.value == 0) break;
    tocKeys.add(k.value);
  }

  final Map<int, int> tocTypes = <int, int>{};
  int curWord = 0;
  int curBit = 8;
  for (final int k in tocKeys) {
    if (curBit == 8) {
      if (pos + 4 > bytes.length) return null;
      curWord =
          bytes[pos] |
          (bytes[pos + 1] << 8) |
          (bytes[pos + 2] << 16) |
          (bytes[pos + 3] << 24);
      pos += 4;
      curBit = 0;
    }
    tocTypes[k] = (curWord >> curBit) & 0x03;
    curBit += 2;
  }
  return (pos: pos, tocTypes: tocTypes);
}

({int objEnd, bool isNonArtboard, bool hasHandleSource, List<int> keptProps})?
_scanRivObjectProperties(
  Uint8List bytes,
  int startPos,
  int typeKey,
  Map<int, int> tocTypes,
) {
  int pos = startPos;
  bool hasParentId = false;
  bool hasHandleSource = false;
  final List<int> keptProps = <int>[];

  while (pos < bytes.length) {
    final int propStart = pos;
    final ({int value, int nextPos}) pkRead = _readRivVarUint(bytes, pos);
    final int pk = pkRead.value;
    pos = pkRead.nextPos;
    if (pk == 0) break;
    switch (pk) {
      case 5:
        hasParentId = true;
      case 313:
        hasHandleSource = true;
    }

    switch (_rivKnownBackingType(pk) ?? tocTypes[pk] ?? 0) {
      case 0:
        pos = _readRivVarUint(bytes, pos).nextPos;
      case 1:
        final ({int value, int nextPos}) lenRead = _readRivVarUint(bytes, pos);
        pos = lenRead.nextPos + lenRead.value;
      case 2 || 3:
        pos += 4;
    }
    if (pos > bytes.length) return null;

    if (typeKey == 148 && !_kOverriddenJoystickProps.contains(pk)) {
      keptProps.addAll(bytes.sublist(propStart, pos));
    }
  }
  final bool isNonArtboard =
      !hasParentId && (typeKey == 533 || (typeKey >= 433 && typeKey <= 455));
  return (
    objEnd: pos,
    isNonArtboard: isNonArtboard,
    hasHandleSource: hasHandleSource,
    keptProps: keptProps,
  );
}

List<_JoystickPatch> _flushPendingArtboardJoysticks(
  List<_PendingJoystick> pending,
  int insertOffset,
  int abObjCount,
) {
  final List<_JoystickPatch> flushed = <_JoystickPatch>[
    for (int i = 0; i < pending.length; i++)
      (
        objStart: pending[i].objStart,
        objEnd: pending[i].objEnd,
        insertOffset: insertOffset,
        handleObjIdx: abObjCount + i,
        joyIdx: pending[i].joyIdx,
        preservedPropBytes: pending[i].preservedPropBytes,
      ),
  ];
  pending.clear();
  return flushed;
}

List<_JoystickPatch>? _collectUnboundJoystickPatches(
  Uint8List bytes,
  int startPos,
  Map<int, int> tocTypes,
) {
  final List<_JoystickPatch> patches = <_JoystickPatch>[];
  final List<_PendingJoystick> pendingAbJoys = <_PendingJoystick>[];
  bool inArtboardScene = false;
  int abObjCount = 0;
  int abJoyCount = 0;
  int pos = startPos;

  while (pos < bytes.length) {
    final int objStart = pos;
    final ({int value, int nextPos}) tkRead = _readRivVarUint(bytes, pos);
    final int tk = tkRead.value;
    pos = tkRead.nextPos;
    if (tk == 0) break;

    switch (tk) {
      case 1:
        patches.addAll(
          _flushPendingArtboardJoysticks(pendingAbJoys, objStart, abObjCount),
        );
        inArtboardScene = true;
        abObjCount = 1;
        abJoyCount = 0;
      case 31 || 53:
        patches.addAll(
          _flushPendingArtboardJoysticks(pendingAbJoys, objStart, abObjCount),
        );
        inArtboardScene = false;
    }

    final scanned = _scanRivObjectProperties(bytes, pos, tk, tocTypes);
    if (scanned == null) return null;
    pos = scanned.objEnd;

    if (!inArtboardScene || tk == 1 || scanned.isNonArtboard) continue;
    if (tk == 148) {
      if (!scanned.hasHandleSource) {
        pendingAbJoys.add((
          objStart: objStart,
          objEnd: scanned.objEnd,
          joyIdx: abJoyCount,
          preservedPropBytes: scanned.keptProps,
        ));
      }
      abJoyCount++;
    }
    abObjCount++;
  }

  patches.addAll(
    _flushPendingArtboardJoysticks(pendingAbJoys, pos, abObjCount),
  );
  return patches;
}

List<int> _encodePatchedJoystick(_JoystickPatch patch) {
  final BytesBuilder joyOut = BytesBuilder(copy: false);
  _writeRivVarUint(joyOut, 148);
  joyOut.add(patch.preservedPropBytes);
  // posX=0, posY=0, width=2, height=2, originX=0.5, originY=0.5 => AABB(-1,-1,+1,+1)
  const List<(int, double)> boundsProps = <(int, double)>[
    (303, 0.0),
    (304, 0.0),
    (305, 2.0),
    (306, 2.0),
    (307, 0.5),
    (308, 0.5),
  ];
  for (final (int key, double val) in boundsProps) {
    _writeRivVarUint(joyOut, key);
    _writeRivFloat32(joyOut, val);
  }
  _writeRivVarUint(joyOut, 313);
  _writeRivVarUint(joyOut, patch.handleObjIdx);
  joyOut.addByte(0);
  return joyOut.takeBytes();
}

List<int> _encodeVirtualHandleNode(int joyIdx) {
  final BytesBuilder nodeOut = BytesBuilder(copy: false);
  final List<int> nameUtf8 = '__va_joy_handle_$joyIdx'.codeUnits;
  _writeRivVarUint(nodeOut, 2); // Node
  _writeRivVarUint(nodeOut, 4); // name
  _writeRivVarUint(nodeOut, nameUtf8.length);
  nodeOut.add(nameUtf8);
  _writeRivVarUint(nodeOut, 5); // parentId = 0 (Artboard)
  _writeRivVarUint(nodeOut, 0);
  _writeRivVarUint(nodeOut, 13); // x = 0.0
  _writeRivFloat32(nodeOut, 0.0);
  _writeRivVarUint(nodeOut, 14); // y = 0.0
  _writeRivFloat32(nodeOut, 0.0);
  nodeOut.addByte(0);
  return nodeOut.takeBytes();
}

Uint8List _applyRivPatches(Uint8List bytes, List<_JoystickPatch> patches) {
  final Map<int, ({int objEnd, List<int> replacement})> replacements =
      <int, ({int objEnd, List<int> replacement})>{};
  final Map<int, List<int>> insertions = <int, List<int>>{};

  for (final _JoystickPatch p in patches) {
    replacements[p.objStart] = (
      objEnd: p.objEnd,
      replacement: _encodePatchedJoystick(p),
    );
    insertions
        .putIfAbsent(p.insertOffset, () => <int>[])
        .addAll(_encodeVirtualHandleNode(p.joyIdx));
  }

  final List<int> eventOffsets = <int>{
    ...replacements.keys,
    ...insertions.keys,
  }.toList()..sort();

  final BytesBuilder result = BytesBuilder(copy: false);
  int cursor = 0;
  for (final int off in eventOffsets) {
    if (off > cursor) {
      result.add(bytes.sublist(cursor, off));
      cursor = off;
    }
    final List<int>? ins = insertions[off];
    if (ins != null) result.add(ins);
    final ({int objEnd, List<int> replacement})? rep = replacements[off];
    if (rep != null) {
      result.add(rep.replacement);
      cursor = rep.objEnd;
    }
  }
  if (cursor < bytes.length) {
    result.add(bytes.sublist(cursor));
  }
  return result.takeBytes();
}

/// Splices a virtual `Node` handle (`__va_joy_handle_<n>`) into any artboard
/// containing a handle-less `Joystick` (`typeKey = 148`, missing `prop 313`),
/// leaving all other `.riv` files completely untouched.
Uint8List _injectVirtualJoystickHandles(Uint8List bytes) {
  final ({int pos, Map<int, int> tocTypes})? header = _parseRivHeaderAndToc(
    bytes,
  );
  if (header == null) return bytes;

  final List<_JoystickPatch>? patches = _collectUnboundJoystickPatches(
    bytes,
    header.pos,
    header.tocTypes,
  );
  if (patches == null || patches.isEmpty) return bytes;
  return _applyRivPatches(bytes, patches);
}

// dart format off
int? _rivKnownBackingType(int propKey) => switch (propKey) {
      395 || 401 => 4,
      4 || 55 || 138 || 203 || 212 || 223 || 246 || 248 || 268 || 280 ||
      359 || 362 || 557 || 561 || 578 || 579 || 582 || 588 || 635 || 654 ||
      662 =>
        1,
      37 || 38 || 88 || 555 || 638 || 651 => 3,
      7 || 8 || 9 || 10 || 11 || 12 || 13 || 14 || 15 || 16 || 17 || 18 ||
      20 || 21 || 24 || 25 || 26 || 31 || 33 || 34 || 35 || 39 || 42 || 46 ||
      47 || 58 || 63 || 64 || 65 || 66 || 70 || 79 || 80 || 81 || 82 || 83 ||
      84 || 85 || 86 || 87 || 89 || 90 || 91 || 96 || 97 || 98 || 99 || 100 ||
      101 || 104 || 105 || 106 || 107 || 108 || 109 || 114 || 115 || 116 ||
      123 || 124 || 126 || 127 || 140 || 157 || 161 || 162 || 163 || 166 ||
      172 || 177 || 182 || 183 || 184 || 185 || 186 || 187 || 199 || 200 ||
      202 || 207 || 208 || 215 || 216 || 229 || 239 || 243 || 274 || 285 ||
      286 || 288 || 292 || 297 || 299 || 300 || 303 || 304 || 305 || 306 ||
      307 || 308 || 317 || 318 || 319 || 321 || 322 || 323 || 324 || 327 ||
      328 || 329 || 330 || 331 || 332 || 334 || 336 || 337 || 338 || 339 ||
      340 || 363 || 366 || 367 || 370 || 371 || 372 || 373 || 380 || 381 ||
      390 || 406 || 407 || 498 || 499 || 500 || 501 || 502 || 503 || 504 ||
      505 || 506 || 507 || 508 || 509 || 510 || 511 || 512 || 513 || 514 ||
      515 || 516 || 517 || 518 || 519 || 520 || 521 || 522 || 523 || 524 ||
      530 || 575 || 592 || 636 || 640 || 652 || 697 || 698 || 699 || 700 ||
      749 || 750 || 751 =>
        2,
      5 || 23 || 32 || 40 || 41 || 48 || 49 || 50 || 51 || 53 || 56 || 57 ||
      59 || 60 || 61 || 62 || 67 || 68 || 69 || 92 || 93 || 94 || 95 || 102 ||
      103 || 110 || 111 || 112 || 113 || 117 || 119 || 120 || 121 || 122 ||
      125 || 128 || 129 || 141 || 149 || 151 || 152 || 155 || 156 || 158 ||
      160 || 164 || 165 || 167 || 168 || 171 || 173 || 174 || 175 || 178 ||
      179 || 180 || 181 || 188 || 189 || 190 || 191 || 192 || 193 || 194 ||
      195 || 196 || 197 || 198 || 201 || 204 || 206 || 224 || 225 || 227 ||
      228 || 236 || 237 || 238 || 240 || 245 || 249 || 272 || 279 || 281 ||
      284 || 287 || 289 || 296 || 298 || 301 || 302 || 312 || 313 || 316 ||
      320 || 325 || 326 || 333 || 335 || 349 || 350 || 356 || 357 || 364 ||
      365 || 376 || 377 || 378 || 389 || 392 || 393 || 399 || 400 || 405 ||
      408 || 494 || 536 || 537 || 538 || 539 || 541 || 546 || 547 || 549 ||
      550 || 551 || 554 || 560 || 564 || 565 || 566 || 574 || 577 || 583 ||
      586 || 587 || 589 || 590 || 591 || 593 || 596 || 597 || 598 || 599 ||
      600 || 601 || 602 || 603 || 604 || 605 || 606 || 607 || 608 || 609 ||
      610 || 611 || 612 || 613 || 614 || 615 || 616 || 617 || 618 || 619 ||
      620 || 621 || 622 || 623 || 624 || 625 || 626 || 627 || 628 || 629 ||
      630 || 631 || 632 || 634 || 637 || 647 || 648 || 649 || 650 || 653 ||
      655 || 656 || 660 || 667 || 668 || 683 || 685 || 703 || 747 || 752 =>
        0,
      _ => null,
    };
// dart format on

/// Draws a [Factory.flutter]-backed [artboard] onto [canvas] fitted with
/// `BoxFit.contain` inside [targetSize].
void drawCanonicalArtboardToCanvas(
  ui.Canvas canvas,
  rive.Artboard artboard,
  ui.Size targetSize,
) {
  if (targetSize.isEmpty || artboard.width <= 0 || artboard.height <= 0) return;
  final rive.Renderer renderer = rive.Renderer.make(canvas);
  renderer.save();
  renderer.align(
    rive.Fit.contain,
    Alignment.center,
    rive.AABB.fromValues(0, 0, targetSize.width, targetSize.height),
    artboard.bounds,
    1.0,
  );
  artboard.draw(renderer);
  renderer.restore();
}

/// Externally driven [rive.BasicArtboardPainter] for [rive.RiveArtboardWidget]
/// that works transparently with BOTH [rive.Factory.rive] (live hardware Rive
/// Renderer) and [rive.Factory.flutter] (headless `flutter test` canvas), and
/// forwards pointer events (`pointerDown`/`pointerMove`/`pointerUp`/`pointerExit`)
/// to an attached [stateMachine] via [rive.RivePointerEventMixin].
final class SyncedRiveArtboardPainter extends rive.BasicArtboardPainter
    with rive.RivePointerEventMixin {
  SyncedRiveArtboardPainter({
    super.fit = rive.Fit.contain,
    super.alignment = Alignment.center,
    this.onPointerHandled,
  }) {
    hitTestBehavior = rive.RiveHitTestBehavior.opaque;
  }

  rive.Artboard? _boundArtboard;

  /// Active canonical [rive.StateMachine] receiving pointer events in SM mode.
  rive.StateMachine? stateMachine;

  /// Active canonical [rive.ViewModelInstance] whose callbacks are flushed on
  /// pointer interactions.
  rive.ViewModelInstance? viewModelInstance;

  /// Optional callback invoked whenever a pointer event is dispatched to
  /// [stateMachine].
  final VoidCallback? onPointerHandled;

  @override
  void artboardChanged(rive.Artboard artboard) {
    _boundArtboard = artboard;
    super.artboardChanged(artboard);
  }

  @override
  bool hitTest(Offset position) {
    final rive.Artboard? ab = _boundArtboard;
    final rive.StateMachine? sm = stateMachine;
    if (ab == null || sm == null) return false;
    return sm.hitTest(
      localToArtboard(
        position: position,
        artboardBounds: ab.bounds,
        fit: fit,
        alignment: alignment,
        size: size,
        scaleFactor: layoutScaleFactor,
      ),
    );
  }

  @override
  void pointerEvent(PointerEvent event, HitTestEntry<HitTestTarget> entry) {
    final rive.Artboard? ab = _boundArtboard;
    final rive.StateMachine? sm = stateMachine;
    if (ab == null || sm == null) return;
    final rive.Vec2D pos = localToArtboard(
      position: event.localPosition,
      artboardBounds: ab.bounds,
      fit: fit,
      alignment: alignment,
      size: size,
      scaleFactor: layoutScaleFactor,
    );
    dispatchPointerEvent(sm, event, pos);
    sm.advanceAndApply(0.0);
    viewModelInstance?.handleCallbacks();
    scheduleRepaint();
    onPointerHandled?.call();
  }

  @override
  bool advance(double elapsedSeconds) => false;

  /// Triggers an immediate redraw into the Rive texture or Flutter canvas.
  void markDirty() => scheduleRepaint();
}
