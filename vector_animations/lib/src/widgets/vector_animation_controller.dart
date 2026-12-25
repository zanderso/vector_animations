// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'vector_animation_widget.dart';
/// Playback and interactive state-machine controller for [VectorAnimation].
library;

import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:vector_animations_codec/vector_animations_codec.dart';

import '../runtime/animation_evaluator.dart';
import '../runtime/animation_renderer.dart';
import '../runtime/audio_delegate.dart';
import '../runtime/compiled_animation.dart';
import '../runtime/view_model_runtime.dart';
import 'audio_cue_scheduler.dart';

/// Controls playback, scrubbing, timeline selection, and interactive state
/// machine inputs for a [VectorAnimation] widget.
///
/// Attach a single [VectorAnimationController] to a [VectorAnimation] widget
/// to play, pause, seek, adjust speed/looping, switch named timeline clips, or
/// drive Rive-compatible state machine inputs (`setBoolInput`,
/// `setNumberInput`, `fireTrigger`).
final class VectorAnimationController extends ChangeNotifier {
  /// Creates a [VectorAnimationController].
  VectorAnimationController({
    bool autoPlay = true,
    double speed = 1.0,
    double? maxFps,
    AnimationLoopMode? loopMode,
    String? initialAnimationName,
    String? initialStateMachineName,
    VectorAnimationAudioDelegate? audioDelegate,
    this.onComplete,
    this.onLoop,
    this.onStateChanged,
    this.onEvent,
  })  : assert(
          maxFps == null || (maxFps > 0.0 && maxFps.isFinite),
          'maxFps must be a positive finite number or null.',
        ),
        _isPlaying = autoPlay,
        _speed = speed,
        _maxFps = maxFps,
        _loopModeOverride = loopMode,
        _requestedAnimationName = initialAnimationName,
        _requestedStateMachineName = initialStateMachineName,
        _audioScheduler = AudioCueScheduler(delegate: audioDelegate) {
    if (kFlutterMemoryAllocationsEnabled) {
      ChangeNotifier.maybeDispatchObjectCreation(this);
    }
  }

  /// Callback invoked when a [AnimationLoopMode.oneShot] clip finishes.
  VoidCallback? onComplete;

  /// Callback invoked each time a [AnimationLoopMode.loop] clip wraps or a
  /// [AnimationLoopMode.pingPong] clip bounces at a boundary.
  VoidCallback? onLoop;

  /// Callback invoked whenever the active state machine state names change.
  void Function(List<String> activeStates)? onStateChanged;

  /// Callback invoked when the active state machine fires a named Rive event.
  void Function(String eventName)? onEvent;

  CompiledAnimation? _animation;
  AnimationEvaluator? _evaluator;
  final AudioCueScheduler _audioScheduler;
  bool _isPlaying;
  double _speed;
  double? _maxFps;
  AnimationLoopMode? _loopModeOverride;
  String? _requestedAnimationName;
  String? _requestedStateMachineName;
  double? _segmentStartFrame;
  double? _segmentEndFrame;
  List<String> _lastReportedStates = const <String>[];

  int _activeCompositionIndex = 0;
  int _activeAnimationIndex = 0;
  int _activeStateMachineIndex = 0;
  double _currentFrame = 0.0;
  bool _pingPongReverse = false;
  bool _usingStateMachine = false;
  int _triggerSequence = 0;
  String? _lastFiredTrigger;
  int _advanceSequence = 0;
  double _lastAdvanceDt = 0.0;
  int _resetSequence = 0;
  final Map<String, ui.Image> _imageOverrides = <String, ui.Image>{};
  final Set<String> _hiddenNodeNames = <String>{};
  final Map<String, String> _textOverrides = <String, String>{};
  final Map<String, ui.Color> _colorOverrides = <String, ui.Color>{};
  late final Map<String, String> _textOverridesView =
      UnmodifiableMapView<String, String>(_textOverrides);
  late final Map<String, ui.Color> _colorOverridesView =
      UnmodifiableMapView<String, ui.Color>(_colorOverrides);

  /// Runtime bitmap sprite overrides keyed by node/entity name (e.g., SVGA `imageKey`).
  Map<String, ui.Image> get imageOverrides => _imageOverrides;

  /// Runtime hidden node names keyed by node/entity name (e.g., SVGA `imageKey`).
  Set<String> get hiddenNodeNames => _hiddenNodeNames;

  /// Runtime text overrides keyed by text node name.
  Map<String, String> get textOverrides => _textOverridesView;

  /// Runtime solid color overrides keyed by node or ancestor group name.
  Map<String, ui.Color> get colorOverrides => _colorOverridesView;

  /// Replaces the raster image drawn by nodes named [key] (such as SVGA
  /// `imageKey` sprites). Pass `null` to restore the embedded image.
  void setImage(String key, ui.Image? image) {
    if (image == null) {
      if (_imageOverrides.remove(key) != null) notifyListeners();
    } else {
      _imageOverrides[key] = image;
      notifyListeners();
    }
  }

  /// Clears all runtime image overrides.
  void clearImageOverrides() {
    if (_imageOverrides.isNotEmpty) {
      _imageOverrides.clear();
      notifyListeners();
    }
  }

  /// Dynamically hides or shows nodes named [key] (such as SVGA `imageKey` sprites).
  void setHidden(String key, bool hidden) {
    final bool changed =
        hidden ? _hiddenNodeNames.add(key) : _hiddenNodeNames.remove(key);
    if (changed) notifyListeners();
  }

  /// Clears all runtime hidden-node overrides.
  void clearHiddenOverrides() {
    if (_hiddenNodeNames.isNotEmpty) {
      _hiddenNodeNames.clear();
      notifyListeners();
    }
  }

  /// Overrides the rendered text of text nodes named [key].
  ///
  /// Pass `null` to restore the authored string. Stored overrides are
  /// automatically re-applied whenever a [CompiledAnimation] attaches.
  void setText(String key, String? text) {
    if (text == null) {
      if (_textOverrides.remove(key) == null) return;
      _applyTextOverrideToEvaluator(key, null);
      notifyListeners();
      return;
    }
    _textOverrides[key] = text;
    _applyTextOverrideToEvaluator(key, text);
    notifyListeners();
  }

  /// Clears all runtime text overrides.
  void clearTextOverrides() {
    if (_textOverrides.isEmpty) return;
    final List<String> keys = _textOverrides.keys.toList(growable: false);
    _textOverrides.clear();
    for (final String key in keys) {
      _applyTextOverrideToEvaluator(key, null);
    }
    notifyListeners();
  }

  /// Overrides solid fill and stroke paint colors on nodes named [key] (and
  /// descendants of groups named [key]).
  ///
  /// Gradient and custom shaders are left intact, and paint/group opacity
  /// modulation is preserved. Pass `null` to restore authored colors.
  void setColor(String key, ui.Color? color) {
    if (color == null) {
      if (_colorOverrides.remove(key) != null) notifyListeners();
      return;
    }
    if (_colorOverrides[key] == color) return;
    _colorOverrides[key] = color;
    notifyListeners();
  }

  /// Clears all runtime color overrides.
  void clearColorOverrides() {
    if (_colorOverrides.isEmpty) return;
    _colorOverrides.clear();
    notifyListeners();
  }

  void _applyTextOverrideToNode(
    AnimationEvaluator eval,
    VectorAnimationData data,
    int compIdx,
    NodeData node,
    String? text,
  ) {
    final int cfgId = node.textConfigId;
    if (cfgId == kNoResourceId || cfgId >= data.textConfigs.length) return;
    final TextConfigData tc = data.textConfigs[cfgId];
    final int runCount = tc.runs.isEmpty ? 1 : tc.runs.length;
    for (int ri = 0; ri < runCount; ri++) {
      if (text != null) {
        eval.setTextRunOverride(
          cfgId,
          ri,
          ri == 0 ? text : '',
          compositionIndex: compIdx,
        );
      } else {
        eval.clearTextRunOverride(cfgId, ri, compositionIndex: compIdx);
      }
    }
  }

  void _applyTextOverrideToEvaluator(String key, String? text) {
    final CompiledAnimation? anim = _animation;
    final AnimationEvaluator? eval = _evaluator;
    if (anim == null || eval == null) return;
    final VectorAnimationData data = anim.data;
    for (int compIdx = 0; compIdx < data.compositions.length; compIdx++) {
      final List<NodeData> nodes = data.compositions[compIdx].nodes;
      for (int ni = 0; ni < nodes.length; ni++) {
        final NodeData node = nodes[ni];
        if (node.kind == NodeKind.text && data.stringAt(node.nameId) == key) {
          _applyTextOverrideToNode(eval, data, compIdx, node, text);
        }
      }
    }
  }

  void _reapplyTextOverrides() {
    if (_textOverrides.isEmpty) return;
    for (final MapEntry<String, String> entry in _textOverrides.entries) {
      _applyTextOverrideToEvaluator(entry.key, entry.value);
    }
  }

  /// Whether an animation asset has been decoded and attached.
  bool get isLoaded => _animation != null;

  /// Attached [CompiledAnimation], or `null` while loading.
  CompiledAnimation? get animation => _animation;

  /// Active [AnimationEvaluator], or `null` while loading.
  AnimationEvaluator? get evaluator => _evaluator;

  /// Whether playback is currently advancing.
  bool get isPlaying => _isPlaying;

  /// Optional audio playback delegate synchronized with VANIM audio cues.
  VectorAnimationAudioDelegate? get audioDelegate => _audioScheduler.delegate;
  set audioDelegate(VectorAnimationAudioDelegate? value) {
    _audioScheduler.setDelegate(value, _audioState);
  }

  /// Whether the attached animation declares any embedded or external audio.
  bool get hasAudio => _animation?.hasAudio ?? false;

  /// Audio assets declared by the attached animation.
  List<AudioAssetData> get audioAssets =>
      _animation?.audioAssets ?? const <AudioAssetData>[];

  /// Timed and event-bound audio cues declared by the attached animation.
  List<AudioCueData> get audioCues =>
      _animation?.audioCues ?? const <AudioCueData>[];

  AudioPlaybackState _audioState() => (
        isPlaying: _isPlaying,
        usingStateMachine: _usingStateMachine,
        compositionIndex: _activeCompositionIndex,
        animationIndex: _activeAnimationIndex,
        currentFrame: _currentFrame,
        fps: fps,
        speed: _speed * (_activeClip?.speed ?? 1.0),
      );

  /// Playback speed multiplier (`1.0` = normal speed, negative = reverse).
  double get speed => _speed;
  set speed(double value) {
    if (_speed == value) return;
    _speed = value;
    _audioScheduler.setSpeed(value * (_activeClip?.speed ?? 1.0));
    notifyListeners();
  }

  /// Optional maximum frames-per-second cap applied by [VectorAnimation]'s
  /// frame ticker (`null` = uncapped display refresh rate).
  double? get maxFps => _maxFps;
  set maxFps(double? value) {
    assert(
      value == null || (value > 0.0 && value.isFinite),
      'maxFps must be a positive finite number or null.',
    );
    if (_maxFps == value) return;
    _maxFps = value;
    notifyListeners();
  }

  /// Active playback loop mode.
  AnimationLoopMode get loopMode {
    if (_loopModeOverride != null) return _loopModeOverride!;
    final AnimationClipData? clip = _activeClip;
    return clip?.loopMode ?? AnimationLoopMode.loop;
  }

  set loopMode(AnimationLoopMode mode) {
    if (_loopModeOverride == mode) return;
    _loopModeOverride = mode;
    notifyListeners();
  }

  /// Clears any explicit [loopMode] override so playback reverts to the active
  /// clip's authored loop mode.
  void clearLoopModeOverride() {
    if (_loopModeOverride == null) return;
    _loopModeOverride = null;
    notifyListeners();
  }

  /// Restricts linear timeline playback to `[startFrame, endFrame]` (clamped
  /// to the active clip's authored `[inPoint, outPoint]`).
  void setSegment(double startFrame, double endFrame) {
    final double clipIn =
        _activeClip?.inPoint ?? _animation?.data.inPoint ?? 0.0;
    final double clipOut =
        _activeClip?.outPoint ?? _animation?.data.outPoint ?? 60.0;
    final double lo = startFrame.clamp(clipIn, clipOut);
    final double hi = endFrame.clamp(lo, clipOut);
    _segmentStartFrame = lo;
    _segmentEndFrame = hi;
    _currentFrame = _currentFrame.clamp(lo, hi);
    if (!_usingStateMachine) {
      _evaluator?.evaluateClip(_activeAnimationIndex, _currentFrame);
    }
    notifyListeners();
  }

  /// Clears any active playback segment set by [setSegment].
  void clearSegment() {
    if (_segmentStartFrame == null && _segmentEndFrame == null) return;
    _segmentStartFrame = null;
    _segmentEndFrame = null;
    notifyListeners();
  }

  /// Whether an interactive state machine is currently driving playback.
  bool get isStateMachineActive => _usingStateMachine;

  /// Index of the active composition / artboard being rendered.
  int get activeCompositionIndex => _activeCompositionIndex;

  /// Index of the active timeline clip when not using a state machine.
  int get activeAnimationIndex => _activeAnimationIndex;

  /// Index of the active state machine when [isStateMachineActive] is true.
  int get activeStateMachineIndex => _activeStateMachineIndex;

  /// Most recent `(clipIndex, frame, weight)` blend tuples emitted by the
  /// active state machine (empty when in timeline mode).
  List<(int clipIdx, double frame, double weight)>
      get activeStateMachineSamples => _usingStateMachine
          ? (_evaluator?.stateMachine?.lastSamples ??
              const <(int, double, double)>[])
          : const <(int, double, double)>[];

  /// Current frame position within the active clip.
  double get currentFrame => _currentFrame;

  /// Frames per second of the active clip (or global default).
  double get fps => _activeClip?.fps ?? _animation?.data.fps ?? 60.0;

  /// Start frame of the active clip (or active playback segment).
  double get inPoint {
    final double clipIn =
        _activeClip?.inPoint ?? _animation?.data.inPoint ?? 0.0;
    return _segmentStartFrame ?? clipIn;
  }

  /// End frame of the active clip (or active playback segment).
  double get outPoint {
    final double clipOut =
        _activeClip?.outPoint ?? _animation?.data.outPoint ?? 60.0;
    return _segmentEndFrame ?? clipOut;
  }

  /// Total duration in frames.
  double get totalFrames => (outPoint - inPoint).clamp(0.0, double.infinity);

  /// Total playback duration as a [Duration].
  Duration get duration {
    if (fps <= 0.0) return Duration.zero;
    return Duration(microseconds: (totalFrames / fps * 1e6).round());
  }

  /// Normalized playback progress in `[0.0, 1.0]`.
  double get progress {
    final double total = totalFrames;
    if (total <= 1e-6) return 0.0;
    return ((_currentFrame - inPoint) / total).clamp(0.0, 1.0);
  }

  /// Name of the active state machine state on layer 0, if a state machine is
  /// running.
  String? get activeStateName => _evaluator?.stateMachine?.activeStateName;

  /// Active state names across all layers of the running state machine.
  List<String> get activeStateNames =>
      _evaluator?.stateMachine?.activeStateNames ?? const <String>[];

  /// Monotonic counter incremented on every [advance] tick so synced companion
  /// renderers (e.g., Canonical `package:rive` previews) can advance in exact
  /// deterministic lockstep with VANIM.
  int get advanceSequence => _advanceSequence;

  /// Time step (in seconds, scaled by [speed]) applied by the most recent
  /// [advance] call.
  double get lastAdvanceDt => _lastAdvanceDt;

  /// Monotonic counter incremented whenever [reset] is called.
  int get resetSequence => _resetSequence;

  /// Available composition / artboard names on the attached asset.
  List<String> get compositionNames {
    final VectorAnimationData? data = _animation?.data;
    if (data == null) return const <String>[];
    return List<String>.generate(
      data.compositions.length,
      (int i) {
        final String? nm = data.stringAt(data.compositions[i].nameId);
        return (nm != null && nm.isNotEmpty) ? nm : 'Artboard $i';
      },
      growable: false,
    );
  }

  /// Available animation names on the attached asset.
  List<String> get animationNames =>
      _animation?.animationNames ?? const <String>[];

  /// Available state machine names on the attached asset.
  List<String> get stateMachineNames {
    final VectorAnimationData? data = _animation?.data;
    if (data == null) return const <String>[];
    return List<String>.generate(
      data.stateMachines.length,
      (int i) {
        final String? nm = data.stringAt(data.stateMachines[i].nameId);
        return (nm != null && nm.isNotEmpty) ? nm : 'StateMachine $i';
      },
      growable: false,
    );
  }

  /// Available state machine input names, if a state machine is active.
  List<String> get stateMachineInputNames =>
      _evaluator?.stateMachine?.inputNames ?? const <String>[];

  AnimationClipData? get _activeClip {
    final CompiledAnimation? anim = _animation;
    if (anim == null ||
        _activeAnimationIndex < 0 ||
        _activeAnimationIndex >= anim.data.animations.length) {
      return null;
    }
    return anim.data.animations[_activeAnimationIndex];
  }

  /// Binds a decoded [CompiledAnimation] to this controller.
  ///
  /// Called internally by the widget when loading completes.
  void attach(CompiledAnimation compiled) {
    _animation = compiled;
    _evaluator = AnimationEvaluator(compiled);
    _reapplyTextOverrides();

    // Resolve requested state machine
    if (compiled.data.stateMachines.isNotEmpty &&
        (_requestedStateMachineName != null ||
            compiled.data.animations.isEmpty)) {
      final int smIdx = _requestedStateMachineName != null
          ? _findStateMachineIndex(
              compiled.data,
              _requestedStateMachineName!,
              fallback: 0,
            )
          : 0;
      final int compIdx = _compositionIndexForStateMachine(
        compiled.data,
        compiled.data.stateMachines[smIdx],
      );
      _evaluator!.stateMachine = _evaluator!.createStateMachineRunner(smIdx);
      _activeStateMachineIndex = smIdx;
      _activeCompositionIndex = compIdx;
      _usingStateMachine = true;
      _evaluator!.advanceStateMachine(0.0);
      _dispatchStateMachineCallbacks();
    } else {
      _usingStateMachine = false;
      final int defaultAnimIdx = compiled.data.defaultAnimationIndex.clamp(
        0,
        compiled.data.animations.isEmpty
            ? 0
            : compiled.data.animations.length - 1,
      );
      _activeAnimationIndex = _requestedAnimationName != null
          ? _findAnimationIndex(
              compiled.data,
              _requestedAnimationName!,
              fallback: defaultAnimIdx,
            )
          : defaultAnimIdx;
      _activeCompositionIndex = _activeClip?.compositionIndex ??
          compiled.data.defaultCompositionIndex;
      _currentFrame = inPoint;
      _evaluator!.evaluateClip(_activeAnimationIndex, _currentFrame);
    }

    _audioScheduler.attach(compiled, _audioState);
    notifyListeners();
  }

  /// Detaches the currently bound animation when the owning widget disposes.
  void detach() {
    _audioScheduler.detach();
    _animation = null;
    _evaluator = null;
    _usingStateMachine = false;
    _lastReportedStates = const <String>[];
  }

  @override
  void dispose() {
    detach();
    _imageOverrides.clear();
    _hiddenNodeNames.clear();
    _textOverrides.clear();
    _colorOverrides.clear();
    onComplete = null;
    onLoop = null;
    onStateChanged = null;
    onEvent = null;
    super.dispose();
  }

  /// Starts or resumes playback.
  void play() {
    if (_isPlaying) return;
    _isPlaying = true;
    _audioScheduler.setPaused(_audioState(), paused: false);
    notifyListeners();
  }

  /// Pauses playback at the current frame.
  void pause() {
    if (!_isPlaying) return;
    _isPlaying = false;
    _audioScheduler.setPaused(_audioState(), paused: true);
    notifyListeners();
  }

  /// Stops playback and rewinds to [inPoint] (or resets the active state
  /// machine back to its entry state when in state-machine mode).
  void stop() {
    _isPlaying = false;
    _pingPongReverse = false;
    _audioScheduler.stopAll();
    if (_usingStateMachine) {
      reset();
      return;
    }
    seekToFrame(inPoint);
  }

  /// Rewinds playback to [inPoint] without changing play/pause state.
  ///
  /// When a state machine is active, resets the state machine back to its
  /// initial entry state and default input values.
  void reset() {
    _pingPongReverse = false;
    _resetSequence++;
    _audioScheduler.stopAll();
    if (_usingStateMachine) {
      final CompiledAnimation? anim = _animation;
      if (anim != null &&
          _activeStateMachineIndex >= 0 &&
          _activeStateMachineIndex < anim.data.stateMachines.length) {
        _evaluator?.stateMachine =
            _evaluator?.createStateMachineRunner(_activeStateMachineIndex);
        _evaluator?.advanceStateMachine(0.0);
        _dispatchStateMachineCallbacks();
      }
      notifyListeners();
      return;
    }
    seekToFrame(inPoint);
  }

  /// Seeks to normalized [progress] in `[0.0, 1.0]`.
  void seek(double progress) {
    final double clamped = progress.clamp(0.0, 1.0);
    seekToFrame(inPoint + totalFrames * clamped);
  }

  /// Seeks directly to [frame] and evaluates the scene immediately.
  void seekToFrame(double frame) {
    _currentFrame = frame.clamp(inPoint, outPoint);
    if (!_usingStateMachine) {
      _evaluator?.evaluateClip(_activeAnimationIndex, _currentFrame);
      _audioScheduler.syncRangedCues(_audioState(), didSeekOrLoop: true);
    }
    notifyListeners();
  }

  /// Selects a composition / artboard by [index] and switches to its first
  /// associated state machine (if currently in state-machine mode and one
  /// exists for [index]) or its first timeline clip.
  void selectComposition(int index) {
    final CompiledAnimation? anim = _animation;
    if (anim == null || index < 0 || index >= anim.data.compositions.length) {
      return;
    }
    if (_usingStateMachine) {
      for (int i = 0; i < anim.data.stateMachines.length; i++) {
        if (_compositionIndexForStateMachine(
              anim.data,
              anim.data.stateMachines[i],
            ) ==
            index) {
          activateStateMachineByIndex(i);
          return;
        }
      }
    }
    _audioScheduler.stopAll();
    _usingStateMachine = false;
    _activeCompositionIndex = index;
    int firstClip = -1;
    for (int i = 0; i < anim.data.animations.length; i++) {
      if (anim.data.animations[i].compositionIndex == index) {
        firstClip = i;
        break;
      }
    }
    if (firstClip >= 0) {
      _activeAnimationIndex = firstClip;
      _currentFrame = inPoint;
      _pingPongReverse = false;
      _evaluator?.evaluateClip(_activeAnimationIndex, _currentFrame);
      _audioScheduler.syncRangedCues(_audioState(), didSeekOrLoop: true);
    } else {
      _evaluator?.resetToStatic();
    }
    notifyListeners();
  }

  /// Selects a timeline clip by [index] and switches out of state-machine mode.
  void selectAnimation(int index) {
    final CompiledAnimation? anim = _animation;
    if (anim == null || index < 0 || index >= anim.data.animations.length) {
      return;
    }
    _audioScheduler.stopAll();
    _usingStateMachine = false;
    _segmentStartFrame = null;
    _segmentEndFrame = null;
    _activeAnimationIndex = index;
    _activeCompositionIndex = anim.data.animations[index].compositionIndex;
    _currentFrame = inPoint;
    _pingPongReverse = false;
    _evaluator?.evaluateClip(_activeAnimationIndex, _currentFrame);
    _audioScheduler.syncRangedCues(_audioState(), didSeekOrLoop: true);
    notifyListeners();
  }

  /// Selects a timeline clip by [name].
  bool selectAnimationByName(String name) {
    final CompiledAnimation? anim = _animation;
    if (anim == null) {
      _requestedAnimationName = name;
      return false;
    }
    final int idx = _findAnimationIndex(anim.data, name);
    if (idx < 0) return false;
    selectAnimation(idx);
    return true;
  }

  /// Activates a state machine by [name] (or index `0` if omitted).
  bool activateStateMachine([String? name]) {
    final CompiledAnimation? anim = _animation;
    if (anim == null || anim.data.stateMachines.isEmpty) {
      _requestedStateMachineName = name;
      return false;
    }
    final int idx = name != null ? _findStateMachineIndex(anim.data, name) : 0;
    if (idx < 0) return false;
    return activateStateMachineByIndex(idx);
  }

  static int _findAnimationIndex(
    VectorAnimationData data,
    String name, {
    int fallback = -1,
  }) {
    for (int i = 0; i < data.animations.length; i++) {
      if (data.stringAt(data.animations[i].nameId) == name) return i;
    }
    return fallback;
  }

  static int _findStateMachineIndex(
    VectorAnimationData data,
    String name, {
    int fallback = -1,
  }) {
    for (int i = 0; i < data.stateMachines.length; i++) {
      if (data.stringAt(data.stateMachines[i].nameId) == name) return i;
    }
    return fallback;
  }

  /// Activates a state machine by [index].
  bool activateStateMachineByIndex(int index) {
    final CompiledAnimation? anim = _animation;
    if (anim == null || index < 0 || index >= anim.data.stateMachines.length) {
      return false;
    }
    final StateMachineData sm = anim.data.stateMachines[index];
    final int compIdx = _compositionIndexForStateMachine(anim.data, sm);
    _audioScheduler.stopAll();
    _evaluator?.stateMachine = _evaluator?.createStateMachineRunner(index);
    _activeStateMachineIndex = index;
    _activeCompositionIndex = compIdx;
    _usingStateMachine = true;
    _lastReportedStates = const <String>[];
    _evaluator?.advanceStateMachine(0.0);
    _dispatchStateMachineCallbacks();
    notifyListeners();
    return true;
  }

  /// Exits state-machine mode and returns to linear timeline clip playback.
  void deactivateStateMachine() {
    if (!_usingStateMachine) return;
    _audioScheduler.stopAll();
    _usingStateMachine = false;
    _evaluator?.stateMachine = null;
    if (_animation != null && _animation!.data.animations.isNotEmpty) {
      _evaluator?.evaluateClip(_activeAnimationIndex, _currentFrame);
      _audioScheduler.syncRangedCues(_audioState(), didSeekOrLoop: true);
    }
    notifyListeners();
  }

  /// Sets a 2D joystick state-machine input (`${name}_x`, `${name}_y`).
  void setJoystickInput(String name, double x, double y) {
    _evaluator?.stateMachine?.setJoystick(name, x, y);
    if (_usingStateMachine) {
      _evaluator?.advanceStateMachine(0.0);
      notifyListeners();
    }
  }

  /// Whether any 2D joystick input has been interactively modified since the
  /// current state machine was activated or reset.
  bool get isJoystickUserControlled =>
      _evaluator?.stateMachine?.hasUserControlledJoystick ?? false;

  static int? _firstAnimationIndexInState(StateData st, int animCount) {
    if (st.kind == StateKind.animation && st.animationIndex < animCount) {
      return st.animationIndex;
    }
    for (final Blend1DChildData child in st.blendChildren) {
      if (child.animationIndex < animCount) {
        return child.animationIndex;
      }
    }
    return null;
  }

  static int _compositionIndexForStateMachine(
    VectorAnimationData data,
    StateMachineData sm,
  ) {
    if (sm.compositionIndex >= 0 &&
        sm.compositionIndex < data.compositions.length) {
      return sm.compositionIndex;
    }
    final int animCount = data.animations.length;
    for (final StateMachineLayerData layer in sm.layers) {
      for (final StateData st in layer.states) {
        final int? animIdx = _firstAnimationIndexInState(st, animCount);
        if (animIdx != null) {
          return data.animations[animIdx].compositionIndex;
        }
      }
    }
    return data.defaultCompositionIndex;
  }

  /// Sets a boolean state machine input by [name].
  void setBoolInput(String name, bool value) {
    _evaluator?.stateMachine?.setBool(name, value);
    if (_usingStateMachine) {
      _evaluator?.advanceStateMachine(0.0);
      _dispatchStateMachineCallbacks();
      notifyListeners();
    }
  }

  /// Gets the current boolean value of state machine input [name].
  bool? getBoolInput(String name) => _evaluator?.stateMachine?.getBool(name);

  /// Sets a numeric state machine input by [name].
  void setNumberInput(String name, double value) {
    _evaluator?.stateMachine?.setNumber(name, value);
    if (_usingStateMachine) {
      _evaluator?.advanceStateMachine(0.0);
      _dispatchStateMachineCallbacks();
      notifyListeners();
    }
  }

  /// Gets the current numeric value of state machine input [name].
  double? getNumberInput(String name) =>
      _evaluator?.stateMachine?.getNumber(name);

  /// Monotonically increasing sequence counter incremented each time
  /// [fireTrigger] is called, allowing synced companion renderers to mirror
  /// one-shot triggers.
  int get triggerSequence => _triggerSequence;

  /// Name of the most recently fired state-machine trigger, if any.
  String? get lastFiredTrigger => _lastFiredTrigger;

  /// Fires a one-shot trigger state machine input by [name].
  void fireTrigger(String name) {
    _evaluator?.stateMachine?.fireTrigger(name);
    if (_usingStateMachine) {
      _triggerSequence++;
      _lastFiredTrigger = name;
      _evaluator?.advanceStateMachine(0.0);
      _dispatchStateMachineCallbacks();
      notifyListeners();
    }
  }

  /// Live ViewModel runtime for Rive Data-Binding animations, if present.
  ViewModelRuntime? get viewModelRuntime => _evaluator?.viewModelRuntime;

  /// Reads a ViewModel property by dot-delimited [dotPath] relative to the
  /// active composition's default ViewModel, or returns `null` if unavailable.
  Object? getViewModelProperty(String dotPath) {
    final ViewModelRuntime? vm = _evaluator?.viewModelRuntime;
    if (vm == null) return null;
    final (LiveViewModelInstance inst, int pi, ViewModelPropertyData prop)? r =
        vm.resolveNamedPath(_activeCompositionIndex, dotPath);
    if (r == null) return null;
    return switch (r.$3.kind) {
      ViewModelPropertyKind.number => r.$1.numbers[r.$2],
      ViewModelPropertyKind.string => r.$1.strings[r.$2],
      ViewModelPropertyKind.boolean => r.$1.bools[r.$2],
      ViewModelPropertyKind.color => r.$1.colors[r.$2],
      ViewModelPropertyKind.enumVal => r.$1.enums[r.$2],
      ViewModelPropertyKind.trigger => r.$1.triggers[r.$2],
      ViewModelPropertyKind.viewModel => r.$1.nestedInstances[r.$2],
      ViewModelPropertyKind.list => r.$1.numbers[r.$2].round(),
    };
  }

  /// Sets a ViewModel property by dot-delimited [dotPath] relative to the
  /// active composition's default ViewModel, re-evaluating and notifying
  /// listeners when updated.
  bool setViewModelProperty(String dotPath, Object value) {
    final ViewModelRuntime? vm = _evaluator?.viewModelRuntime;
    if (vm == null) return false;
    if (!vm.setPropertyByName(_activeCompositionIndex, dotPath, value)) {
      return false;
    }
    notifyViewModelChanged();
    return true;
  }

  /// Fires a ViewModel trigger by dot-delimited [dotPath] relative to the
  /// active composition's default ViewModel.
  bool fireViewModelTrigger(String dotPath) {
    final ViewModelRuntime? vm = _evaluator?.viewModelRuntime;
    if (vm == null) return false;
    if (!vm.fireTriggerByName(_activeCompositionIndex, dotPath)) return false;
    notifyViewModelChanged();
    return true;
  }

  /// Re-evaluates the current state machine or timeline frame after external
  /// mutations to [viewModelRuntime] and notifies listeners.
  void notifyViewModelChanged() {
    if (_evaluator == null) return;
    if (_usingStateMachine) {
      _evaluator!.advanceStateMachine(0.0);
      _dispatchStateMachineCallbacks();
    } else if (_animation != null && _animation!.data.animations.isNotEmpty) {
      _evaluator!.evaluateClip(_activeAnimationIndex, _currentFrame);
    }
    notifyListeners();
  }

  /// Forwards a pointer listener hit on [nodeIndex] to the active state
  /// machine.
  void handlePointerEvent(PointerListenerEvent event, int nodeIndex) {
    if (!_usingStateMachine) return;
    _evaluator?.stateMachine?.handlePointerEvent(event, nodeIndex);
    _evaluator?.advanceStateMachine(0.0);
    _dispatchStateMachineCallbacks();
    notifyListeners();
  }

  /// Dispatches a pointer event at composition-space [localPos] through
  /// [renderer] to the active state machine and any live nested precomp state
  /// machines.
  bool dispatchPointerEvent(
    PointerListenerEvent event,
    ui.Offset localPos,
    AnimationRenderer renderer,
  ) {
    if (!_usingStateMachine) return false;
    final StateMachineRunner? sm = _evaluator?.stateMachine;
    if (sm == null) return false;
    final bool handled = renderer.dispatchPointerEvent(
      event,
      localPos,
      sm,
      compositionIndex: _activeCompositionIndex,
    );
    if (handled) {
      _evaluator?.advanceStateMachine(0.0);
      _dispatchStateMachineCallbacks();
      notifyListeners();
    }
    return handled;
  }

  void _dispatchStateMachineCallbacks() {
    final StateMachineRunner? sm = _evaluator?.stateMachine;
    if (sm == null) return;
    if (sm.hasPendingFiredEvents) {
      final List<String> events = sm.drainFiredEvents();
      final void Function(String)? eventCb = onEvent;
      for (final String ev in events) {
        _audioScheduler.fireEvent(
          ev,
          compositionIndex: _activeCompositionIndex,
          speed: _speed,
        );
        eventCb?.call(ev);
      }
    }
    final List<String> curr = sm.activeStateNames;
    bool changed = curr.length != _lastReportedStates.length;
    if (!changed) {
      for (int i = 0; i < curr.length; i++) {
        if (curr[i] != _lastReportedStates[i]) {
          changed = true;
          break;
        }
      }
    }
    if (changed) {
      _lastReportedStates = List<String>.of(curr, growable: false);
      onStateChanged?.call(_lastReportedStates);
    }
  }

  static ({double frame, bool didLoop, bool reverse}) _foldPingPongFrame(
    double next,
    double inPoint,
    double outPoint,
    bool reverse,
  ) {
    if (next <= outPoint && next >= inPoint) {
      return (frame: next, didLoop: false, reverse: reverse);
    }
    // Fold arbitrarily large dt cleanly over the 2*total ping-pong period,
    // supporting both positive and negative playback speeds without sticking.
    final double total = outPoint - inPoint;
    final double period = 2.0 * total;
    double phase = (next - inPoint) % period;
    if (phase < 0.0) phase += period;
    // Determine how many boundary reflections occurred to flip direction accurately.
    final int bounces = next > outPoint
        ? ((next - inPoint) / total).floor()
        : (((inPoint - next) / total).floor() + 1);
    final double frame =
        phase <= total ? inPoint + phase : outPoint - (phase - total);
    return (
      frame: frame,
      didLoop: true,
      reverse: bounces.isOdd ? !reverse : reverse,
    );
  }

  ({double frame, bool didLoop, bool didComplete}) _resolveLoopFrame(
    double next,
    double deltaFrames,
  ) {
    final double total = totalFrames;
    switch (loopMode) {
      case AnimationLoopMode.oneShot:
        if (deltaFrames >= 0.0 && next >= outPoint) {
          _isPlaying = false;
          return (frame: outPoint, didLoop: false, didComplete: true);
        }
        if (deltaFrames < 0.0 && next <= inPoint) {
          _isPlaying = false;
          return (frame: inPoint, didLoop: false, didComplete: true);
        }
        return (frame: next, didLoop: false, didComplete: false);
      case AnimationLoopMode.loop:
        final bool didLoop = next >= outPoint || next < inPoint;
        double wrapped = inPoint + ((next - inPoint) % total);
        if (wrapped < inPoint) wrapped += total;
        return (frame: wrapped, didLoop: didLoop, didComplete: false);
      case AnimationLoopMode.pingPong:
        final ({double frame, bool didLoop, bool reverse}) folded =
            _foldPingPongFrame(next, inPoint, outPoint, _pingPongReverse);
        _pingPongReverse = folded.reverse;
        return (
          frame: folded.frame,
          didLoop: folded.didLoop,
          didComplete: false,
        );
    }
  }

  /// Advances the animation by [dtSeconds].
  ///
  /// Invoked automatically on every frame tick by the widget's `Ticker`, or
  /// manually in deterministic benchmarks and tests.
  void advance(double dtSeconds) {
    if (!_isPlaying || _animation == null || _evaluator == null) return;
    final double clipSpeed = _activeClip?.speed ?? 1.0;
    final double scaledDt = dtSeconds * _speed;

    if (_usingStateMachine) {
      final double smDt = scaledDt.abs();
      _lastAdvanceDt = smDt;
      _advanceSequence++;
      _evaluator!.advanceStateMachine(smDt);
      _dispatchStateMachineCallbacks();
      notifyListeners();
      return;
    }

    if (totalFrames <= 1e-6) return;

    final double prevFrame = _currentFrame;
    final double effectiveSpeed = _speed * clipSpeed;
    final double deltaFrames =
        dtSeconds * effectiveSpeed * fps * (_pingPongReverse ? -1.0 : 1.0);
    final ({double frame, bool didLoop, bool didComplete}) step =
        _resolveLoopFrame(_currentFrame + deltaFrames, deltaFrames);

    _currentFrame = step.frame;
    _evaluator!.evaluateClip(
      _activeAnimationIndex,
      _currentFrame,
      nestedDtSeconds: (dtSeconds * effectiveSpeed).abs(),
    );
    _syncTimelineAudio(
      prevFrame: prevFrame,
      currFrame: _currentFrame,
      didLoop: step.didLoop,
      didComplete: step.didComplete,
      effectiveSpeed: effectiveSpeed,
    );
    notifyListeners();
    if (step.didLoop) onLoop?.call();
    if (step.didComplete) onComplete?.call();
  }

  void _syncTimelineAudio({
    required double prevFrame,
    required double currFrame,
    required bool didLoop,
    required bool didComplete,
    required double effectiveSpeed,
  }) {
    final AudioPlaybackState audioState = _audioState();
    _audioScheduler
      ..syncRangedCues(audioState, didSeekOrLoop: didLoop)
      ..fireFrameOneShots(
        audioState,
        prevFrame: prevFrame,
        currFrame: currFrame,
        didLoop: didLoop,
        inPoint: inPoint,
        outPoint: outPoint,
      );
    _dispatchLinearClipEvents(
      prevFrame: prevFrame,
      currFrame: currFrame,
      didLoop: didLoop,
      effectiveSpeed: effectiveSpeed,
    );
    if (didComplete) {
      _audioScheduler.stopAll();
    }
  }

  void _dispatchLinearClipEvents({
    required double prevFrame,
    required double currFrame,
    required bool didLoop,
    required double effectiveSpeed,
  }) {
    final AnimationClipData? clip = _activeClip;
    final CompiledAnimation? anim = _animation;
    if (clip == null || anim == null || clip.events.isEmpty) return;
    final void Function(String)? eventCb = onEvent;
    for (final AnimationEventData ev in clip.events) {
      if (!AudioCueScheduler.didCrossFrame(
        ev.frame,
        prevFrame: prevFrame,
        currFrame: currFrame,
        didLoop: didLoop,
        inPoint: inPoint,
        outPoint: outPoint,
      )) {
        continue;
      }
      final String? name = anim.data.stringAt(ev.nameId);
      if (name == null || name.isEmpty) continue;
      _audioScheduler.fireEvent(
        name,
        compositionIndex: _activeCompositionIndex,
        speed: effectiveSpeed,
      );
      eventCb?.call(name);
    }
  }
}
