// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'svg_frontend.dart';

final class _ResolvedGradient {
  const _ResolvedGradient({
    required this.element,
    required this.stopsOwner,
    this.gradientUnits,
    this.spreadMethod,
    this.gradientTransform,
    this.x1,
    this.y1,
    this.x2,
    this.y2,
    this.cx,
    this.cy,
    this.r,
    this.fx,
    this.fy,
    this.fr,
  });

  final XmlElement element;
  final XmlElement stopsOwner;
  final String? gradientUnits;
  final String? spreadMethod;
  final String? gradientTransform;
  final String? x1;
  final String? y1;
  final String? x2;
  final String? y2;
  final String? cx;
  final String? cy;
  final String? r;
  final String? fx;
  final String? fy;
  final String? fr;
}

final class _SvgContext {
  _SvgContext({
    required this.doc,
    required this.comp,
    required this.anim,
    required this.fps,
    required this.viewportWidth,
    required this.viewportHeight,
    this.rootFontSize = 16.0,
    Map<String, XmlElement>? elementsById,
    Map<String, int>? useRefCounts,
    Map<String, int>? sharedUseComps,
    Map<String, int>? sharedPatternRowComps,
    Map<String, int>? shaderIdsById,
    Map<String, List<int>>? filterEffectIdsById,
    Set<String>? activeUseIds,
    Set<IrTrack>? nonRepeatingTracks,
    Map<IrTrack, _SmilTrackMeta>? trackMeta,
    List<_CssRule>? cssRules,
    Map<String, List<_CssKeyframeStop>>? cssKeyframes,
    Map<XmlElement, (double, double)>? resolvedSmilTimes,
    Map<String, (double, double)>? resolvedSmilTimesById,
  })  : elementsById = elementsById ?? <String, XmlElement>{},
        useRefCounts = useRefCounts ?? <String, int>{},
        sharedUseComps = sharedUseComps ?? <String, int>{},
        sharedPatternRowComps = sharedPatternRowComps ?? <String, int>{},
        shaderIdsById = shaderIdsById ?? <String, int>{},
        filterEffectIdsById = filterEffectIdsById ?? <String, List<int>>{},
        activeUseIds = activeUseIds ?? <String>{},
        nonRepeatingTracks = nonRepeatingTracks ?? <IrTrack>{},
        trackMeta = trackMeta ?? <IrTrack, _SmilTrackMeta>{},
        cssRules = cssRules ?? <_CssRule>[],
        cssKeyframes = cssKeyframes ?? <String, List<_CssKeyframeStop>>{},
        resolvedSmilTimes =
            resolvedSmilTimes ?? <XmlElement, (double, double)>{},
        resolvedSmilTimesById =
            resolvedSmilTimesById ?? <String, (double, double)>{};

  final IrDocument doc;
  final IrComposition comp;
  final IrAnimation anim;
  final double fps;
  double viewportWidth;
  double viewportHeight;
  double rootFontSize;

  double get viewportDiag =>
      math.sqrt(
        viewportWidth * viewportWidth + viewportHeight * viewportHeight,
      ) /
      math.sqrt2;

  final Map<String, XmlElement> elementsById;
  final Map<String, int> useRefCounts;
  final Map<String, int> sharedUseComps;
  final Map<String, int> sharedPatternRowComps;
  final Map<String, int> shaderIdsById;
  final Map<String, List<int>> filterEffectIdsById;
  final Set<String> activeUseIds;
  final Set<IrTrack> nonRepeatingTracks;
  final Map<IrTrack, _SmilTrackMeta> trackMeta;
  final List<_CssRule> cssRules;
  final Map<String, List<_CssKeyframeStop>> cssKeyframes;
  final Map<XmlElement, (double, double)> resolvedSmilTimes;
  final Map<String, (double, double)> resolvedSmilTimesById;

  _SvgContext subContext(IrComposition subComp) => _SvgContext(
        doc: doc,
        comp: subComp,
        anim: anim,
        fps: fps,
        viewportWidth: viewportWidth,
        viewportHeight: viewportHeight,
        rootFontSize: rootFontSize,
        elementsById: elementsById,
        useRefCounts: useRefCounts,
        sharedUseComps: sharedUseComps,
        sharedPatternRowComps: sharedPatternRowComps,
        shaderIdsById: shaderIdsById,
        filterEffectIdsById: filterEffectIdsById,
        activeUseIds: activeUseIds,
        nonRepeatingTracks: nonRepeatingTracks,
        trackMeta: trackMeta,
        cssRules: cssRules,
        cssKeyframes: cssKeyframes,
        resolvedSmilTimes: resolvedSmilTimes,
        resolvedSmilTimesById: resolvedSmilTimesById,
      );
}

final class _SmilTrackMeta {
  const _SmilTrackMeta(
    this.beginFrame,
    this.durFrame, {
    this.endFrame,
    this.freeze = false,
    this.revertBase,
  });
  final double beginFrame;
  final double durFrame;
  final double? endFrame;
  final bool freeze;
  final IrKeyframe? revertBase;
}

final class _SmilTiming {
  const _SmilTiming({
    required this.beginSec,
    required this.durSec,
    required this.activeDurSec,
    required this.finiteReps,
    required this.isIndefinite,
  });

  final double beginSec;
  final double durSec;
  final double? activeDurSec;
  final double? finiteReps;
  final bool isIndefinite;
}

enum _SmilValueMode { valueList, fromTo, fromBy, toOnly, byOnly }

final class _SmilValueSpec {
  const _SmilValueSpec({
    required this.mode,
    this.values = const <String>[],
    this.from,
    this.to,
    this.by,
  });

  final _SmilValueMode mode;
  final List<String> values;
  final String? from;
  final String? to;
  final String? by;
}

enum _CssStepPosition { jumpStart, jumpEnd, jumpBoth, jumpNone }

final class _CssTiming {
  const _CssTiming.linear()
      : isLinear = true,
        bezier = null,
        steps = null,
        stepPos = null;
  const _CssTiming.bezier(List<double> this.bezier)
      : isLinear = false,
        steps = null,
        stepPos = null;
  const _CssTiming.steps(int this.steps, _CssStepPosition this.stepPos)
      : isLinear = false,
        bezier = null;

  final bool isLinear;
  final List<double>? bezier;
  final int? steps;
  final _CssStepPosition? stepPos;

  bool get isSteps => steps != null && stepPos != null;

  /// Flips a CSS timing curve (`1 - f(1 - t)`) for reversed playback per
  /// CSS Animations Level 1 §3.6 & CSS Easing Functions Level 1 §2.3.
  _CssTiming reversed() {
    if (isLinear) return this;
    if (bezier != null && bezier!.length >= 4) {
      return _CssTiming.bezier(<double>[
        1.0 - bezier![2],
        1.0 - bezier![3],
        1.0 - bezier![0],
        1.0 - bezier![1],
      ]);
    }
    if (isSteps) {
      final _CssStepPosition revPos = switch (stepPos!) {
        _CssStepPosition.jumpStart => _CssStepPosition.jumpEnd,
        _CssStepPosition.jumpEnd => _CssStepPosition.jumpStart,
        _CssStepPosition.jumpBoth => _CssStepPosition.jumpBoth,
        _CssStepPosition.jumpNone => _CssStepPosition.jumpNone,
      };
      return _CssTiming.steps(steps!, revPos);
    }
    return this;
  }
}

final class _FilterPrimNode {
  const _FilterPrimNode({
    required this.tag,
    required this.el,
    required this.inName,
    required this.in2Name,
    required this.resultName,
    required this.prev,
  });

  final String tag;
  final XmlElement el;
  final String? inName;
  final String? in2Name;
  final String? resultName;
  final _FilterPrimNode? prev;
}

final class _CssDecl {
  const _CssDecl(this.name, this.value, {this.important = false});
  final String name;
  final String value;
  final bool important;
}

enum _CssCombinator { descendant, child, adjacentSibling, generalSibling }

final class _CssRule {
  const _CssRule({
    required this.selector,
    required this.declarations,
    required this.order,
  });

  final _CssSelector selector;
  final List<_CssDecl> declarations;
  final int order;
}

final class _CssKeyframeStop {
  const _CssKeyframeStop(this.offset, this.declarations);
  final double offset;
  final Map<String, String> declarations;
}

enum _CssAnimDirection { normal, reverse, alternate, alternateReverse }

final class _CssAnimationSpec {
  const _CssAnimationSpec({
    required this.name,
    required this.durSec,
    required this.delaySec,
    required this.timing,
    required this.infinite,
    required this.iterationCount,
    required this.direction,
    required this.fillForwards,
    required this.fillBackwards,
    this.paused = false,
  });

  final String name;
  final double durSec;
  final double delaySec;
  final _CssTiming timing;
  final bool infinite;
  final double iterationCount;
  final _CssAnimDirection direction;
  final bool fillForwards;
  final bool fillBackwards;
  final bool paused;
}
