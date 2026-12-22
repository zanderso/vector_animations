// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Animated SVG (SVG 1.1 + SMIL) compiler frontend.
///
/// Parses SVG DOM elements, `<defs>` gradients/clips/masks/filters/symbols,
/// presentation & inline CSS styles, and SMIL animation elements (`<animate>`,
/// `<animateTransform>`, `<animateMotion>`, `<animateColor>`, `<set>`) into
/// the common [IrDocument] representation.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:csslib/parser.dart' as css_parser;
import 'package:csslib/visitor.dart' as css;
import 'package:vector_animations_codec/vector_animations_codec.dart';
import 'package:xml/xml.dart';

import '../ir/ir.dart';
import '../ir/path_math.dart';

part 'svg_frontend_css.dart';
part 'svg_frontend_css_animations.dart';
part 'svg_frontend_elements.dart';
part 'svg_frontend_filters.dart';
part 'svg_frontend_geometry.dart';
part 'svg_frontend_models.dart';
part 'svg_frontend_smil.dart';

/// Compiles SVG 1.1 documents with SMIL animations into an [IrDocument].
final class SvgAnimationFrontend {
  /// Creates an [SvgAnimationFrontend] targeting [defaultFps].
  const SvgAnimationFrontend({this.defaultFps = 60.0});

  /// Target timeline frame rate for converting SMIL seconds to frames.
  final double defaultFps;

  /// Parses [svgSource] and lowers it to an [IrDocument].
  IrDocument compile(String svgSource) {
    final XmlDocument xml;
    try {
      xml = XmlDocument.parse(svgSource);
    } on XmlException catch (e) {
      throw FormatException('Invalid SVG XML: ${e.message}');
    }
    final XmlElement root = xml.rootElement;
    if (root.name.local.toLowerCase() != 'svg') {
      throw FormatException(
        'Expected <svg> root element, found <${root.name.local}>',
      );
    }

    final (
      double width,
      double height,
      (double, double, double, double)? viewBox,
    ) = _parseRootDimensions(root);
    final IrDocument doc = IrDocument(
      width: width,
      height: height,
      fps: defaultFps,
      inPoint: 0.0,
      outPoint: defaultFps * 2.0,
      sourceFormat: 'svg',
    );

    final IrComposition comp = IrComposition(
      name: root.getAttribute('id') ?? 'svg_root',
      width: width,
      height: height,
    );
    doc.compositions.add(comp);

    final IrAnimation mainAnim = IrAnimation(
      name: 'smil_timeline',
      fps: defaultFps,
      inPoint: 0.0,
      outPoint: defaultFps,
    );
    doc.animations.add(mainAnim);

    final _SvgContext ctx = _SvgContext(
      doc: doc,
      comp: comp,
      anim: mainAnim,
      fps: defaultFps,
      viewportWidth: viewBox != null ? viewBox.$3 : width,
      viewportHeight: viewBox != null ? viewBox.$4 : height,
    );

    // Pass 1: Index all elements by `id` for `<use>`, `<mpath>`, `url(#id)`,
    // collect `<style>` stylesheets + `@keyframes` + `@font-face`, and resolve
    // SMIL syncbase timings.
    _indexDefs(root, ctx);
    _parseStylesheets(root, ctx);
    _resolveSmilTimings(root, ctx);

    // Resolve root `<svg>` font-size before pre-compiling defs / visiting children
    // so `rem` units honor root `font-size`.
    final _InheritedStyle rootOwnStyle =
        const _InheritedStyle().merge(root, ctx);
    ctx.rootFontSize = rootOwnStyle.fontSize;

    // Pass 2: Pre-compile `<defs>` gradients, clipPaths, masks, filters.
    _precompileDefs(rootOwnStyle, ctx);

    // Pass 3: Emit root `<svg>` node (when root carries visual attributes or
    // SMIL/CSS animations), viewBox mapping transform, and traverse children.
    final int childParentId = _emitRootContainers(
      root,
      rootOwnStyle,
      viewBox,
      ctx,
    );
    final _InheritedStyle rootStyle = rootOwnStyle.forChildren();
    for (final XmlElement child in root.childElements) {
      _visitElement(child, childParentId, rootStyle, ctx);
    }

    // Pass 4: Compute timeline outPoint, apply SMIL `fill="remove"` reversion,
    // and tile indefinitely repeating tracks across `[0, finalOut]`.
    final double finalOut = _computeTimelineOutPoint(mainAnim, ctx, defaultFps);
    mainAnim.outPoint = finalOut;
    doc.outPoint = finalOut;
    _finalizeAnimationTracks(mainAnim, finalOut, ctx);

    return doc;
  }

  void _precompileDefs(_InheritedStyle rootOwnStyle, _SvgContext ctx) {
    for (final XmlElement el in ctx.elementsById.values) {
      switch (el.name.local) {
        case 'linearGradient':
          ctx.shaderIdsById[el.getAttribute('id')!] = _compileLinearGradient(
            el,
            ctx,
            hostStyle: rootOwnStyle,
          );
        case 'radialGradient':
          ctx.shaderIdsById[el.getAttribute('id')!] = _compileRadialGradient(
            el,
            ctx,
            hostStyle: rootOwnStyle,
          );
        case 'filter':
          ctx.filterEffectIdsById[el.getAttribute('id')!] = _compileFilter(
            el,
            ctx,
            currentColor: rootOwnStyle.color,
          );
      }
    }
  }

  int _emitRootContainers(
    XmlElement root,
    _InheritedStyle rootOwnStyle,
    (double, double, double, double)? viewBox,
    _SvgContext ctx,
  ) {
    final Affine2D rootVbTf = viewBox != null
        ? _computeViewBoxTransform(
            0.0,
            0.0,
            ctx.doc.width,
            ctx.doc.height,
            viewBox.$1,
            viewBox.$2,
            viewBox.$3,
            viewBox.$4,
            root.getAttribute('preserveAspectRatio'),
          )
        : Affine2D.identity;
    final Affine2D rootAttrTf = parseSvgTransform(
      root.getAttribute('transform'),
    );
    final Affine2D rootTf = _composeStaticCssTransform(
      rootAttrTf,
      rootOwnStyle,
      null,
      ctx,
    );
    final List<IrMask> rootMasks = _resolveClipMasks(root, rootOwnStyle, ctx);
    final List<int> rootEffectIds = _resolveFilters(root, rootOwnStyle, ctx);
    final (MatteMode rootMatteMode, int rootMatteSource) = _resolveSvgMask(
      root,
      rootOwnStyle,
      -1,
      rootTf,
      ctx,
    );
    final bool rootHasAnim = root.childElements.any(
          (XmlElement c) => _smilElementTags.contains(c.name.local),
        ) ||
        _parseCssAnimations(rootOwnStyle).isNotEmpty;
    final bool rootHasVisualNode = !rootTf.isIdentity ||
        (rootOwnStyle.opacity - 1.0).abs() > 1e-6 ||
        !rootOwnStyle.visible ||
        rootOwnStyle.blendMode != CodecBlendMode.srcOver ||
        rootMasks.isNotEmpty ||
        rootEffectIds.isNotEmpty ||
        rootMatteMode != MatteMode.none ||
        rootHasAnim;

    int childParentId = -1;
    if (rootHasVisualNode) {
      final IrNode rootNode = _createStyledNode(
        root,
        NodeKind.group,
        (
          parentNodeId: -1,
          style: rootOwnStyle,
          tf: rootTf,
          masks: rootMasks,
          matteMode: rootMatteMode,
          matteSourceNodeId: rootMatteSource,
          effectIds: rootEffectIds,
          ctx: ctx,
        ),
        nameOverride: root.getAttribute('id') ?? 'svg_root',
        visibleOverride: _isContainerVisible(root, rootOwnStyle, ctx),
      );
      ctx.comp.nodes.add(rootNode);
      childParentId = _attachSmilAnimations(
        root,
        rootNode,
        null,
        null,
        null,
        ctx,
      );
      _attachCssAnimations(root, rootOwnStyle, rootNode, null, null, null, ctx);
    }

    if (!rootVbTf.isIdentity) {
      final int vbNodeId = ctx.comp.nodes.length;
      ctx.comp.nodes.add(
        IrNode(
          id: vbNodeId,
          kind: NodeKind.group,
          parentId: childParentId,
          name: 'svg_viewbox',
          transform: IrTransform(affineMatrix: rootVbTf.toList()),
        ),
      );
      childParentId = vbNodeId;
    }
    return childParentId;
  }

  static double _computeTimelineOutPoint(
    IrAnimation mainAnim,
    _SvgContext ctx,
    double defaultFps,
  ) {
    double maxFrame = 0.0;
    for (final IrTrack track in mainAnim.tracks) {
      final double metaEnd = switch (ctx.trackMeta[track]) {
        _SmilTrackMeta(:final double endFrame) => endFrame,
        _SmilTrackMeta(:final double durFrame, :final double beginFrame)
            when durFrame > 1e-3 && beginFrame < 0.0 =>
          durFrame,
        _SmilTrackMeta(:final double durFrame, :final double beginFrame)
            when durFrame > 1e-3 =>
          beginFrame + durFrame,
        _ => 0.0,
      };
      if (metaEnd > maxFrame) maxFrame = metaEnd;
      for (final IrKeyframe kf in track.keyframes) {
        if (kf.frame > maxFrame) maxFrame = kf.frame;
      }
    }
    return maxFrame > 0.0 ? maxFrame : defaultFps;
  }

  static void _applyFillRemoveReversion(
    IrTrack track,
    _SmilTrackMeta? meta,
    double finalOut,
  ) {
    if (meta == null ||
        meta.freeze ||
        meta.revertBase == null ||
        track.keyframes.isEmpty) {
      return;
    }
    final double lastKfFrame = track.keyframes.last.frame;
    final double endF = meta.endFrame ?? lastKfFrame;
    if (lastKfFrame < endF - 1e-3) {
      // Discrete / hold tracks whose final keyframe precedes `endF` hold until
      // exact `endF` and then revert cleanly.
      track.keyframes.last.interpolation = InterpolationMode.hold;
      track.keyframes.add(_cloneKeyframe(meta.revertBase!, endF));
    } else if (endF < finalOut - 1e-3) {
      track.keyframes.last.interpolation = InterpolationMode.hold;
      track.keyframes.add(_cloneKeyframe(meta.revertBase!, endF + 1e-4));
    } else if (endF <= finalOut + 1e-3) {
      // SMIL active intervals are half-open `[begin, end)`; emit a terminal
      // hold->revert pair at `endF` so `t == 1.0` reverts cleanly.
      track.keyframes.last.interpolation = InterpolationMode.hold;
      track.keyframes.add(_cloneKeyframe(meta.revertBase!, endF));
    }
  }

  static void _appendTiledCycle(
    List<IrKeyframe> cycleBase,
    List<IrKeyframe> tiled,
    double offset, {
    required bool checkSeam,
  }) {
    for (int k = 0; k < cycleBase.length; k++) {
      final IrKeyframe b = cycleBase[k];
      final double f = b.frame + offset;
      if (checkSeam && k == 0 && tiled.isNotEmpty) {
        final IrKeyframe prev = tiled.last;
        if ((f - prev.frame).abs() < 1e-3) {
          if (_keyframesDiffer(prev, b)) {
            // Half-open repeating intervals `[start, end)`: keep previous
            // terminal value just before `f` and start new cycle at exact `f`.
            prev
              ..frame = f - 1e-4
              ..interpolation = InterpolationMode.hold;
            tiled.add(_cloneKeyframe(b, f));
          } else {
            // Preserve the new cycle's outgoing interpolation/easing.
            prev
              ..interpolation = b.interpolation
              ..easingX1 = b.easingX1
              ..easingY1 = b.easingY1
              ..easingX2 = b.easingX2
              ..easingY2 = b.easingY2;
          }
          continue;
        }
      }
      tiled.add(_cloneKeyframe(b, f));
    }
  }

  static void _tileRepeatingTrack(
    IrTrack track,
    _SmilTrackMeta? meta,
    double finalOut,
  ) {
    if (track.keyframes.length < 2) return;
    final double beginF = meta?.beginFrame ?? track.keyframes.first.frame;
    final double durF = meta?.durFrame ??
        (track.keyframes.last.frame - track.keyframes.first.frame);
    if (durF <= 1e-3) return;

    // Separate any leading hold keyframe at 0.0 (for positive `begin`) from
    // the repeating cycle keyframes in `[beginF, beginF + durF]`.
    IrKeyframe? leadingHold;
    List<IrKeyframe> cycleBase = track.keyframes;
    if (beginF > 1e-3 &&
        cycleBase.length >= 3 &&
        cycleBase.first.frame.abs() < 1e-4 &&
        cycleBase.first.interpolation == InterpolationMode.hold) {
      leadingHold = cycleBase.first;
      cycleBase = cycleBase.sublist(1);
    }

    final int firstRep = beginF < -1e-4 ? ((-beginF) / durF).floor() : 0;
    final int lastRep = ((finalOut - beginF) / durF).ceil().clamp(
          firstRep,
          firstRep + 64,
        );
    final bool needsTiling = firstRep > 0 ||
        lastRep > firstRep + 1 ||
        (beginF + durF) < finalOut - 1e-3;
    if (!needsTiling) return;

    final List<IrKeyframe> tiled = <IrKeyframe>[
      if (leadingHold != null && firstRep == 0) leadingHold,
    ];
    for (int r = firstRep; r < lastRep; r++) {
      final double off = r * durF;
      if (beginF + off > finalOut + 1e-3) break;
      _appendTiledCycle(cycleBase, tiled, off, checkSeam: r > firstRep);
    }
    if (tiled.length >= 2) {
      track.keyframes
        ..clear()
        ..addAll(tiled);
    }
  }

  static void _finalizeAnimationTracks(
    IrAnimation mainAnim,
    double finalOut,
    _SvgContext ctx,
  ) {
    for (final IrTrack track in mainAnim.tracks) {
      final _SmilTrackMeta? meta = ctx.trackMeta[track];
      if (ctx.nonRepeatingTracks.contains(track)) {
        _applyFillRemoveReversion(track, meta, finalOut);
      } else {
        _tileRepeatingTrack(track, meta, finalOut);
      }
    }
  }

  static bool _keyframesDiffer(IrKeyframe a, IrKeyframe b) =>
      switch (b.valueType) {
        KeyframeValueType.scalar =>
          (a.scalarValue - b.scalarValue).abs() > 1e-3,
        KeyframeValueType.vec2 =>
          (a.vec2X - b.vec2X).abs() > 1e-3 || (a.vec2Y - b.vec2Y).abs() > 1e-3,
        KeyframeValueType.color => a.colorValue != b.colorValue,
        KeyframeValueType.boolVal => a.boolValue != b.boolValue,
        KeyframeValueType.intVal =>
          a.intValue != b.intValue || a.stringValue != b.stringValue,
        KeyframeValueType.floatList => _floatListsDiffer(
            a.floatListValue,
            b.floatListValue,
          ),
      };

  static bool _floatListsDiffer(List<double>? a, List<double>? b) {
    if (a == null || b == null) return a != b;
    if (a.length != b.length) return true;
    for (int i = 0; i < a.length; i++) {
      if ((a[i] - b[i]).abs() > 1e-3) return true;
    }
    return false;
  }

  static IrKeyframe _cloneKeyframe(IrKeyframe k, double frame) => IrKeyframe(
        frame: frame,
        valueType: k.valueType,
        interpolation: k.interpolation,
        easingX1: k.easingX1,
        easingY1: k.easingY1,
        easingX2: k.easingX2,
        easingY2: k.easingY2,
        scalarValue: k.scalarValue,
        vec2X: k.vec2X,
        vec2Y: k.vec2Y,
        colorValue: k.colorValue,
        boolValue: k.boolValue,
        intValue: k.intValue,
        stringValue: k.stringValue,
        floatListValue: k.floatListValue != null
            ? List<double>.of(k.floatListValue!)
            : null,
      );

  /// Interpolates between adjacent keyframes [a] and [b] at [targetFrame],
  /// honoring `hold`, `linear`, and `cubicBezier` easing curves.
  static IrKeyframe _interpolateKeyframe(
    IrKeyframe a,
    IrKeyframe b,
    double targetFrame,
  ) {
    final double span = b.frame - a.frame;
    final double rawT = span.abs() < 1e-9
        ? 1.0
        : ((targetFrame - a.frame) / span).clamp(0.0, 1.0);
    if (a.interpolation == InterpolationMode.hold) {
      return _cloneKeyframe(a, targetFrame)
        ..interpolation = InterpolationMode.hold;
    }
    final double t = a.interpolation == InterpolationMode.cubicBezier
        ? sampleCubicEasingCurve(
            rawT,
            a.easingX1,
            a.easingY1,
            a.easingX2,
            a.easingY2,
          )
        : rawT;
    return _lerpKeyframeValue(a, b, t, targetFrame);
  }

  /// Linearly blends the value payload of [a] and [b] at blend factor [t]
  /// into a new keyframe at [frame].
  static IrKeyframe _lerpKeyframeValue(
    IrKeyframe a,
    IrKeyframe b,
    double t,
    double frame, {
    InterpolationMode interpolation = InterpolationMode.linear,
  }) {
    switch (a.valueType) {
      case KeyframeValueType.scalar:
        return IrKeyframe(
          frame: frame,
          valueType: KeyframeValueType.scalar,
          interpolation: interpolation,
          scalarValue: a.scalarValue + (b.scalarValue - a.scalarValue) * t,
        );
      case KeyframeValueType.vec2:
        return IrKeyframe(
          frame: frame,
          valueType: KeyframeValueType.vec2,
          interpolation: interpolation,
          vec2X: a.vec2X + (b.vec2X - a.vec2X) * t,
          vec2Y: a.vec2Y + (b.vec2Y - a.vec2Y) * t,
        );
      case KeyframeValueType.color:
        final int ca = a.colorValue;
        final int cb = b.colorValue;
        final int aa = (ca >>> 24) & 0xFF, ba = (cb >>> 24) & 0xFF;
        final int ar = (ca >>> 16) & 0xFF, br = (cb >>> 16) & 0xFF;
        final int ag = (ca >>> 8) & 0xFF, bg = (cb >>> 8) & 0xFF;
        final int ab = ca & 0xFF, bb = cb & 0xFF;
        final int oa = (aa + (ba - aa) * t).round().clamp(0, 255);
        final int or = (ar + (br - ar) * t).round().clamp(0, 255);
        final int og = (ag + (bg - ag) * t).round().clamp(0, 255);
        final int ob = (ab + (bb - ab) * t).round().clamp(0, 255);
        return IrKeyframe(
          frame: frame,
          valueType: KeyframeValueType.color,
          interpolation: interpolation,
          colorValue: (oa << 24) | (or << 16) | (og << 8) | ob,
        );
      case KeyframeValueType.floatList:
        final List<double> av = a.floatListValue ?? const <double>[];
        final List<double> bv = b.floatListValue ?? const <double>[];
        final int n = math.min(av.length, bv.length);
        return IrKeyframe(
          frame: frame,
          valueType: KeyframeValueType.floatList,
          interpolation: interpolation,
          floatListValue: List<double>.generate(
            n,
            (int i) => av[i] + (bv[i] - av[i]) * t,
          ),
        );
      case KeyframeValueType.boolVal:
      case KeyframeValueType.intVal:
        return _cloneKeyframe(t < 1.0 ? a : b, frame)
          ..interpolation = interpolation;
    }
  }

  /// Evaluates a sorted keyframe list at [targetFrame] (used for paused CSS
  /// animations and negative-delay sampling).
  static IrKeyframe _sampleKeyframesAt(
    List<IrKeyframe> kfs,
    double targetFrame,
  ) {
    if (kfs.length == 1 || targetFrame <= kfs.first.frame) {
      return _cloneKeyframe(kfs.first, targetFrame)
        ..interpolation = InterpolationMode.hold;
    }
    if (targetFrame >= kfs.last.frame) {
      return _cloneKeyframe(kfs.last, targetFrame)
        ..interpolation = InterpolationMode.hold;
    }
    for (int i = 0; i < kfs.length - 1; i++) {
      final IrKeyframe a = kfs[i];
      final IrKeyframe b = kfs[i + 1];
      if (targetFrame >= a.frame && targetFrame <= b.frame) {
        if ((targetFrame - b.frame).abs() < 1e-6) {
          return _cloneKeyframe(b, targetFrame)
            ..interpolation = InterpolationMode.hold;
        }
        return _interpolateKeyframe(a, b, targetFrame)
          ..interpolation = InterpolationMode.hold;
      }
    }
    return _cloneKeyframe(kfs.last, targetFrame)
      ..interpolation = InterpolationMode.hold;
  }

  static (double, double, double, double)? _parseViewBox(XmlElement el) {
    final String? viewBox = el.getAttribute('viewBox');
    if (viewBox == null || viewBox.trim().isEmpty) return null;
    final List<double> nums = _parseNumberList(viewBox);
    if (nums.length >= 4 && nums[2] > 0.0 && nums[3] > 0.0) {
      return (nums[0], nums[1], nums[2], nums[3]);
    }
    return null;
  }

  static double? _parsePositiveRootDim(String? raw) {
    if (raw == null) return null;
    final String s = raw.trim();
    if (s.isEmpty || s.endsWith('%')) return null;
    final double? v = _parseCssLength(s);
    return (v != null && v > 0.0) ? v : null;
  }

  (double, double, (double, double, double, double)?) _parseRootDimensions(
    XmlElement root,
  ) {
    final (double, double, double, double)? vb = _parseViewBox(root);
    double? w = _parsePositiveRootDim(root.getAttribute('width'));
    double? h = _parsePositiveRootDim(root.getAttribute('height'));
    if (vb != null) {
      (w, h) = switch ((w, h)) {
        (null, null) => (vb.$3, vb.$4),
        (null, final double hv) => (hv * (vb.$3 / vb.$4), hv),
        (final double wv, null) => (wv, wv * (vb.$4 / vb.$3)),
        _ => (w, h),
      };
    }
    return (w ?? 300.0, h ?? 150.0, vb);
  }

  /// Computes the 2D affine matrix mapping `viewBox` `(vbX, vbY, vbW, vbH)`
  /// into viewport `(vpX, vpY, vpW, vpH)` honoring SVG `preserveAspectRatio`.
  static Affine2D _computeViewBoxTransform(
    double vpX,
    double vpY,
    double vpW,
    double vpH,
    double vbX,
    double vbY,
    double vbW,
    double vbH,
    String? preserveAspectRatio,
  ) {
    if (vbW <= 1e-9 || vbH <= 1e-9 || vpW <= 1e-9 || vpH <= 1e-9) {
      return Affine2D.identity;
    }
    final List<String> tokens = (preserveAspectRatio ?? '')
        .trim()
        .split(RegExp(r'\s+'))
        .where((String t) => t.isNotEmpty)
        .toList();
    int idx = 0;
    if (idx < tokens.length && tokens[idx].toLowerCase() == 'defer') {
      idx++;
    }
    final String align =
        idx < tokens.length ? tokens[idx].toLowerCase() : 'xmidymid';
    final String meetOrSlice =
        idx + 1 < tokens.length ? tokens[idx + 1].toLowerCase() : 'meet';

    if (align == 'none') {
      final double sx = vpW / vbW;
      final double sy = vpH / vbH;
      final double tx = vpX - vbX * sx;
      final double ty = vpY - vbY * sy;
      return Affine2D(sx, 0.0, 0.0, sy, tx, ty);
    }

    final double scaleX = vpW / vbW;
    final double scaleY = vpH / vbH;
    final double s = meetOrSlice == 'slice'
        ? math.max(scaleX, scaleY)
        : math.min(scaleX, scaleY);
    final double extraX = vpW - vbW * s;
    final double extraY = vpH - vbH * s;
    final double ox = align.startsWith('xmin')
        ? 0.0
        : (align.startsWith('xmax') ? extraX : extraX * 0.5);
    final double oy = align.endsWith('ymin')
        ? 0.0
        : (align.endsWith('ymax') ? extraY : extraY * 0.5);
    final double tx = vpX + ox - vbX * s;
    final double ty = vpY + oy - vbY * s;
    return Affine2D(s, 0.0, 0.0, s, tx, ty);
  }

  static String? _useRefId(XmlElement el) {
    final String? href =
        el.getAttribute('href') ?? el.getAttribute('xlink:href');
    if (href == null) return null;
    final String trimmed = href.trim();
    return trimmed.startsWith('#') && trimmed.length > 1
        ? trimmed.substring(1)
        : null;
  }

  void _indexDefs(XmlElement el, _SvgContext ctx) {
    final String? id = el.getAttribute('id');
    if (id != null && id.isNotEmpty) {
      ctx.elementsById[id] = el;
    }
    if (el.name.local == 'use') {
      final String? refId = _useRefId(el);
      if (refId != null) {
        ctx.useRefCounts[refId] = (ctx.useRefCounts[refId] ?? 0) + 1;
      }
    }
    for (final XmlElement child in el.childElements) {
      _indexDefs(child, ctx);
    }
  }
}
