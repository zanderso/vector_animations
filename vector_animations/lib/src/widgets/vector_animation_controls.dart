// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Ready-to-use playback scrubber and state-machine control panel for
/// [VectorAnimationController].
library;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

import 'vector_animation_controller.dart';

/// Displays interactive playback controls (play/pause, reset, timeline
/// scrubber, speed selector, loop mode toggle, and state-machine inputs) bound
/// to a [VectorAnimationController].
class VectorAnimationControls extends StatefulWidget {
  /// Creates a [VectorAnimationControls] panel bound to [controller].
  const VectorAnimationControls({
    super.key,
    required this.controller,
    this.showPlaybackControls = true,
    this.showSpeedSelector = true,
    this.showStateMachineInputs = true,
    this.verticalStateMachineLayout = false,
  });

  /// Controller driven by these controls.
  final VectorAnimationController controller;

  /// Whether to render the transport row (play/pause, reset, scrubber, loop).
  final bool showPlaybackControls;

  /// Whether to render playback speed chips (`0.5x`, `1x`, `2x`).
  final bool showSpeedSelector;

  /// Whether to render interactive controls for state machine inputs when
  /// active.
  final bool showStateMachineInputs;

  /// Whether to lay out state machine controls vertically (e.g. for a desktop
  /// side panel) instead of in a compact horizontal [Wrap].
  final bool verticalStateMachineLayout;

  @override
  State<VectorAnimationControls> createState() =>
      _VectorAnimationControlsState();
}

class _VectorAnimationControlsState extends State<VectorAnimationControls> {
  StateMachineData? _cachedSm;
  VectorAnimationData? _cachedData;
  _StateMachineMeta? _cachedMeta;

  VectorAnimationController get controller => widget.controller;
  bool get showPlaybackControls => widget.showPlaybackControls;
  bool get showSpeedSelector => widget.showSpeedSelector;
  bool get showStateMachineInputs => widget.showStateMachineInputs;
  bool get verticalStateMachineLayout => widget.verticalStateMachineLayout;

  _StateMachineMeta? _getCachedStateMachineMeta() {
    final StateMachineData? sm = controller.evaluator?.stateMachine?.machine;
    final VectorAnimationData? data = controller.animation?.data;
    if (identical(sm, _cachedSm) && identical(data, _cachedData)) {
      return _cachedMeta;
    }
    _cachedSm = sm;
    _cachedData = data;
    _cachedMeta = _extractStateMachineMeta(sm, data);
    return _cachedMeta;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, _) {
        final _StateMachineMeta? smMeta = _getCachedStateMachineMeta();
        final bool smActive = controller.isStateMachineActive;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (showPlaybackControls)
              Row(
                children: <Widget>[
                  IconButton(
                    tooltip: controller.isPlaying ? 'Pause' : 'Play',
                    icon: Icon(
                      controller.isPlaying ? Icons.pause : Icons.play_arrow,
                    ),
                    onPressed: controller.isPlaying
                        ? controller.pause
                        : controller.play,
                  ),
                  IconButton(
                    tooltip: 'Reset',
                    icon: const Icon(Icons.replay),
                    onPressed: controller.reset,
                  ),
                  Expanded(
                    child: Semantics(
                      label: 'Animation timeline progress',
                      child: Slider(
                        value: controller.progress.clamp(0.0, 1.0),
                        semanticFormatterCallback: (double v) =>
                            '${(v * 100).round()}%',
                        onChanged: smActive ? null : controller.seek,
                      ),
                    ),
                  ),
                  Text(
                    smActive
                        ? 'SM'
                        : '${controller.currentFrame.toStringAsFixed(0)}/${controller.outPoint.toStringAsFixed(0)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (!showSpeedSelector)
                    PopupMenuButton<double>(
                      tooltip: 'Playback speed',
                      initialValue: controller.speed,
                      onSelected: (double sp) => controller.speed = sp,
                      itemBuilder: (BuildContext context) =>
                          const <PopupMenuEntry<double>>[
                        PopupMenuItem<double>(value: 0.5, child: Text('0.5x')),
                        PopupMenuItem<double>(value: 1.0, child: Text('1.0x')),
                        PopupMenuItem<double>(value: 1.5, child: Text('1.5x')),
                        PopupMenuItem<double>(value: 2.0, child: Text('2.0x')),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        child: Text(
                          '${controller.speed == controller.speed.roundToDouble() ? controller.speed.toInt() : controller.speed}x',
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: smActive
                        ? 'Loop mode (controlled by state machine)'
                        : 'Loop mode: ${controller.loopMode.name}',
                    icon: Icon(_loopIcon(controller.loopMode)),
                    onPressed: smActive
                        ? null
                        : () {
                            final List<AnimationLoopMode> modes =
                                AnimationLoopMode.values;
                            final int next =
                                (controller.loopMode.index + 1) % modes.length;
                            controller.loopMode = modes[next];
                          },
                  ),
                ],
              ),
            if (showPlaybackControls && showSpeedSelector)
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  const Text('Speed:'),
                  for (final double sp in const <double>[0.5, 1.0, 1.5, 2.0])
                    ChoiceChip(
                      label: Text('${sp}x'),
                      selected: (controller.speed - sp).abs() < 0.01,
                      onSelected: (_) => controller.speed = sp,
                    ),
                ],
              ),
            if (showStateMachineInputs &&
                controller.isStateMachineActive &&
                smMeta != null)
              Padding(
                padding: EdgeInsets.only(top: showPlaybackControls ? 8 : 0),
                child: verticalStateMachineLayout
                    ? _buildVerticalStateMachineControls(context, smMeta)
                    : Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          _buildStateChip(context),
                          for (final _InputMeta inp in smMeta.inputs)
                            _buildInputControl(context, inp),
                        ],
                      ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildStateChip(BuildContext context) {
    final String stateLabel = controller.activeStateNames.isNotEmpty
        ? controller.activeStateNames.join(' • ')
        : (controller.activeStateName ?? 'Active');
    if (verticalStateMachineLayout) {
      final ThemeData theme = Theme.of(context);
      final ColorScheme cs = theme.colorScheme;
      return Container(
        key: const ValueKey<String>('sm_state_chip'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(Icons.account_tree, size: 16, color: cs.primary),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'State: $stateLabel',
                style: theme.textTheme.bodySmall,
                softWrap: true,
              ),
            ),
          ],
        ),
      );
    }
    return Chip(
      key: const ValueKey<String>('sm_state_chip'),
      avatar: const Icon(Icons.account_tree, size: 16),
      label: Text('State: $stateLabel'),
    );
  }

  Widget _buildVerticalStateMachineControls(
    BuildContext context,
    _StateMachineMeta smMeta,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildStateChip(context),
        if (smMeta.inputs.isNotEmpty) const SizedBox(height: 8),
        for (final _InputMeta inp in smMeta.inputs) ...<Widget>[
          _buildInputControl(context, inp),
          const SizedBox(height: 6),
        ],
      ],
    );
  }

  Widget _buildInputControl(BuildContext context, _InputMeta inp) {
    final String name = inp.name;
    switch (inp.kind) {
      case StateMachineInputKind.boolean:
        final bool val = controller.getBoolInput(name) ?? false;
        return InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => controller.setBoolInput(name, !val),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              mainAxisSize: verticalStateMachineLayout
                  ? MainAxisSize.max
                  : MainAxisSize.min,
              children: <Widget>[
                Checkbox(
                  key: ValueKey<String>('sm_bool_$name'),
                  value: val,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (bool? next) {
                    if (next != null) {
                      controller.setBoolInput(name, next);
                    }
                  },
                ),
                const SizedBox(width: 4),
                if (verticalStateMachineLayout)
                  Expanded(
                    child: Text(
                      name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  )
                else
                  Text(name),
              ],
            ),
          ),
        );
      case StateMachineInputKind.trigger:
        final ActionChip chip = ActionChip(
          key: ValueKey<String>('sm_trigger_$name'),
          avatar: const Icon(Icons.bolt, size: 16),
          label: Text(name, overflow: TextOverflow.ellipsis),
          onPressed: () => controller.fireTrigger(name),
        );
        return verticalStateMachineLayout
            ? Align(alignment: Alignment.centerLeft, child: chip)
            : chip;
      case StateMachineInputKind.number:
        final double val = controller.getNumberInput(name) ?? 0.0;
        final double minVal = inp.minValue;
        final double maxVal =
            inp.maxValue > minVal ? inp.maxValue : minVal + 1.0;
        final int? divisions = inp.divisions;
        final String displayVal = divisions != null
            ? val.round().toString()
            : val.toStringAsFixed(maxVal > 10 ? 0 : 2);
        final Widget slider = Semantics(
          label: name,
          child: Slider(
            key: ValueKey<String>('sm_number_$name'),
            value: val.clamp(minVal, maxVal),
            min: minVal,
            max: maxVal,
            divisions: divisions,
            label: divisions != null ? displayVal : null,
            semanticFormatterCallback: (double v) =>
                divisions != null ? v.round().toString() : v.toStringAsFixed(2),
            onChanged: (double v) => controller.setNumberInput(
              name,
              divisions != null ? v.roundToDouble() : v,
            ),
          ),
        );
        if (verticalStateMachineLayout) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '$name: $displayVal',
                style: Theme.of(context).textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
              slider,
            ],
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('$name: $displayVal'),
            SizedBox(width: 120, child: slider),
          ],
        );
    }
  }

  static _StateMachineMeta? _extractStateMachineMeta(
    StateMachineData? sm,
    VectorAnimationData? data,
  ) {
    if (sm == null || data == null) return null;
    final List<_InputMeta> inputs = <_InputMeta>[];
    for (int idx = 0; idx < sm.inputs.length; idx++) {
      final StateMachineInputData inp = sm.inputs[idx];
      final String name = data.stringAt(inp.nameId) ?? 'input';
      double minV = 0.0;
      double maxV = 1.0;
      int? divisions;
      if (inp.kind == StateMachineInputKind.number) {
        final (double lo, double hi, int? divs) =
            _inferNumberMeta(sm, idx, name, inp.defaultNumber);
        minV = lo;
        maxV = hi;
        divisions = divs;
      }
      inputs.add(
        _InputMeta(
          name,
          inp.kind,
          minValue: minV,
          maxValue: maxV,
          divisions: divisions,
        ),
      );
    }
    return _StateMachineMeta(inputs);
  }

  static (double, double, int?) _inferNumberMeta(
    StateMachineData sm,
    int inputIndex,
    String name,
    double defaultValue,
  ) {
    double? lo;
    double? hi;
    bool hasCondition = false;
    bool allIntConditions = true;
    bool usedInBlendOrJoystick = false;
    void record(double v) {
      lo = lo == null ? v : (v < lo! ? v : lo!);
      hi = hi == null ? v : (v > hi! ? v : hi!);
    }

    for (final StateMachineLayerData layer in sm.layers) {
      for (final StateTransitionData tr in layer.transitions) {
        for (final TransitionConditionData c in tr.conditions) {
          if (c.inputIndex == inputIndex) {
            hasCondition = true;
            if ((c.numberValue - c.numberValue.roundToDouble()).abs() > 1e-4) {
              allIntConditions = false;
            }
            record(c.numberValue);
          }
        }
      }
      for (final StateData st in layer.states) {
        if (st.kind == StateKind.blend1D && st.blendInputIndex == inputIndex) {
          usedInBlendOrJoystick = true;
          for (final Blend1DChildData child in st.blendChildren) {
            record(child.value);
          }
        } else if (st.kind == StateKind.blendDirect) {
          final bool isJoystickAxis =
              name.endsWith('_x') || name.endsWith('_y');
          for (final Blend1DChildData child in st.blendChildren) {
            if (child.value >= 0.0 && child.value.round() == inputIndex) {
              usedInBlendOrJoystick = true;
              if (isJoystickAxis) {
                record(-1.0);
                record(1.0);
              } else {
                // Rive BlendAnimationDirect numeric inputs use 0..100 mix percent.
                record(0.0);
                record(100.0);
              }
            }
          }
        }
      }
    }

    if (name.endsWith('_x') || name.endsWith('_y')) {
      usedInBlendOrJoystick = true;
      record(-1.0);
      record(1.0);
    }

    if (lo != null && hi != null) {
      final double minBound = lo! > 0.0 ? 0.0 : lo!;
      final double maxBound = hi! <= minBound ? minBound + 1.0 : hi!;
      final double finalMin = defaultValue < minBound ? defaultValue : minBound;
      final double finalMax = defaultValue > maxBound ? defaultValue : maxBound;
      final double span = finalMax - finalMin;
      final int? divs = (hasCondition &&
              allIntConditions &&
              !usedInBlendOrJoystick &&
              span >= 1.0 &&
              span <= 20.0 &&
              (span - span.roundToDouble()).abs() < 1e-4)
          ? span.round()
          : null;
      return (finalMin, finalMax, divs);
    }
    final double minBound = defaultValue < 0.0 ? -100.0 : 0.0;
    final double maxBound = defaultValue.abs() <= 1.0 ? 1.0 : 100.0;
    return (minBound, maxBound, null);
  }

  static IconData _loopIcon(AnimationLoopMode mode) => switch (mode) {
        AnimationLoopMode.oneShot => Icons.looks_one,
        AnimationLoopMode.loop => Icons.repeat,
        AnimationLoopMode.pingPong => Icons.swap_horiz,
      };
}

final class _InputMeta {
  const _InputMeta(
    this.name,
    this.kind, {
    this.minValue = 0.0,
    this.maxValue = 1.0,
    this.divisions,
  });

  final String name;
  final StateMachineInputKind kind;
  final double minValue;
  final double maxValue;
  final int? divisions;
}

final class _StateMachineMeta {
  const _StateMachineMeta(this.inputs);

  final List<_InputMeta> inputs;
}
