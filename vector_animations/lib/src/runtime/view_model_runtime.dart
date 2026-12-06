// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Runtime ViewModel state, Data-Binding evaluator, and VM transition/action
/// engine for Rive Data-Binding animations.
library;

import 'dart:math' as math;

import 'package:vector_animations_codec/vector_animations_codec.dart';

/// Callback notified whenever a property on a [LiveViewModelInstance] changes.
typedef ViewModelPropertyListener = void Function(
  LiveViewModelInstance instance,
  int propertyIndex,
);

/// Per-binding runtime state for Rive `DataConverterInterpolator` (`tk=534`).
///
/// Supports linear, cubic Bézier, and elastic easing curves with proper
/// initial-frame settling and explicit [reset].
final class DataBindInterpolatorState {
  /// Creates an interpolator state anchored at [initialValue].
  DataBindInterpolatorState(double initialValue)
      : fromValue = initialValue,
        toValue = initialValue,
        currentValue = initialValue;

  /// Starting value of the active interpolation segment.
  double fromValue;

  /// Target value of the active interpolation segment.
  double toValue;

  /// Current interpolated output value.
  double currentValue;

  /// Elapsed time in seconds along the active segment.
  double elapsed = 0.0;

  /// Whether an interpolation transition is currently in flight.
  bool active = false;

  /// Whether at least one positive time step has settled the initial binding.
  bool settledWithTime = false;

  /// Resets the interpolator to [value] (or [currentValue] if omitted),
  /// clearing any in-flight transition and returning to the unsettled state so
  /// the next bound value snaps cleanly.
  void reset([double? value]) {
    final double v = value ?? currentValue;
    fromValue = v;
    toValue = v;
    currentValue = v;
    elapsed = 0.0;
    active = false;
    settledWithTime = false;
  }

  /// Advances any in-flight interpolation by [dtSeconds] and latches [target]
  /// if it changed, applying optional [easingStep] (`cubic` or `elastic`).
  double step(
    double target,
    double duration,
    double dtSeconds, {
    DataConverterStepData? easingStep,
  }) {
    if (duration <= 1e-5) {
      fromValue = toValue = currentValue = target;
      active = false;
      if (dtSeconds > 0.0) settledWithTime = true;
      return target;
    }
    // Snap initial binding before any positive time step has settled an
    // earlier value, then smoothly interpolate subsequent target changes over
    // `duration` seconds (matching Rive `DataConverterInterpolator`).
    if (!settledWithTime) {
      fromValue = toValue = currentValue = target;
      active = false;
      if (dtSeconds > 0.0) settledWithTime = true;
      return target;
    }
    // Match Rive `DataConverterInterpolator` order: `advance(dt)` progresses
    // any in-flight interpolation before `convert(target)` latches a newly
    // changed target at `elapsed = 0.0`.
    if (active && dtSeconds > 0.0) {
      elapsed += dtSeconds;
      if (elapsed >= duration) {
        elapsed = duration;
        currentValue = toValue;
        active = false;
      } else {
        final double rawT = (elapsed / duration).clamp(0.0, 1.0);
        final double easedT = easingStep != null
            ? ViewModelRuntime.evaluateInterpolatorEasing(rawT, easingStep)
            : rawT;
        currentValue = fromValue + (toValue - fromValue) * easedT;
      }
    }
    if ((target - toValue).abs() > 1e-6) {
      fromValue = currentValue;
      toValue = target;
      elapsed = 0.0;
      active = true;
    }
    return currentValue;
  }
}

/// Mutable live instance of one [ViewModelDefData].
final class LiveViewModelInstance {
  /// Creates a live instance initialized from [def] and optional preset [preset].
  LiveViewModelInstance({
    required this.viewModelIndex,
    required this.name,
    required ViewModelDefData def,
    required VectorAnimationData data,
    ViewModelInstanceData? preset,
  })  : numbers = List<double>.filled(def.properties.length, 0.0),
        strings = List<String>.filled(def.properties.length, ''),
        bools = List<bool>.filled(def.properties.length, false),
        colors = List<int>.filled(def.properties.length, 0),
        enums = List<int>.filled(def.properties.length, 0),
        triggers = List<bool>.filled(def.properties.length, false),
        nestedRefLocalIndices =
            List<int>.filled(def.properties.length, -1),
        nestedInstances =
            List<LiveViewModelInstance?>.filled(def.properties.length, null),
        initialListGlobalIndices = List<List<int>>.generate(
          def.properties.length,
          (_) => <int>[],
        ),
        lists = List<List<LiveViewModelInstance>>.generate(
          def.properties.length,
          (_) => <LiveViewModelInstance>[],
        ) {
    if (preset != null) {
      for (final ViewModelInstanceValueData v in preset.values) {
        final int pi = v.propertyIndex;
        if (pi < 0 || pi >= def.properties.length) continue;
        switch (def.properties[pi].kind) {
          case ViewModelPropertyKind.number:
            numbers[pi] = v.numberValue;
          case ViewModelPropertyKind.string:
            strings[pi] = data.stringAt(v.stringValueId) ?? '';
          case ViewModelPropertyKind.boolean:
            bools[pi] = v.intValue != 0;
          case ViewModelPropertyKind.color:
            colors[pi] = v.intValue;
          case ViewModelPropertyKind.enumVal:
            enums[pi] = v.intValue;
          case ViewModelPropertyKind.viewModel:
            nestedRefLocalIndices[pi] = v.intValue;
          case ViewModelPropertyKind.list:
            if (v.listItemInstanceIndices.isNotEmpty) {
              initialListGlobalIndices[pi].addAll(v.listItemInstanceIndices);
            }
          case ViewModelPropertyKind.trigger:
            break;
        }
      }
    }
  }

  /// Private copy constructor backing [ViewModelRuntime.cloneInstance].
  LiveViewModelInstance._clone(
    LiveViewModelInstance src, {
    required this.name,
    required List<LiveViewModelInstance?> clonedNested,
    required List<List<LiveViewModelInstance>> clonedLists,
  })  : viewModelIndex = src.viewModelIndex,
        numbers = List<double>.of(src.numbers),
        strings = List<String>.of(src.strings),
        bools = List<bool>.of(src.bools),
        colors = List<int>.of(src.colors),
        enums = List<int>.of(src.enums),
        triggers = List<bool>.filled(src.triggers.length, false),
        nestedRefLocalIndices = List<int>.of(src.nestedRefLocalIndices),
        nestedInstances = clonedNested,
        initialListGlobalIndices = List<List<int>>.generate(
          src.initialListGlobalIndices.length,
          (int i) => List<int>.of(src.initialListGlobalIndices[i]),
        ),
        lists = clonedLists;

  /// Index into `VectorAnimationData.viewModels`.
  final int viewModelIndex;

  /// Human-readable instance name.
  final String name;

  /// Current numeric property values.
  final List<double> numbers;

  /// Current string property values.
  final List<String> strings;

  /// Current boolean property values.
  final List<bool> bools;

  /// Current 32-bit ARGB color values.
  final List<int> colors;

  /// Current enum option indices.
  final List<int> enums;

  /// Pending trigger pulses (cleared after each full tick).
  final List<bool> triggers;

  /// Local instance indices (within target VM type) for nested VM properties.
  final List<int> nestedRefLocalIndices;

  /// Resolved nested [LiveViewModelInstance] references.
  final List<LiveViewModelInstance?> nestedInstances;

  /// Preset global instance indices for `ViewModelPropertyKind.list` properties.
  final List<List<int>> initialListGlobalIndices;

  /// Live dynamic element lists for `ViewModelPropertyKind.list` properties.
  final List<List<LiveViewModelInstance>> lists;
}

/// Manages all live [LiveViewModelInstance]s for a [VectorAnimationData].
final class ViewModelRuntime {
  /// Constructs a [ViewModelRuntime] initialized from [data]'s ViewModel presets.
  ViewModelRuntime(this.data) {
    final Map<int, List<LiveViewModelInstance>> byVm =
        <int, List<LiveViewModelInstance>>{};
    final List<LiveViewModelInstance?> presetGlobalSlots =
        List<LiveViewModelInstance?>.filled(
      data.viewModelInstances.length,
      null,
    );
    for (int i = 0; i < data.viewModelInstances.length; i++) {
      final ViewModelInstanceData preset = data.viewModelInstances[i];
      if (preset.viewModelIndex >= data.viewModels.length) continue;
      final ViewModelDefData def = data.viewModels[preset.viewModelIndex];
      final LiveViewModelInstance inst = LiveViewModelInstance(
        viewModelIndex: preset.viewModelIndex,
        name: data.stringAt(preset.nameId) ?? 'Instance_$i',
        def: def,
        data: data,
        preset: preset,
      );
      _instances.add(inst);
      presetGlobalSlots[i] = inst;
      byVm
          .putIfAbsent(preset.viewModelIndex, () => <LiveViewModelInstance>[])
          .add(inst);
    }
    // Ensure every declared ViewModel has at least one default instance.
    for (int vmIdx = 0; vmIdx < data.viewModels.length; vmIdx++) {
      if (!byVm.containsKey(vmIdx) || byVm[vmIdx]!.isEmpty) {
        final LiveViewModelInstance fallback = LiveViewModelInstance(
          viewModelIndex: vmIdx,
          name: 'Default_$vmIdx',
          def: data.viewModels[vmIdx],
          data: data,
        );
        _instances.add(fallback);
        byVm.putIfAbsent(vmIdx, () => <LiveViewModelInstance>[]).add(fallback);
      }
    }
    _instancesByVm.addAll(byVm);

    // Initialize active default instance per ViewModel honoring
    // `ViewModelDefData.defaultInstanceId` (`Rive prop 567`).
    for (int vmIdx = 0; vmIdx < data.viewModels.length; vmIdx++) {
      final List<LiveViewModelInstance> list = _instancesByVm[vmIdx]!;
      final int defId = data.viewModels[vmIdx].defaultInstanceId;
      if (defId >= 0 && defId < list.length) {
        _activeInstanceByVm[vmIdx] = list[defId];
      } else if (defId >= 0 &&
          defId < presetGlobalSlots.length &&
          presetGlobalSlots[defId] != null &&
          presetGlobalSlots[defId]!.viewModelIndex == vmIdx) {
        _activeInstanceByVm[vmIdx] = presetGlobalSlots[defId]!;
      } else {
        _activeInstanceByVm[vmIdx] = list.first;
      }
    }

    // Link nested ViewModel instance references (`ViewModelInstanceViewModel`)
    // and populate initial list items (`ViewModelInstanceListItem 427`).
    final Set<int> claimedListGlobalSlots = <int>{};
    final List<LiveViewModelInstance> initialInstances =
        List<LiveViewModelInstance>.of(_instances);
    for (final LiveViewModelInstance inst in initialInstances) {
      final ViewModelDefData def = data.viewModels[inst.viewModelIndex];
      for (int pi = 0; pi < def.properties.length; pi++) {
        final ViewModelPropertyData prop = def.properties[pi];
        if (prop.kind == ViewModelPropertyKind.viewModel &&
            prop.refIndex < data.viewModels.length) {
          final List<LiveViewModelInstance>? candidates =
              _instancesByVm[prop.refIndex];
          if (candidates != null && candidates.isNotEmpty) {
            final int localIdx = inst.nestedRefLocalIndices[pi];
            inst.nestedInstances[pi] =
                (localIdx >= 0 && localIdx < candidates.length)
                    ? candidates[localIdx]
                    : (_activeInstanceByVm[prop.refIndex] ?? candidates.first);
          }
        } else if (prop.kind == ViewModelPropertyKind.list) {
          for (final int globalIdx in inst.initialListGlobalIndices[pi]) {
            if (globalIdx < 0 || globalIdx >= presetGlobalSlots.length) {
              continue;
            }
            final LiveViewModelInstance? slot = presetGlobalSlots[globalIdx];
            if (slot == null) continue;
            if (claimedListGlobalSlots.add(globalIdx)) {
              inst.lists[pi].add(slot);
            } else {
              // Duplicate reference to the same preset gets an independent clone
              // so mutating one list item never mutates its sibling.
              inst.lists[pi].add(cloneInstance(slot));
            }
          }
        }
      }
    }
  }

  /// Owning animation data.
  final VectorAnimationData data;

  final List<LiveViewModelInstance> _instances = <LiveViewModelInstance>[];
  final Map<int, List<LiveViewModelInstance>> _instancesByVm =
      <int, List<LiveViewModelInstance>>{};
  final Map<int, LiveViewModelInstance> _activeInstanceByVm =
      <int, LiveViewModelInstance>{};
  final List<ViewModelPropertyListener> _propertyListeners =
      <ViewModelPropertyListener>[];

  /// Monotonically incremented when any ViewModel property changes.
  int version = 0;

  /// Registers a listener invoked whenever any property on any live instance changes.
  void addPropertyListener(ViewModelPropertyListener listener) {
    if (!_propertyListeners.contains(listener)) {
      _propertyListeners.add(listener);
    }
  }

  /// Removes a previously registered property change listener.
  void removePropertyListener(ViewModelPropertyListener listener) {
    _propertyListeners.remove(listener);
  }

  void _notifyPropertyChanged(LiveViewModelInstance inst, int propIndex) {
    if (_propertyListeners.isEmpty) return;
    final List<ViewModelPropertyListener> snapshot =
        List<ViewModelPropertyListener>.of(_propertyListeners);
    for (final ViewModelPropertyListener cb in snapshot) {
      cb(inst, propIndex);
    }
  }

  /// Returns an unmodifiable list of all registered [LiveViewModelInstance]s
  /// for [viewModelIndex].
  List<LiveViewModelInstance> instancesForVm(int viewModelIndex) {
    final List<LiveViewModelInstance>? list = _instancesByVm[viewModelIndex];
    return list == null
        ? const <LiveViewModelInstance>[]
        : List<LiveViewModelInstance>.unmodifiable(list);
  }

  /// Returns the active default [LiveViewModelInstance] for [viewModelIndex],
  /// honoring `ViewModelDefData.defaultInstanceId` and any calls to
  /// [selectInstanceByName] / [setActiveInstance].
  LiveViewModelInstance? defaultInstanceForVm(int viewModelIndex) {
    final LiveViewModelInstance? active = _activeInstanceByVm[viewModelIndex];
    if (active != null) return active;
    final List<LiveViewModelInstance>? list = _instancesByVm[viewModelIndex];
    return (list != null && list.isNotEmpty) ? list.first : null;
  }

  /// Switches the active preset instance for [viewModelIndex] to the first
  /// instance named [instanceName]. Returns `true` if found.
  bool selectInstanceByName(int viewModelIndex, String instanceName) {
    final List<LiveViewModelInstance>? list = _instancesByVm[viewModelIndex];
    if (list == null) return false;
    for (final LiveViewModelInstance cand in list) {
      if (cand.name == instanceName) {
        return setActiveInstance(viewModelIndex, cand);
      }
    }
    return false;
  }

  /// Sets [instance] as the active default instance for [viewModelIndex].
  /// Returns `false` if `instance.viewModelIndex` does not match [viewModelIndex].
  bool setActiveInstance(int viewModelIndex, LiveViewModelInstance instance) {
    if (instance.viewModelIndex != viewModelIndex) return false;
    if (!_instances.contains(instance)) {
      _instances.add(instance);
    }
    final List<LiveViewModelInstance> list = _instancesByVm.putIfAbsent(
      viewModelIndex,
      () => <LiveViewModelInstance>[],
    );
    if (!list.contains(instance)) {
      list.add(instance);
    }
    if (!identical(_activeInstanceByVm[viewModelIndex], instance)) {
      _activeInstanceByVm[viewModelIndex] = instance;
      version++;
      final int propCount = viewModelIndex >= 0 &&
              viewModelIndex < data.viewModels.length
          ? data.viewModels[viewModelIndex].properties.length
          : 0;
      for (int pi = 0; pi < propCount; pi++) {
        _notifyPropertyChanged(instance, pi);
      }
    }
    return true;
  }

  /// Clones [source] into a fresh independent [LiveViewModelInstance] registered
  /// with this runtime.
  ///
  /// When [deep] is `true`, recursively clones nested ViewModel instances and
  /// list element instances as well.
  LiveViewModelInstance cloneInstance(
    LiveViewModelInstance source, {
    String? name,
    bool deep = false,
  }) {
    final List<LiveViewModelInstance?> clonedNested =
        List<LiveViewModelInstance?>.generate(
      source.nestedInstances.length,
      (int i) {
        final LiveViewModelInstance? n = source.nestedInstances[i];
        if (n == null) return null;
        return deep ? cloneInstance(n, deep: true) : n;
      },
    );
    final List<List<LiveViewModelInstance>> clonedLists =
        List<List<LiveViewModelInstance>>.generate(
      source.lists.length,
      (int i) => <LiveViewModelInstance>[
        for (final LiveViewModelInstance item in source.lists[i])
          deep ? cloneInstance(item, deep: true) : item,
      ],
    );
    final LiveViewModelInstance copy = LiveViewModelInstance._clone(
      source,
      name: name ?? '${source.name}_clone',
      clonedNested: clonedNested,
      clonedLists: clonedLists,
    );
    _instances.add(copy);
    _instancesByVm
        .putIfAbsent(copy.viewModelIndex, () => <LiveViewModelInstance>[])
        .add(copy);
    return copy;
  }

  /// Returns the default [LiveViewModelInstance] for [compositionIndex], or null.
  LiveViewModelInstance? defaultInstanceForComposition(int compositionIndex) {
    if (compositionIndex < 0 ||
        compositionIndex >= data.compositionViewModelIds.length) {
      return null;
    }
    final int vmId = data.compositionViewModelIds[compositionIndex];
    if (vmId == kNoResourceId || vmId >= data.viewModels.length) return null;
    return defaultInstanceForVm(vmId);
  }

  /// Resolves a Rive `[vmIdx, propIdx, ...]` path to `(targetInstance, propIdx)`.
  (LiveViewModelInstance inst, int propIdx)? _resolvePath(
    List<int> path, {
    LiveViewModelInstance? context,
  }) {
    if (path.length < 2) return null;
    final int rootVm = path[0];
    LiveViewModelInstance? cur =
        (context != null && context.viewModelIndex == rootVm)
            ? context
            : defaultInstanceForVm(rootVm);
    if (cur == null) return null;

    for (int i = 1; i < path.length - 1; i++) {
      final int pi = path[i];
      if (pi < 0 || pi >= cur!.nestedInstances.length) return null;
      cur = cur.nestedInstances[pi];
      if (cur == null) return null;
    }
    final int leafProp = path.last;
    if (cur == null ||
        leafProp < 0 ||
        leafProp >= data.viewModels[cur.viewModelIndex].properties.length) {
      return null;
    }
    return (cur, leafProp);
  }

  /// Returns the [ViewModelPropertyKind] at [path], or `null` if invalid.
  ViewModelPropertyKind? propertyKindAt(
    List<int> path, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return null;
    return data.viewModels[r.$1.viewModelIndex].properties[r.$2].kind;
  }

  /// Resolves a nested artboard `boundVmPath` (`prop 582`) to a child
  /// [LiveViewModelInstance].
  LiveViewModelInstance? resolveNestedInstance(
    List<int> path, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int propIdx)? r =
        _resolvePath(path, context: context);
    if (r == null) return null;
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];
    if (prop.kind != ViewModelPropertyKind.viewModel) return null;
    return r.$1.nestedInstances[r.$2];
  }

  /// Returns an unmodifiable view of the list elements at [path].
  List<LiveViewModelInstance> getList(
    List<int> path, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return const <LiveViewModelInstance>[];
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];
    if (prop.kind != ViewModelPropertyKind.list) {
      return const <LiveViewModelInstance>[];
    }
    return List<LiveViewModelInstance>.unmodifiable(r.$1.lists[r.$2]);
  }

  /// Returns the number of items in the list property at [path].
  int listLength(List<int> path, {LiveViewModelInstance? context}) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return 0;
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];
    if (prop.kind != ViewModelPropertyKind.list) return 0;
    return r.$1.lists[r.$2].length;
  }

  /// Appends (or inserts at [index]) [item] into the list property at [path].
  bool listAdd(
    List<int> path,
    LiveViewModelInstance item, {
    LiveViewModelInstance? context,
    int? index,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return false;
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];
    if (prop.kind != ViewModelPropertyKind.list) return false;
    if (prop.refIndex < data.viewModels.length &&
        item.viewModelIndex != prop.refIndex) {
      return false;
    }
    if (!_instances.contains(item)) {
      _instances.add(item);
      _instancesByVm
          .putIfAbsent(item.viewModelIndex, () => <LiveViewModelInstance>[])
          .add(item);
    }
    final List<LiveViewModelInstance> target = r.$1.lists[r.$2];
    if (index == null || index >= target.length) {
      target.add(item);
    } else {
      target.insert(index.clamp(0, target.length), item);
    }
    version++;
    _notifyPropertyChanged(r.$1, r.$2);
    return true;
  }

  /// Removes and returns the element at [index] in the list property at [path].
  LiveViewModelInstance? listRemoveAt(
    List<int> path,
    int index, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return null;
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];
    if (prop.kind != ViewModelPropertyKind.list) return null;
    final List<LiveViewModelInstance> target = r.$1.lists[r.$2];
    if (index < 0 || index >= target.length) return null;
    final LiveViewModelInstance removed = target.removeAt(index);
    version++;
    _notifyPropertyChanged(r.$1, r.$2);
    return removed;
  }

  /// Swaps the elements at [indexA] and [indexB] in the list property at [path].
  bool listSwap(
    List<int> path,
    int indexA,
    int indexB, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return false;
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];
    if (prop.kind != ViewModelPropertyKind.list) return false;
    final List<LiveViewModelInstance> target = r.$1.lists[r.$2];
    if (indexA < 0 ||
        indexA >= target.length ||
        indexB < 0 ||
        indexB >= target.length) {
      return false;
    }
    if (indexA != indexB) {
      final LiveViewModelInstance tmp = target[indexA];
      target[indexA] = target[indexB];
      target[indexB] = tmp;
      version++;
      _notifyPropertyChanged(r.$1, r.$2);
    }
    return true;
  }

  /// Gets the numeric value at [path].
  double getNumber(List<int> path, {LiveViewModelInstance? context}) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return 0.0;
    return r.$1.numbers[r.$2];
  }

  /// Sets the numeric value at [path].
  void setNumber(
    List<int> path,
    double value, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return;
    if ((r.$1.numbers[r.$2] - value).abs() > 1e-6) {
      r.$1.numbers[r.$2] = value;
      version++;
      _notifyPropertyChanged(r.$1, r.$2);
    }
  }

  /// Gets the string value at [path].
  String getString(List<int> path, {LiveViewModelInstance? context}) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return '';
    return r.$1.strings[r.$2];
  }

  /// Sets the string value at [path].
  void setString(
    List<int> path,
    String value, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return;
    if (r.$1.strings[r.$2] != value) {
      r.$1.strings[r.$2] = value;
      version++;
      _notifyPropertyChanged(r.$1, r.$2);
    }
  }

  /// Gets the enum option index at [path].
  int getEnum(List<int> path, {LiveViewModelInstance? context}) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return 0;
    return r.$1.enums[r.$2];
  }

  /// Sets the enum option index at [path].
  void setEnum(
    List<int> path,
    int enumIndex, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return;
    if (r.$1.enums[r.$2] != enumIndex) {
      r.$1.enums[r.$2] = enumIndex;
      version++;
      _notifyPropertyChanged(r.$1, r.$2);
    }
  }

  /// Gets the boolean value at [path].
  bool getBool(List<int> path, {LiveViewModelInstance? context}) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return false;
    return r.$1.bools[r.$2];
  }

  /// Sets the boolean value at [path].
  void setBool(
    List<int> path,
    bool value, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return;
    if (r.$1.bools[r.$2] != value) {
      r.$1.bools[r.$2] = value;
      version++;
      _notifyPropertyChanged(r.$1, r.$2);
    }
  }

  /// Gets the 32-bit ARGB color value at [path].
  int getColor(List<int> path, {LiveViewModelInstance? context}) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return 0;
    return r.$1.colors[r.$2];
  }

  /// Sets the 32-bit ARGB color value at [path].
  void setColor(
    List<int> path,
    int argb, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return;
    if (r.$1.colors[r.$2] != argb) {
      r.$1.colors[r.$2] = argb;
      version++;
      _notifyPropertyChanged(r.$1, r.$2);
    }
  }

  /// Fires the one-shot trigger at [path].
  void fireTrigger(List<int> path, {LiveViewModelInstance? context}) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return;
    r.$1.triggers[r.$2] = true;
    version++;
    _notifyPropertyChanged(r.$1, r.$2);
  }

  /// Checks whether the trigger at [path] is currently pulsed.
  bool isTriggerFired(List<int> path, {LiveViewModelInstance? context}) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(path, context: context);
    if (r == null) return false;
    return r.$1.triggers[r.$2];
  }

  /// Clears all pending trigger pulses across all live instances after a full
  /// tick (root + all nested state machines) has observed them.
  void consumeTriggers() {
    for (final LiveViewModelInstance inst in _instances) {
      for (int i = 0; i < inst.triggers.length; i++) {
        inst.triggers[i] = false;
      }
    }
  }

  /// Applies a full [DataConverterStepKind.rangeMapper] step.
  ///
  /// `step.p0 = minIn`, `step.p1 = maxIn`, `step.p2 = minOut`, `step.p3 = maxOut`.
  /// `step.flags`: bit 0 = clamp, bit 1 = reverse, bit 2 = modulo.
  static double applyRangeMapperStep(double v, DataConverterStepData step) {
    final double minIn = step.p0;
    final double maxIn = step.p1;
    final double minOut = step.p2;
    final double maxOut = step.p3;
    final double spanIn = maxIn - minIn;
    double t = spanIn.abs() > 1e-9 ? (v - minIn) / spanIn : 0.0;
    final bool clampFlag = (step.flags & 0x01) != 0;
    final bool reverseFlag = (step.flags & 0x02) != 0;
    final bool moduloFlag = (step.flags & 0x04) != 0;
    if (moduloFlag) {
      t = t - t.floorToDouble();
    } else if (clampFlag) {
      t = t.clamp(0.0, 1.0);
    }
    if (reverseFlag) {
      t = 1.0 - t;
    }
    return minOut + (maxOut - minOut) * t;
  }

  /// Applies a [DataConverterStepKind.operation] step with divide/mod-by-zero guards.
  static double applyOperationStep(double v, DataConverterStepData step) {
    final int opIdx = step.flags.clamp(0, DataConverterOp.values.length - 1);
    final DataConverterOp op = DataConverterOp.values[opIdx];
    return switch (op) {
      DataConverterOp.add => v + step.p0,
      DataConverterOp.sub => v - step.p0,
      DataConverterOp.mul => v * step.p0,
      DataConverterOp.div => step.p0.abs() > 1e-12 ? v / step.p0 : 0.0,
      DataConverterOp.mod => step.p0.abs() > 1e-12 ? v % step.p0 : 0.0,
      DataConverterOp.round => v.roundToDouble(),
      DataConverterOp.floor => v.floorToDouble(),
      DataConverterOp.ceil => v.ceilToDouble(),
    };
  }

  /// Formats a numeric or color value using a [DataConverterStepKind.toStringFmt] step.
  static String applyToStringStep(
    double v,
    DataConverterStepData step, {
    int? colorArgb,
  }) {
    final int decimals = step.flags & 0x0F;
    final int roundIdx = (step.flags >> 4) & 0x03;
    final DataConverterRounding rounding = DataConverterRounding
        .values[roundIdx.clamp(0, DataConverterRounding.values.length - 1)];
    final bool stripTrailingZeros = (step.flags & 0x40) != 0;
    final bool hexFormat = (step.flags & 0x80) != 0;
    if (hexFormat) {
      if (colorArgb != null) {
        if (decimals == 6) {
          return '#${(colorArgb & 0xFFFFFF).toRadixString(16).toUpperCase().padLeft(6, '0')}';
        }
        return '#${(colorArgb & 0xFFFFFFFF).toRadixString(16).toUpperCase().padLeft(8, '0')}';
      }
      final int iv = switch (rounding) {
        DataConverterRounding.round => v.round(),
        DataConverterRounding.floor => v.floor(),
        DataConverterRounding.ceil => v.ceil(),
        DataConverterRounding.trunc => v.truncate(),
      };
      return iv < 0
          ? '-${(-iv).toRadixString(16).toUpperCase()}'
          : iv.toRadixString(16).toUpperCase();
    }
    final double factor = math.pow(10, decimals).toDouble();
    final double scaled = v * factor;
    double rounded = switch (rounding) {
          DataConverterRounding.round => scaled.roundToDouble(),
          DataConverterRounding.floor => scaled.floorToDouble(),
          DataConverterRounding.ceil => scaled.ceilToDouble(),
          DataConverterRounding.trunc => scaled.truncateToDouble(),
        } /
        factor;
    if (rounded.abs() < 1e-12) {
      rounded = 0.0;
    }
    String out = rounded.toStringAsFixed(decimals);
    if (stripTrailingZeros && decimals > 0 && out.contains('.')) {
      int end = out.length;
      while (end > 0 && out.codeUnitAt(end - 1) == 0x30) {
        end--;
      }
      if (end > 0 && out.codeUnitAt(end - 1) == 0x2E) {
        end--;
      }
      out = out.substring(0, end);
    }
    return out;
  }

  /// Evaluates easing `f(t)` for a [DataConverterStepKind.interpolate] step.
  static double evaluateInterpolatorEasing(
    double t,
    DataConverterStepData step,
  ) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    final int easingIdx =
        (step.flags & 0x0F).clamp(0, DataConverterEasing.values.length - 1);
    final DataConverterEasing easing = DataConverterEasing.values[easingIdx];
    switch (easing) {
      case DataConverterEasing.linear:
        return t;
      case DataConverterEasing.cubic:
        return _evalCubicBezierY(t, step.p1, step.p2, step.p3, step.p4);
      case DataConverterEasing.elastic:
        final int dir = (step.flags >> 4) & 0x03; // 0=in, 1=out, 2=inOut
        final double amp = step.p1 > 0.0 ? step.p1 : 1.0;
        final double period = step.p2 > 1e-4 ? step.p2 : 0.4;
        return _evalElastic(t, dir, amp, period);
    }
  }

  static double _evalCubicBezierY(
    double x,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    double sampleX(double u) {
      final double inv = 1.0 - u;
      return 3.0 * inv * inv * u * x1 + 3.0 * inv * u * u * x2 + u * u * u;
    }

    double sampleDX(double u) {
      final double inv = 1.0 - u;
      return 3.0 * inv * inv * x1 +
          6.0 * inv * u * (x2 - x1) +
          3.0 * u * u * (1.0 - x2);
    }

    double u = x;
    for (int i = 0; i < 6; i++) {
      final double err = sampleX(u) - x;
      if (err.abs() < 1e-6) break;
      final double dx = sampleDX(u);
      if (dx.abs() < 1e-6) break;
      u = (u - err / dx).clamp(0.0, 1.0);
    }
    if ((sampleX(u) - x).abs() > 1e-5) {
      double lo = 0.0;
      double hi = 1.0;
      for (int i = 0; i < 16; i++) {
        final double mid = 0.5 * (lo + hi);
        if (sampleX(mid) < x) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      u = 0.5 * (lo + hi);
    }
    final double inv = 1.0 - u;
    return 3.0 * inv * inv * u * y1 + 3.0 * inv * u * u * y2 + u * u * u;
  }

  static double _evalElastic(
    double t,
    int dir,
    double amplitude,
    double period,
  ) {
    final double a = math.max(1.0, amplitude);
    final double s = (period / (2.0 * math.pi)) * math.asin(1.0 / a);
    switch (dir) {
      case 0: // easeIn
        final double u = t - 1.0;
        return -(a *
            math.pow(2.0, 10.0 * u) *
            math.sin((u - s) * (2.0 * math.pi) / period));
      case 2: // easeInOut
        final double u = t * 2.0 - 1.0;
        if (u < 0.0) {
          return -0.5 *
              a *
              math.pow(2.0, 10.0 * u) *
              math.sin((u - s) * (2.0 * math.pi) / period);
        }
        return 0.5 *
                a *
                math.pow(2.0, -10.0 * u) *
                math.sin((u - s) * (2.0 * math.pi) / period) +
            1.0;
      default: // 1 = easeOut
        return a *
                math.pow(2.0, -10.0 * t) *
                math.sin((t - s) * (2.0 * math.pi) / period) +
            1.0;
    }
  }

  /// Evaluates a formatted string from [db] for a text-run data binding.
  String evalStringBinding(
    DataBindData db, {
    LiveViewModelInstance? context,
    DataBindInterpolatorState Function(int stepIndex, double initialValue)?
        interpolatorForStep,
    double dtSeconds = 0.0,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(db.sourcePath, context: context);
    if (r == null) return '';
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];

    if (db.converterChain.isNotEmpty) {
      double numVal = switch (prop.kind) {
        ViewModelPropertyKind.number => r.$1.numbers[r.$2],
        ViewModelPropertyKind.boolean => r.$1.bools[r.$2] ? 1.0 : 0.0,
        ViewModelPropertyKind.enumVal => r.$1.enums[r.$2].toDouble(),
        ViewModelPropertyKind.color => r.$1.colors[r.$2].toDouble(),
        _ => 0.0,
      };
      bool boolVal = prop.kind == ViewModelPropertyKind.boolean
          ? r.$1.bools[r.$2]
          : numVal != 0.0;
      int? colorVal =
          prop.kind == ViewModelPropertyKind.color ? r.$1.colors[r.$2] : null;
      String? formatted;
      for (int si = 0; si < db.converterChain.length; si++) {
        final DataConverterStepData step = db.converterChain[si];
        switch (step.kind) {
          case DataConverterStepKind.rangeMapper:
            numVal = applyRangeMapperStep(numVal, step);
            colorVal = null;
          case DataConverterStepKind.operation:
            numVal = applyOperationStep(numVal, step);
            colorVal = null;
          case DataConverterStepKind.boolNegate:
            boolVal = !boolVal;
            numVal = boolVal ? 1.0 : 0.0;
          case DataConverterStepKind.boolToNumber:
            numVal = boolVal
                ? (step.p0 != 0.0 ? step.p0 : 1.0)
                : step.p1;
            colorVal = null;
          case DataConverterStepKind.interpolate:
            if (interpolatorForStep != null) {
              final DataBindInterpolatorState st =
                  interpolatorForStep(si, numVal);
              numVal = st.step(numVal, step.p0, dtSeconds, easingStep: step);
            }
          case DataConverterStepKind.toStringFmt:
            formatted = applyToStringStep(numVal, step, colorArgb: colorVal);
        }
      }
      if (formatted != null) return formatted;
      if (prop.kind == ViewModelPropertyKind.string) {
        return r.$1.strings[r.$2];
      }
      if ((numVal - numVal.roundToDouble()).abs() < 1e-4) {
        return numVal.round().toString();
      }
      return numVal.toStringAsFixed(1);
    }

    switch (prop.kind) {
      case ViewModelPropertyKind.string:
        return r.$1.strings[r.$2];
      case ViewModelPropertyKind.number:
        double v = r.$1.numbers[r.$2];
        if (db.converterKind == DataBindConverterKind.scale) {
          v *= db.converterParam;
        } else if (db.converterKind == DataBindConverterKind.offset) {
          v += db.converterParam;
        }
        if (db.converterKind == DataBindConverterKind.toStringInt ||
            db.converterKind == DataBindConverterKind.interpolateToStringInt ||
            (v - v.roundToDouble()).abs() < 1e-4) {
          return v.round().toString();
        }
        return v.toStringAsFixed(1);
      case ViewModelPropertyKind.boolean:
        return r.$1.bools[r.$2] ? 'true' : 'false';
      case ViewModelPropertyKind.enumVal:
        final int ei = r.$1.enums[r.$2];
        if (prop.refIndex < data.viewModelEnums.length) {
          final ViewModelEnumData en = data.viewModelEnums[prop.refIndex];
          if (ei >= 0 && ei < en.valueNameIds.length) {
            return data.stringAt(en.valueNameIds[ei]) ?? '';
          }
        }
        return ei.toString();
      case ViewModelPropertyKind.color:
        return '#${(r.$1.colors[r.$2] & 0xFFFFFFFF).toRadixString(16).toUpperCase().padLeft(8, '0')}';
      default:
        return '';
    }
  }

  /// Evaluates a numeric value from [db], applying any converter or converter chain.
  double evalNumberBinding(
    DataBindData db, {
    LiveViewModelInstance? context,
    DataBindInterpolatorState Function(int stepIndex, double initialValue)?
        interpolatorForStep,
    double dtSeconds = 0.0,
  }) {
    if (db.converterChain.isNotEmpty) {
      final (LiveViewModelInstance inst, int pi)? r =
          _resolvePath(db.sourcePath, context: context);
      final ViewModelPropertyKind? pKind = r != null
          ? data.viewModels[r.$1.viewModelIndex].properties[r.$2].kind
          : null;
      double v = switch (pKind) {
        ViewModelPropertyKind.number => r!.$1.numbers[r.$2],
        ViewModelPropertyKind.boolean => r!.$1.bools[r.$2] ? 1.0 : 0.0,
        ViewModelPropertyKind.enumVal => r!.$1.enums[r.$2].toDouble(),
        _ => getNumber(db.sourcePath, context: context),
      };
      bool boolVal = pKind == ViewModelPropertyKind.boolean
          ? r!.$1.bools[r.$2]
          : v != 0.0;
      for (int si = 0; si < db.converterChain.length; si++) {
        final DataConverterStepData step = db.converterChain[si];
        switch (step.kind) {
          case DataConverterStepKind.rangeMapper:
            v = applyRangeMapperStep(v, step);
          case DataConverterStepKind.operation:
            v = applyOperationStep(v, step);
          case DataConverterStepKind.boolNegate:
            boolVal = !boolVal;
            v = boolVal ? 1.0 : 0.0;
          case DataConverterStepKind.boolToNumber:
            v = boolVal ? (step.p0 != 0.0 ? step.p0 : 1.0) : step.p1;
          case DataConverterStepKind.interpolate:
            if (interpolatorForStep != null) {
              final DataBindInterpolatorState st = interpolatorForStep(si, v);
              v = st.step(v, step.p0, dtSeconds, easingStep: step);
            }
          case DataConverterStepKind.toStringFmt:
            break;
        }
      }
      return v;
    }

    double v = getNumber(db.sourcePath, context: context);
    switch (db.converterKind) {
      case DataBindConverterKind.scale:
        v *= db.converterParam;
      case DataBindConverterKind.offset:
        v += db.converterParam;
      case DataBindConverterKind.subtractConst:
        v = v > db.converterParam ? v - db.converterParam : 0.0;
      case DataBindConverterKind.rangeMapToVm:
        final double maxIn =
            db.converterParam.abs() > 1e-6 ? db.converterParam : 100.0;
        final double t = (v / maxIn).clamp(0.0, 1.0);
        final int maxVm = db.targetSubId >> 8;
        final int maxProp = db.targetSubId & 0xFF;
        final double maxOut = getNumber(<int>[maxVm, maxProp], context: context);
        v = t * maxOut;
      case DataBindConverterKind.boolToNumber:
        return getBool(db.sourcePath, context: context)
            ? (db.converterParam != 0.0 ? db.converterParam : 1.0)
            : 0.0;
      case DataBindConverterKind.none:
      case DataBindConverterKind.toStringInt:
      case DataBindConverterKind.interpolate:
      case DataBindConverterKind.interpolateToStringInt:
        break;
    }
    return v;
  }

  /// Evaluates a boolean value from [db] (supports bool, negated bool, or numeric `!= 0`).
  bool evalBoolBinding(
    DataBindData db, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(db.sourcePath, context: context);
    if (r == null) return false;
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];
    bool val = switch (prop.kind) {
      ViewModelPropertyKind.boolean => r.$1.bools[r.$2],
      ViewModelPropertyKind.number => r.$1.numbers[r.$2] != 0.0,
      ViewModelPropertyKind.enumVal => r.$1.enums[r.$2] != 0,
      _ => false,
    };
    for (final DataConverterStepData step in db.converterChain) {
      if (step.kind == DataConverterStepKind.boolNegate) {
        val = !val;
      }
    }
    return val;
  }

  /// Evaluates an integer index from [db] (supports enum, number, or boolean).
  int evalIntBinding(
    DataBindData db, {
    LiveViewModelInstance? context,
  }) {
    final (LiveViewModelInstance inst, int pi)? r =
        _resolvePath(db.sourcePath, context: context);
    if (r == null) return 0;
    final ViewModelPropertyData prop =
        data.viewModels[r.$1.viewModelIndex].properties[r.$2];
    if (db.converterChain.isNotEmpty ||
        db.converterKind != DataBindConverterKind.none) {
      return evalNumberBinding(db, context: context).round();
    }
    return switch (prop.kind) {
      ViewModelPropertyKind.enumVal => r.$1.enums[r.$2],
      ViewModelPropertyKind.number => r.$1.numbers[r.$2].round(),
      ViewModelPropertyKind.boolean => r.$1.bools[r.$2] ? 1 : 0,
      _ => 0,
    };
  }

  /// Evaluates a [VmTransitionConditionData] against the live ViewModel state.
  bool evaluateCondition(
    VmTransitionConditionData cond, {
    required bool ignoreTriggers,
    LiveViewModelInstance? context,
    int listIndex = 0,
    Map<int, double>? prevNumberCache,
    int conditionKey = 0,
  }) {
    final bool hasRhsPath =
        cond.rhsSourcePath != null && cond.rhsSourcePath!.length >= 2;
    switch (cond.kind) {
      case VmConditionKind.enumCompare:
        final int cur = getEnum(cond.sourcePath, context: context);
        final int rhs = hasRhsPath
            ? getEnum(cond.rhsSourcePath!, context: context)
            : cond.compareInt;
        return switch (cond.op) {
          ConditionOp.equal => cur == rhs,
          ConditionOp.notEqual => cur != rhs,
          ConditionOp.lessThan => cur < rhs,
          ConditionOp.lessThanOrEqual => cur <= rhs,
          ConditionOp.greaterThan => cur > rhs,
          ConditionOp.greaterThanOrEqual => cur >= rhs,
        };
      case VmConditionKind.triggerFired:
        if (ignoreTriggers) return false;
        return isTriggerFired(cond.sourcePath, context: context);
      case VmConditionKind.numberChanged:
        final double cur = getNumber(cond.sourcePath, context: context);
        if (prevNumberCache == null) return false;
        final double? prev = prevNumberCache[conditionKey];
        prevNumberCache[conditionKey] = cur;
        if (prev == null) return false;
        return (cur - prev).abs() > 1e-4;
      case VmConditionKind.numberCompare:
        final double cur = getNumber(cond.sourcePath, context: context);
        final double rhs = hasRhsPath
            ? getNumber(cond.rhsSourcePath!, context: context)
            : (cond.compareToListIndex
                ? listIndex.toDouble()
                : cond.compareValue);
        return switch (cond.op) {
          ConditionOp.equal => (cur - rhs).abs() < 1e-4,
          ConditionOp.notEqual => (cur - rhs).abs() >= 1e-4,
          ConditionOp.lessThan => cur < rhs,
          ConditionOp.lessThanOrEqual => cur <= rhs,
          ConditionOp.greaterThan => cur > rhs,
          ConditionOp.greaterThanOrEqual => cur >= rhs,
        };
      case VmConditionKind.boolCompare:
        final bool cur = getBool(cond.sourcePath, context: context);
        final bool rhs = hasRhsPath
            ? getBool(cond.rhsSourcePath!, context: context)
            : (cond.compareInt != 0);
        return cond.op == ConditionOp.notEqual ? cur != rhs : cur == rhs;
      case VmConditionKind.stringCompare:
        final String cur = getString(cond.sourcePath, context: context);
        final String rhs = hasRhsPath
            ? getString(cond.rhsSourcePath!, context: context)
            : (data.stringAt(cond.compareStringId) ?? '');
        return cond.op == ConditionOp.notEqual ? cur != rhs : cur == rhs;
      case VmConditionKind.colorCompare:
        final int cur = getColor(cond.sourcePath, context: context);
        final int rhs = hasRhsPath
            ? getColor(cond.rhsSourcePath!, context: context)
            : cond.compareInt;
        return cond.op == ConditionOp.notEqual ? cur != rhs : cur == rhs;
    }
  }

  /// Executes a [VmListenerActionData] mutation against the live ViewModel.
  void executeAction(
    VmListenerActionData action, {
    LiveViewModelInstance? context,
  }) {
    switch (action.op) {
      case VmActionOp.fireTrigger:
        fireTrigger(action.targetPath, context: context);
      case VmActionOp.setString:
        setString(
          action.targetPath,
          data.stringAt(action.stringValueId) ?? '',
          context: context,
        );
      case VmActionOp.setNumber:
        setNumber(action.targetPath, action.numberValue, context: context);
      case VmActionOp.addNumberFromPath:
        final double cur = getNumber(action.targetPath, context: context);
        final double delta = action.valuePath != null
            ? getNumber(action.valuePath!, context: context)
            : action.numberValue;
        setNumber(action.targetPath, cur + delta, context: context);
      case VmActionOp.subNumberFromPath:
        final double cur = getNumber(action.targetPath, context: context);
        final double delta = action.valuePath != null
            ? getNumber(action.valuePath!, context: context)
            : action.numberValue;
        setNumber(action.targetPath, cur - delta, context: context);
      case VmActionOp.mulNumberFromPath:
        final double cur = getNumber(action.targetPath, context: context);
        final double factor = action.valuePath != null
            ? getNumber(action.valuePath!, context: context)
            : action.numberValue;
        setNumber(action.targetPath, cur * factor, context: context);
      case VmActionOp.setEnum:
        setEnum(action.targetPath, action.intValue, context: context);
      case VmActionOp.setBool:
        setBool(action.targetPath, action.intValue != 0, context: context);
      case VmActionOp.toggleBool:
        setBool(
          action.targetPath,
          !getBool(action.targetPath, context: context),
          context: context,
        );
      case VmActionOp.setColor:
        setColor(action.targetPath, action.intValue, context: context);
      case VmActionOp.copyProperty:
        final List<int>? srcPath = action.valuePath;
        if (srcPath == null || srcPath.length < 2) return;
        final (LiveViewModelInstance dstInst, int dstPi)? dst =
            _resolvePath(action.targetPath, context: context);
        if (dst == null) return;
        final ViewModelPropertyKind dstKind =
            data.viewModels[dst.$1.viewModelIndex].properties[dst.$2].kind;
        switch (dstKind) {
          case ViewModelPropertyKind.number:
            setNumber(
              action.targetPath,
              getNumber(srcPath, context: context),
              context: context,
            );
          case ViewModelPropertyKind.string:
            setString(
              action.targetPath,
              getString(srcPath, context: context),
              context: context,
            );
          case ViewModelPropertyKind.boolean:
            setBool(
              action.targetPath,
              getBool(srcPath, context: context),
              context: context,
            );
          case ViewModelPropertyKind.color:
            setColor(
              action.targetPath,
              getColor(srcPath, context: context),
              context: context,
            );
          case ViewModelPropertyKind.enumVal:
            setEnum(
              action.targetPath,
              getEnum(srcPath, context: context),
              context: context,
            );
          case ViewModelPropertyKind.trigger:
            if (isTriggerFired(srcPath, context: context)) {
              fireTrigger(action.targetPath, context: context);
            }
          case ViewModelPropertyKind.viewModel:
          case ViewModelPropertyKind.list:
            break;
        }
    }
  }

  (LiveViewModelInstance inst, int propIdx, ViewModelPropertyData prop)?
      _resolveSegsFrom(LiveViewModelInstance? start, List<String> segs) {
    LiveViewModelInstance? cur = start;
    if (cur == null || segs.isEmpty) return null;
    for (int si = 0; si < segs.length; si++) {
      final String seg = segs[si];
      final ViewModelDefData def = data.viewModels[cur!.viewModelIndex];
      int found = -1;
      for (int pi = 0; pi < def.properties.length; pi++) {
        if (data.stringAt(def.properties[pi].nameId) == seg) {
          found = pi;
          break;
        }
      }
      if (found < 0) return null;
      final ViewModelPropertyData prop = def.properties[found];
      if (si == segs.length - 1) {
        return (cur, found, prop);
      }
      if (prop.kind != ViewModelPropertyKind.viewModel) return null;
      cur = cur.nestedInstances[found];
      if (cur == null) return null;
    }
    return null;
  }

  /// Resolves a dot- or slash-delimited property path (e.g. `"Button.Pressed"`,
  /// `"Button/Pressed"`, `"Item_Selection.Item_Selection"`, `"Item_Value"`)
  /// starting from [compositionIndex]'s active ViewModel, falling back only to
  /// the primary root composition's ViewModel (`defaultCompositionIndex`) when
  /// [compositionIndex]'s own VM does not declare the property.
  (LiveViewModelInstance inst, int propIdx, ViewModelPropertyData prop)?
      resolveNamedPath(int compositionIndex, String dotPath) {
    final List<String> segs = dotPath
        .split(RegExp(r'[./]'))
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);
    if (segs.isEmpty) return null;
    final LiveViewModelInstance? own =
        defaultInstanceForComposition(compositionIndex);
    final (LiveViewModelInstance, int, ViewModelPropertyData)? direct =
        _resolveSegsFrom(own, segs);
    if (direct != null) return direct;
    // Root-composition fallback: e.g. a hosted sub-artboard whose own VM is
    // empty referencing a property owned by the root composition's VM.
    final LiveViewModelInstance? rootInst =
        defaultInstanceForComposition(data.defaultCompositionIndex);
    if (rootInst != null && !identical(rootInst, own)) {
      final (LiveViewModelInstance, int, ViewModelPropertyData)? fromRoot =
          _resolveSegsFrom(rootInst, segs);
      if (fromRoot != null) return fromRoot;
    }
    return null;
  }

  /// Sets a property by dot-delimited name relative to [compositionIndex]'s
  /// active ViewModel (used to sync unified UI controls with Canonical Rive).
  bool setPropertyByName(
    int compositionIndex,
    String dotPath,
    Object value,
  ) {
    final (LiveViewModelInstance inst, int pi, ViewModelPropertyData prop)? r =
        resolveNamedPath(compositionIndex, dotPath);
    if (r == null) return false;
    final LiveViewModelInstance inst = r.$1;
    final int pi = r.$2;
    final ViewModelPropertyData prop = r.$3;
    switch (prop.kind) {
      case ViewModelPropertyKind.number:
        if (value is num) {
          inst.numbers[pi] = value.toDouble();
          version++;
          _notifyPropertyChanged(inst, pi);
          return true;
        }
      case ViewModelPropertyKind.string:
        if (value is String) {
          inst.strings[pi] = value;
          version++;
          _notifyPropertyChanged(inst, pi);
          return true;
        }
      case ViewModelPropertyKind.boolean:
        if (value is bool) {
          inst.bools[pi] = value;
          version++;
          _notifyPropertyChanged(inst, pi);
          return true;
        }
      case ViewModelPropertyKind.color:
        if (value is int) {
          inst.colors[pi] = value;
          version++;
          _notifyPropertyChanged(inst, pi);
          return true;
        }
      case ViewModelPropertyKind.enumVal:
        if (value is int) {
          inst.enums[pi] = value;
          version++;
          _notifyPropertyChanged(inst, pi);
          return true;
        }
        if (value is String && prop.refIndex < data.viewModelEnums.length) {
          final ViewModelEnumData en = data.viewModelEnums[prop.refIndex];
          for (int ei = 0; ei < en.valueNameIds.length; ei++) {
            if (data.stringAt(en.valueNameIds[ei]) == value) {
              inst.enums[pi] = ei;
              version++;
              _notifyPropertyChanged(inst, pi);
              return true;
            }
          }
        }
      case ViewModelPropertyKind.trigger:
        inst.triggers[pi] = true;
        version++;
        _notifyPropertyChanged(inst, pi);
        return true;
      case ViewModelPropertyKind.viewModel:
      case ViewModelPropertyKind.list:
        return false;
    }
    return false;
  }

  /// Fires a ViewModel trigger by dot-delimited name relative to
  /// [compositionIndex]'s active ViewModel.
  bool fireTriggerByName(int compositionIndex, String dotPath) =>
      setPropertyByName(compositionIndex, dotPath, true);
}
