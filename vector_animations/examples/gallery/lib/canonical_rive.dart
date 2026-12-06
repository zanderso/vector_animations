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
    assetLoader: (oobImage == null && oobFont == null)
        ? null
        : (rive.FileAsset asset, Uint8List? embeddedBytes) {
            if (oobImage != null &&
                asset is rive.ImageAsset &&
                (embeddedBytes == null || embeddedBytes.isEmpty)) {
              return asset.renderImage(oobImage);
            }
            if (oobFont != null &&
                asset is rive.FontAsset &&
                (embeddedBytes == null || embeddedBytes.isEmpty)) {
              return asset.font(oobFont);
            }
            return false;
          },
  );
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

/// Recursively locates a ViewModel trigger property matching [name] (exact or
/// case-insensitive).
rive.ViewModelInstanceTrigger? findViewModelTrigger(
  rive.ViewModelInstance? vmi,
  String name, {
  int depth = 0,
}) {
  if (vmi == null || depth > 3) return null;
  final rive.ViewModelInstanceTrigger? direct = vmi.trigger(name);
  if (direct != null) return direct;
  final String lower = name.toLowerCase();
  for (final rive.ViewModelProperty prop in vmi.properties) {
    if (prop.type == rive.DataType.trigger && prop.name.toLowerCase() == lower) {
      return vmi.trigger(prop.name);
    }
    if (prop.type == rive.DataType.viewModel) {
      final rive.ViewModelInstanceTrigger? nested = findViewModelTrigger(
        vmi.viewModel(prop.name),
        name,
        depth: depth + 1,
      );
      if (nested != null) return nested;
    }
  }
  return null;
}

/// Recursively locates a ViewModel boolean property matching [name].
rive.ViewModelInstanceBoolean? findViewModelBoolean(
  rive.ViewModelInstance? vmi,
  String name, {
  int depth = 0,
}) {
  if (vmi == null || depth > 3) return null;
  final rive.ViewModelInstanceBoolean? direct = vmi.boolean(name);
  if (direct != null) return direct;
  final String lower = name.toLowerCase();
  for (final rive.ViewModelProperty prop in vmi.properties) {
    if (prop.type == rive.DataType.boolean && prop.name.toLowerCase() == lower) {
      return vmi.boolean(prop.name);
    }
    if (prop.type == rive.DataType.viewModel) {
      final rive.ViewModelInstanceBoolean? nested = findViewModelBoolean(
        vmi.viewModel(prop.name),
        name,
        depth: depth + 1,
      );
      if (nested != null) return nested;
    }
  }
  return null;
}

/// Recursively locates a ViewModel number property matching [name].
rive.ViewModelInstanceNumber? findViewModelNumber(
  rive.ViewModelInstance? vmi,
  String name, {
  int depth = 0,
}) {
  if (vmi == null || depth > 3) return null;
  final rive.ViewModelInstanceNumber? direct = vmi.number(name);
  if (direct != null) return direct;
  final String lower = name.toLowerCase();
  for (final rive.ViewModelProperty prop in vmi.properties) {
    if (prop.type == rive.DataType.number && prop.name.toLowerCase() == lower) {
      return vmi.number(prop.name);
    }
    if (prop.type == rive.DataType.viewModel) {
      final rive.ViewModelInstanceNumber? nested = findViewModelNumber(
        vmi.viewModel(prop.name),
        name,
        depth: depth + 1,
      );
      if (nested != null) return nested;
    }
  }
  return null;
}

/// Recursively locates a ViewModel enumerator property matching [name].
rive.ViewModelInstanceEnum? findViewModelEnum(
  rive.ViewModelInstance? vmi,
  String name, {
  int depth = 0,
}) {
  if (vmi == null || depth > 3) return null;
  final rive.ViewModelInstanceEnum? direct = vmi.enumerator(name);
  if (direct != null) return direct;
  final String lower = name.toLowerCase();
  for (final rive.ViewModelProperty prop in vmi.properties) {
    if (prop.type == rive.DataType.enumType &&
        prop.name.toLowerCase() == lower) {
      return vmi.enumerator(prop.name);
    }
    if (prop.type == rive.DataType.viewModel) {
      final rive.ViewModelInstanceEnum? nested = findViewModelEnum(
        vmi.viewModel(prop.name),
        name,
        depth: depth + 1,
      );
      if (nested != null) return nested;
    }
  }
  return null;
}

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
  final List<CanonicalViewModelProp> out = <CanonicalViewModelProp>[];

  void walk(rive.ViewModelInstance cur, String prefix, int depth) {
    for (final rive.ViewModelProperty prop in cur.properties) {
      final String fullPath =
          prefix.isEmpty ? prop.name : '$prefix/${prop.name}';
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
          if (depth < maxDepth) {
            final rive.ViewModelInstance? child = cur.viewModel(prop.name);
            if (child != null) {
              walk(child, fullPath, depth + 1);
            }
          }
        default:
          break;
      }
    }
  }

  walk(vmi, '', 0);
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
  final rive.Component? handle =
      artboard.component('__va_joy_handle_$joystickIndex');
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

/// Applies a joystick axis animation (`val` in `[-1, 1]`) directly to
/// [artboard], mirroring C++ `Joystick::apply()`.
void applyCanonicalJoystickAxis(
  rive.Artboard artboard,
  String animationName,
  double value,
) {
  final rive.Animation? anim = artboard.animationNamed(animationName);
  if (anim == null) return;
  try {
    final double norm = ((value + 1.0) * 0.5).clamp(0.0, 1.0);
    anim.time = anim.duration * norm;
    anim.apply(mix: 1.0);
  } finally {
    anim.dispose();
  }
}

/// Splices a virtual `Node` handle (`__va_joy_handle_<n>`) into any artboard
/// containing a handle-less `Joystick` (`typeKey = 148`, missing `prop 313`),
/// leaving all other `.riv` files completely untouched.
Uint8List _injectVirtualJoystickHandles(Uint8List bytes) {
  if (bytes.length < 8 ||
      bytes[0] != 0x52 ||
      bytes[1] != 0x49 ||
      bytes[2] != 0x56 ||
      bytes[3] != 0x45) {
    return bytes;
  }

  int pos = 4;
  int readVarUint() {
    int res = 0;
    int shift = 0;
    while (pos < bytes.length) {
      final int b = bytes[pos++];
      res |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) break;
      shift += 7;
    }
    return res;
  }

  final int major = readVarUint();
  readVarUint(); // minor
  readVarUint(); // fileId
  if (major != 7) return bytes;

  final List<int> tocKeys = <int>[];
  while (pos < bytes.length) {
    final int k = readVarUint();
    if (k == 0) break;
    tocKeys.add(k);
  }
  final Map<int, int> tocTypes = <int, int>{};
  int curWord = 0;
  int curBit = 8;
  for (final int k in tocKeys) {
    if (curBit == 8) {
      if (pos + 4 > bytes.length) return bytes;
      curWord = bytes[pos] |
          (bytes[pos + 1] << 8) |
          (bytes[pos + 2] << 16) |
          (bytes[pos + 3] << 24);
      pos += 4;
      curBit = 0;
    }
    tocTypes[k] = (curWord >> curBit) & 0x03;
    curBit += 2;
  }

  int backingType(int pk) {
    final int? known = _rivKnownBackingType(pk);
    if (known != null) return known;
    return tocTypes[pk] ?? 0;
  }

  // Record byte spans of handle-less Joysticks and insertion points right
  // before the first LinearAnimation / StateMachine / next Artboard / EOF.
  final List<({int objStart, int objEnd, int insertOffset, int handleObjIdx, int joyIdx, List<int> preservedPropBytes})>
      patches = <({int objStart, int objEnd, int insertOffset, int handleObjIdx, int joyIdx, List<int> preservedPropBytes})>[];

  bool inArtboardScene = false;
  int abObjCount = 0;
  int abJoyCount = 0;
  final List<({int objStart, int objEnd, int joyIdx, List<int> preservedPropBytes})>
      pendingAbJoys = <({int objStart, int objEnd, int joyIdx, List<int> preservedPropBytes})>[];

  void flushAb(int insertOffset) {
    if (pendingAbJoys.isEmpty) return;
    for (int i = 0; i < pendingAbJoys.length; i++) {
      final p = pendingAbJoys[i];
      patches.add((
        objStart: p.objStart,
        objEnd: p.objEnd,
        insertOffset: insertOffset,
        handleObjIdx: abObjCount + i,
        joyIdx: p.joyIdx,
        preservedPropBytes: p.preservedPropBytes,
      ));
    }
    pendingAbJoys.clear();
  }

  while (pos < bytes.length) {
    final int objStart = pos;
    final int tk = readVarUint();
    if (tk == 0) break;

    if (tk == 1) {
      if (inArtboardScene) flushAb(objStart);
      inArtboardScene = true;
      abObjCount = 1;
      abJoyCount = 0;
    } else if (tk == 31 || tk == 53) {
      if (inArtboardScene) {
        flushAb(objStart);
        inArtboardScene = false;
      }
    }

    bool hasParentId = false;
    bool hasHandleSource = false;
    final List<int> keptProps = <int>[];

    while (pos < bytes.length) {
      final int propStart = pos;
      final int pk = readVarUint();
      if (pk == 0) break;
      if (pk == 5) hasParentId = true;
      if (pk == 313) hasHandleSource = true;
      final int bt = backingType(pk);
      if (bt == 0) {
        readVarUint();
      } else if (bt == 1) {
        final int len = readVarUint();
        pos += len;
        if (pos > bytes.length) return bytes;
      } else if (bt == 2 || bt == 3) {
        pos += 4;
        if (pos > bytes.length) return bytes;
      }
      // Keep all Joystick props except geometry/handle fields we override.
      if (tk == 148 &&
          pk != 303 &&
          pk != 304 &&
          pk != 305 &&
          pk != 306 &&
          pk != 307 &&
          pk != 308 &&
          pk != 313) {
        keptProps.addAll(bytes.sublist(propStart, pos));
      }
    }
    final int objEnd = pos;

    if (inArtboardScene && tk != 1) {
      final bool isNonArtboard =
          ((tk >= 433 && tk <= 455) || tk == 533) && !hasParentId;
      if (!isNonArtboard) {
        if (tk == 148) {
          if (!hasHandleSource) {
            pendingAbJoys.add((
              objStart: objStart,
              objEnd: objEnd,
              joyIdx: abJoyCount,
              preservedPropBytes: keptProps,
            ));
          }
          abJoyCount++;
        }
        abObjCount++;
      }
    }
  }
  if (inArtboardScene) flushAb(pos);
  if (patches.isEmpty) return bytes;

  void writeVarUint(BytesBuilder out, int v) {
    int n = v;
    while (true) {
      int byte = n & 0x7F;
      n >>= 7;
      if (n != 0) byte |= 0x80;
      out.addByte(byte);
      if (n == 0) break;
    }
  }

  void writeFloat32(BytesBuilder out, double v) {
    final ByteData bd = ByteData(4)..setFloat32(0, v, Endian.little);
    out.add(bd.buffer.asUint8List());
  }

  // Group patches by objStart (replacement) and insertOffset (node insertion).
  final Map<int, ({int objEnd, List<int> replacement})> replacements =
      <int, ({int objEnd, List<int> replacement})>{};
  final Map<int, List<int>> insertions = <int, List<int>>{};

  for (final p in patches) {
    final BytesBuilder joyOut = BytesBuilder(copy: false);
    writeVarUint(joyOut, 148);
    joyOut.add(p.preservedPropBytes);
    // posX=0, posY=0, width=2, height=2, originX=0.5, originY=0.5 => AABB(-1,-1,+1,+1)
    writeVarUint(joyOut, 303);
    writeFloat32(joyOut, 0.0);
    writeVarUint(joyOut, 304);
    writeFloat32(joyOut, 0.0);
    writeVarUint(joyOut, 305);
    writeFloat32(joyOut, 2.0);
    writeVarUint(joyOut, 306);
    writeFloat32(joyOut, 2.0);
    writeVarUint(joyOut, 307);
    writeFloat32(joyOut, 0.5);
    writeVarUint(joyOut, 308);
    writeFloat32(joyOut, 0.5);
    writeVarUint(joyOut, 313);
    writeVarUint(joyOut, p.handleObjIdx);
    joyOut.addByte(0);
    replacements[p.objStart] = (objEnd: p.objEnd, replacement: joyOut.takeBytes());

    final BytesBuilder nodeOut = BytesBuilder(copy: false);
    final List<int> nameUtf8 = '__va_joy_handle_${p.joyIdx}'.codeUnits;
    writeVarUint(nodeOut, 2); // Node
    writeVarUint(nodeOut, 4); // name
    writeVarUint(nodeOut, nameUtf8.length);
    nodeOut.add(nameUtf8);
    writeVarUint(nodeOut, 5); // parentId = 0 (Artboard)
    writeVarUint(nodeOut, 0);
    writeVarUint(nodeOut, 13); // x = 0.0
    writeFloat32(nodeOut, 0.0);
    writeVarUint(nodeOut, 14); // y = 0.0
    writeFloat32(nodeOut, 0.0);
    nodeOut.addByte(0);
    insertions.putIfAbsent(p.insertOffset, () => <int>[]).addAll(nodeOut.takeBytes());
  }

  final List<int> eventOffsets = <int>{
    ...replacements.keys,
    ...insertions.keys,
  }.toList()
    ..sort();

  final BytesBuilder result = BytesBuilder(copy: false);
  int cursor = 0;
  for (final int off in eventOffsets) {
    if (off > cursor) {
      result.add(bytes.sublist(cursor, off));
      cursor = off;
    }
    final List<int>? ins = insertions[off];
    if (ins != null) {
      result.add(ins);
    }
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
