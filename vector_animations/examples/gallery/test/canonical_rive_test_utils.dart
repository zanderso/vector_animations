// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:rive/rive.dart' as rive;

/// Recursively locates a ViewModel enumerator property matching [name] (exact
/// or case-insensitive) on [vmi] up to 3 nesting levels deep.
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
