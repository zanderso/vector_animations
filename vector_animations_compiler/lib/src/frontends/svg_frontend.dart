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
    for (final XmlElement el in ctx.elementsById.values) {
      switch (el.name.local) {
        case 'linearGradient':
          ctx.shaderIdsById[el.getAttribute('id')!] =
              _compileLinearGradient(el, ctx, hostStyle: rootOwnStyle);
        case 'radialGradient':
          ctx.shaderIdsById[el.getAttribute('id')!] =
              _compileRadialGradient(el, ctx, hostStyle: rootOwnStyle);
        case 'filter':
          ctx.filterEffectIdsById[el.getAttribute('id')!] =
              _compileFilter(el, ctx, currentColor: rootOwnStyle.color);
      }
    }

    // Pass 3: Emit root `<svg>` node (when root carries visual attributes or
    // SMIL/CSS animations) and viewBox mapping transform (`minX`/`minY`,
    // viewport scaling, `preserveAspectRatio`).
    final Affine2D rootVbTf = viewBox != null
        ? _computeViewBoxTransform(
            0.0,
            0.0,
            width,
            height,
            viewBox.$1,
            viewBox.$2,
            viewBox.$3,
            viewBox.$4,
            root.getAttribute('preserveAspectRatio'),
          )
        : Affine2D.identity;
    final Affine2D rootAttrTf =
        parseSvgTransform(root.getAttribute('transform'));
    final Affine2D rootTf =
        _composeStaticCssTransform(rootAttrTf, rootOwnStyle, null, ctx);
    final List<IrMask> rootMasks = _resolveClipMasks(root, rootOwnStyle, ctx);
    final List<int> rootEffectIds = _resolveFilters(root, rootOwnStyle, ctx);
    final (MatteMode rootMatteMode, int rootMatteSource) =
        _resolveSvgMask(root, rootOwnStyle, -1, rootTf, ctx);
    final bool rootHasSmil = root.childElements.any((XmlElement c) {
      final String t = c.name.local;
      return t == 'animate' ||
          t == 'animateColor' ||
          t == 'animateTransform' ||
          t == 'animateMotion' ||
          t == 'set';
    });
    final bool rootHasCssAnim = _parseCssAnimations(rootOwnStyle).isNotEmpty;
    final bool rootHasVisualNode = !rootTf.isIdentity ||
        (rootOwnStyle.opacity - 1.0).abs() > 1e-6 ||
        !rootOwnStyle.visible ||
        rootOwnStyle.blendMode != CodecBlendMode.srcOver ||
        rootMasks.isNotEmpty ||
        rootEffectIds.isNotEmpty ||
        rootMatteMode != MatteMode.none ||
        rootHasSmil ||
        rootHasCssAnim;

    int childParentId = -1;
    if (rootHasVisualNode) {
      final bool rootEffectiveVisible = rootOwnStyle.displayNone
          ? false
          : (rootOwnStyle.visibilityHidden
              ? _hasVisibleDescendant(root, ctx)
              : true);
      final int rootNodeId = ctx.comp.nodes.length;
      final IrNode rootNode = IrNode(
        id: rootNodeId,
        kind: NodeKind.group,
        parentId: -1,
        name: root.getAttribute('id') ?? 'svg_root',
        opacity: rootOwnStyle.opacity,
        visible: rootEffectiveVisible,
        blendMode: rootOwnStyle.blendMode,
        transform: rootTf.isIdentity
            ? IrTransform()
            : IrTransform(affineMatrix: rootTf.toList()),
        masks: rootMasks,
        matteMode: rootMatteMode,
        matteSourceNodeId: rootMatteSource,
        effectIds: rootEffectIds,
      );
      ctx.comp.nodes.add(rootNode);
      childParentId =
          _attachSmilAnimations(root, rootNode, null, null, null, ctx);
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

    final _InheritedStyle rootStyle = rootOwnStyle.forChildren();
    for (final XmlElement child in root.childElements) {
      _visitElement(child, childParentId, rootStyle, ctx);
    }

    // Compute final animation end frame from collected SMIL & CSS tracks.
    double maxFrame = 0.0;
    for (final IrTrack track in mainAnim.tracks) {
      final _SmilTrackMeta? meta = ctx.trackMeta[track];
      if (meta != null) {
        if (meta.endFrame != null && meta.endFrame! > maxFrame) {
          maxFrame = meta.endFrame!;
        } else if (meta.durFrame > 1e-3) {
          final double cycleEnd = meta.beginFrame < 0.0
              ? meta.durFrame
              : meta.beginFrame + meta.durFrame;
          if (cycleEnd > maxFrame) maxFrame = cycleEnd;
        }
      }
      for (final IrKeyframe kf in track.keyframes) {
        if (kf.frame > maxFrame) maxFrame = kf.frame;
      }
    }
    final double finalOut = maxFrame > 0.0 ? maxFrame : defaultFps;
    mainAnim.outPoint = finalOut;
    doc.outPoint = finalOut;

    // Apply SMIL `fill="remove"` reversion on non-repeating tracks that finish
    // before `finalOut`, and tile indefinitely repeating tracks across `[0, finalOut]`.
    for (final IrTrack track in mainAnim.tracks) {
      final _SmilTrackMeta? meta = ctx.trackMeta[track];
      if (ctx.nonRepeatingTracks.contains(track)) {
        if (meta != null &&
            !meta.freeze &&
            meta.revertBase != null &&
            track.keyframes.isNotEmpty) {
          final double lastKfFrame = track.keyframes.last.frame;
          final double endF = meta.endFrame ?? lastKfFrame;
          if (lastKfFrame < endF - 1e-3) {
            // Discrete / hold tracks whose final keyframe precedes `endF`
            // hold until exact `endF` and then revert cleanly.
            track.keyframes.last.interpolation = InterpolationMode.hold;
            track.keyframes.add(_cloneKeyframe(meta.revertBase!, endF));
          } else if (endF < finalOut - 1e-3) {
            track.keyframes.last.interpolation = InterpolationMode.hold;
            track.keyframes.add(_cloneKeyframe(meta.revertBase!, endF + 1e-4));
          } else if (endF <= finalOut + 1e-3) {
            // SMIL active intervals are half-open `[begin, end)`; when
            // `fill="remove"` (default) ends exactly at `finalOut`, emit a
            // terminal hold->revert pair at `endF` so `t == 1.0` reverts to
            // the base attribute value while `t < 1.0` still interpolates cleanly.
            track.keyframes.last.interpolation = InterpolationMode.hold;
            track.keyframes.add(_cloneKeyframe(meta.revertBase!, endF));
          }
        }
        continue;
      }
      if (track.keyframes.length < 2) continue;
      final double beginF = meta?.beginFrame ?? track.keyframes.first.frame;
      final double durF = meta?.durFrame ??
          (track.keyframes.last.frame - track.keyframes.first.frame);
      if (durF <= 1e-3) continue;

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
      final int lastRep =
          ((finalOut - beginF) / durF).ceil().clamp(firstRep, firstRep + 64);
      final bool needsTiling = firstRep > 0 ||
          lastRep > firstRep + 1 ||
          (beginF + durF) < finalOut - 1e-3;
      if (!needsTiling) continue;

      final List<IrKeyframe> tiled = <IrKeyframe>[];
      if (leadingHold != null && firstRep == 0) {
        tiled.add(leadingHold);
      }
      for (int r = firstRep; r < lastRep; r++) {
        final double off = r * durF;
        if (beginF + off > finalOut + 1e-3) break;
        for (int k = 0; k < cycleBase.length; k++) {
          final IrKeyframe b = cycleBase[k];
          final double f = b.frame + off;
          if (r > firstRep && k == 0 && tiled.isNotEmpty) {
            final IrKeyframe prev = tiled.last;
            if ((f - prev.frame).abs() < 1e-3) {
              final bool differs = _keyframesDiffer(prev, b);
              if (differs) {
                // CSS/SMIL repeating intervals are half-open `[start, end)`:
                // place the previous cycle's terminal value just before `f` and
                // the new cycle's initial value at exact `f` so sampling at the
                // exact seam evaluates the start of the new cycle.
                prev.frame = f - 1e-4;
                prev.interpolation = InterpolationMode.hold;
                tiled.add(_cloneKeyframe(b, f));
              } else {
                // Preserve the new cycle's outgoing interpolation/easing on the
                // shared seam keyframe so cycles 2+ retain cubic-bezier easing.
                prev.interpolation = b.interpolation;
                prev.easingX1 = b.easingX1;
                prev.easingY1 = b.easingY1;
                prev.easingX2 = b.easingX2;
                prev.easingY2 = b.easingY2;
              }
              continue;
            }
            // Otherwise `prev.frame < f` (e.g. `calcMode="discrete"` where the
            // last stop is at `(N-1)/N * durF`): keep `prev` in place so its
            // value holds through `[prev.frame, f)` and start the next cycle at `f`.
          }
          tiled.add(_cloneKeyframe(b, f));
        }
      }
      if (tiled.length >= 2) {
        track.keyframes
          ..clear()
          ..addAll(tiled);
      }
    }

    return doc;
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

  (double, double, (double, double, double, double)?) _parseRootDimensions(
    XmlElement root,
  ) {
    final (double, double, double, double)? vb = _parseViewBox(root);
    double? parseRootDim(String? raw) {
      if (raw == null) return null;
      final String s = raw.trim();
      if (s.isEmpty || s.endsWith('%')) return null;
      final double? v = _parseCssLength(s);
      return (v != null && v > 0.0) ? v : null;
    }

    double? w = parseRootDim(root.getAttribute('width'));
    double? h = parseRootDim(root.getAttribute('height'));
    if (vb != null) {
      if (w == null && h == null) {
        w = vb.$3;
        h = vb.$4;
      } else if (w == null && h != null) {
        w = h * (vb.$3 / vb.$4);
      } else if (h == null && w != null) {
        h = w * (vb.$4 / vb.$3);
      }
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

  static bool _isMultiElementUseTarget(XmlElement target) {
    final String tag = target.name.local;
    if (tag != 'g' && tag != 'symbol' && tag != 'svg' && tag != 'a') {
      return false;
    }
    int visualLeafCount = 0;
    bool hasNestedUse = false;
    void walk(XmlElement el) {
      for (final XmlElement child in el.childElements) {
        final String ct = child.name.local;
        if (ct == 'defs' ||
            ct == 'title' ||
            ct == 'desc' ||
            ct == 'metadata' ||
            ct == 'style' ||
            ct == 'animate' ||
            ct == 'animateColor' ||
            ct == 'animateTransform' ||
            ct == 'animateMotion' ||
            ct == 'set') {
          continue;
        }
        if (ct == 'use') {
          hasNestedUse = true;
          return;
        }
        if (ct == 'g' || ct == 'a' || ct == 'switch') {
          walk(child);
        } else {
          visualLeafCount++;
          if (visualLeafCount >= 2) return;
          walk(child);
        }
        if (visualLeafCount >= 2 || hasNestedUse) return;
      }
    }

    walk(target);
    return hasNestedUse || visualLeafCount >= 2;
  }

  bool _subtreeHasUseCycle(
    XmlElement el,
    Set<String> path,
    _SvgContext ctx,
    Set<String> safeIds,
  ) {
    for (final XmlElement child in el.childElements) {
      final String tag = child.name.local;
      if (tag == 'defs' ||
          tag == 'title' ||
          tag == 'desc' ||
          tag == 'metadata' ||
          tag == 'style') {
        continue;
      }
      if (tag == 'use') {
        final String? refId = _useRefId(child);
        if (refId != null) {
          if (path.contains(refId)) return true;
          if (safeIds.contains(refId)) continue;
          final XmlElement? next = ctx.elementsById[refId];
          if (next != null) {
            path.add(refId);
            final bool hasCycle = _subtreeHasUseCycle(next, path, ctx, safeIds);
            path.remove(refId);
            if (hasCycle) return true;
            safeIds.add(refId);
          }
        }
      } else {
        if (_subtreeHasUseCycle(child, path, ctx, safeIds)) return true;
      }
    }
    return false;
  }

  bool _subtreeHasAnimations(
    XmlElement el,
    _InheritedStyle parentStyle,
    _SvgContext ctx,
    Set<String> visitedUseIds,
  ) {
    final String tag = el.name.local;
    if (tag == 'animate' ||
        tag == 'animateColor' ||
        tag == 'animateTransform' ||
        tag == 'animateMotion' ||
        tag == 'set') {
      return true;
    }
    if (tag == 'defs' ||
        tag == 'title' ||
        tag == 'desc' ||
        tag == 'metadata' ||
        tag == 'style') {
      return false;
    }
    final _InheritedStyle st = parentStyle.merge(el, ctx);
    if (_parseCssAnimations(st).isNotEmpty) {
      return true;
    }
    final _InheritedStyle childStyle = st.forChildren();
    if (tag == 'use') {
      final String? refId = _useRefId(el);
      if (refId != null && visitedUseIds.add(refId)) {
        final XmlElement? target = ctx.elementsById[refId];
        if (target != null &&
            _subtreeHasAnimations(target, childStyle, ctx, visitedUseIds)) {
          return true;
        }
      }
    }
    for (final XmlElement child in el.childElements) {
      if (_subtreeHasAnimations(child, childStyle, ctx, visitedUseIds)) {
        return true;
      }
    }
    return false;
  }

  static const css_parser.PreprocessorOptions _cssOptions =
      css_parser.PreprocessorOptions(
    useColors: false,
    checked: false,
    warningsAsErrors: false,
    throwOnErrors: false,
    polyfill: false,
    inputFile: 'memory',
  );

  /// Parses all `<style>` elements in the SVG into CSS selector rules and
  /// `@keyframes` animation definitions (`H-SVG-4`) using `package:csslib`.
  void _parseStylesheets(XmlElement el, _SvgContext ctx) {
    if (el.name.local == 'style') {
      _parseCssText(el.innerText, ctx);
      return;
    }
    for (final XmlElement child in el.childElements) {
      _parseStylesheets(child, ctx);
    }
  }

  void _parseCssText(String rawCss, _SvgContext ctx) {
    if (rawCss.trim().isEmpty) return;
    try {
      final List<css_parser.Message> errors = <css_parser.Message>[];
      final css.StyleSheet sheet = css_parser.parse(
        rawCss,
        errors: errors,
        options: _cssOptions,
      );
      _SvgCssAstCollector(ctx).visitStyleSheet(sheet);
    } on Object {
      // Guard against unhandled csslib 1.0.2 parser errors on malformed CSS.
    }
    // Extract inline `@font-face` blocks directly as well in case csslib
    // drops or splits long `data:font/...;base64,...` URIs inside `url(...)`.
    _extractInlineFontFacesFromRawCss(rawCss, ctx);
  }

  static void _extractInlineFontFacesFromRawCss(
    String rawCss,
    _SvgContext ctx,
  ) {
    final RegExp blockRe = RegExp(
      r'@font-face\s*\{([^}]*)\}',
      caseSensitive: false,
      dotAll: true,
    );
    for (final RegExpMatch m in blockRe.allMatches(rawCss)) {
      final String body = m.group(1)!;
      final RegExpMatch? famM = RegExp(
        r'''font-family\s*:\s*([^;]+)''',
        caseSensitive: false,
      ).firstMatch(body);
      final RegExpMatch? srcM = RegExp(
        r'''src\s*:\s*([\s\S]+?)(?:;|$)''',
        caseSensitive: false,
      ).firstMatch(body);
      if (famM != null && srcM != null) {
        _registerInlineFontFace(famM.group(1)!, srcM.group(1)!, ctx);
      }
    }
  }

  static void _registerInlineFontFace(
    String rawFamily,
    String rawSrc,
    _SvgContext ctx,
  ) {
    final String family =
        rawFamily.trim().replaceAll(RegExp('''^['"]|['"]\$'''), '').trim();
    if (family.isEmpty) return;
    if (ctx.doc.fonts.any((IrFontAsset f) => f.name == family)) return;
    final RegExpMatch? dataM = RegExp(
      r'''url\(\s*['"]?data:(?:font/[a-z0-9.+-]+|application/(?:x-font-[a-z0-9.+-]+|font-[a-z0-9.+-]+|octet-stream))(?:;[^,)]*)?;base64,([^)'"\s]+)['"]?\s*\)''',
      caseSensitive: false,
    ).firstMatch(rawSrc);
    if (dataM == null) return;
    try {
      final Uint8List bytes =
          base64Decode(dataM.group(1)!.replaceAll(RegExp(r'\s+'), ''));
      if (bytes.isEmpty) return;
      ctx.doc.fonts.add(IrFontAsset(name: family, bytes: bytes));
    } catch (_) {
      // Ignore malformed base64 font data.
    }
  }

  static String _printCssNode(css.TreeNode node) {
    try {
      final _IdentPreservingCssPrinter printer = _IdentPreservingCssPrinter();
      node.visit(printer);
      return printer.toString();
    } on Object {
      // Guard against csslib 1.0.2 CssPrinter null-derefs on malformed ASTs.
      return '';
    }
  }

  static List<_CssDecl> _extractCssDecls(css.DeclarationGroup group) {
    final List<_CssDecl> out = <_CssDecl>[];
    for (final css.TreeNode item in group.declarations) {
      if (item is css.Declaration) {
        final String rawProp = item.property.trim();
        // CSS custom properties (`--*`) are case-sensitive per CSS Variables Level 1.
        String key = rawProp.startsWith('--') ? rawProp : rawProp.toLowerCase();
        if (item is css.VarDefinition) {
          final String def = item.definedName.trim();
          if (def.isNotEmpty) {
            key = def.startsWith('--') ? def : '--$def';
          }
        }
        final css.Expression? expr = item.expression;
        if (key.isEmpty || expr == null) continue;
        final String val = _printCssNode(expr).trim();
        if (val.isEmpty) continue;
        out.add(_CssDecl(key, val, important: item.important));
      }
    }
    return out;
  }

  /// Resolves CSS `var(--name[, fallback])` references against [customProps].
  static String _resolveCssVars(String raw, Map<String, String> customProps) {
    if (!raw.contains('var(')) return raw;
    String cur = raw;
    for (int depth = 0; depth < 8 && cur.contains('var('); depth++) {
      final String next = _replaceOneVarPass(cur, customProps);
      if (next == cur) break;
      cur = next;
    }
    return cur;
  }

  static String _replaceOneVarPass(
    String input,
    Map<String, String> customProps,
  ) {
    final StringBuffer out = StringBuffer();
    int i = 0;
    while (i < input.length) {
      final int idx = input.indexOf('var(', i);
      if (idx < 0) {
        out.write(input.substring(i));
        break;
      }
      out.write(input.substring(i, idx));
      int depth = 0;
      int close = -1;
      for (int j = idx + 3; j < input.length; j++) {
        final int c = input.codeUnitAt(j);
        if (c == 0x28) {
          depth++;
        } else if (c == 0x29) {
          depth--;
          if (depth == 0) {
            close = j;
            break;
          }
        }
      }
      if (close < 0) {
        out.write(input.substring(idx));
        break;
      }
      final String inside = input.substring(idx + 4, close).trim();
      final int comma = _findTopLevelComma(inside);
      // Preserve case: CSS custom property names are case-sensitive.
      final String varName =
          (comma >= 0 ? inside.substring(0, comma) : inside).trim();
      final String? fallback =
          comma >= 0 ? inside.substring(comma + 1).trim() : null;
      final String? resolved = customProps[varName] ??
          (varName.startsWith('--') ? null : customProps['--$varName']);
      if (resolved != null) {
        out.write(resolved);
      } else if (fallback != null) {
        out.write(fallback);
      } else {
        out.write(input.substring(idx, close + 1));
      }
      i = close + 1;
    }
    return out.toString();
  }

  static int _findTopLevelComma(String s) {
    int depth = 0;
    for (int i = 0; i < s.length; i++) {
      final int c = s.codeUnitAt(i);
      if (c == 0x28) {
        depth++;
      } else if (c == 0x29) {
        depth = math.max(0, depth - 1);
      } else if (c == 0x2C && depth == 0) {
        return i;
      }
    }
    return -1;
  }

  /// Resolves SMIL syncbase timings (`begin="step1.end+0.2s"`,
  /// `begin="id.begin+0.5s"`) across all SMIL elements in the document (`H-SVG-5`).
  void _resolveSmilTimings(XmlElement root, _SvgContext ctx) {
    final List<XmlElement> smilEls = <XmlElement>[];
    void collect(XmlElement el) {
      final String tag = el.name.local;
      if (tag == 'animate' ||
          tag == 'animateColor' ||
          tag == 'animateTransform' ||
          tag == 'animateMotion' ||
          tag == 'set') {
        smilEls.add(el);
      }
      for (final XmlElement c in el.childElements) {
        collect(c);
      }
    }

    collect(root);
    if (smilEls.isEmpty) return;

    // Fixed-point resolution handles arbitrary acyclic syncbase chains.
    for (int iter = 0; iter < 16; iter++) {
      bool changed = false;
      for (final XmlElement el in smilEls) {
        final double? resolvedBegin =
            _tryResolveBeginSeconds(el.getAttribute('begin'), ctx);
        if (resolvedBegin == null) continue;
        final double dur = _parseTimeSeconds(el.getAttribute('dur')) ?? 1.0;
        final _SmilTiming? timing =
            _computeSmilTiming(el, resolvedBegin, dur, ctx);
        final double totalDur = timing?.activeDurSec ?? dur;
        final double resolvedEnd = resolvedBegin + totalDur;
        final (double, double)? prev = ctx.resolvedSmilTimes[el];
        if (prev == null ||
            (prev.$1 - resolvedBegin).abs() > 1e-6 ||
            (prev.$2 - resolvedEnd).abs() > 1e-6) {
          ctx.resolvedSmilTimes[el] = (resolvedBegin, resolvedEnd);
          final String? id = el.getAttribute('id');
          if (id != null && id.isNotEmpty) {
            ctx.resolvedSmilTimesById[id] = (resolvedBegin, resolvedEnd);
          }
          changed = true;
        }
      }
      if (!changed) break;
    }
  }

  double? _tryResolveBeginSeconds(String? raw, _SvgContext ctx) {
    if (raw == null || raw.trim().isEmpty) return 0.0;
    return _tryResolveTimeListSeconds(raw, ctx);
  }

  /// Resolves a SMIL begin/end time-value list (`;` separated) into the
  /// earliest finite time in seconds, or `null` when only `indefinite` /
  /// unresolved event tokens appear.
  double? _tryResolveTimeListSeconds(String? raw, _SvgContext ctx) {
    if (raw == null || raw.trim().isEmpty) return null;
    double? best;
    for (final String part in raw.split(';')) {
      final String s = part.trim();
      if (s.isEmpty) continue;
      if (s.toLowerCase() == 'indefinite') continue;
      final double? direct = _parseTimeSeconds(s);
      if (direct != null) {
        if (best == null || direct < best) best = direct;
        continue;
      }
      // Syncbase syntax: `<id>.(begin|end)([+-]<clock-value>)?`
      final RegExpMatch? m = RegExp(
        r'^([A-Za-z_][\w-]*)\.(begin|end)\s*([+-]\s*[\d:.]+(?:ms|min|s|h)?)?$',
        caseSensitive: false,
      ).firstMatch(s);
      if (m != null) {
        final String refId = m.group(1)!;
        final String anchor = m.group(2)!.toLowerCase();
        final String? offsetRaw = m.group(3);
        final (double, double)? refTimes = ctx.resolvedSmilTimesById[refId];
        if (refTimes != null) {
          final double base = anchor == 'begin' ? refTimes.$1 : refTimes.$2;
          double delta = 0.0;
          if (offsetRaw != null && offsetRaw.isNotEmpty) {
            final String compact = offsetRaw.replaceAll(RegExp(r'\s+'), '');
            delta = _parseTimeSeconds(compact) ?? 0.0;
          }
          final double t = base + delta;
          if (best == null || t < best) best = t;
        }
      }
    }
    return best;
  }

  double? _resolveSmilBeginSeconds(XmlElement el, _SvgContext ctx) {
    final String? raw = el.getAttribute('begin');
    if (raw == null || raw.trim().isEmpty) return 0.0;
    final (double, double)? resolved = ctx.resolvedSmilTimes[el];
    if (resolved != null) return resolved.$1;
    return _tryResolveTimeListSeconds(raw, ctx);
  }

  /// Resolves full SMIL active timing (`begin`, `dur`, `repeatCount`,
  /// `repeatDur`, `end`), returning `null` if the element should not play
  /// (e.g. `begin="indefinite"`, `repeatCount="0"`, or `end <= begin`).
  _SmilTiming? _resolveSmilTiming(XmlElement el, _SvgContext ctx) {
    final double? beginSec = _resolveSmilBeginSeconds(el, ctx);
    if (beginSec == null) return null;
    final double durSec = _parseTimeSeconds(el.getAttribute('dur')) ?? 1.0;
    if (durSec <= 1e-6) return null;
    return _computeSmilTiming(el, beginSec, durSec, ctx);
  }

  _SmilTiming? _computeSmilTiming(
    XmlElement el,
    double beginSec,
    double durSec,
    _SvgContext ctx,
  ) {
    final String rcRaw =
        (el.getAttribute('repeatCount') ?? '').trim().toLowerCase();
    double? repCount;
    if (rcRaw == 'indefinite') {
      repCount = double.infinity;
    } else if (rcRaw.isNotEmpty) {
      final double? parsed = double.tryParse(rcRaw);
      if (parsed != null) {
        if (parsed <= 0.0) return null;
        repCount = parsed;
      }
    }

    final String rdRaw =
        (el.getAttribute('repeatDur') ?? '').trim().toLowerCase();
    double? repDurSec;
    if (rdRaw == 'indefinite') {
      repDurSec = double.infinity;
    } else if (rdRaw.isNotEmpty) {
      final double? parsed = _parseTimeSeconds(rdRaw);
      if (parsed != null) {
        if (parsed <= 0.0) return null;
        repDurSec = parsed;
      }
    }

    bool isIndefinite = false;
    double? activeDurSec;
    if (repCount == null && repDurSec == null) {
      activeDurSec = durSec;
    } else if (repCount != null && repDurSec == null) {
      if (repCount.isInfinite) {
        isIndefinite = true;
      } else {
        activeDurSec = durSec * repCount;
      }
    } else if (repCount == null && repDurSec != null) {
      if (repDurSec.isInfinite) {
        isIndefinite = true;
      } else {
        activeDurSec = repDurSec;
      }
    } else {
      final double fromCount =
          repCount!.isInfinite ? double.infinity : durSec * repCount;
      final double fromDur = repDurSec!;
      final double combined = math.min(fromCount, fromDur);
      if (combined.isInfinite) {
        isIndefinite = true;
      } else {
        activeDurSec = combined;
      }
    }

    final double? endSec =
        _tryResolveTimeListSeconds(el.getAttribute('end'), ctx);
    if (endSec != null) {
      final double maxFromEnd = endSec - beginSec;
      if (maxFromEnd <= 1e-6) return null;
      if (activeDurSec == null || maxFromEnd < activeDurSec) {
        activeDurSec = maxFromEnd;
        isIndefinite = false;
      }
    }

    final double? finiteReps = isIndefinite ? null : (activeDurSec! / durSec);
    return _SmilTiming(
      beginSec: beginSec,
      durSec: durSec,
      activeDurSec: activeDurSec,
      finiteReps: finiteReps,
      isIndefinite: isIndefinite,
    );
  }

  /// Resolves a `<linearGradient>` or `<radialGradient>` element along with any
  /// `href`/`xlink:href` template inheritance chain (with cycle protection).
  _ResolvedGradient _resolveGradientChain(XmlElement el, _SvgContext ctx) {
    final List<XmlElement> chain = <XmlElement>[];
    final Set<String> visitedIds = <String>{};
    XmlElement? cur = el;
    int guard = 0;
    while (cur != null && guard++ < 16) {
      final String? curId = cur.getAttribute('id');
      if (curId != null && curId.isNotEmpty) {
        if (!visitedIds.add(curId)) break;
      }
      chain.add(cur);
      final String? href =
          cur.getAttribute('href') ?? cur.getAttribute('xlink:href');
      final String? refId =
          href != null && href.startsWith('#') ? href.substring(1) : null;
      if (refId == null || visitedIds.contains(refId)) break;
      final XmlElement? next = ctx.elementsById[refId];
      if (next == null ||
          (next.name.local != 'linearGradient' &&
              next.name.local != 'radialGradient')) {
        break;
      }
      cur = next;
    }

    String? pickAttr(String name) {
      for (final XmlElement e in chain) {
        final String? v = e.getAttribute(name);
        if (v != null && v.trim().isNotEmpty) return v;
      }
      return null;
    }

    XmlElement stopsOwner = el;
    for (final XmlElement e in chain) {
      if (e.childElements.any((XmlElement c) => c.name.local == 'stop')) {
        stopsOwner = e;
        break;
      }
    }

    return _ResolvedGradient(
      element: el,
      stopsOwner: stopsOwner,
      gradientUnits: pickAttr('gradientUnits'),
      spreadMethod: pickAttr('spreadMethod'),
      gradientTransform: pickAttr('gradientTransform'),
      x1: pickAttr('x1'),
      y1: pickAttr('y1'),
      x2: pickAttr('x2'),
      y2: pickAttr('y2'),
      cx: pickAttr('cx'),
      cy: pickAttr('cy'),
      r: pickAttr('r'),
      fx: pickAttr('fx'),
      fy: pickAttr('fy'),
      fr: pickAttr('fr'),
    );
  }

  int _compileLinearGradient(
    XmlElement el,
    _SvgContext ctx, {
    _InheritedStyle? hostStyle,
  }) {
    final _ResolvedGradient g = _resolveGradientChain(el, ctx);
    final bool userSpace = g.gradientUnits == 'userSpaceOnUse';
    final double refW = ctx.viewportWidth;
    final double refH = ctx.viewportHeight;
    final double x1 = _parseGradientCoord(g.x1, 0.0, refW, userSpace);
    final double y1 = _parseGradientCoord(g.y1, 0.0, refH, userSpace);
    final double x2 = _parseGradientCoord(g.x2, 1.0, refW, userSpace);
    final double y2 = _parseGradientCoord(g.y2, 0.0, refH, userSpace);
    final Affine2D gt = parseSvgTransform(g.gradientTransform);
    final (List<int> colors, List<double> stops) = _parseGradientStops(
      g.stopsOwner,
      ctx,
      hostStyle: hostStyle,
    );
    final IrShader shader = IrShader(
      kind: ShaderKind.linearGradient,
      tileMode: _parseSpreadMethod(g.spreadMethod),
      startX: x1,
      startY: y1,
      endX: x2,
      endY: y2,
      colors: colors,
      stops: stops,
      transform: gt.isIdentity ? null : gt.toList(),
    );
    final int id = ctx.doc.shaders.length;
    ctx.doc.shaders.add(shader);
    return id;
  }

  int _compileRadialGradient(
    XmlElement el,
    _SvgContext ctx, {
    _InheritedStyle? hostStyle,
  }) {
    final _ResolvedGradient g = _resolveGradientChain(el, ctx);
    final bool userSpace = g.gradientUnits == 'userSpaceOnUse';
    final double refW = ctx.viewportWidth;
    final double refH = ctx.viewportHeight;
    final double refR = math.max(refW, refH);
    final double cx = _parseGradientCoord(g.cx, 0.5, refW, userSpace);
    final double cy = _parseGradientCoord(g.cy, 0.5, refH, userSpace);
    final double r = _parseGradientCoord(g.r, 0.5, refR, userSpace);
    final bool hasFocal = g.fx != null || g.fy != null;
    final double? fx = hasFocal
        ? (g.fx != null ? _parseGradientCoord(g.fx, 0.5, refW, userSpace) : cx)
        : null;
    final double? fy = hasFocal
        ? (g.fy != null ? _parseGradientCoord(g.fy, 0.5, refH, userSpace) : cy)
        : null;
    final double fr =
        g.fr != null ? _parseGradientCoord(g.fr, 0.0, refR, userSpace) : 0.0;
    final Affine2D gt = parseSvgTransform(g.gradientTransform);
    final (List<int> colors, List<double> stops) = _parseGradientStops(
      g.stopsOwner,
      ctx,
      hostStyle: hostStyle,
    );
    final IrShader shader = IrShader(
      kind: ShaderKind.radialGradient,
      tileMode: _parseSpreadMethod(g.spreadMethod),
      startX: cx,
      startY: cy,
      radius: r,
      focalX: fx,
      focalY: fy,
      focalRadius: fr,
      colors: colors,
      stops: stops,
      transform: gt.isIdentity ? null : gt.toList(),
    );
    final int id = ctx.doc.shaders.length;
    ctx.doc.shaders.add(shader);
    return id;
  }

  (List<int>, List<double>) _parseGradientStops(
    XmlElement el,
    _SvgContext ctx, {
    _InheritedStyle? hostStyle,
  }) {
    final List<int> colors = <int>[];
    final List<double> stops = <double>[];
    final _InheritedStyle gradBase =
        (hostStyle ?? const _InheritedStyle()).merge(el, ctx).forChildren();
    double maxOffset = 0.0;
    for (final XmlElement stop in el.childElements) {
      if (stop.name.local != 'stop') continue;
      final Map<String, String> cascaded =
          _computeElementCascadedCss(stop, gradBase.customProps, ctx);
      final String? colorAttr = cascaded['color'] ?? stop.getAttribute('color');
      final int curColor = (colorAttr != null &&
              colorAttr.trim().toLowerCase() != 'inherit' &&
              colorAttr.trim().toLowerCase() != 'currentcolor')
          ? (parseCssColor(colorAttr) ?? gradBase.color)
          : gradBase.color;
      double offset = _parsePercentOrNumber(stop.getAttribute('offset'), 0.0)
          .clamp(0.0, 1.0);
      if (offset < maxOffset) offset = maxOffset;
      maxOffset = offset;
      final String? rawStopColor =
          cascaded['stop-color'] ?? stop.getAttribute('stop-color');
      final int baseColor =
          _resolveCssColorValue(rawStopColor, curColor) ?? 0xFF000000;
      final String? rawStopOp =
          cascaded['stop-opacity'] ?? stop.getAttribute('stop-opacity');
      final double op = _parseOpacityValue(rawStopOp, 1.0);
      final int alpha =
          (((baseColor >>> 24) & 0xFF) * op).round().clamp(0, 255);
      colors.add((alpha << 24) | (baseColor & 0x00FFFFFF));
      stops.add(offset);
    }
    if (colors.isEmpty) {
      colors.addAll(<int>[0xFF000000, 0xFFFFFFFF]);
      stops.addAll(<double>[0.0, 1.0]);
    }
    return (colors, stops);
  }

  /// Compiles single- or multi-primitive SVG `<filter>` DAGs (`feGaussianBlur`,
  /// `feDropShadow`, `feOffset`, `feFlood`, `feColorMatrix`, `feMerge`, `feBlend`,
  /// `feComposite`) into ordered `IrEffect` entries (`H-SVG-7`).
  List<int> _compileFilter(
    XmlElement el,
    _SvgContext ctx, {
    int currentColor = 0xFF000000,
  }) {
    final Map<String, String> filterCss = _parseStyleAttr(el);
    final int filterColor = parseCssColor(
          filterCss['color'] ?? el.getAttribute('color'),
        ) ??
        currentColor;
    int primColor(XmlElement prim, Map<String, String> st) =>
        parseCssColor(st['color'] ?? prim.getAttribute('color')) ?? filterColor;
    final List<_FilterPrimNode> nodes = <_FilterPrimNode>[];
    final Map<String, _FilterPrimNode> byResult = <String, _FilterPrimNode>{};
    _FilterPrimNode? lastNode;

    for (final XmlElement prim in el.childElements) {
      final String tag = prim.name.local;
      final String? inAttr = prim.getAttribute('in');
      final String? in2Attr = prim.getAttribute('in2');
      final String? resultAttr = prim.getAttribute('result');
      final _FilterPrimNode node = _FilterPrimNode(
        tag: tag,
        el: prim,
        inName: inAttr,
        in2Name: in2Attr,
        resultName: resultAttr,
        prev: lastNode,
      );
      nodes.add(node);
      if (resultAttr != null && resultAttr.isNotEmpty) {
        byResult[resultAttr] = node;
      }
      lastNode = node;
    }

    _FilterPrimNode? resolveInput(String? name, _FilterPrimNode? fallbackPrev) {
      if (name == null || name.isEmpty) return fallbackPrev;
      if (name == 'SourceGraphic' || name == 'SourceAlpha') return null;
      return byResult[name];
    }

    // Walk backwards through a shadow branch (feGaussianBlur / feOffset /
    // feFlood / feColorMatrix / feComposite) to extract (dx, dy, sigma, color)
    // and verify it originates from SourceAlpha or flood+SourceAlpha.
    ({
      double dx,
      double dy,
      double sigma,
      int color,
      Set<_FilterPrimNode> used
    })? tryExtractShadowBranch(_FilterPrimNode start) {
      double dx = 0.0, dy = 0.0, sigma = 0.0;
      int color = 0xFF000000;
      bool sawAlphaOrFlood = false;
      final Set<_FilterPrimNode> used = <_FilterPrimNode>{};
      _FilterPrimNode? cur = start;
      int guard = 0;
      while (cur != null && guard++ < 16) {
        used.add(cur);
        switch (cur.tag) {
          case 'feGaussianBlur':
            final List<double> stdDev =
                _parseNumberList(cur.el.getAttribute('stdDeviation') ?? '2');
            if (stdDev.isNotEmpty) sigma = math.max(sigma, stdDev[0]);
            if (cur.inName == 'SourceAlpha') sawAlphaOrFlood = true;
            cur = resolveInput(cur.inName, cur.prev);
          case 'feOffset':
            dx += _parseLength(cur.el.getAttribute('dx')) ?? 0.0;
            dy += _parseLength(cur.el.getAttribute('dy')) ?? 0.0;
            if (cur.inName == 'SourceAlpha') sawAlphaOrFlood = true;
            cur = resolveInput(cur.inName, cur.prev);
          case 'feFlood':
            final Map<String, String> st = _parseStyleAttr(cur.el);
            final int baseC = _resolveCssColorValue(
                  st['flood-color'] ?? cur.el.getAttribute('flood-color'),
                  primColor(cur.el, st),
                ) ??
                0xFF000000;
            final double fop = _parseOpacityValue(
              st['flood-opacity'] ?? cur.el.getAttribute('flood-opacity'),
              1.0,
            );
            final int a = (((baseC >>> 24) & 0xFF) * fop).round().clamp(0, 255);
            color = (a << 24) | (baseC & 0x00FFFFFF);
            sawAlphaOrFlood = true;
            cur = null;
          case 'feComposite':
            final String op =
                (cur.el.getAttribute('operator') ?? 'over').toLowerCase();
            if (op == 'in') {
              // Flood color masked by blurred alpha
              final _FilterPrimNode? aNode = resolveInput(cur.inName, cur.prev);
              final _FilterPrimNode? bNode = resolveInput(cur.in2Name, null);
              if (aNode != null && aNode.tag == 'feFlood') {
                used.add(aNode);
                final Map<String, String> st = _parseStyleAttr(aNode.el);
                final int baseC = _resolveCssColorValue(
                      st['flood-color'] ?? aNode.el.getAttribute('flood-color'),
                      primColor(aNode.el, st),
                    ) ??
                    0xFF000000;
                final double fop = _parseOpacityValue(
                  st['flood-opacity'] ?? aNode.el.getAttribute('flood-opacity'),
                  1.0,
                );
                final int a =
                    (((baseC >>> 24) & 0xFF) * fop).round().clamp(0, 255);
                color = (a << 24) | (baseC & 0x00FFFFFF);
                sawAlphaOrFlood = true;
              }
              if (cur.in2Name == 'SourceAlpha') sawAlphaOrFlood = true;
              cur = bNode;
            } else {
              cur = null;
            }
          case 'feColorMatrix':
            final List<double> vals =
                _parseNumberList(cur.el.getAttribute('values') ?? '');
            if (vals.length == 20) {
              // Extract tint/alpha multiplier from matrix offset column / alpha scale
              final int r = (vals[4] * 255.0).round().clamp(0, 255);
              final int g = (vals[9] * 255.0).round().clamp(0, 255);
              final int b = (vals[14] * 255.0).round().clamp(0, 255);
              final int a = (vals[18] * 255.0).round().clamp(0, 255);
              if (a > 0) {
                color = (a << 24) | (r << 16) | (g << 8) | b;
              }
            }
            if (cur.inName == 'SourceAlpha') sawAlphaOrFlood = true;
            cur = resolveInput(cur.inName, cur.prev);
          default:
            cur = null;
        }
      }
      if (!sawAlphaOrFlood && dx == 0.0 && dy == 0.0) return null;
      return (dx: dx, dy: dy, sigma: sigma, color: color, used: used);
    }

    final List<int> ids = <int>[];
    final Set<_FilterPrimNode> consumed = <_FilterPrimNode>{};

    // Pass A: Detect composite drop-shadow DAGs (`feMerge` / `feComposite` /
    // `feBlend` combining an offset+blurred branch under `SourceGraphic`).
    for (final _FilterPrimNode node in nodes) {
      if (node.tag == 'feMerge') {
        final List<String> mergeIns = <String>[];
        for (final XmlElement mn in node.el.childElements) {
          if (mn.name.local == 'feMergeNode') {
            final String? mIn = mn.getAttribute('in');
            if (mIn != null && mIn.isNotEmpty) mergeIns.add(mIn);
          }
        }
        final int sgIdx = mergeIns.indexOf('SourceGraphic');
        if (sgIdx > 0) {
          for (int i = 0; i < sgIdx; i++) {
            final _FilterPrimNode? branch = byResult[mergeIns[i]];
            if (branch != null) {
              final extracted = tryExtractShadowBranch(branch);
              if (extracted != null) {
                consumed.addAll(extracted.used);
                consumed.add(node);
                ids.add(ctx.doc.effects.length);
                ctx.doc.effects.add(
                  IrEffect(
                    kind: EffectKind.dropShadow,
                    params: <double>[
                      extracted.dx,
                      extracted.dy,
                      extracted.sigma,
                    ],
                    intParams: <int>[extracted.color],
                  ),
                );
              }
            }
          }
        }
      } else if ((node.tag == 'feComposite' &&
              (node.el.getAttribute('operator') ?? 'over') == 'over') ||
          node.tag == 'feBlend') {
        final bool sgOnTop = node.inName == 'SourceGraphic';
        final _FilterPrimNode? under = sgOnTop
            ? resolveInput(node.in2Name, null)
            : (node.in2Name == 'SourceGraphic'
                ? resolveInput(node.inName, node.prev)
                : null);
        if (under != null) {
          final extracted = tryExtractShadowBranch(under);
          if (extracted != null) {
            consumed.addAll(extracted.used);
            consumed.add(node);
            ids.add(ctx.doc.effects.length);
            ctx.doc.effects.add(
              IrEffect(
                kind: EffectKind.dropShadow,
                params: <double>[extracted.dx, extracted.dy, extracted.sigma],
                intParams: <int>[extracted.color],
              ),
            );
          }
        }
      } else if (node.tag == 'feComposite' &&
          (node.el.getAttribute('operator') ?? '').toLowerCase() == 'in') {
        final _FilterPrimNode? flood = resolveInput(node.inName, node.prev);
        if (flood != null &&
            flood.tag == 'feFlood' &&
            (node.in2Name == 'SourceGraphic' ||
                node.in2Name == 'SourceAlpha')) {
          final Map<String, String> st = _parseStyleAttr(flood.el);
          final int baseC = _resolveCssColorValue(
                st['flood-color'] ?? flood.el.getAttribute('flood-color'),
                primColor(flood.el, st),
              ) ??
              0xFF000000;
          final double fop = _parseOpacityValue(
            st['flood-opacity'] ?? flood.el.getAttribute('flood-opacity'),
            1.0,
          );
          consumed.add(flood);
          consumed.add(node);
          ids.add(ctx.doc.effects.length);
          ctx.doc.effects.add(
            IrEffect(
              kind: EffectKind.fillOverlay,
              params: <double>[fop.clamp(0.0, 1.0)],
              intParams: <int>[baseC],
            ),
          );
        }
      }
    }

    // Pass B: Emit any remaining unconsumed filter primitives in document order.
    for (final _FilterPrimNode node in nodes) {
      if (consumed.contains(node)) continue;
      final XmlElement prim = node.el;
      switch (node.tag) {
        case 'feGaussianBlur':
          final List<double> stdDev =
              _parseNumberList(prim.getAttribute('stdDeviation') ?? '2');
          final double sx = stdDev.isNotEmpty ? stdDev[0] : 2.0;
          final double sy = stdDev.length > 1 ? stdDev[1] : sx;
          ids.add(ctx.doc.effects.length);
          ctx.doc.effects.add(
            IrEffect(kind: EffectKind.gaussianBlur, params: <double>[sx, sy]),
          );
        case 'feDropShadow':
          final double dx = _parseCssLength(prim.getAttribute('dx')) ?? 2.0;
          final double dy = _parseCssLength(prim.getAttribute('dy')) ?? 2.0;
          final List<double> stdDev =
              _parseNumberList(prim.getAttribute('stdDeviation') ?? '2');
          final double sx = stdDev.isNotEmpty ? stdDev[0] : 2.0;
          final double sy = stdDev.length > 1 ? stdDev[1] : sx;
          final double sigma = 0.5 * (sx + sy);
          final Map<String, String> st = _parseStyleAttr(prim);
          final int rawC = _resolveCssColorValue(
                st['flood-color'] ?? prim.getAttribute('flood-color'),
                primColor(prim, st),
              ) ??
              0xFF000000;
          final double fop = _parseOpacityValue(
            st['flood-opacity'] ?? prim.getAttribute('flood-opacity'),
            1.0,
          );
          final int a = (((rawC >>> 24) & 0xFF) * fop).round().clamp(0, 255);
          ids.add(ctx.doc.effects.length);
          ctx.doc.effects.add(
            IrEffect(
              kind: EffectKind.dropShadow,
              params: stdDev.length > 1
                  ? <double>[dx, dy, sigma, sx, sy]
                  : <double>[dx, dy, sx],
              intParams: <int>[(a << 24) | (rawC & 0x00FFFFFF)],
            ),
          );
        case 'feColorMatrix':
          final List<double>? matrix = _parseColorMatrixPrimitive(prim);
          if (matrix != null && matrix.length == 20) {
            ids.add(ctx.doc.effects.length);
            ctx.doc.effects.add(
              IrEffect(kind: EffectKind.colorMatrix, params: matrix),
            );
          }
      }
    }
    return ids;
  }

  static List<double>? _parseColorMatrixPrimitive(XmlElement prim) {
    final String type = (prim.getAttribute('type') ?? 'matrix').toLowerCase();
    final List<double> vals =
        _parseNumberList(prim.getAttribute('values') ?? '');
    switch (type) {
      case 'matrix':
        return vals.length == 20 ? vals : null;
      case 'saturate':
        final double s = vals.isNotEmpty ? vals[0] : 1.0;
        final double inv = 1.0 - s;
        return <double>[
          0.213 * inv + s,
          0.715 * inv,
          0.072 * inv,
          0,
          0,
          0.213 * inv,
          0.715 * inv + s,
          0.072 * inv,
          0,
          0,
          0.213 * inv,
          0.715 * inv,
          0.072 * inv + s,
          0,
          0,
          0,
          0,
          0,
          1,
          0,
        ];
      case 'huerotate':
        final double deg = vals.isNotEmpty ? vals[0] : 0.0;
        final double rad = deg * math.pi / 180.0;
        final double c = math.cos(rad);
        final double s = math.sin(rad);
        return <double>[
          0.213 + c * 0.787 - s * 0.213,
          0.715 - c * 0.715 - s * 0.715,
          0.072 - c * 0.072 + s * 0.928,
          0,
          0,
          0.213 - c * 0.213 + s * 0.143,
          0.715 + c * 0.285 + s * 0.140,
          0.072 - c * 0.072 - s * 0.283,
          0,
          0,
          0.213 - c * 0.213 - s * 0.787,
          0.715 - c * 0.715 + s * 0.715,
          0.072 + c * 0.928 + s * 0.072,
          0,
          0,
          0,
          0,
          0,
          1,
          0,
        ];
      case 'luminancetoalpha':
        return <double>[
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0.2126,
          0.7152,
          0.0722,
          0,
          0,
        ];
      default:
        return null;
    }
  }

  void _visitElement(
    XmlElement el,
    int parentNodeId,
    _InheritedStyle inherited,
    _SvgContext ctx,
  ) {
    final String tag = el.name.local;
    if (tag == 'defs' ||
        tag == 'style' ||
        tag == 'title' ||
        tag == 'desc' ||
        tag == 'metadata' ||
        tag == 'linearGradient' ||
        tag == 'radialGradient' ||
        tag == 'pattern' ||
        tag == 'clipPath' ||
        tag == 'mask' ||
        tag == 'marker' ||
        tag == 'filter' ||
        tag == 'symbol' ||
        tag == 'animate' ||
        tag == 'animateTransform' ||
        tag == 'animateMotion' ||
        tag == 'animateColor' ||
        tag == 'set') {
      return;
    }

    final _InheritedStyle style = inherited.merge(el, ctx);
    final Affine2D attrTf = parseSvgTransform(el.getAttribute('transform'));
    final Affine2D tf = _composeStaticCssTransform(attrTf, style, null, ctx);
    final bool hasAnimCssTf = _hasAnimatedCssTransform(style, ctx);
    final IrTransform nodeTransform =
        tf.isIdentity ? IrTransform() : IrTransform(affineMatrix: tf.toList());
    final List<int> effectIds = _resolveFilters(el, style, ctx);

    if (tag == 'g' || tag == 'a') {
      final List<IrMask> masks = _resolveClipMasks(el, style, ctx);
      final (MatteMode matteMode, int matteSourceNodeId) =
          _resolveSvgMask(el, style, parentNodeId, tf, ctx);
      final bool groupVisible = style.displayNone
          ? false
          : (style.visibilityHidden ? _hasVisibleDescendant(el, ctx) : true);
      int groupParentId = parentNodeId;
      IrTransform groupTf = nodeTransform;
      if (!attrTf.isIdentity && hasAnimCssTf) {
        final int staticWrapId = ctx.comp.nodes.length;
        ctx.comp.nodes.add(
          IrNode(
            id: staticWrapId,
            kind: NodeKind.group,
            parentId: parentNodeId,
            transform: IrTransform(affineMatrix: attrTf.toList()),
          ),
        );
        groupParentId = staticWrapId;
        groupTf = IrTransform();
      }
      final int nodeId = ctx.comp.nodes.length;
      final IrNode groupNode = IrNode(
        id: nodeId,
        kind: NodeKind.group,
        parentId: groupParentId,
        name: el.getAttribute('id'),
        opacity: style.opacity,
        visible: groupVisible,
        blendMode: style.blendMode,
        transform: groupTf,
        masks: masks,
        matteMode: matteMode,
        matteSourceNodeId: matteSourceNodeId,
        effectIds: effectIds,
      );
      ctx.comp.nodes.add(groupNode);
      final int childParentId = _attachSmilAnimations(
        el,
        groupNode,
        null,
        null,
        null,
        ctx,
        style: style,
      );
      _attachCssAnimations(el, style, groupNode, null, null, null, ctx);
      for (final XmlElement child in el.childElements) {
        _visitElement(child, childParentId, style.forChildren(), ctx);
      }
      return;
    }

    if (tag == 'svg') {
      final double nx = _parseCssLength(
            el.getAttribute('x'),
            fontSize: style.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportWidth,
          ) ??
          0.0;
      final double ny = _parseCssLength(
            el.getAttribute('y'),
            fontSize: style.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportHeight,
          ) ??
          0.0;
      final double nw = _parseCssLength(
            el.getAttribute('width'),
            fontSize: style.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportWidth,
          ) ??
          ctx.viewportWidth;
      final double nh = _parseCssLength(
            el.getAttribute('height'),
            fontSize: style.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportHeight,
          ) ??
          ctx.viewportHeight;
      final Affine2D nestedTf = tf.multiply(Affine2D.translate(nx, ny));
      final List<IrMask> masks = _resolveClipMasks(el, style, ctx);
      final String? overflow =
          (el.getAttribute('overflow') ?? style.overflow)?.trim().toLowerCase();
      if (overflow != 'visible' && nw > 0.0 && nh > 0.0) {
        final int clipGid = ctx.doc.geometries.length;
        ctx.doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[0.0, 0.0, nw, nh, 0.0, 0.0],
          ),
        );
        masks.add(IrMask(geometryId: clipGid, mode: MaskMode.intersect));
      }
      final (MatteMode matteMode, int matteSourceNodeId) =
          _resolveSvgMask(el, style, parentNodeId, nestedTf, ctx);
      final bool groupVisible = style.displayNone
          ? false
          : (style.visibilityHidden ? _hasVisibleDescendant(el, ctx) : true);
      final int nodeId = ctx.comp.nodes.length;
      final IrNode svgNode = IrNode(
        id: nodeId,
        kind: NodeKind.group,
        parentId: parentNodeId,
        name: el.getAttribute('id'),
        opacity: style.opacity,
        visible: groupVisible,
        blendMode: style.blendMode,
        transform: nestedTf.isIdentity
            ? IrTransform()
            : IrTransform(affineMatrix: nestedTf.toList()),
        masks: masks,
        matteMode: matteMode,
        matteSourceNodeId: matteSourceNodeId,
        effectIds: effectIds,
      );
      ctx.comp.nodes.add(svgNode);
      int childParentId =
          _attachSmilAnimations(el, svgNode, null, null, null, ctx);
      _attachCssAnimations(el, style, svgNode, null, null, null, ctx);

      final (double, double, double, double)? vb = _parseViewBox(el);
      if (vb != null) {
        final Affine2D vbTf = _computeViewBoxTransform(
          0.0,
          0.0,
          nw,
          nh,
          vb.$1,
          vb.$2,
          vb.$3,
          vb.$4,
          el.getAttribute('preserveAspectRatio'),
        );
        if (!vbTf.isIdentity) {
          final int vbId = ctx.comp.nodes.length;
          ctx.comp.nodes.add(
            IrNode(
              id: vbId,
              kind: NodeKind.group,
              parentId: childParentId,
              transform: IrTransform(affineMatrix: vbTf.toList()),
            ),
          );
          childParentId = vbId;
        }
      }

      final double prevVpW = ctx.viewportWidth;
      final double prevVpH = ctx.viewportHeight;
      ctx.viewportWidth = vb != null ? vb.$3 : nw;
      ctx.viewportHeight = vb != null ? vb.$4 : nh;
      try {
        for (final XmlElement child in el.childElements) {
          _visitElement(child, childParentId, style.forChildren(), ctx);
        }
      } finally {
        ctx.viewportWidth = prevVpW;
        ctx.viewportHeight = prevVpH;
      }
      return;
    }

    if (tag == 'use') {
      final String? refId = _useRefId(el);
      if (refId == null || ctx.activeUseIds.contains(refId)) {
        return;
      }
      final XmlElement? target = ctx.elementsById[refId];
      if (target != null) {
        ctx.activeUseIds.add(refId);
        try {
          final double x = _parseCssLength(
                el.getAttribute('x'),
                fontSize: style.fontSize,
                rootFontSize: ctx.rootFontSize,
                percentBase: ctx.viewportWidth,
              ) ??
              0.0;
          final double y = _parseCssLength(
                el.getAttribute('y'),
                fontSize: style.fontSize,
                rootFontSize: ctx.rootFontSize,
                percentBase: ctx.viewportHeight,
              ) ??
              0.0;
          final Affine2D combined = tf.multiply(Affine2D.translate(x, y));
          final List<IrMask> masks = _resolveClipMasks(el, style, ctx);
          final (MatteMode matteMode, int matteSourceNodeId) =
              _resolveSvgMask(el, style, parentNodeId, combined, ctx);
          final bool useVisible = style.displayNone
              ? false
              : (style.visibilityHidden
                  ? _hasVisibleDescendant(target, ctx)
                  : true);
          final int nodeId = ctx.comp.nodes.length;
          final IrNode useGroup = IrNode(
            id: nodeId,
            kind: NodeKind.group,
            parentId: parentNodeId,
            name: el.getAttribute('id') ?? 'use_$refId',
            opacity: style.opacity,
            visible: useVisible,
            blendMode: style.blendMode,
            transform: combined.isIdentity
                ? IrTransform()
                : IrTransform(affineMatrix: combined.toList()),
            masks: masks,
            matteMode: matteMode,
            matteSourceNodeId: matteSourceNodeId,
            effectIds: effectIds,
          );
          ctx.comp.nodes.add(useGroup);
          int childParentId =
              _attachSmilAnimations(el, useGroup, null, null, null, ctx);
          _attachCssAnimations(el, style, useGroup, null, null, null, ctx);

          final _InheritedStyle childStyle = style.forChildren();
          final double? useW = target.name.local == 'symbol'
              ? _parseCssLength(
                  el.getAttribute('width'),
                  fontSize: style.fontSize,
                  rootFontSize: ctx.rootFontSize,
                  percentBase: ctx.viewportWidth,
                )
              : null;
          final double? useH = target.name.local == 'symbol'
              ? _parseCssLength(
                  el.getAttribute('height'),
                  fontSize: style.fontSize,
                  rootFontSize: ctx.rootFontSize,
                  percentBase: ctx.viewportHeight,
                )
              : null;

          final bool canShareSubComp = (ctx.useRefCounts[refId] ?? 0) >= 2 &&
              _isMultiElementUseTarget(target) &&
              !_subtreeHasUseCycle(
                target,
                Set<String>.of(ctx.activeUseIds),
                ctx,
                <String>{},
              ) &&
              !_subtreeHasAnimations(
                target,
                childStyle,
                ctx,
                <String>{refId},
              );

          if (canShareSubComp) {
            final String symbolViewBoxKey = target.name.local == 'symbol'
                ? '${useW?.toStringAsFixed(4)}x${useH?.toStringAsFixed(4)}'
                : '';
            final String cacheKey =
                '$refId|${childStyle.inheritedStyleCacheKey()}|'
                '${ctx.viewportWidth.toStringAsFixed(4)}x'
                '${ctx.viewportHeight.toStringAsFixed(4)}|$symbolViewBoxKey';
            int? subCompIdx = ctx.sharedUseComps[cacheKey];
            if (subCompIdx == null) {
              final IrComposition subComp = IrComposition(
                name: 'use_$refId',
                width: ctx.viewportWidth,
                height: ctx.viewportHeight,
                clipToBounds: false,
              );
              subCompIdx = ctx.doc.compositions.length;
              ctx.doc.compositions.add(subComp);
              ctx.sharedUseComps[cacheKey] = subCompIdx;
              final _SvgContext subCtx = ctx.subContext(subComp);
              if (target.name.local == 'symbol') {
                int subParentId = -1;
                final (double, double, double, double)? symVb =
                    _parseViewBox(target);
                if (symVb != null &&
                    useW != null &&
                    useH != null &&
                    useW > 0 &&
                    useH > 0) {
                  final Affine2D symTf = _computeViewBoxTransform(
                    0.0,
                    0.0,
                    useW,
                    useH,
                    symVb.$1,
                    symVb.$2,
                    symVb.$3,
                    symVb.$4,
                    target.getAttribute('preserveAspectRatio'),
                  );
                  if (!symTf.isIdentity) {
                    subParentId = subCtx.comp.nodes.length;
                    subCtx.comp.nodes.add(
                      IrNode(
                        id: subParentId,
                        kind: NodeKind.group,
                        parentId: -1,
                        transform: IrTransform(affineMatrix: symTf.toList()),
                      ),
                    );
                  }
                }
                final _InheritedStyle symStyle =
                    childStyle.merge(target, subCtx).forChildren();
                for (final XmlElement child in target.childElements) {
                  _visitElement(child, subParentId, symStyle, subCtx);
                }
              } else {
                _visitElement(target, -1, childStyle, subCtx);
              }
            }
            if (childParentId == nodeId) {
              useGroup.kind = NodeKind.precomp;
              useGroup.precompIndex = subCompIdx;
            } else {
              ctx.comp.nodes.add(
                IrNode(
                  id: ctx.comp.nodes.length,
                  kind: NodeKind.precomp,
                  parentId: childParentId,
                  name: 'use_${refId}_ref',
                  precompIndex: subCompIdx,
                ),
              );
            }
          } else if (target.name.local == 'symbol') {
            final (double, double, double, double)? symVb =
                _parseViewBox(target);
            if (symVb != null &&
                useW != null &&
                useH != null &&
                useW > 0 &&
                useH > 0) {
              final Affine2D symTf = _computeViewBoxTransform(
                0.0,
                0.0,
                useW,
                useH,
                symVb.$1,
                symVb.$2,
                symVb.$3,
                symVb.$4,
                target.getAttribute('preserveAspectRatio'),
              );
              if (!symTf.isIdentity) {
                final int symId = ctx.comp.nodes.length;
                ctx.comp.nodes.add(
                  IrNode(
                    id: symId,
                    kind: NodeKind.group,
                    parentId: childParentId,
                    transform: IrTransform(affineMatrix: symTf.toList()),
                  ),
                );
                childParentId = symId;
              }
            }
            final _InheritedStyle symStyle =
                childStyle.merge(target, ctx).forChildren();
            for (final XmlElement child in target.childElements) {
              _visitElement(child, childParentId, symStyle, ctx);
            }
          } else {
            // Visit `<g>` and all other targets directly so `<g>`'s own
            // attributes, transform, opacity, clip, and animations are preserved.
            _visitElement(target, childParentId, childStyle, ctx);
          }
        } finally {
          ctx.activeUseIds.remove(refId);
        }
      }
      return;
    }

    if (tag == 'image') {
      final List<IrMask> masks = _resolveClipMasks(el, style, ctx);
      final (MatteMode matteMode, int matteSourceNodeId) =
          _resolveSvgMask(el, style, parentNodeId, tf, ctx);
      _emitImageElement(
        el,
        parentNodeId,
        style,
        tf,
        masks,
        matteMode,
        matteSourceNodeId,
        effectIds,
        ctx,
      );
      return;
    }

    if (tag == 'text') {
      final List<IrMask> masks = _resolveClipMasks(el, style, ctx);
      final (MatteMode matteMode, int matteSourceNodeId) =
          _resolveSvgMask(el, style, parentNodeId, tf, ctx);
      _emitTextElement(
        el,
        parentNodeId,
        style,
        tf,
        masks,
        matteMode,
        matteSourceNodeId,
        effectIds,
        ctx,
      );
      return;
    }

    // Vector shape primitives
    final bool needsSvgCircleStart = (tag == 'circle' || tag == 'ellipse') &&
        _elementUsesDashedStroke(el, style, ctx) &&
        !el.childElements.any((XmlElement c) {
          if (c.name.local != 'animate' && c.name.local != 'set') return false;
          if (_resolveSmilBeginSeconds(c, ctx) == null) return false;
          final String? a = c.getAttribute('attributeName');
          return a == 'r' || a == 'rx' || a == 'ry' || a == 'cx' || a == 'cy';
        });
    final IrGeometry? geom = _parseShapeGeometry(
      el,
      style.fillRule,
      svg3OClockEllipse: needsSvgCircleStart,
      style: style,
      ctx: ctx,
    );
    if (geom == null) return;

    // Re-compose static CSS `transform` with shape bbox when `transform-box: fill-box`
    // is active (now that `geom` is known).
    final Affine2D shapeTf =
        _composeStaticCssTransform(attrTf, style, geom, ctx);
    final IrTransform shapeNodeTransform = shapeTf.isIdentity
        ? IrTransform()
        : IrTransform(affineMatrix: shapeTf.toList());

    // Resolve clips and masks AFTER `geom` and `shapeTf` are known so
    // `clipPathUnits="objectBoundingBox"`, `maskUnits`, `maskContentUnits`, and
    // mask alignment with `shapeTf` are exact.
    final List<IrMask> masks =
        _resolveClipMasks(el, style, ctx, hostGeom: geom);
    final (MatteMode matteMode, int matteSourceNodeId) = _resolveSvgMask(
      el,
      style,
      parentNodeId,
      shapeTf,
      ctx,
      hostGeom: geom,
    );

    // Apply `pathLength` scaling to dashArray and dashOffset per SVG spec.
    _InheritedStyle effectiveStyle = style;
    final double? pathLengthAttr =
        double.tryParse((el.getAttribute('pathLength') ?? '').trim());
    if (pathLengthAttr != null && pathLengthAttr > 1e-6) {
      final double actualLen = _computeGeometryPathLength(geom);
      if (actualLen > 1e-6) {
        final double scale = actualLen / pathLengthAttr;
        effectiveStyle = style.copyWith(
          dashArray: style.dashArray?.map((double d) => d * scale).toList(),
          dashOffset: style.dashOffset * scale,
        );
      }
    }

    // Detect active SMIL `x`/`y`/`cx`/`cy` animations BEFORE baking OBB
    // gradients so origin-shifted `rect`/`ellipse` geometry keeps OBB
    // gradients aligned as the shape translates.
    bool animatesPosX = false;
    bool animatesPosY = false;
    for (final XmlElement c in el.childElements) {
      if (c.name.local == 'animate' || c.name.local == 'set') {
        if (_resolveSmilBeginSeconds(c, ctx) == null) continue;
        final String a = (c.getAttribute('attributeName') ?? '').trim();
        if (a == 'x' || a == 'cx') animatesPosX = true;
        if (a == 'y' || a == 'cy') animatesPosY = true;
      }
    }
    final bool hasSmilXY = (animatesPosX || animatesPosY) &&
        (geom.kind == GeometryKind.rect || geom.kind == GeometryKind.ellipse) &&
        geom.params.length >= 2;
    double smilBaseX = 0.0;
    double smilBaseY = 0.0;

    final int geomId = ctx.doc.geometries.length;
    ctx.doc.geometries.add(geom);

    // Check for `<pattern>` fill (`fill="url(#patternId)"`) (`H-SVG-2`).
    final String? fillUrlId = _extractUrlId(effectiveStyle.fill);
    final XmlElement? patternEl =
        fillUrlId != null ? ctx.elementsById[fillUrlId] : null;
    if (patternEl != null && patternEl.name.local == 'pattern') {
      _emitPatternFilledShape(
        el: el,
        patternEl: patternEl,
        geom: geom,
        geomId: geomId,
        parentNodeId: parentNodeId,
        style: effectiveStyle,
        nodeTransform: shapeNodeTransform,
        masks: masks,
        matteMode: matteMode,
        matteSourceNodeId: matteSourceNodeId,
        effectIds: effectIds,
        ctx: ctx,
      );
      return;
    }

    if (hasSmilXY) {
      if (animatesPosX) {
        smilBaseX = geom.params[0];
        geom.params[0] = 0.0;
      }
      if (animatesPosY) {
        smilBaseY = geom.params[1];
        geom.params[1] = 0.0;
      }
    }

    final List<int> paintIds =
        _createPaintsForStyle(effectiveStyle, ctx, geometry: geom);
    final int? fillPaintId = paintIds
        .where((int id) => ctx.doc.paints[id].style == CodecPaintStyle.fill)
        .firstOrNull;
    final int? strokePaintId = paintIds
        .where((int id) => ctx.doc.paints[id].style == CodecPaintStyle.stroke)
        .firstOrNull;

    final List<XmlElement> animTfs = el.childElements
        .where(
          (XmlElement c) =>
              c.name.local == 'animateTransform' &&
              _resolveSmilBeginSeconds(c, ctx) != null,
        )
        .toList();
    final bool hasAdditiveAnimTf = animTfs.any(
      (XmlElement c) =>
          (c.getAttribute('additive') ?? '').toLowerCase() == 'sum' ||
          (c.getAttribute('by') != null &&
              c.getAttribute('from') == null &&
              c.getAttribute('values') == null),
    );
    final bool needsCssStaticWrap = !attrTf.isIdentity && hasAnimCssTf;
    final bool needsOuterTfWrapper = animTfs.length > 1 ||
        (hasSmilXY && (!shapeTf.isIdentity || animTfs.isNotEmpty)) ||
        (!shapeTf.isIdentity && hasAdditiveAnimTf) ||
        needsCssStaticWrap;
    int effectiveParentId = parentNodeId;
    IrTransform leafTf = shapeNodeTransform;
    List<IrMask> leafMasks = masks;
    MatteMode leafMatteMode = matteMode;
    int leafMatteSource = matteSourceNodeId;
    if (needsOuterTfWrapper) {
      final IrTransform outerTf =
          needsCssStaticWrap && animTfs.isEmpty && !hasSmilXY
              ? IrTransform(affineMatrix: attrTf.toList())
              : shapeNodeTransform;
      final int outerId = ctx.comp.nodes.length;
      ctx.comp.nodes.add(
        IrNode(
          id: outerId,
          kind: NodeKind.group,
          parentId: parentNodeId,
          transform: outerTf,
          masks: masks,
          matteMode: matteMode,
          matteSourceNodeId: matteSourceNodeId,
        ),
      );
      effectiveParentId = outerId;
      for (final XmlElement atf in animTfs) {
        final int wId = ctx.comp.nodes.length;
        final IrNode wNode = IrNode(
          id: wId,
          kind: NodeKind.group,
          parentId: effectiveParentId,
        );
        ctx.comp.nodes.add(wNode);
        final int before = ctx.anim.tracks.length;
        _compileAnimateTransform(atf, wNode, ctx);
        _recordSmilTrackMeta(atf, before, ctx);
        effectiveParentId = wId;
      }
      leafTf = IrTransform();
      leafMasks = <IrMask>[];
      leafMatteMode = MatteMode.none;
      leafMatteSource = -1;
    }
    if (hasSmilXY) {
      leafTf = IrTransform(posX: smilBaseX, posY: smilBaseY);
    }

    final bool hasMarkers = (tag == 'path' ||
            tag == 'line' ||
            tag == 'polyline' ||
            tag == 'polygon') &&
        (effectiveStyle.markerStart != null ||
            effectiveStyle.markerMid != null ||
            effectiveStyle.markerEnd != null);
    final List<String> paintOrder = _parsePaintOrder(effectiveStyle.paintOrder);
    final bool markersBeforeShape = hasMarkers &&
        paintOrder.indexOf('markers') <
            math.min(paintOrder.indexOf('fill'), paintOrder.indexOf('stroke'));

    if (markersBeforeShape) {
      _emitMarkersForShape(
        geom: geom,
        parentNodeId: effectiveParentId,
        shapeTf: needsOuterTfWrapper ? Affine2D.identity : shapeTf,
        style: effectiveStyle,
        ctx: ctx,
      );
    }

    final int nodeId = ctx.comp.nodes.length;
    final IrNode shapeNode = IrNode(
      id: nodeId,
      kind: NodeKind.shape,
      parentId: effectiveParentId,
      name: el.getAttribute('id'),
      opacity: effectiveStyle.opacity,
      visible: effectiveStyle.visible,
      blendMode: effectiveStyle.blendMode,
      transform: leafTf,
      masks: leafMasks,
      matteMode: leafMatteMode,
      matteSourceNodeId: leafMatteSource,
      effectIds: effectIds,
      geometryIds: <int>[geomId],
      paintIds: paintIds,
    );
    ctx.comp.nodes.add(shapeNode);

    if (hasMarkers && !markersBeforeShape) {
      _emitMarkersForShape(
        geom: geom,
        parentNodeId: effectiveParentId,
        shapeTf: needsOuterTfWrapper ? Affine2D.identity : shapeTf,
        style: effectiveStyle,
        ctx: ctx,
      );
    }

    _attachSmilAnimations(
      el,
      shapeNode,
      geomId,
      fillPaintId,
      strokePaintId,
      ctx,
      skipAnimateTransform: needsOuterTfWrapper,
      style: effectiveStyle,
    );
    final int? curFillPaintId = shapeNode.paintIds
        .where((int id) => ctx.doc.paints[id].style == CodecPaintStyle.fill)
        .firstOrNull;
    final int? curStrokePaintId = shapeNode.paintIds
        .where((int id) => ctx.doc.paints[id].style == CodecPaintStyle.stroke)
        .firstOrNull;
    _attachCssAnimations(
      el,
      effectiveStyle,
      shapeNode,
      geomId,
      curFillPaintId,
      curStrokePaintId,
      ctx,
    );
  }

  /// Resolves `mask="url(#id)"` into a sibling matte-source group subtree
  /// (`MatteMode.luma` default per SVG spec, `MatteMode.alpha` when
  /// `mask-type="alpha"`), honoring `maskUnits` and `maskContentUnits`.
  (MatteMode, int) _resolveSvgMask(
    XmlElement el,
    _InheritedStyle style,
    int parentNodeId,
    Affine2D hostTransform,
    _SvgContext ctx, {
    IrGeometry? hostGeom,
  }) {
    final String? maskAttr = style.mask ?? el.getAttribute('mask');
    final String? maskId = _extractUrlId(maskAttr);
    if (maskId == null) return (MatteMode.none, -1);
    final XmlElement? maskEl = ctx.elementsById[maskId];
    if (maskEl == null || maskEl.name.local != 'mask') {
      return (MatteMode.none, -1);
    }

    final Map<String, String> maskCss = _parseStyleAttr(maskEl);
    final String maskType = (maskCss['mask-type'] ??
            maskEl.getAttribute('mask-type') ??
            'luminance')
        .trim()
        .toLowerCase();
    final MatteMode mode =
        maskType == 'alpha' ? MatteMode.alpha : MatteMode.luma;

    final (double, double, double, double)? bbox =
        hostGeom != null ? _geometryBoundingBox(hostGeom) : null;
    final bool maskUnitsUserSpace =
        maskEl.getAttribute('maskUnits') == 'userSpaceOnUse';
    final bool contentUnitsObb =
        maskEl.getAttribute('maskContentUnits') == 'objectBoundingBox';

    // Clip mask content to the `<mask x y width height>` region when explicit
    // bounds are authored on `<mask>`.
    final List<IrMask> maskRegionClip = <IrMask>[];
    if (maskEl.getAttribute('x') != null ||
        maskEl.getAttribute('y') != null ||
        maskEl.getAttribute('width') != null ||
        maskEl.getAttribute('height') != null) {
      final double refX = maskUnitsUserSpace ? 0.0 : (bbox?.$1 ?? 0.0);
      final double refY = maskUnitsUserSpace ? 0.0 : (bbox?.$2 ?? 0.0);
      final double refW = maskUnitsUserSpace
          ? ctx.viewportWidth
          : (bbox?.$3 ?? ctx.viewportWidth);
      final double refH = maskUnitsUserSpace
          ? ctx.viewportHeight
          : (bbox?.$4 ?? ctx.viewportHeight);
      final double mx = refX +
          _parseGradientCoord(
            maskEl.getAttribute('x'),
            -0.1,
            refW,
            maskUnitsUserSpace,
          );
      final double my = refY +
          _parseGradientCoord(
            maskEl.getAttribute('y'),
            -0.1,
            refH,
            maskUnitsUserSpace,
          );
      final double mw = _parseGradientCoord(
        maskEl.getAttribute('width'),
        1.2,
        refW,
        maskUnitsUserSpace,
      );
      final double mh = _parseGradientCoord(
        maskEl.getAttribute('height'),
        1.2,
        refH,
        maskUnitsUserSpace,
      );
      if (mw > 0.0 && mh > 0.0) {
        final int clipGid = ctx.doc.geometries.length;
        ctx.doc.geometries.add(
          IrGeometry(
            kind: GeometryKind.rect,
            params: <double>[mx, my, mw, mh, 0.0, 0.0],
          ),
        );
        maskRegionClip.add(
          IrMask(geometryId: clipGid, mode: MaskMode.intersect),
        );
      }
    }

    final int sourceNodeId = ctx.comp.nodes.length;
    ctx.comp.nodes.add(
      IrNode(
        id: sourceNodeId,
        kind: NodeKind.group,
        parentId: parentNodeId,
        name: 'svg_mask_$maskId',
        isMatteSource: true,
        transform: hostTransform.isIdentity
            ? IrTransform()
            : IrTransform(affineMatrix: hostTransform.toList()),
        masks: maskRegionClip,
      ),
    );

    int contentParentId = sourceNodeId;
    if (contentUnitsObb && bbox != null && bbox.$3 > 1e-6 && bbox.$4 > 1e-6) {
      final int obbNodeId = ctx.comp.nodes.length;
      final Affine2D obbTf =
          Affine2D(bbox.$3, 0.0, 0.0, bbox.$4, bbox.$1, bbox.$2);
      ctx.comp.nodes.add(
        IrNode(
          id: obbNodeId,
          kind: NodeKind.group,
          parentId: sourceNodeId,
          transform: IrTransform(affineMatrix: obbTf.toList()),
        ),
      );
      contentParentId = obbNodeId;
    }

    final _InheritedStyle maskRootStyle =
        const _InheritedStyle(fill: 'black').merge(maskEl, ctx).forChildren();
    for (final XmlElement child in maskEl.childElements) {
      _visitElement(child, contentParentId, maskRootStyle, ctx);
    }
    return (mode, sourceNodeId);
  }

  /// Decodes inline `data:image/...;base64,...` `<image>` elements into
  /// `IrImageAsset` + `NodeKind.image` (`H-SVG-2`).
  void _emitImageElement(
    XmlElement el,
    int parentNodeId,
    _InheritedStyle style,
    Affine2D tf,
    List<IrMask> masks,
    MatteMode matteMode,
    int matteSourceNodeId,
    List<int> effectIds,
    _SvgContext ctx,
  ) {
    final String? href =
        el.getAttribute('href') ?? el.getAttribute('xlink:href');
    if (href == null || !href.startsWith('data:')) return;
    final RegExpMatch? m = RegExp(
      r'^data:image/(png|jpeg|jpg|webp)(?:;[^,]*)?;base64,([\s\S]+)$',
      caseSensitive: false,
    ).firstMatch(href.trim());
    if (m == null) return;

    final String fmtStr = m.group(1)!.toLowerCase();
    final CodecImageFormat fmt = switch (fmtStr) {
      'jpeg' || 'jpg' => CodecImageFormat.jpeg,
      'webp' => CodecImageFormat.webp,
      _ => CodecImageFormat.png,
    };
    Uint8List bytes;
    try {
      bytes = base64Decode(m.group(2)!.replaceAll(RegExp(r'\s+'), ''));
    } catch (_) {
      return;
    }
    if (bytes.isEmpty) return;

    final double x = _parseCssLength(
          el.getAttribute('x'),
          fontSize: style.fontSize,
          rootFontSize: ctx.rootFontSize,
          percentBase: ctx.viewportWidth,
        ) ??
        0.0;
    final double y = _parseCssLength(
          el.getAttribute('y'),
          fontSize: style.fontSize,
          rootFontSize: ctx.rootFontSize,
          percentBase: ctx.viewportHeight,
        ) ??
        0.0;
    final double? attrW = _parseCssLength(
      el.getAttribute('width'),
      fontSize: style.fontSize,
      rootFontSize: ctx.rootFontSize,
      percentBase: ctx.viewportWidth,
    );
    final double? attrH = _parseCssLength(
      el.getAttribute('height'),
      fontSize: style.fontSize,
      rootFontSize: ctx.rootFontSize,
      percentBase: ctx.viewportHeight,
    );
    if ((attrW != null && attrW <= 0.0) || (attrH != null && attrH <= 0.0)) {
      return;
    }
    final (CodecImageFormat _, int intrinsicW, int intrinsicH) =
        inspectEncodedImage(
      bytes,
      fallbackFormat: fmt,
      fallbackWidth: (attrW ?? 1.0).round().clamp(1, 8192),
      fallbackHeight: (attrH ?? 1.0).round().clamp(1, 8192),
    );
    final double targetW = attrW ?? intrinsicW.toDouble();
    final double targetH = attrH ?? intrinsicH.toDouble();

    final int imgId = ctx.doc.images.length;
    ctx.doc.images.add(
      IrImageAsset(
        format: fmt,
        width: intrinsicW,
        height: intrinsicH,
        bytes: bytes,
        name: el.getAttribute('id') ?? 'svg_img_$imgId',
      ),
    );

    final String? parAttr = el.getAttribute('preserveAspectRatio');
    final Affine2D parTf = _computeViewBoxTransform(
      x,
      y,
      targetW,
      targetH,
      0.0,
      0.0,
      intrinsicW.toDouble(),
      intrinsicH.toDouble(),
      parAttr,
    );
    final List<IrMask> sliceMasks = <IrMask>[];
    final bool isSlice = parAttr != null &&
        parAttr.toLowerCase().contains('slice') &&
        !parAttr.toLowerCase().contains('none');
    if (isSlice) {
      final Affine2D? invPar = parTf.invert();
      if (invPar != null) {
        final (double cx0, double cy0) = invPar.apply(x, y);
        final (double cx1, double cy1) = invPar.apply(x + targetW, y + targetH);
        final double clipX = math.min(cx0, cx1);
        final double clipY = math.min(cy0, cy1);
        final double clipW = (cx1 - cx0).abs();
        final double clipH = (cy1 - cy0).abs();
        if (clipW > 1e-4 && clipH > 1e-4) {
          final int clipGid = ctx.doc.geometries.length;
          ctx.doc.geometries.add(
            IrGeometry(
              kind: GeometryKind.rect,
              params: <double>[clipX, clipY, clipW, clipH, 0.0, 0.0],
            ),
          );
          sliceMasks.add(
            IrMask(geometryId: clipGid, mode: MaskMode.intersect),
          );
        }
      }
    }

    final bool hasChildAnims =
        el.childElements.isNotEmpty || _parseCssAnimations(style).isNotEmpty;
    if (hasChildAnims) {
      // Keep the element's `transform`, SMIL/CSS animations, opacity, masks,
      // and effects on an outer host group so `<animateTransform>` operates in
      // user space without overwriting the `<image>`'s `(x, y, width, height)`
      // `preserveAspectRatio` placement transform (`parTf`).
      final int hostId = ctx.comp.nodes.length;
      final IrNode hostGroup = IrNode(
        id: hostId,
        kind: NodeKind.group,
        parentId: parentNodeId,
        name: el.getAttribute('id'),
        opacity: style.opacity,
        visible: style.visible,
        blendMode: style.blendMode,
        transform: tf.isIdentity
            ? IrTransform()
            : IrTransform(affineMatrix: tf.toList()),
        masks: masks,
        matteMode: matteMode,
        matteSourceNodeId: matteSourceNodeId,
        effectIds: effectIds,
      );
      ctx.comp.nodes.add(hostGroup);
      final int childParentId = _attachSmilAnimations(
        el,
        hostGroup,
        null,
        null,
        null,
        ctx,
        style: style,
      );
      _attachCssAnimations(el, style, hostGroup, null, null, null, ctx);

      final int imgNodeId = ctx.comp.nodes.length;
      ctx.comp.nodes.add(
        IrNode(
          id: imgNodeId,
          kind: NodeKind.image,
          parentId: childParentId,
          transform: parTf.isIdentity
              ? IrTransform()
              : IrTransform(affineMatrix: parTf.toList()),
          masks: sliceMasks,
          imageId: imgId,
        ),
      );
      return;
    }

    final Affine2D imgTf = tf.multiply(parTf);
    final List<IrMask> effectiveMasks = <IrMask>[...masks, ...sliceMasks];
    final int nodeId = ctx.comp.nodes.length;
    final IrNode imgNode = IrNode(
      id: nodeId,
      kind: NodeKind.image,
      parentId: parentNodeId,
      name: el.getAttribute('id'),
      opacity: style.opacity,
      visible: style.visible,
      blendMode: style.blendMode,
      transform: imgTf.isIdentity
          ? IrTransform()
          : IrTransform(affineMatrix: imgTf.toList()),
      masks: effectiveMasks,
      matteMode: matteMode,
      matteSourceNodeId: matteSourceNodeId,
      effectIds: effectIds,
      imageId: imgId,
    );
    ctx.comp.nodes.add(imgNode);
  }

  /// Lowers a `<pattern>` fill into a shape-clipped group of tiled pattern cells
  /// (plus optional stroke overlay), rendering identically across VANIM, GLSL,
  /// and Flutter GPU (`H-SVG-2`).
  void _emitPatternFilledShape({
    required XmlElement el,
    required XmlElement patternEl,
    required IrGeometry geom,
    required int geomId,
    required int parentNodeId,
    required _InheritedStyle style,
    required IrTransform nodeTransform,
    required List<IrMask> masks,
    required MatteMode matteMode,
    required int matteSourceNodeId,
    required List<int> effectIds,
    required _SvgContext ctx,
  }) {
    final (double bx, double by, double bw, double bh) =
        _geometryBoundingBox(geom) ??
            (0.0, 0.0, ctx.comp.width, ctx.comp.height);
    final bool userSpace =
        patternEl.getAttribute('patternUnits') == 'userSpaceOnUse';
    final double px = _parseGradientCoord(
          patternEl.getAttribute('x'),
          0.0,
          userSpace ? ctx.comp.width : bw,
          userSpace,
        ) +
        (userSpace ? 0.0 : bx);
    final double py = _parseGradientCoord(
          patternEl.getAttribute('y'),
          0.0,
          userSpace ? ctx.comp.height : bh,
          userSpace,
        ) +
        (userSpace ? 0.0 : by);
    final double pw = _parseGradientCoord(
      patternEl.getAttribute('width'),
      1.0,
      userSpace ? ctx.comp.width : bw,
      userSpace,
    );
    final double ph = _parseGradientCoord(
      patternEl.getAttribute('height'),
      1.0,
      userSpace ? ctx.comp.height : bh,
      userSpace,
    );

    final int hostGroupId = ctx.comp.nodes.length;
    final IrNode hostGroup = IrNode(
      id: hostGroupId,
      kind: NodeKind.group,
      parentId: parentNodeId,
      name: el.getAttribute('id'),
      opacity: style.opacity,
      visible: style.visible,
      blendMode: style.blendMode,
      transform: nodeTransform,
      masks: masks,
      matteMode: matteMode,
      matteSourceNodeId: matteSourceNodeId,
      effectIds: effectIds,
    );
    ctx.comp.nodes.add(hostGroup);

    if (pw > 1e-3 && ph > 1e-3 && bw > 1e-3 && bh > 1e-3) {
      // Keep the host shape's clip boundary on an untransformed `clipGroupId`
      // so `patternTransform` transforms only the pattern tiles inside it!
      final int clipGroupId = ctx.comp.nodes.length;
      ctx.comp.nodes.add(
        IrNode(
          id: clipGroupId,
          kind: NodeKind.group,
          parentId: hostGroupId,
          opacity: style.fillOpacity,
          masks: <IrMask>[
            IrMask(geometryId: geomId, mode: MaskMode.intersect),
          ],
        ),
      );

      final Affine2D patTf =
          parseSvgTransform(patternEl.getAttribute('patternTransform'));
      int tileParentId = clipGroupId;
      double minTileX = bx, maxTileX = bx + bw;
      double minTileY = by, maxTileY = by + bh;
      if (!patTf.isIdentity) {
        tileParentId = ctx.comp.nodes.length;
        ctx.comp.nodes.add(
          IrNode(
            id: tileParentId,
            kind: NodeKind.group,
            parentId: clipGroupId,
            transform: IrTransform(affineMatrix: patTf.toList()),
          ),
        );
        final Affine2D? invPat = patTf.invert();
        if (invPat != null) {
          final List<(double, double)> corners = <(double, double)>[
            invPat.apply(bx, by),
            invPat.apply(bx + bw, by),
            invPat.apply(bx + bw, by + bh),
            invPat.apply(bx, by + bh),
          ];
          minTileX = corners.map(((double, double) p) => p.$1).reduce(math.min);
          maxTileX = corners.map(((double, double) p) => p.$1).reduce(math.max);
          minTileY = corners.map(((double, double) p) => p.$2).reduce(math.min);
          maxTileY = corners.map(((double, double) p) => p.$2).reduce(math.max);
        }
      }

      final int ixStart = ((minTileX - px) / pw).floor();
      final int ixEnd = ((maxTileX - px) / pw).ceil();
      final int iyStart = ((minTileY - py) / ph).floor();
      final int iyEnd = ((maxTileY - py) / ph).ceil();
      final int maxCols = math.min(ixEnd - ixStart, 48);
      final int maxRows = math.min(iyEnd - iyStart, 48);

      // Validate ALL `<pattern>` children first before adding any shared
      // geometries or paints to `ctx.doc` so aborting `allSimpleShapes` never
      // leaks orphan resources.
      final _InheritedStyle patStyle = const _InheritedStyle(fill: 'black')
          .merge(patternEl, ctx)
          .forChildren();
      final List<({IrGeometry geom, _InheritedStyle cs, Affine2D tf})>
          pendingSimple =
          <({IrGeometry geom, _InheritedStyle cs, Affine2D tf})>[];
      bool allSimpleShapes = patternEl.childElements.isNotEmpty;
      for (final XmlElement child in patternEl.childElements) {
        final _InheritedStyle cs = patStyle.merge(child, ctx);
        final IrGeometry? cg =
            _parseShapeGeometry(child, cs.fillRule, style: cs, ctx: ctx);
        if (cg == null ||
            child.childElements.isNotEmpty ||
            _extractUrlId(cs.fill) != null) {
          allSimpleShapes = false;
          break;
        }
        pendingSimple.add((
          geom: cg,
          cs: cs,
          tf: parseSvgTransform(child.getAttribute('transform')),
        ));
      }

      final List<
          ({
            int geomId,
            List<int> paintIds,
            Affine2D tf,
            double op,
            CodecBlendMode blend
          })> fastShapes = <({
        int geomId,
        List<int> paintIds,
        Affine2D tf,
        double op,
        CodecBlendMode blend
      })>[];
      if (allSimpleShapes) {
        for (final item in pendingSimple) {
          final int cGid = ctx.doc.geometries.length;
          ctx.doc.geometries.add(item.geom);
          final List<int> cPaints =
              _createPaintsForStyle(item.cs, ctx, geometry: item.geom);
          fastShapes.add((
            geomId: cGid,
            paintIds: cPaints,
            tf: item.tf,
            op: item.cs.opacity,
            blend: item.cs.blendMode,
          ));
        }
      }

      final bool useSharedPatternRows = allSimpleShapes &&
          maxRows >= 4 &&
          maxCols >= 4 &&
          maxRows * maxCols > 256;
      if (useSharedPatternRows) {
        final String patId = patternEl.getAttribute('id') ?? 'pat';
        final String rowKey =
            '$patId|${pw.toStringAsFixed(4)}|${ph.toStringAsFixed(4)}|'
            '$maxCols|${patStyle.inheritedStyleCacheKey()}';
        int? rowCompIdx = ctx.sharedPatternRowComps[rowKey];
        if (rowCompIdx == null) {
          final IrComposition rowComp = IrComposition(
            name: 'pat_row_$patId',
            width: ctx.viewportWidth,
            height: ctx.viewportHeight,
            clipToBounds: false,
          );
          rowCompIdx = ctx.doc.compositions.length;
          ctx.doc.compositions.add(rowComp);
          ctx.sharedPatternRowComps[rowKey] = rowCompIdx;
          for (int col = 0; col < maxCols; col++) {
            final double colX = col * pw;
            for (final s in fastShapes) {
              final Affine2D cellTf =
                  Affine2D.translate(colX, 0.0).multiply(s.tf);
              rowComp.nodes.add(
                IrNode(
                  id: rowComp.nodes.length,
                  kind: NodeKind.shape,
                  parentId: -1,
                  opacity: s.op,
                  blendMode: s.blend,
                  transform: IrTransform(affineMatrix: cellTf.toList()),
                  geometryIds: <int>[s.geomId],
                  paintIds: List<int>.of(s.paintIds),
                ),
              );
            }
          }
        }
        final double originX = px + ixStart * pw;
        for (int row = 0; row < maxRows; row++) {
          final double ty = py + (iyStart + row) * ph;
          ctx.comp.nodes.add(
            IrNode(
              id: ctx.comp.nodes.length,
              kind: NodeKind.precomp,
              parentId: tileParentId,
              transform: IrTransform(posX: originX, posY: ty),
              precompIndex: rowCompIdx,
            ),
          );
        }
      } else {
        for (int row = 0; row < maxRows; row++) {
          final double ty = py + (iyStart + row) * ph;
          for (int col = 0; col < maxCols; col++) {
            final double tx = px + (ixStart + col) * pw;
            if (allSimpleShapes) {
              for (final s in fastShapes) {
                final Affine2D cellTf =
                    Affine2D.translate(tx, ty).multiply(s.tf);
                ctx.comp.nodes.add(
                  IrNode(
                    id: ctx.comp.nodes.length,
                    kind: NodeKind.shape,
                    parentId: tileParentId,
                    opacity: s.op,
                    blendMode: s.blend,
                    transform: IrTransform(affineMatrix: cellTf.toList()),
                    geometryIds: <int>[s.geomId],
                    paintIds: List<int>.of(s.paintIds),
                  ),
                );
              }
            } else {
              final int tileId = ctx.comp.nodes.length;
              ctx.comp.nodes.add(
                IrNode(
                  id: tileId,
                  kind: NodeKind.group,
                  parentId: tileParentId,
                  transform: IrTransform(posX: tx, posY: ty),
                ),
              );
              for (final XmlElement child in patternEl.childElements) {
                _visitElement(child, tileId, patStyle, ctx);
              }
            }
          }
        }
      }
    }

    // If the pattern-filled shape also has a stroke, emit the stroke on top.
    int? strokePaintId;
    if (style.stroke != null && style.stroke != 'none') {
      final _InheritedStyle strokeOnly = style.copyWith(fill: 'none');
      final List<int> strokePaints =
          _createPaintsForStyle(strokeOnly, ctx, geometry: geom);
      if (strokePaints.isNotEmpty) {
        strokePaintId = strokePaints.first;
        ctx.comp.nodes.add(
          IrNode(
            id: ctx.comp.nodes.length,
            kind: NodeKind.shape,
            parentId: hostGroupId,
            geometryIds: <int>[geomId],
            paintIds: strokePaints,
          ),
        );
      }
    }

    _attachSmilAnimations(el, hostGroup, geomId, null, strokePaintId, ctx);
    _attachCssAnimations(
        el, style, hostGroup, geomId, null, strokePaintId, ctx);
  }

  static double _dominantBaselineOffsetY(
    String? dominantBaseline,
    double fontSize,
  ) {
    final String db = (dominantBaseline ?? '').trim().toLowerCase();
    return switch (db) {
      'middle' => fontSize * 0.35,
      'central' => fontSize * 0.35,
      'mathematical' => fontSize * 0.4,
      'hanging' => fontSize * 0.72,
      'text-before-edge' || 'text-top' => fontSize * 0.85,
      'text-after-edge' || 'text-bottom' => -fontSize * 0.2,
      _ => 0.0,
    };
  }

  /// Lowers `<text>` and nested `<tspan>` runs into `NodeKind.text` (`H-SVG-3`),
  /// using [IrTextConfig.runs] for inline `<tspan>` children and honoring
  /// `dominant-baseline` and root/child `dx`/`dy`.
  void _emitTextElement(
    XmlElement el,
    int parentNodeId,
    _InheritedStyle style,
    Affine2D tf,
    List<IrMask> masks,
    MatteMode matteMode,
    int matteSourceNodeId,
    List<int> effectIds,
    _SvgContext ctx,
  ) {
    final double baseX = (_parseCssLength(
              el.getAttribute('x'),
              fontSize: style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportWidth,
            ) ??
            0.0) +
        (_parseCssLength(
              el.getAttribute('dx'),
              fontSize: style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportWidth,
            ) ??
            0.0);
    final double baseY = (_parseCssLength(
              el.getAttribute('y'),
              fontSize: style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportHeight,
            ) ??
            0.0) +
        (_parseCssLength(
              el.getAttribute('dy'),
              fontSize: style.fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportHeight,
            ) ??
            0.0);
    final bool hasTspans =
        el.childElements.any((XmlElement c) => c.name.local == 'tspan');

    (int?, int?) createTextPaints(_InheritedStyle s) {
      final List<int> paintIds = _createPaintsForStyle(s, ctx);
      final int? fillId = paintIds
          .where((int id) => ctx.doc.paints[id].style == CodecPaintStyle.fill)
          .firstOrNull;
      final int? strokeId = paintIds
          .where((int id) => ctx.doc.paints[id].style == CodecPaintStyle.stroke)
          .firstOrNull;
      return (fillId, strokeId);
    }

    bool isStrokeFirst(_InheritedStyle s) {
      final List<String> order = _parsePaintOrder(s.paintOrder);
      return order.indexOf('stroke') < order.indexOf('fill');
    }

    if (!hasTspans) {
      final (int? fillId, int? strokeId) = createTextPaints(style);
      final int textCfgId = ctx.doc.textConfigs.length;
      ctx.doc.textConfigs.add(
        IrTextConfig(
          text: el.innerText.trim(),
          fontFamily: style.fontFamily,
          fontSize: style.fontSize,
          fontWeight: style.fontWeight,
          italic: style.italic,
          letterSpacing: style.letterSpacing,
          textAlign: style.textAlign,
          fillPaintId: fillId,
          strokePaintId: strokeId,
          strokeFirst: isStrokeFirst(style),
        ),
      );
      final double yAdj = baseY +
          _dominantBaselineOffsetY(style.dominantBaseline, style.fontSize);
      final Affine2D textTf = tf.multiply(Affine2D.translate(baseX, yAdj));
      final int nodeId = ctx.comp.nodes.length;
      final IrNode node = IrNode(
        id: nodeId,
        kind: NodeKind.text,
        parentId: parentNodeId,
        name: el.getAttribute('id'),
        opacity: style.opacity,
        visible: style.visible,
        blendMode: style.blendMode,
        transform: textTf.isIdentity
            ? IrTransform()
            : IrTransform(affineMatrix: textTf.toList()),
        masks: masks,
        matteMode: matteMode,
        matteSourceNodeId: matteSourceNodeId,
        effectIds: effectIds,
        textConfigId: textCfgId,
      );
      ctx.comp.nodes.add(node);
      _attachSmilAnimations(el, node, null, fillId, strokeId, ctx);
      _attachCssAnimations(el, style, node, null, fillId, strokeId, ctx);
      return;
    }

    // Collect chunks: contiguous inline text + unpositioned `<tspan>` children
    // fold into a single `IrTextConfig` with styled `IrTextRun` entries; any
    // `<tspan>` with explicit `x`/`y`/`dx`/`dy` or its own SMIL/CSS animations
    // begins a new positioned chunk.
    final List<
        ({
          double x,
          double y,
          _InheritedStyle baseStyle,
          XmlElement? sourceEl,
          List<IrTextRun> runs,
          int? primaryFillId,
          int? primaryStrokeId,
        })> chunks = <({
      double x,
      double y,
      _InheritedStyle baseStyle,
      XmlElement? sourceEl,
      List<IrTextRun> runs,
      int? primaryFillId,
      int? primaryStrokeId,
    })>[];

    double curX = baseX;
    double curY = baseY;
    List<IrTextRun> curRuns = <IrTextRun>[];
    double curChunkX = baseX;
    double curChunkY = baseY;
    _InheritedStyle curChunkStyle = style;
    XmlElement? curChunkEl;
    int? curPrimaryFill;
    int? curPrimaryStroke;

    void flushChunk() {
      if (curRuns.isEmpty) return;
      // Trim leading whitespace on first run and trailing whitespace on last run.
      curRuns.first.text = curRuns.first.text.trimLeft();
      curRuns.last.text = curRuns.last.text.trimRight();
      curRuns.removeWhere((IrTextRun r) => r.text.isEmpty);
      if (curRuns.isEmpty) return;
      chunks.add((
        x: curChunkX,
        y: curChunkY,
        baseStyle: curChunkStyle,
        sourceEl: curChunkEl,
        runs: List<IrTextRun>.of(curRuns),
        primaryFillId: curPrimaryFill,
        primaryStrokeId: curPrimaryStroke,
      ));
      curRuns = <IrTextRun>[];
      curChunkEl = null;
      curPrimaryFill = null;
      curPrimaryStroke = null;
    }

    bool tspanHasAnimation(XmlElement tspan, _InheritedStyle ts) {
      if (_parseCssAnimations(ts).isNotEmpty) return true;
      for (final XmlElement c in tspan.childElements) {
        final String t = c.name.local;
        if (t == 'animate' ||
            t == 'animateColor' ||
            t == 'animateTransform' ||
            t == 'animateMotion' ||
            t == 'set') {
          return true;
        }
      }
      return false;
    }

    void collectTextNodes(
        XmlElement container, _InheritedStyle containerStyle) {
      for (final XmlNode child in container.nodes) {
        if (child is XmlText) {
          final String collapsed = child.value.replaceAll(RegExp(r'\s+'), ' ');
          if (collapsed.trim().isEmpty) {
            // Preserve a single inter-run space when inside an active chunk.
            if (curRuns.isNotEmpty &&
                collapsed.isNotEmpty &&
                !curRuns.last.text.endsWith(' ')) {
              curRuns.last.text = '${curRuns.last.text} ';
            }
            continue;
          }
          if (curRuns.isEmpty) {
            curChunkX = curX;
            curChunkY = curY;
            curChunkStyle = containerStyle;
          }
          final (int? fillId, int? strokeId) = createTextPaints(containerStyle);
          curPrimaryFill ??= fillId;
          curPrimaryStroke ??= strokeId;
          curRuns.add(
            IrTextRun(
              text: collapsed,
              fontFamily: containerStyle.fontFamily,
              fontSize: containerStyle.fontSize,
              fontWeight: containerStyle.fontWeight,
              italic: containerStyle.italic,
              letterSpacing: containerStyle.letterSpacing,
              fillPaintId: fillId,
              strokePaintId: strokeId,
              strokeFirst: isStrokeFirst(containerStyle),
            ),
          );
          curX += collapsed.trim().length * containerStyle.fontSize * 0.6;
        } else if (child is XmlElement && child.name.local == 'tspan') {
          final _InheritedStyle ts = containerStyle.merge(child, ctx);
          final double? tx = _parseCssLength(
            child.getAttribute('x'),
            fontSize: ts.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportWidth,
          );
          final double? ty = _parseCssLength(
            child.getAttribute('y'),
            fontSize: ts.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportHeight,
          );
          final double? dx = _parseCssLength(
            child.getAttribute('dx'),
            fontSize: ts.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportWidth,
          );
          final double? dy = _parseCssLength(
            child.getAttribute('dy'),
            fontSize: ts.fontSize,
            rootFontSize: ctx.rootFontSize,
            percentBase: ctx.viewportHeight,
          );
          final bool positioned =
              tx != null || ty != null || dx != null || dy != null;
          final bool animated = tspanHasAnimation(child, ts);
          if (positioned || animated) {
            flushChunk();
            curX = (tx ?? curX) + (dx ?? 0.0);
            curY = (ty ?? curY) + (dy ?? 0.0);
            curChunkX = curX;
            curChunkY = curY;
            curChunkStyle = ts;
            curChunkEl = child;
            collectTextNodes(child, ts);
            if (animated) flushChunk();
          } else {
            collectTextNodes(child, ts);
          }
        }
      }
    }

    collectTextNodes(el, style.forChildren());
    flushChunk();

    if (chunks.isEmpty) return;

    // Single inline chunk (no positioned/animated `<tspan>`): emit one
    // `NodeKind.text` with multi-style `IrTextConfig.runs` directly.
    if (chunks.length == 1 && chunks.first.sourceEl == null) {
      final chunk = chunks.first;
      final String combined = chunk.runs.map((IrTextRun r) => r.text).join();
      final IrTextRun firstRun = chunk.runs.first;
      final int cfgId = ctx.doc.textConfigs.length;
      ctx.doc.textConfigs.add(
        IrTextConfig(
          text: combined,
          fontFamily: firstRun.fontFamily ?? style.fontFamily,
          fontSize: firstRun.fontSize,
          fontWeight: firstRun.fontWeight,
          italic: firstRun.italic,
          letterSpacing: firstRun.letterSpacing,
          textAlign: style.textAlign,
          fillPaintId: firstRun.fillPaintId,
          strokePaintId: firstRun.strokePaintId,
          strokeFirst: firstRun.strokeFirst,
          runs: chunk.runs,
        ),
      );
      final double yAdj = chunk.y +
          _dominantBaselineOffsetY(style.dominantBaseline, style.fontSize);
      final Affine2D textTf = tf.multiply(Affine2D.translate(chunk.x, yAdj));
      final int nodeId = ctx.comp.nodes.length;
      final IrNode node = IrNode(
        id: nodeId,
        kind: NodeKind.text,
        parentId: parentNodeId,
        name: el.getAttribute('id'),
        opacity: style.opacity,
        visible: style.visible,
        blendMode: style.blendMode,
        transform: textTf.isIdentity
            ? IrTransform()
            : IrTransform(affineMatrix: textTf.toList()),
        masks: masks,
        matteMode: matteMode,
        matteSourceNodeId: matteSourceNodeId,
        effectIds: effectIds,
        textConfigId: cfgId,
      );
      ctx.comp.nodes.add(node);
      _attachSmilAnimations(
        el,
        node,
        null,
        chunk.primaryFillId,
        chunk.primaryStrokeId,
        ctx,
      );
      _attachCssAnimations(
        el,
        style,
        node,
        null,
        chunk.primaryFillId,
        chunk.primaryStrokeId,
        ctx,
      );
      return;
    }

    // Multiple positioned chunks: emit host group + one `NodeKind.text` per chunk.
    final int groupId = ctx.comp.nodes.length;
    final IrNode textGroup = IrNode(
      id: groupId,
      kind: NodeKind.group,
      parentId: parentNodeId,
      name: el.getAttribute('id'),
      opacity: style.opacity,
      visible: style.visible,
      blendMode: style.blendMode,
      transform: tf.isIdentity
          ? IrTransform()
          : IrTransform(affineMatrix: tf.toList()),
      masks: masks,
      matteMode: matteMode,
      matteSourceNodeId: matteSourceNodeId,
      effectIds: effectIds,
    );
    ctx.comp.nodes.add(textGroup);

    for (final chunk in chunks) {
      final String combined = chunk.runs.map((IrTextRun r) => r.text).join();
      final IrTextRun firstRun = chunk.runs.first;
      final int cfgId = ctx.doc.textConfigs.length;
      ctx.doc.textConfigs.add(
        IrTextConfig(
          text: combined,
          fontFamily: firstRun.fontFamily ?? chunk.baseStyle.fontFamily,
          fontSize: firstRun.fontSize,
          fontWeight: firstRun.fontWeight,
          italic: firstRun.italic,
          letterSpacing: firstRun.letterSpacing,
          textAlign: chunk.baseStyle.textAlign,
          fillPaintId: firstRun.fillPaintId,
          strokePaintId: firstRun.strokePaintId,
          strokeFirst: firstRun.strokeFirst,
          runs: chunk.runs,
        ),
      );
      final double yAdj = chunk.y +
          _dominantBaselineOffsetY(
            chunk.baseStyle.dominantBaseline,
            chunk.baseStyle.fontSize,
          );
      final IrNode chunkNode = IrNode(
        id: ctx.comp.nodes.length,
        kind: NodeKind.text,
        parentId: groupId,
        name: chunk.sourceEl?.getAttribute('id'),
        opacity: chunk.sourceEl != null ? chunk.baseStyle.opacity : 1.0,
        visible: chunk.baseStyle.visible,
        blendMode: chunk.baseStyle.blendMode,
        transform: IrTransform(posX: chunk.x, posY: yAdj),
        textConfigId: cfgId,
      );
      ctx.comp.nodes.add(chunkNode);
      if (chunk.sourceEl != null) {
        _attachSmilAnimations(
          chunk.sourceEl!,
          chunkNode,
          null,
          chunk.primaryFillId,
          chunk.primaryStrokeId,
          ctx,
        );
        _attachCssAnimations(
          chunk.sourceEl!,
          chunk.baseStyle,
          chunkNode,
          null,
          chunk.primaryFillId,
          chunk.primaryStrokeId,
          ctx,
        );
      }
    }

    _attachSmilAnimations(el, textGroup, null, null, null, ctx);
    _attachCssAnimations(el, style, textGroup, null, null, null, ctx);
  }

  bool _elementUsesDashedStroke(
    XmlElement el,
    _InheritedStyle style,
    _SvgContext ctx,
  ) {
    if (style.dashArray != null && style.dashArray!.isNotEmpty) return true;
    for (final XmlElement c in el.childElements) {
      if (c.name.local == 'animate') {
        final String? attr = c.getAttribute('attributeName');
        if (attr == 'stroke-dasharray' || attr == 'stroke-dashoffset') {
          return true;
        }
      }
    }
    for (final _CssAnimationSpec spec in _parseCssAnimations(style)) {
      final List<_CssKeyframeStop>? stops = ctx.cssKeyframes[spec.name];
      if (stops == null) continue;
      for (final _CssKeyframeStop s in stops) {
        if (s.declarations.containsKey('stroke-dasharray') ||
            s.declarations.containsKey('stroke-dashoffset')) {
          return true;
        }
      }
    }
    return false;
  }

  /// Builds an SVG 2 spec-compliant ellipse/circle path starting at 3 o'clock
  /// `(cx + rx, cy)` going clockwise so `stroke-dasharray` / `stroke-dashoffset`
  /// align identically with browsers.
  static IrGeometry _svg3OClockEllipsePath(
    double cx,
    double cy,
    double rx,
    double ry,
    PathFillRule fillRule,
  ) {
    const double k = 0.5522847498307936;
    final double mx = rx * k;
    final double my = ry * k;
    return IrGeometry(
      kind: GeometryKind.staticPath,
      fillRule: fillRule,
      verbs: const <int>[
        PathVerb.moveTo,
        PathVerb.cubicTo,
        PathVerb.cubicTo,
        PathVerb.cubicTo,
        PathVerb.cubicTo,
        PathVerb.close,
      ],
      coordinates: <double>[
        cx + rx,
        cy,
        cx + rx,
        cy + my,
        cx + mx,
        cy + ry,
        cx,
        cy + ry,
        cx - mx,
        cy + ry,
        cx - rx,
        cy + my,
        cx - rx,
        cy,
        cx - rx,
        cy - my,
        cx - mx,
        cy - ry,
        cx,
        cy - ry,
        cx + mx,
        cy - ry,
        cx + rx,
        cy - my,
        cx + rx,
        cy,
      ],
    );
  }

  IrGeometry? _parseShapeGeometry(
    XmlElement el,
    PathFillRule fillRule, {
    bool svg3OClockEllipse = false,
    _InheritedStyle? style,
    _SvgContext? ctx,
  }) {
    final double fs = style?.fontSize ?? 16.0;
    final double rfs = ctx?.rootFontSize ?? 16.0;
    final double vpW = ctx?.viewportWidth ?? 300.0;
    final double vpH = ctx?.viewportHeight ?? 150.0;
    final double vpDiag =
        ctx?.viewportDiag ?? (math.sqrt(vpW * vpW + vpH * vpH) / math.sqrt2);

    double? lenX(String? raw) => _parseCssLength(
          raw,
          fontSize: fs,
          rootFontSize: rfs,
          percentBase: vpW,
        );
    double? lenY(String? raw) => _parseCssLength(
          raw,
          fontSize: fs,
          rootFontSize: rfs,
          percentBase: vpH,
        );
    double? lenD(String? raw) => _parseCssLength(
          raw,
          fontSize: fs,
          rootFontSize: rfs,
          percentBase: vpDiag,
        );

    switch (el.name.local) {
      case 'path':
        final String? cssD = style?.pathData;
        final String d;
        if (cssD != null) {
          d = cssD.trim().toLowerCase() == 'none'
              ? ''
              : (_extractCssPathData(cssD) ?? el.getAttribute('d') ?? '');
        } else {
          d = el.getAttribute('d') ?? '';
        }
        final (List<int> verbs, List<double> coords) = parseSvgPathData(d);
        final bool hasMorph = el.childElements.any(
          (XmlElement c) =>
              c.name.local == 'animate' &&
              c.getAttribute('attributeName') == 'd',
        );
        return IrGeometry(
          kind: hasMorph ? GeometryKind.morphPath : GeometryKind.staticPath,
          fillRule: fillRule,
          verbs: verbs,
          coordinates: coords,
        );
      case 'rect':
        final double x = lenX(el.getAttribute('x')) ?? 0.0;
        final double y = lenY(el.getAttribute('y')) ?? 0.0;
        final double w = lenX(el.getAttribute('width')) ?? 0.0;
        final double h = lenY(el.getAttribute('height')) ?? 0.0;
        if (w < 0.0 || h < 0.0) return null;
        if (w <= 0.0 || h <= 0.0) {
          final bool animatesDim = el.childElements.any((XmlElement c) {
            if (c.name.local != 'animate') return false;
            final String? a = c.getAttribute('attributeName');
            return a == 'width' || a == 'height';
          });
          if (!animatesDim) return null;
        }
        final double rawRx =
            lenX(el.getAttribute('rx')) ?? lenY(el.getAttribute('ry')) ?? 0.0;
        final double rawRy = lenY(el.getAttribute('ry')) ?? rawRx;
        final double rx = rawRx < 0.0 ? 0.0 : rawRx;
        final double ry = rawRy < 0.0 ? 0.0 : rawRy;
        return IrGeometry(
          kind: GeometryKind.rect,
          fillRule: fillRule,
          params: <double>[x, y, w, h, rx, ry],
        );
      case 'circle':
        final double cx = lenX(el.getAttribute('cx')) ?? 0.0;
        final double cy = lenY(el.getAttribute('cy')) ?? 0.0;
        final double r = lenD(el.getAttribute('r')) ?? 0.0;
        if (r < 0.0) return null;
        if (svg3OClockEllipse) {
          return _svg3OClockEllipsePath(cx, cy, r, r, fillRule);
        }
        return IrGeometry(
          kind: GeometryKind.ellipse,
          fillRule: fillRule,
          params: <double>[cx, cy, r, r],
        );
      case 'ellipse':
        final double cx = lenX(el.getAttribute('cx')) ?? 0.0;
        final double cy = lenY(el.getAttribute('cy')) ?? 0.0;
        final double rx = lenX(el.getAttribute('rx')) ?? 0.0;
        final double ry = lenY(el.getAttribute('ry')) ?? 0.0;
        if (rx < 0.0 || ry < 0.0) return null;
        if (svg3OClockEllipse) {
          return _svg3OClockEllipsePath(cx, cy, rx, ry, fillRule);
        }
        return IrGeometry(
          kind: GeometryKind.ellipse,
          fillRule: fillRule,
          params: <double>[cx, cy, rx, ry],
        );
      case 'line':
        final double x1 = lenX(el.getAttribute('x1')) ?? 0.0;
        final double y1 = lenY(el.getAttribute('y1')) ?? 0.0;
        final double x2 = lenX(el.getAttribute('x2')) ?? 0.0;
        final double y2 = lenY(el.getAttribute('y2')) ?? 0.0;
        return IrGeometry(
          kind: GeometryKind.staticPath,
          fillRule: fillRule,
          verbs: <int>[PathVerb.moveTo, PathVerb.lineTo],
          coordinates: <double>[x1, y1, x2, y2],
        );
      case 'polyline':
      case 'polygon':
        final List<double> pts =
            _parseNumberList(el.getAttribute('points') ?? '');
        if (pts.length < 4) return null;
        final List<int> verbs = <int>[PathVerb.moveTo];
        final List<double> coords = <double>[pts[0], pts[1]];
        for (int i = 2; i + 1 < pts.length; i += 2) {
          verbs.add(PathVerb.lineTo);
          coords.addAll(<double>[pts[i], pts[i + 1]]);
        }
        if (el.name.local == 'polygon') {
          verbs.add(PathVerb.close);
        }
        return IrGeometry(
          kind: GeometryKind.staticPath,
          fillRule: fillRule,
          verbs: verbs,
          coordinates: coords,
        );
      default:
        return null;
    }
  }

  static List<String> _parsePaintOrder(String? raw) {
    final List<String> defaults = <String>['fill', 'stroke', 'markers'];
    if (raw == null ||
        raw.trim().isEmpty ||
        raw.trim().toLowerCase() == 'normal') {
      return defaults;
    }
    final List<String> out = <String>[];
    for (final String tok in raw.trim().toLowerCase().split(RegExp(r'\s+'))) {
      if ((tok == 'fill' || tok == 'stroke' || tok == 'markers') &&
          !out.contains(tok)) {
        out.add(tok);
      }
    }
    for (final String d in defaults) {
      if (!out.contains(d)) out.add(d);
    }
    return out;
  }

  List<int> _createPaintsForStyle(
    _InheritedStyle style,
    _SvgContext ctx, {
    IrGeometry? geometry,
  }) {
    int? resolveGradientForShape(String urlId) {
      final XmlElement? gradEl = ctx.elementsById[urlId];
      if (gradEl != null &&
          (gradEl.name.local == 'linearGradient' ||
              gradEl.name.local == 'radialGradient')) {
        final _ResolvedGradient g = _resolveGradientChain(gradEl, ctx);
        final bool userSpace = g.gradientUnits == 'userSpaceOnUse';
        final Affine2D gradTf = parseSvgTransform(g.gradientTransform);
        if (!userSpace && geometry != null) {
          final (double x, double y, double w, double h)? bbox =
              _geometryBoundingBox(geometry);
          if (bbox != null && (bbox.$3 > 1e-3 || bbox.$4 > 1e-3)) {
            final (List<int> colors, List<double> stops) = _parseGradientStops(
              g.stopsOwner,
              ctx,
              hostStyle: style,
            );
            final bool hasGradTf = !gradTf.isIdentity;
            if (gradEl.name.local == 'linearGradient') {
              if (hasGradTf) {
                final double x1 = _parsePercentOrNumber(g.x1, 0.0);
                final double y1 = _parsePercentOrNumber(g.y1, 0.0);
                final double x2 = _parsePercentOrNumber(g.x2, 1.0);
                final double y2 = _parsePercentOrNumber(g.y2, 0.0);
                final Affine2D obbMat =
                    Affine2D(bbox.$3, 0.0, 0.0, bbox.$4, bbox.$1, bbox.$2)
                        .multiply(gradTf);
                final int id = ctx.doc.shaders.length;
                ctx.doc.shaders.add(
                  IrShader(
                    kind: ShaderKind.linearGradient,
                    tileMode: _parseSpreadMethod(g.spreadMethod),
                    startX: x1,
                    startY: y1,
                    endX: x2,
                    endY: y2,
                    colors: colors,
                    stops: stops,
                    transform: obbMat.toList(),
                  ),
                );
                return id;
              }
              final double x1 =
                  bbox.$1 + _parseGradientCoord(g.x1, 0.0, bbox.$3, false);
              final double y1 =
                  bbox.$2 + _parseGradientCoord(g.y1, 0.0, bbox.$4, false);
              final double x2 =
                  bbox.$1 + _parseGradientCoord(g.x2, 1.0, bbox.$3, false);
              final double y2 =
                  bbox.$2 + _parseGradientCoord(g.y2, 0.0, bbox.$4, false);
              final int id = ctx.doc.shaders.length;
              ctx.doc.shaders.add(
                IrShader(
                  kind: ShaderKind.linearGradient,
                  tileMode: _parseSpreadMethod(g.spreadMethod),
                  startX: x1,
                  startY: y1,
                  endX: x2,
                  endY: y2,
                  colors: colors,
                  stops: stops,
                ),
              );
              return id;
            } else {
              if (hasGradTf) {
                final double cx = _parsePercentOrNumber(g.cx, 0.5);
                final double cy = _parsePercentOrNumber(g.cy, 0.5);
                final double r = _parsePercentOrNumber(g.r, 0.5);
                final bool hasFocal = g.fx != null || g.fy != null;
                final double? fx = hasFocal
                    ? (g.fx != null ? _parsePercentOrNumber(g.fx, 0.5) : cx)
                    : null;
                final double? fy = hasFocal
                    ? (g.fy != null ? _parsePercentOrNumber(g.fy, 0.5) : cy)
                    : null;
                final double fr =
                    g.fr != null ? _parsePercentOrNumber(g.fr, 0.0) : 0.0;
                final Affine2D obbMat =
                    Affine2D(bbox.$3, 0.0, 0.0, bbox.$4, bbox.$1, bbox.$2)
                        .multiply(gradTf);
                final int id = ctx.doc.shaders.length;
                ctx.doc.shaders.add(
                  IrShader(
                    kind: ShaderKind.radialGradient,
                    tileMode: _parseSpreadMethod(g.spreadMethod),
                    startX: cx,
                    startY: cy,
                    radius: r,
                    focalX: fx,
                    focalY: fy,
                    focalRadius: fr,
                    colors: colors,
                    stops: stops,
                    transform: obbMat.toList(),
                  ),
                );
                return id;
              }
              final double cx =
                  bbox.$1 + _parseGradientCoord(g.cx, 0.5, bbox.$3, false);
              final double cy =
                  bbox.$2 + _parseGradientCoord(g.cy, 0.5, bbox.$4, false);
              final double r = _parseGradientCoord(
                g.r,
                0.5,
                math.max(bbox.$3, bbox.$4),
                false,
              );
              final bool hasFocal = g.fx != null || g.fy != null;
              final double? fx = hasFocal
                  ? (g.fx != null
                      ? bbox.$1 + _parseGradientCoord(g.fx, 0.5, bbox.$3, false)
                      : cx)
                  : null;
              final double? fy = hasFocal
                  ? (g.fy != null
                      ? bbox.$2 + _parseGradientCoord(g.fy, 0.5, bbox.$4, false)
                      : cy)
                  : null;
              final double fr = g.fr != null
                  ? _parseGradientCoord(
                      g.fr,
                      0.0,
                      math.max(bbox.$3, bbox.$4),
                      false,
                    )
                  : 0.0;
              final int id = ctx.doc.shaders.length;
              ctx.doc.shaders.add(
                IrShader(
                  kind: ShaderKind.radialGradient,
                  tileMode: _parseSpreadMethod(g.spreadMethod),
                  startX: cx,
                  startY: cy,
                  radius: r,
                  focalX: fx,
                  focalY: fy,
                  focalRadius: fr,
                  colors: colors,
                  stops: stops,
                ),
              );
              return id;
            }
          }
        }
      }
      return ctx.shaderIdsById[urlId];
    }

    int? fillPaintId;
    final String? fillRaw = style.fill;
    if (fillRaw != 'none') {
      int? shaderId;
      int fillColor = 0xFF000000;
      final String? urlId = _extractUrlId(fillRaw);
      if (urlId != null && ctx.shaderIdsById.containsKey(urlId)) {
        shaderId = resolveGradientForShape(urlId);
        fillColor = 0xFFFFFFFF;
      } else if (fillRaw != null) {
        fillColor = _resolveCssColorValue(fillRaw, style.color) ?? 0xFF000000;
      }
      fillPaintId = ctx.doc.paints.length;
      ctx.doc.paints.add(
        IrPaint(
          style: CodecPaintStyle.fill,
          color: fillColor,
          opacity: style.fillOpacity,
          shaderId: shaderId,
        ),
      );
    }

    int? strokePaintId;
    final String? strokeRaw = style.stroke;
    if (strokeRaw != null && strokeRaw != 'none') {
      int? shaderId;
      int strokeColor = 0xFF000000;
      final String? urlId = _extractUrlId(strokeRaw);
      if (urlId != null && ctx.shaderIdsById.containsKey(urlId)) {
        shaderId = resolveGradientForShape(urlId);
        strokeColor = 0xFFFFFFFF;
      } else {
        strokeColor =
            _resolveCssColorValue(strokeRaw, style.color) ?? 0xFF000000;
      }
      strokePaintId = ctx.doc.paints.length;
      ctx.doc.paints.add(
        IrPaint(
          style: CodecPaintStyle.stroke,
          color: strokeColor,
          opacity: style.strokeOpacity,
          shaderId: shaderId,
          strokeWidth: style.strokeWidth,
          strokeCap: style.strokeCap,
          strokeJoin: style.strokeJoin,
          miterLimit: style.strokeMiterLimit,
          dashArray: style.dashArray,
          dashOffset: style.dashOffset,
        ),
      );
    }

    final List<String> order = _parsePaintOrder(style.paintOrder);
    final List<int> ids = <int>[];
    for (final String layer in order) {
      if (layer == 'fill' && fillPaintId != null) {
        ids.add(fillPaintId);
      } else if (layer == 'stroke' && strokePaintId != null) {
        ids.add(strokePaintId);
      }
    }
    return ids;
  }

  /// Computes a tight axis-aligned bounding box `(minX, minY, width, height)`
  /// for [g], evaluating exact quadratic and cubic Bézier extrema rather than
  /// loose control-point hulls.
  static (double, double, double, double)? _geometryBoundingBox(IrGeometry g) {
    switch (g.kind) {
      case GeometryKind.rect:
        if (g.params.length >= 4) {
          return (g.params[0], g.params[1], g.params[2], g.params[3]);
        }
      case GeometryKind.ellipse:
        if (g.params.length >= 4) {
          return (
            g.params[0] - g.params[2],
            g.params[1] - g.params[3],
            g.params[2] * 2,
            g.params[3] * 2,
          );
        }
      case GeometryKind.staticPath:
      case GeometryKind.morphPath:
        if (g.coordinates.length >= 2) {
          double minX = double.infinity, minY = double.infinity;
          double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

          void includeX(double x) {
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
          }

          void includeY(double y) {
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
          }

          void includeQuadAxis(
            double p0,
            double p1,
            double p2,
            void Function(double) inc,
          ) {
            inc(p0);
            inc(p2);
            final double denom = p0 - 2.0 * p1 + p2;
            if (denom.abs() > 1e-9) {
              final double t = (p0 - p1) / denom;
              if (t > 0.0 && t < 1.0) {
                final double mt = 1.0 - t;
                inc(mt * mt * p0 + 2.0 * mt * t * p1 + t * t * p2);
              }
            }
          }

          void includeCubicAxis(
            double p0,
            double p1,
            double p2,
            double p3,
            void Function(double) inc,
          ) {
            inc(p0);
            inc(p3);
            final double a = -p0 + 3.0 * p1 - 3.0 * p2 + p3;
            final double b = 2.0 * (p0 - 2.0 * p1 + p2);
            final double c = p1 - p0;
            void evalAt(double t) {
              if (t > 0.0 && t < 1.0) {
                final double mt = 1.0 - t;
                inc(
                  mt * mt * mt * p0 +
                      3.0 * mt * mt * t * p1 +
                      3.0 * mt * t * t * p2 +
                      t * t * t * p3,
                );
              }
            }

            if (a.abs() < 1e-9) {
              if (b.abs() > 1e-9) evalAt(-c / b);
            } else {
              final double disc = b * b - 4.0 * a * c;
              if (disc >= 0.0) {
                final double sq = math.sqrt(disc);
                evalAt((-b + sq) / (2.0 * a));
                evalAt((-b - sq) / (2.0 * a));
              }
            }
          }

          if (g.verbs.isEmpty) {
            for (int i = 0; i + 1 < g.coordinates.length; i += 2) {
              includeX(g.coordinates[i]);
              includeY(g.coordinates[i + 1]);
            }
          } else {
            double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
            int ci = 0;
            for (final int v in g.verbs) {
              switch (v) {
                case PathVerb.moveTo:
                  if (ci + 2 <= g.coordinates.length) {
                    cx = sx = g.coordinates[ci];
                    cy = sy = g.coordinates[ci + 1];
                    includeX(cx);
                    includeY(cy);
                  }
                  ci += 2;
                case PathVerb.lineTo:
                  if (ci + 2 <= g.coordinates.length) {
                    cx = g.coordinates[ci];
                    cy = g.coordinates[ci + 1];
                    includeX(cx);
                    includeY(cy);
                  }
                  ci += 2;
                case PathVerb.quadTo:
                  if (ci + 4 <= g.coordinates.length) {
                    final double qx = g.coordinates[ci];
                    final double qy = g.coordinates[ci + 1];
                    final double nx = g.coordinates[ci + 2];
                    final double ny = g.coordinates[ci + 3];
                    includeQuadAxis(cx, qx, nx, includeX);
                    includeQuadAxis(cy, qy, ny, includeY);
                    cx = nx;
                    cy = ny;
                  }
                  ci += 4;
                case PathVerb.cubicTo:
                  if (ci + 6 <= g.coordinates.length) {
                    final double x1 = g.coordinates[ci];
                    final double y1 = g.coordinates[ci + 1];
                    final double x2 = g.coordinates[ci + 2];
                    final double y2 = g.coordinates[ci + 3];
                    final double nx = g.coordinates[ci + 4];
                    final double ny = g.coordinates[ci + 5];
                    includeCubicAxis(cx, x1, x2, nx, includeX);
                    includeCubicAxis(cy, y1, y2, ny, includeY);
                    cx = nx;
                    cy = ny;
                  }
                  ci += 6;
                case PathVerb.close:
                  cx = sx;
                  cy = sy;
              }
            }
          }
          if (minX.isFinite && maxX.isFinite) {
            return (minX, minY, maxX - minX, maxY - minY);
          }
        }
      case GeometryKind.polystar:
      case GeometryKind.uvMesh:
        break;
    }
    return null;
  }

  /// Computes the geometric arc length of [g] for SVG `pathLength` scaling.
  static double _computeGeometryPathLength(IrGeometry g) {
    if (g.kind == GeometryKind.ellipse && g.params.length >= 4) {
      final double rx = g.params[2].abs();
      final double ry = g.params[3].abs();
      if ((rx - ry).abs() < 1e-6) return 2.0 * math.pi * rx;
    }
    final IrGeometry pathG =
        (g.kind == GeometryKind.staticPath || g.kind == GeometryKind.morphPath)
            ? g
            : bakeParametricToPath(g);

    const List<double> glNodes = <double>[
      0.0469100770306680,
      0.2307653449471585,
      0.5000000000000000,
      0.7692346550528415,
      0.9530899229693320,
    ];
    const List<double> glWeights = <double>[
      0.1184634425280945,
      0.2393143352496832,
      0.2844444444444444,
      0.2393143352496832,
      0.1184634425280945,
    ];

    double cubicLen(
      double x0,
      double y0,
      double x1,
      double y1,
      double x2,
      double y2,
      double x3,
      double y3,
    ) {
      double acc = 0.0;
      const int segs = 4;
      for (int s = 0; s < segs; s++) {
        final double u0 = s / segs;
        const double du = 1.0 / segs;
        double segLen = 0.0;
        for (int k = 0; k < 5; k++) {
          final double t = u0 + glNodes[k] * du;
          final double mt = 1.0 - t;
          final double dx = 3.0 * mt * mt * (x1 - x0) +
              6.0 * mt * t * (x2 - x1) +
              3.0 * t * t * (x3 - x2);
          final double dy = 3.0 * mt * mt * (y1 - y0) +
              6.0 * mt * t * (y2 - y1) +
              3.0 * t * t * (y3 - y2);
          segLen += glWeights[k] * math.sqrt(dx * dx + dy * dy);
        }
        acc += segLen * du;
      }
      return acc;
    }

    double total = 0.0;
    double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
    int ci = 0;
    for (final int v in pathG.verbs) {
      switch (v) {
        case PathVerb.moveTo:
          if (ci + 2 <= pathG.coordinates.length) {
            cx = sx = pathG.coordinates[ci];
            cy = sy = pathG.coordinates[ci + 1];
          }
          ci += 2;
        case PathVerb.lineTo:
          if (ci + 2 <= pathG.coordinates.length) {
            final double nx = pathG.coordinates[ci];
            final double ny = pathG.coordinates[ci + 1];
            total += math.sqrt((nx - cx) * (nx - cx) + (ny - cy) * (ny - cy));
            cx = nx;
            cy = ny;
          }
          ci += 2;
        case PathVerb.quadTo:
          if (ci + 4 <= pathG.coordinates.length) {
            final double qx = pathG.coordinates[ci];
            final double qy = pathG.coordinates[ci + 1];
            final double nx = pathG.coordinates[ci + 2];
            final double ny = pathG.coordinates[ci + 3];
            total += cubicLen(
              cx,
              cy,
              cx + 2.0 / 3.0 * (qx - cx),
              cy + 2.0 / 3.0 * (qy - cy),
              nx + 2.0 / 3.0 * (qx - nx),
              ny + 2.0 / 3.0 * (qy - ny),
              nx,
              ny,
            );
            cx = nx;
            cy = ny;
          }
          ci += 4;
        case PathVerb.cubicTo:
          if (ci + 6 <= pathG.coordinates.length) {
            final double x1 = pathG.coordinates[ci];
            final double y1 = pathG.coordinates[ci + 1];
            final double x2 = pathG.coordinates[ci + 2];
            final double y2 = pathG.coordinates[ci + 3];
            final double nx = pathG.coordinates[ci + 4];
            final double ny = pathG.coordinates[ci + 5];
            total += cubicLen(cx, cy, x1, y1, x2, y2, nx, ny);
            cx = nx;
            cy = ny;
          }
          ci += 6;
        case PathVerb.close:
          total += math.sqrt((sx - cx) * (sx - cx) + (sy - cy) * (sy - cy));
          cx = sx;
          cy = sy;
      }
    }
    return total;
  }

  /// Checks whether any descendant of [el] explicitly sets `visibility="visible"`
  /// (without an intervening `display="none"`), so a container with
  /// `visibility="hidden"` remains traversable to reveal that descendant.
  bool _hasVisibleDescendant(XmlElement el, _SvgContext ctx) {
    for (final XmlElement child in el.childElements) {
      final Map<String, String> cssMap =
          _computeElementCascadedCss(child, const <String, String>{}, ctx);
      final String? disp = (cssMap['display'] ?? child.getAttribute('display'))
          ?.trim()
          .toLowerCase();
      if (disp == 'none') continue;
      final String? vis =
          (cssMap['visibility'] ?? child.getAttribute('visibility'))
              ?.trim()
              .toLowerCase();
      if (vis == 'visible') return true;
      if (_hasVisibleDescendant(child, ctx)) return true;
    }
    return false;
  }

  /// Emits `<marker>` instances for `marker-start`, `marker-mid`, and
  /// `marker-end` along the vertices of [geom].
  void _emitMarkersForShape({
    required IrGeometry geom,
    required int parentNodeId,
    required Affine2D shapeTf,
    required _InheritedStyle style,
    required _SvgContext ctx,
  }) {
    final String? startId = _extractUrlId(style.markerStart);
    final String? midId = _extractUrlId(style.markerMid);
    final String? endId = _extractUrlId(style.markerEnd);
    if (startId == null && midId == null && endId == null) return;

    final List<({double x, double y, double angle, bool isStart, bool isEnd})>
        verts = _extractMarkerVertices(geom);
    if (verts.isEmpty) return;

    for (final v in verts) {
      final String? refId = v.isStart ? startId : (v.isEnd ? endId : midId);
      if (refId == null) continue;
      if (ctx.activeUseIds.contains('marker:$refId')) continue;
      final XmlElement? markerEl = ctx.elementsById[refId];
      if (markerEl == null || markerEl.name.local != 'marker') continue;

      final String orientRaw =
          (markerEl.getAttribute('orient') ?? '0').trim().toLowerCase();
      final double orientRad;
      if (orientRaw == 'auto') {
        orientRad = v.angle;
      } else if (orientRaw == 'auto-start-reverse') {
        orientRad = v.isStart ? v.angle + math.pi : v.angle;
      } else {
        final List<double> nums = _parseNumberList(orientRaw);
        orientRad =
            nums.isNotEmpty ? _parseAngleRad(orientRaw, nums.first) : 0.0;
      }

      final String markerUnits =
          (markerEl.getAttribute('markerUnits') ?? 'strokeWidth').trim();
      final double unitScale =
          markerUnits == 'userSpaceOnUse' ? 1.0 : style.strokeWidth;
      final double markerW =
          _parseCssLength(markerEl.getAttribute('markerWidth')) ?? 3.0;
      final double markerH =
          _parseCssLength(markerEl.getAttribute('markerHeight')) ?? 3.0;
      final (double, double, double, double)? vb = _parseViewBox(markerEl);

      double parseRef(String? raw, double size, {required bool isX}) {
        if (raw == null) return 0.0;
        final String low = raw.trim().toLowerCase();
        if (low == 'center') return size * 0.5;
        if (isX && low == 'left') return 0.0;
        if (isX && low == 'right') return size;
        if (!isX && low == 'top') return 0.0;
        if (!isX && low == 'bottom') return size;
        return _parseCssLength(raw) ?? 0.0;
      }

      final double refX = parseRef(
        markerEl.getAttribute('refX'),
        vb != null ? vb.$3 : markerW,
        isX: true,
      );
      final double refY = parseRef(
        markerEl.getAttribute('refY'),
        vb != null ? vb.$4 : markerH,
        isX: false,
      );

      Affine2D innerTf;
      if (vb != null) {
        final Affine2D vbTf = _computeViewBoxTransform(
          0.0,
          0.0,
          markerW,
          markerH,
          vb.$1,
          vb.$2,
          vb.$3,
          vb.$4,
          markerEl.getAttribute('preserveAspectRatio'),
        );
        final (double rxV, double ryV) = vbTf.apply(refX, refY);
        innerTf = Affine2D.translate(-rxV, -ryV).multiply(vbTf);
      } else {
        innerTf = Affine2D.translate(-refX, -refY);
      }

      final Affine2D markerTf = shapeTf
          .multiply(Affine2D.translate(v.x, v.y))
          .multiply(Affine2D.rotate(orientRad))
          .multiply(Affine2D.scale(unitScale, unitScale))
          .multiply(innerTf);

      final int markerGroupId = ctx.comp.nodes.length;
      ctx.comp.nodes.add(
        IrNode(
          id: markerGroupId,
          kind: NodeKind.group,
          parentId: parentNodeId,
          name: 'marker_$refId',
          opacity: style.opacity,
          visible: style.visible,
          blendMode: style.blendMode,
          transform: markerTf.isIdentity
              ? IrTransform()
              : IrTransform(affineMatrix: markerTf.toList()),
        ),
      );

      ctx.activeUseIds.add('marker:$refId');
      try {
        final _InheritedStyle markerStyle = const _InheritedStyle(fill: 'black')
            .merge(markerEl, ctx)
            .forChildren();
        for (final XmlElement child in markerEl.childElements) {
          _visitElement(child, markerGroupId, markerStyle, ctx);
        }
      } finally {
        ctx.activeUseIds.remove('marker:$refId');
      }
    }
  }

  /// Extracts `(x, y, tangentAngle, isStart, isEnd)` vertices from [geom]
  /// for `<marker>` placement.
  static List<({double x, double y, double angle, bool isStart, bool isEnd})>
      _extractMarkerVertices(IrGeometry geom) {
    final IrGeometry pathG = (geom.kind == GeometryKind.staticPath ||
            geom.kind == GeometryKind.morphPath)
        ? geom
        : bakeParametricToPath(geom);
    final List<
        ({
          double x,
          double y,
          double inAx,
          double inAy,
          double outAx,
          double outAy
        })> pts = <({
      double x,
      double y,
      double inAx,
      double inAy,
      double outAx,
      double outAy
    })>[];
    final List<
        ({
          double sx,
          double sy,
          double ex,
          double ey,
          double tx0,
          double ty0,
          double tx1,
          double ty1
        })> segs = <({
      double sx,
      double sy,
      double ex,
      double ey,
      double tx0,
      double ty0,
      double tx1,
      double ty1
    })>[];

    (double, double) unit(double dx, double dy) {
      final double l = math.sqrt(dx * dx + dy * dy);
      return l > 1e-6 ? (dx / l, dy / l) : (1.0, 0.0);
    }

    double cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
    int ci = 0;
    for (final int v in pathG.verbs) {
      switch (v) {
        case PathVerb.moveTo:
          if (ci + 2 <= pathG.coordinates.length) {
            cx = sx = pathG.coordinates[ci];
            cy = sy = pathG.coordinates[ci + 1];
          }
          ci += 2;
        case PathVerb.lineTo:
          if (ci + 2 <= pathG.coordinates.length) {
            final double nx = pathG.coordinates[ci];
            final double ny = pathG.coordinates[ci + 1];
            final (double tx, double ty) = unit(nx - cx, ny - cy);
            segs.add((
              sx: cx,
              sy: cy,
              ex: nx,
              ey: ny,
              tx0: tx,
              ty0: ty,
              tx1: tx,
              ty1: ty
            ));
            cx = nx;
            cy = ny;
          }
          ci += 2;
        case PathVerb.quadTo:
          if (ci + 4 <= pathG.coordinates.length) {
            final double qx = pathG.coordinates[ci];
            final double qy = pathG.coordinates[ci + 1];
            final double nx = pathG.coordinates[ci + 2];
            final double ny = pathG.coordinates[ci + 3];
            final (double tx0, double ty0) = unit(
              (qx - cx).abs() > 1e-5 || (qy - cy).abs() > 1e-5
                  ? qx - cx
                  : nx - cx,
              (qx - cx).abs() > 1e-5 || (qy - cy).abs() > 1e-5
                  ? qy - cy
                  : ny - cy,
            );
            final (double tx1, double ty1) = unit(
              (nx - qx).abs() > 1e-5 || (ny - qy).abs() > 1e-5
                  ? nx - qx
                  : nx - cx,
              (nx - qx).abs() > 1e-5 || (ny - qy).abs() > 1e-5
                  ? ny - qy
                  : ny - cy,
            );
            segs.add((
              sx: cx,
              sy: cy,
              ex: nx,
              ey: ny,
              tx0: tx0,
              ty0: ty0,
              tx1: tx1,
              ty1: ty1
            ));
            cx = nx;
            cy = ny;
          }
          ci += 4;
        case PathVerb.cubicTo:
          if (ci + 6 <= pathG.coordinates.length) {
            final double x1 = pathG.coordinates[ci];
            final double y1 = pathG.coordinates[ci + 1];
            final double x2 = pathG.coordinates[ci + 2];
            final double y2 = pathG.coordinates[ci + 3];
            final double nx = pathG.coordinates[ci + 4];
            final double ny = pathG.coordinates[ci + 5];
            final bool d0Ok = (x1 - cx).abs() > 1e-5 || (y1 - cy).abs() > 1e-5;
            final bool d1Ok = (nx - x2).abs() > 1e-5 || (ny - y2).abs() > 1e-5;
            final (double tx0, double ty0) =
                unit(d0Ok ? x1 - cx : nx - cx, d0Ok ? y1 - cy : ny - cy);
            final (double tx1, double ty1) =
                unit(d1Ok ? nx - x2 : nx - cx, d1Ok ? ny - y2 : ny - cy);
            segs.add((
              sx: cx,
              sy: cy,
              ex: nx,
              ey: ny,
              tx0: tx0,
              ty0: ty0,
              tx1: tx1,
              ty1: ty1
            ));
            cx = nx;
            cy = ny;
          }
          ci += 6;
        case PathVerb.close:
          if ((sx - cx).abs() > 1e-4 || (sy - cy).abs() > 1e-4) {
            final (double tx, double ty) = unit(sx - cx, sy - cy);
            segs.add((
              sx: cx,
              sy: cy,
              ex: sx,
              ey: sy,
              tx0: tx,
              ty0: ty,
              tx1: tx,
              ty1: ty
            ));
          }
          cx = sx;
          cy = sy;
      }
    }
    if (segs.isEmpty) return const [];

    pts.add((
      x: segs.first.sx,
      y: segs.first.sy,
      inAx: segs.first.tx0,
      inAy: segs.first.ty0,
      outAx: segs.first.tx0,
      outAy: segs.first.ty0,
    ));
    for (int i = 0; i < segs.length; i++) {
      final seg = segs[i];
      final bool isLast = i == segs.length - 1;
      final next = isLast ? seg : segs[i + 1];
      pts.add((
        x: seg.ex,
        y: seg.ey,
        inAx: seg.tx1,
        inAy: seg.ty1,
        outAx: isLast ? seg.tx1 : next.tx0,
        outAy: isLast ? seg.ty1 : next.ty0,
      ));
    }

    final List<({double x, double y, double angle, bool isStart, bool isEnd})>
        out =
        <({double x, double y, double angle, bool isStart, bool isEnd})>[];
    for (int i = 0; i < pts.length; i++) {
      final p = pts[i];
      double bx = p.inAx + p.outAx;
      double by = p.inAy + p.outAy;
      if (bx * bx + by * by < 1e-8) {
        bx = p.outAx;
        by = p.outAy;
      }
      out.add((
        x: p.x,
        y: p.y,
        angle: math.atan2(by, bx),
        isStart: i == 0,
        isEnd: i == pts.length - 1,
      ));
    }
    return out;
  }

  List<IrMask> _resolveClipMasks(
    XmlElement el,
    _InheritedStyle style,
    _SvgContext ctx, {
    IrGeometry? hostGeom,
  }) {
    final String? clipAttr = style.clipPath ?? el.getAttribute('clip-path');
    final String? clipId = _extractUrlId(clipAttr);
    if (clipId == null) return <IrMask>[];
    final XmlElement? clipEl = ctx.elementsById[clipId];
    if (clipEl == null) return <IrMask>[];

    final bool obb =
        clipEl.getAttribute('clipPathUnits') == 'objectBoundingBox';
    Affine2D baseTf = Affine2D.identity;
    if (obb && hostGeom != null) {
      final (double, double, double, double)? bbox =
          _geometryBoundingBox(hostGeom);
      if (bbox != null && (bbox.$3 > 1e-6 || bbox.$4 > 1e-6)) {
        baseTf = Affine2D(bbox.$3, 0.0, 0.0, bbox.$4, bbox.$1, bbox.$2);
      }
    }
    baseTf =
        baseTf.multiply(parseSvgTransform(clipEl.getAttribute('transform')));

    final String? parentClipRule = _extractClipRule(clipEl);
    final List<IrMask> masks = <IrMask>[];

    void collectClipChild(
      XmlElement child,
      Affine2D parentTf,
      String? inheritedRule,
    ) {
      final String? ruleStr = _extractClipRule(child) ?? inheritedRule;
      final PathFillRule fillRule =
          ruleStr == 'evenodd' ? PathFillRule.evenOdd : PathFillRule.nonZero;
      final Affine2D childTf =
          parentTf.multiply(parseSvgTransform(child.getAttribute('transform')));
      if (child.name.local == 'use') {
        final String? href =
            child.getAttribute('href') ?? child.getAttribute('xlink:href');
        final String? refId =
            href != null && href.startsWith('#') ? href.substring(1) : null;
        if (refId == null || ctx.activeUseIds.contains('clip:$refId')) return;
        final XmlElement? target = ctx.elementsById[refId];
        if (target == null) return;
        final double ux = _parseCssLength(child.getAttribute('x')) ?? 0.0;
        final double uy = _parseCssLength(child.getAttribute('y')) ?? 0.0;
        final Affine2D useTf = childTf.multiply(Affine2D.translate(ux, uy));
        ctx.activeUseIds.add('clip:$refId');
        try {
          if (target.name.local == 'symbol' || target.name.local == 'g') {
            final Affine2D gTf = useTf
                .multiply(parseSvgTransform(target.getAttribute('transform')));
            for (final XmlElement sub in target.childElements) {
              collectClipChild(sub, gTf, ruleStr);
            }
          } else {
            collectClipChild(target, useTf, ruleStr);
          }
        } finally {
          ctx.activeUseIds.remove('clip:$refId');
        }
        return;
      }

      IrGeometry? g =
          _parseShapeGeometry(child, fillRule, style: style, ctx: ctx);
      if (g == null) return;
      if (!childTf.isIdentity) {
        final IrGeometry baked = bakeParametricToPath(g);
        final List<double> coords = List<double>.of(baked.coordinates);
        childTf.applyToCoordinates(coords);
        g = IrGeometry(
          kind: GeometryKind.staticPath,
          fillRule: baked.fillRule,
          verbs: List<int>.of(baked.verbs),
          coordinates: coords,
        );
      }
      final int gid = ctx.doc.geometries.length;
      ctx.doc.geometries.add(g);
      // Per SVG spec, multiple shape children inside a single `<clipPath>`
      // combine via UNION (`MaskMode.add`), not intersection!
      masks.add(
        IrMask(
          geometryId: gid,
          mode: masks.isEmpty ? MaskMode.intersect : MaskMode.add,
        ),
      );
    }

    for (final XmlElement child in clipEl.childElements) {
      collectClipChild(child, baseTf, parentClipRule);
    }
    return masks;
  }

  static String? _extractClipRule(XmlElement el) {
    final String? attr = el.getAttribute('clip-rule')?.trim().toLowerCase();
    if (attr != null && attr.isNotEmpty) return attr;
    final String? style = el.getAttribute('style');
    if (style != null) {
      for (final String decl in style.split(';')) {
        final int idx = decl.indexOf(':');
        if (idx > 0 &&
            decl.substring(0, idx).trim().toLowerCase() == 'clip-rule') {
          return decl.substring(idx + 1).trim().toLowerCase();
        }
      }
    }
    return null;
  }

  /// Resolves SVG `filter="url(#id)"` and CSS `filter:` functions (`blur()`,
  /// `drop-shadow()`, `grayscale()`, `sepia()`, `saturate()`, `hue-rotate()`,
  /// `brightness()`, `contrast()`, `invert()`, `opacity()`).
  List<int> _resolveFilters(
    XmlElement el,
    _InheritedStyle style,
    _SvgContext ctx,
  ) {
    final String? rawFilter =
        (style.filter ?? el.getAttribute('filter'))?.trim();
    if (rawFilter == null ||
        rawFilter.isEmpty ||
        rawFilter.toLowerCase() == 'none') {
      return <int>[];
    }

    final List<int> ids = <int>[];
    // Parse top-level filter function calls `name(args...)`, handling nested
    // parentheses (e.g. `drop-shadow(2px 4px 6px rgba(0, 0, 0, 0.5))`).
    int i = 0;
    while (i < rawFilter.length) {
      while (i < rawFilter.length && rawFilter.codeUnitAt(i) <= 32) {
        i++;
      }
      if (i >= rawFilter.length) break;
      final int openParen = rawFilter.indexOf('(', i);
      if (openParen < 0) break;
      final String fnName =
          rawFilter.substring(i, openParen).trim().toLowerCase();
      int depth = 0;
      int closeParen = -1;
      for (int j = openParen; j < rawFilter.length; j++) {
        final int c = rawFilter.codeUnitAt(j);
        if (c == 0x28) {
          depth++;
        } else if (c == 0x29) {
          depth--;
          if (depth == 0) {
            closeParen = j;
            break;
          }
        }
      }
      if (closeParen < 0) break;
      final String body = rawFilter.substring(openParen + 1, closeParen).trim();
      i = closeParen + 1;

      if (fnName == 'url') {
        final String? filterId = _extractUrlId('url($body)');
        if (filterId != null) {
          ids.addAll(ctx.filterEffectIdsById[filterId] ?? const <int>[]);
        }
        continue;
      }

      final IrEffect? fx = _compileCssFilterFunction(fnName, body, style, ctx);
      if (fx != null) {
        ids.add(ctx.doc.effects.length);
        ctx.doc.effects.add(fx);
      }
    }
    return ids;
  }

  static IrEffect? _compileCssFilterFunction(
    String fnName,
    String body,
    _InheritedStyle style,
    _SvgContext ctx,
  ) {
    double parseAmount(double fallback, {double? maxVal}) {
      if (body.isEmpty) return fallback;
      final double v = _parsePercentOrNumber(body, fallback);
      if (v < 0.0) return 0.0;
      return maxVal != null ? math.min(v, maxVal) : v;
    }

    switch (fnName) {
      case 'blur':
        final double sigma = _parseCssLength(
              body,
              fontSize: style.fontSize,
              rootFontSize: ctx.rootFontSize,
            ) ??
            0.0;
        return IrEffect(
          kind: EffectKind.gaussianBlur,
          params: <double>[math.max(0.0, sigma), math.max(0.0, sigma)],
        );
      case 'drop-shadow':
        final List<String> toks = _tokenizeCssValue(body);
        final List<double> lengths = <double>[];
        int? color;
        for (final String tok in toks) {
          final double? l = _parseCssLength(
            tok,
            fontSize: style.fontSize,
            rootFontSize: ctx.rootFontSize,
          );
          if (l != null &&
              !tok.startsWith('#') &&
              !tok.toLowerCase().startsWith('rgb') &&
              !tok.toLowerCase().startsWith('hsl')) {
            lengths.add(l);
          } else {
            color ??= _resolveCssColorValue(tok, style.color);
          }
        }
        final double dx = lengths.isNotEmpty ? lengths[0] : 0.0;
        final double dy = lengths.length > 1 ? lengths[1] : 0.0;
        final double blur =
            lengths.length > 2 ? math.max(0.0, lengths[2]) : 0.0;
        return IrEffect(
          kind: EffectKind.dropShadow,
          params: <double>[dx, dy, blur],
          intParams: <int>[color ?? style.color],
        );
      case 'grayscale':
        final double amt = parseAmount(1.0, maxVal: 1.0);
        final double s = 1.0 - amt;
        return IrEffect(
          kind: EffectKind.colorMatrix,
          params: <double>[
            0.2126 + 0.7874 * s,
            0.7152 - 0.7152 * s,
            0.0722 - 0.0722 * s,
            0,
            0,
            0.2126 - 0.2126 * s,
            0.7152 + 0.2848 * s,
            0.0722 - 0.0722 * s,
            0,
            0,
            0.2126 - 0.2126 * s,
            0.7152 - 0.7152 * s,
            0.0722 + 0.9278 * s,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
          ],
        );
      case 'sepia':
        final double amt = parseAmount(1.0, maxVal: 1.0);
        final double s = 1.0 - amt;
        return IrEffect(
          kind: EffectKind.colorMatrix,
          params: <double>[
            0.393 + 0.607 * s,
            0.769 - 0.769 * s,
            0.189 - 0.189 * s,
            0,
            0,
            0.349 - 0.349 * s,
            0.686 + 0.314 * s,
            0.168 - 0.168 * s,
            0,
            0,
            0.272 - 0.272 * s,
            0.534 - 0.534 * s,
            0.131 + 0.869 * s,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
          ],
        );
      case 'saturate':
        final double s = parseAmount(1.0);
        final double inv = 1.0 - s;
        return IrEffect(
          kind: EffectKind.colorMatrix,
          params: <double>[
            0.213 * inv + s,
            0.715 * inv,
            0.072 * inv,
            0,
            0,
            0.213 * inv,
            0.715 * inv + s,
            0.072 * inv,
            0,
            0,
            0.213 * inv,
            0.715 * inv,
            0.072 * inv + s,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
          ],
        );
      case 'hue-rotate':
        final List<double> nums = _parseNumberList(body);
        final double rad =
            nums.isNotEmpty ? _parseAngleRad(body, nums.first) : 0.0;
        final double c = math.cos(rad);
        final double s = math.sin(rad);
        return IrEffect(
          kind: EffectKind.colorMatrix,
          params: <double>[
            0.213 + c * 0.787 - s * 0.213,
            0.715 - c * 0.715 - s * 0.715,
            0.072 - c * 0.072 + s * 0.928,
            0,
            0,
            0.213 - c * 0.213 + s * 0.143,
            0.715 + c * 0.285 + s * 0.140,
            0.072 - c * 0.072 - s * 0.283,
            0,
            0,
            0.213 - c * 0.213 - s * 0.787,
            0.715 - c * 0.715 + s * 0.715,
            0.072 + c * 0.928 + s * 0.072,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
          ],
        );
      case 'brightness':
        final double b = parseAmount(1.0);
        return IrEffect(
          kind: EffectKind.colorMatrix,
          params: <double>[
            b,
            0,
            0,
            0,
            0,
            0,
            b,
            0,
            0,
            0,
            0,
            0,
            b,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
          ],
        );
      case 'contrast':
        final double c = parseAmount(1.0);
        final double t = 0.5 * (1.0 - c) * 255.0;
        return IrEffect(
          kind: EffectKind.colorMatrix,
          params: <double>[
            c,
            0,
            0,
            0,
            t,
            0,
            c,
            0,
            0,
            t,
            0,
            0,
            c,
            0,
            t,
            0,
            0,
            0,
            1,
            0,
          ],
        );
      case 'invert':
        final double amt = parseAmount(1.0, maxVal: 1.0);
        final double sc = 1.0 - 2.0 * amt;
        final double off = amt * 255.0;
        return IrEffect(
          kind: EffectKind.colorMatrix,
          params: <double>[
            sc,
            0,
            0,
            0,
            off,
            0,
            sc,
            0,
            0,
            off,
            0,
            0,
            sc,
            0,
            off,
            0,
            0,
            0,
            1,
            0,
          ],
        );
      case 'opacity':
        final double op = parseAmount(1.0, maxVal: 1.0);
        return IrEffect(
          kind: EffectKind.colorMatrix,
          params: <double>[
            1,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
            0,
            0,
            0,
            0,
            op,
            0,
          ],
        );
      default:
        return null;
    }
  }

  void _recordSmilTrackMeta(
    XmlElement smilEl,
    int beforeCount,
    _SvgContext ctx, {
    IrKeyframe? revertBase,
  }) {
    if (beforeCount >= ctx.anim.tracks.length) return;
    final _SmilTiming? timing = _resolveSmilTiming(smilEl, ctx);
    final double beginF = (timing?.beginSec ?? 0.0) * ctx.fps;
    final double durF = (timing?.durSec ?? 1.0) * ctx.fps;
    final double? endF = timing != null && timing.activeDurSec != null
        ? (timing.beginSec + timing.activeDurSec!) * ctx.fps
        : null;
    final bool isSet = smilEl.name.local == 'set';
    final bool isIndefinite = timing?.isIndefinite ?? false;
    final bool nonRep = isSet || !isIndefinite;
    final bool freeze =
        (smilEl.getAttribute('fill') ?? '').trim().toLowerCase() == 'freeze';
    for (int i = beforeCount; i < ctx.anim.tracks.length; i++) {
      final IrTrack tr = ctx.anim.tracks[i];
      final _SmilTrackMeta? existing = ctx.trackMeta[tr];
      ctx.trackMeta[tr] = _SmilTrackMeta(
        beginF,
        durF,
        endFrame: existing?.endFrame ?? endF,
        freeze: isSet ? true : freeze,
        revertBase: isSet ? null : (revertBase ?? existing?.revertBase),
      );
      if (nonRep) {
        ctx.nonRepeatingTracks.add(tr);
      }
    }
  }

  /// Resolves CSS `transform-origin` relative to either the element's bounding
  /// box (`transform-box: fill-box`) or the SVG viewport (`view-box`, default).
  static (double, double)? _resolveTransformOrigin(
    _InheritedStyle style,
    IrGeometry? geom,
    _SvgContext ctx,
  ) {
    final String? raw = style.transformOrigin;
    if (raw == null || raw.trim().isEmpty) return null;
    final bool fillBox =
        (style.transformBox ?? '').trim().toLowerCase() == 'fill-box';
    final (double, double, double, double)? refBox = fillBox && geom != null
        ? _geometryBoundingBox(geom)
        : (0.0, 0.0, ctx.doc.width, ctx.doc.height);
    return _parseTransformOrigin(
      raw,
      refBox,
      fontSize: style.fontSize,
      rootFontSize: ctx.rootFontSize,
    );
  }

  /// Parses a CSS/SVG `transform` list into an [Affine2D], supporting 2D
  /// transforms plus `rotateZ`, `translate3d`, `scale3d`, `skew(x, y)`, and
  /// space-tolerant function calls.
  static Affine2D _parseCssTransformMatrix(String? raw) {
    if (raw == null ||
        raw.trim().isEmpty ||
        raw.trim().toLowerCase() == 'none') {
      return Affine2D.identity;
    }
    Affine2D m = Affine2D.identity;
    final RegExp fnRe = RegExp(r'([a-zA-Z0-9]+)\s*\(([^)]*)\)');
    for (final RegExpMatch match in fnRe.allMatches(raw)) {
      final String fn = match.group(1)!.toLowerCase();
      final String body = match.group(2)!;
      final List<double> args = _parseNumberList(body);
      switch (fn) {
        case 'translate':
        case 'translate3d':
          if (args.isNotEmpty) {
            m = m.multiply(
              Affine2D.translate(args[0], args.length > 1 ? args[1] : 0.0),
            );
          }
        case 'translatex':
          if (args.isNotEmpty) {
            m = m.multiply(Affine2D.translate(args[0], 0.0));
          }
        case 'translatey':
          if (args.isNotEmpty) {
            m = m.multiply(Affine2D.translate(0.0, args[0]));
          }
        case 'scale':
          if (args.isNotEmpty) {
            m = m.multiply(
              Affine2D.scale(args[0], args.length > 1 ? args[1] : args[0]),
            );
          }
        case 'scale3d':
          if (args.isNotEmpty) {
            m = m.multiply(
              Affine2D.scale(args[0], args.length > 1 ? args[1] : 1.0),
            );
          }
        case 'scalex':
          if (args.isNotEmpty) {
            m = m.multiply(Affine2D.scale(args[0], 1.0));
          }
        case 'scaley':
          if (args.isNotEmpty) {
            m = m.multiply(Affine2D.scale(1.0, args[0]));
          }
        case 'rotate':
        case 'rotatez':
          if (args.isNotEmpty) {
            final double rad = _parseAngleRad(body, args[0]);
            if (fn == 'rotate' && args.length >= 3) {
              m = m
                  .multiply(Affine2D.translate(args[1], args[2]))
                  .multiply(Affine2D.rotate(rad))
                  .multiply(Affine2D.translate(-args[1], -args[2]));
            } else {
              m = m.multiply(Affine2D.rotate(rad));
            }
          }
        case 'skewx':
          if (args.isNotEmpty) {
            m = m.multiply(
              Affine2D(1, 0, math.tan(_parseAngleRad(body, args[0])), 1, 0, 0),
            );
          }
        case 'skewy':
          if (args.isNotEmpty) {
            m = m.multiply(
              Affine2D(1, math.tan(_parseAngleRad(body, args[0])), 0, 1, 0, 0),
            );
          }
        case 'skew':
          final List<String> parts = body.split(',');
          double ax = 0.0, ay = 0.0;
          if (parts.isNotEmpty) {
            final List<double> n0 = _parseNumberList(parts[0]);
            if (n0.isNotEmpty) ax = _parseAngleRad(parts[0], n0[0]);
          }
          if (parts.length > 1) {
            final List<double> n1 = _parseNumberList(parts[1]);
            if (n1.isNotEmpty) ay = _parseAngleRad(parts[1], n1[0]);
          }
          m = m.multiply(Affine2D(1, math.tan(ay), math.tan(ax), 1, 0, 0));
        case 'matrix':
          if (args.length >= 6) {
            m = m.multiply(
              Affine2D(args[0], args[1], args[2], args[3], args[4], args[5]),
            );
          }
      }
    }
    return m;
  }

  /// Composes XML `transform` attribute with static CSS `transform` (pivoted
  /// around CSS `transform-origin` when present).
  Affine2D _composeStaticCssTransform(
    Affine2D attrTf,
    _InheritedStyle style,
    IrGeometry? geom,
    _SvgContext ctx,
  ) {
    final String? cssTfRaw = style.transform;
    if (cssTfRaw == null ||
        cssTfRaw.trim().isEmpty ||
        cssTfRaw.trim().toLowerCase() == 'none') {
      return attrTf;
    }
    final Affine2D cssM = _parseCssTransformMatrix(cssTfRaw);
    if (cssM.isIdentity) return attrTf;
    final (double, double)? origin = _resolveTransformOrigin(style, geom, ctx);
    if (origin != null && (origin.$1.abs() > 1e-6 || origin.$2.abs() > 1e-6)) {
      return attrTf
          .multiply(Affine2D.translate(origin.$1, origin.$2))
          .multiply(cssM)
          .multiply(Affine2D.translate(-origin.$1, -origin.$2));
    }
    return attrTf.multiply(cssM);
  }

  bool _hasAnimatedCssTransform(_InheritedStyle style, _SvgContext ctx) {
    for (final _CssAnimationSpec spec in _parseCssAnimations(style)) {
      if (!spec.infinite &&
          spec.iterationCount <= 0.0 &&
          !spec.fillForwards &&
          !spec.fillBackwards) {
        continue;
      }
      final List<_CssKeyframeStop>? stops = ctx.cssKeyframes[spec.name];
      if (stops == null) continue;
      if (stops.any(
          (_CssKeyframeStop s) => s.declarations.containsKey('transform'))) {
        return true;
      }
    }
    return false;
  }

  /// Creates an initial transparent fill or stroke paint on [node] so animating
  /// `fill` or `stroke` starting from `none` transitions smoothly.
  static int? _ensureAnimatedPaint(
    IrNode node,
    _InheritedStyle style, {
    required bool isFill,
    required _SvgContext ctx,
  }) {
    if (node.kind == NodeKind.shape) {
      final int paintId = ctx.doc.paints.length;
      if (isFill) {
        ctx.doc.paints.add(
          IrPaint(
            style: CodecPaintStyle.fill,
            color: 0x00000000,
            opacity: style.fillOpacity,
          ),
        );
      } else {
        ctx.doc.paints.add(
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0x00000000,
            opacity: style.strokeOpacity,
            strokeWidth: style.strokeWidth,
            strokeCap: style.strokeCap,
            strokeJoin: style.strokeJoin,
            miterLimit: style.strokeMiterLimit,
            dashArray: style.dashArray,
            dashOffset: style.dashOffset,
          ),
        );
      }
      final List<String> order = _parsePaintOrder(style.paintOrder);
      final bool fillFirst = order.indexOf('fill') <= order.indexOf('stroke');
      if (isFill && fillFirst) {
        node.paintIds.insert(0, paintId);
      } else if (!isFill && !fillFirst) {
        node.paintIds.insert(0, paintId);
      } else {
        node.paintIds.add(paintId);
      }
      return paintId;
    }
    if (node.kind == NodeKind.text && node.textConfigId != null) {
      final IrTextConfig cfg = ctx.doc.textConfigs[node.textConfigId!];
      final int paintId = ctx.doc.paints.length;
      if (isFill) {
        ctx.doc.paints.add(
          IrPaint(
            style: CodecPaintStyle.fill,
            color: 0x00000000,
            opacity: style.fillOpacity,
          ),
        );
        cfg.fillPaintId = paintId;
      } else {
        ctx.doc.paints.add(
          IrPaint(
            style: CodecPaintStyle.stroke,
            color: 0x00000000,
            opacity: style.strokeOpacity,
            strokeWidth: style.strokeWidth,
            strokeCap: style.strokeCap,
            strokeJoin: style.strokeJoin,
            miterLimit: style.strokeMiterLimit,
            dashArray: style.dashArray,
            dashOffset: style.dashOffset,
          ),
        );
        cfg.strokePaintId = paintId;
      }
      return paintId;
    }
    return null;
  }

  /// Builds timed stops `(offsetInCycle, rawValue, timingForOutgoingSegment)`
  /// for one CSS animation cycle (handling `normal`, `reverse`, `alternate`,
  /// `alternate-reverse`, per-keyframe `animation-timing-function`, fractional
  /// and zero `animation-iteration-count`, and implicit `0%`/`100%` endpoint
  /// synthesis from [baseRawValue]).
  static ({
    List<({double offset, String value, _CssTiming timing})> stops,
    double cycleDurF,
    double activeDurF,
    bool isAlternating,
  }) _buildCssPropCycle(
    List<_CssKeyframeStop> rawStops,
    String prop,
    String? baseRawValue,
    _CssAnimationSpec spec,
    double durF,
  ) {
    // Extract stops that specify `prop`, preserving per-stop timing overrides.
    final List<({double offset, String value, _CssTiming timing})> base =
        <({double offset, String value, _CssTiming timing})>[];
    for (final _CssKeyframeStop s in rawStops) {
      final String? v = s.declarations[prop];
      if (v != null) {
        final _CssTiming t =
            s.declarations.containsKey('animation-timing-function')
                ? _parseCssTimingFunction(
                    s.declarations['animation-timing-function'])
                : spec.timing;
        base.add((offset: s.offset, value: v, timing: t));
      }
    }
    if (base.isEmpty) {
      return (
        stops: const <({double offset, String value, _CssTiming timing})>[],
        cycleDurF: durF,
        activeDurF: durF,
        isAlternating: false,
      );
    }

    // Synthesize missing 0% / 100% endpoints from underlying computed style
    // (CSS Animations Level 1 §4.2).
    if (base.first.offset > 1e-4 && baseRawValue != null) {
      base.insert(0, (offset: 0.0, value: baseRawValue, timing: spec.timing));
    }
    if (base.last.offset < 1.0 - 1e-4 && baseRawValue != null) {
      base.add((offset: 1.0, value: baseRawValue, timing: spec.timing));
    }
    if (base.length < 2) {
      return (
        stops: const <({double offset, String value, _CssTiming timing})>[],
        cycleDurF: durF,
        activeDurF: durF,
        isAlternating: false,
      );
    }

    List<({double offset, String value, _CssTiming timing})> reversedOf(
      List<({double offset, String value, _CssTiming timing})> src,
    ) {
      final int n = src.length;
      final List<({double offset, String value, _CssTiming timing})> rev =
          <({double offset, String value, _CssTiming timing})>[];
      for (int i = n - 1; i >= 0; i--) {
        // Outgoing segment from rev[k] (= src[i]) to rev[k+1] (= src[i-1])
        // traverses original segment src[i-1] -> src[i] backwards.
        final _CssTiming segTiming =
            i > 0 ? src[i - 1].timing.reversed() : const _CssTiming.linear();
        rev.add((
          offset: 1.0 - src[i].offset,
          value: src[i].value,
          timing: segTiming,
        ));
      }
      return rev;
    }

    if (spec.infinite) {
      switch (spec.direction) {
        case _CssAnimDirection.normal:
          return (
            stops: base,
            cycleDurF: durF,
            activeDurF: durF,
            isAlternating: false,
          );
        case _CssAnimDirection.reverse:
          return (
            stops: reversedOf(base),
            cycleDurF: durF,
            activeDurF: durF,
            isAlternating: false,
          );
        case _CssAnimDirection.alternate:
        case _CssAnimDirection.alternateReverse:
          final List<({double offset, String value, _CssTiming timing})>
              firstHalf = spec.direction == _CssAnimDirection.alternate
                  ? base
                  : reversedOf(base);
          final List<({double offset, String value, _CssTiming timing})>
              secondHalf = spec.direction == _CssAnimDirection.alternate
                  ? reversedOf(base)
                  : base;
          final List<({double offset, String value, _CssTiming timing})>
              pingPong = <({double offset, String value, _CssTiming timing})>[
            for (int i = 0; i < firstHalf.length; i++)
              (
                offset: firstHalf[i].offset * 0.5,
                value: firstHalf[i].value,
                timing: i == firstHalf.length - 1
                    ? secondHalf.first.timing
                    : firstHalf[i].timing,
              ),
            for (int i = 1; i < secondHalf.length; i++)
              (
                offset: 0.5 + secondHalf[i].offset * 0.5,
                value: secondHalf[i].value,
                timing: secondHalf[i].timing,
              ),
          ];
          return (
            stops: pingPong,
            cycleDurF: durF * 2.0,
            activeDurF: durF * 2.0,
            isAlternating: true,
          );
      }
    }

    // Zero iteration count: single initial stop (0% or 100% when reversed).
    if (spec.iterationCount <= 0.0) {
      final bool isRev = spec.direction == _CssAnimDirection.reverse ||
          spec.direction == _CssAnimDirection.alternateReverse;
      final ({double offset, String value, _CssTiming timing}) initStop =
          isRev ? reversedOf(base).first : base.first;
      return (
        stops: <({double offset, String value, _CssTiming timing})>[
          (
            offset: 0.0,
            value: initStop.value,
            timing: const _CssTiming.linear()
          ),
        ],
        cycleDurF: 0.0,
        activeDurF: 0.0,
        isAlternating: false,
      );
    }

    // Finite iteration count (including fractional counts like 0.5 or 1.5):
    // unroll ceil(iterationCount) full iterations and record exact `activeDurF`
    // so keyframe expansion truncates and interpolates the terminal stop cleanly.
    final int reps = math.max(1, spec.iterationCount.ceil());
    final List<({double offset, String value, _CssTiming timing})> unrolled =
        <({double offset, String value, _CssTiming timing})>[];
    for (int iter = 0; iter < reps; iter++) {
      final bool isRev = switch (spec.direction) {
        _CssAnimDirection.normal => false,
        _CssAnimDirection.reverse => true,
        _CssAnimDirection.alternate => iter.isOdd,
        _CssAnimDirection.alternateReverse => iter.isEven,
      };
      final List<({double offset, String value, _CssTiming timing})> seq =
          isRev ? reversedOf(base) : base;
      for (int i = 0; i < seq.length; i++) {
        final double off = (iter + seq[i].offset) / reps;
        if (iter > 0 && i == 0 && unrolled.isNotEmpty) {
          if (unrolled.last.value == seq[i].value) {
            unrolled[unrolled.length - 1] = (
              offset: unrolled.last.offset,
              value: unrolled.last.value,
              timing: seq[i].timing,
            );
            continue;
          }
          // Instant jump between non-matching endpoints across iterations
          unrolled.add((
            offset: (iter + 1e-5) / reps,
            value: seq[i].value,
            timing: seq[i].timing,
          ));
          continue;
        }
        unrolled.add((offset: off, value: seq[i].value, timing: seq[i].timing));
      }
    }
    return (
      stops: unrolled,
      cycleDurF: durF * reps,
      activeDurF: durF * spec.iterationCount,
      isAlternating: false,
    );
  }

  /// Expands any CSS `steps(...)` / `step-start` / `step-end` segments into
  /// discrete `InterpolationMode.hold` keyframes and truncates finite tracks
  /// to [truncateEndFrame] (for fractional `animation-iteration-count`).
  static List<IrKeyframe> _finalizeCssKeyframes(
    List<IrKeyframe> rawKfs,
    List<_CssTiming> timings, {
    double? truncateEndFrame,
  }) {
    if (rawKfs.isEmpty) return rawKfs;
    final List<IrKeyframe> expanded = <IrKeyframe>[];
    for (int i = 0; i < rawKfs.length; i++) {
      final IrKeyframe cur = rawKfs[i];
      if (i == rawKfs.length - 1) {
        // Append final stop unless the previous step segment already placed a
        // keyframe at the exact same frame with the same value.
        if (expanded.isEmpty ||
            (expanded.last.frame - cur.frame).abs() > 1e-4 ||
            _keyframesDiffer(expanded.last, cur)) {
          expanded.add(_cloneKeyframe(cur, cur.frame));
        }
        break;
      }
      final IrKeyframe next = rawKfs[i + 1];
      final _CssTiming timing =
          i < timings.length ? timings[i] : const _CssTiming.linear();
      if (!timing.isSteps) {
        if (expanded.isNotEmpty &&
            (expanded.last.frame - cur.frame).abs() < 1e-4 &&
            !_keyframesDiffer(expanded.last, cur)) {
          expanded.last.interpolation = cur.interpolation;
          expanded.last.easingX1 = cur.easingX1;
          expanded.last.easingY1 = cur.easingY1;
          expanded.last.easingX2 = cur.easingX2;
          expanded.last.easingY2 = cur.easingY2;
        } else {
          expanded.add(_cloneKeyframe(cur, cur.frame));
        }
        continue;
      }

      // Expand `steps(n, pos)` across `[cur.frame, next.frame]` using hold kfs.
      final int n = math.max(1, timing.steps!);
      final _CssStepPosition pos = timing.stepPos!;
      final double t0 = cur.frame;
      final double dt = next.frame - t0;
      for (int k = 0; k < n; k++) {
        final double stepFrame = t0 + (k / n) * dt;
        final double p = switch (pos) {
          _CssStepPosition.jumpEnd => k / n,
          _CssStepPosition.jumpStart => (k + 1) / n,
          _CssStepPosition.jumpBoth => (k + 1) / (n + 1),
          _CssStepPosition.jumpNone => n > 1 ? k / (n - 1) : 0.0,
        };
        final IrKeyframe stepKf = _lerpKeyframeValue(
          cur,
          next,
          p,
          stepFrame,
          interpolation: InterpolationMode.hold,
        );
        if (k == 0 &&
            expanded.isNotEmpty &&
            (expanded.last.frame - stepFrame).abs() < 1e-4) {
          expanded[expanded.length - 1] = stepKf;
        } else {
          expanded.add(stepKf);
        }
      }
    }

    if (truncateEndFrame == null || expanded.length < 2) {
      return expanded;
    }
    if (expanded.last.frame <= truncateEndFrame + 1e-3) {
      return expanded;
    }

    // Truncate keyframes at `truncateEndFrame`, interpolating the terminal stop.
    final List<IrKeyframe> cut = <IrKeyframe>[];
    for (int i = 0; i < expanded.length; i++) {
      final IrKeyframe kf = expanded[i];
      if (kf.frame <= truncateEndFrame + 1e-3) {
        cut.add(kf);
      } else {
        if (cut.isNotEmpty && cut.last.frame < truncateEndFrame - 1e-3) {
          cut.add(_interpolateKeyframe(cut.last, kf, truncateEndFrame));
        }
        break;
      }
    }
    return cut;
  }

  /// Extracts an SVG path data string from a CSS `d` value such as
  /// `path('M...')`, `path("M...")`, `path(evenodd, 'M...')`, or bare SVG
  /// `d` attribute commands using `package:csslib`'s AST parser. Returns `null`
  /// for `none`, empty, or unrecognized values.
  static String? _extractCssPathData(String raw) {
    final String s = raw.trim();
    if (s.isEmpty || s.toLowerCase() == 'none') return null;
    if (s.startsWith('M') || s.startsWith('m')) {
      return s;
    }
    try {
      final List<css_parser.Message> errors = <css_parser.Message>[];
      final css.StyleSheet sheet = css_parser.parse(
        '* { d: $s; }',
        errors: errors,
        options: _cssOptions,
      );
      final _CssPathFunctionVisitor visitor = _CssPathFunctionVisitor();
      for (final css.TreeNode node in sheet.topLevels) {
        if (node is css.RuleSet) {
          for (final css.TreeNode d in node.declarationGroup.declarations) {
            if (d is css.Declaration && d.expression != null) {
              d.expression!.visit(visitor);
              if (visitor.pathData != null) return visitor.pathData;
            }
          }
        }
      }
    } on Object {
      // Guard against unhandled csslib 1.0.2 parser errors on malformed values.
      return null;
    }
    return null;
  }

  /// Lowers CSS `animation` / `@keyframes` declarations on [el] into IR tracks
  /// (`H-SVG-4`).
  void _attachCssAnimations(
    XmlElement el,
    _InheritedStyle style,
    IrNode node,
    int? geomId,
    int? fillPaintId,
    int? strokePaintId,
    _SvgContext ctx,
  ) {
    final List<_CssAnimationSpec> specs = _parseCssAnimations(style);
    if (specs.isEmpty) return;

    // Determine whether any matching CSS animation on this element animates
    // `transform`; only apply `transform-origin` pivot to the node transform
    // when CSS transform tracks will drive it.
    final bool hasAnimatedCssTransform = _hasAnimatedCssTransform(style, ctx);

    if (hasAnimatedCssTransform && style.transformOrigin != null) {
      final IrGeometry? geom =
          geomId != null ? ctx.doc.geometries[geomId] : null;
      final (double, double)? origin =
          _resolveTransformOrigin(style, geom, ctx);
      if (origin != null) {
        node.transform.anchorX = origin.$1;
        node.transform.anchorY = origin.$2;
        node.transform.posX += origin.$1;
        node.transform.posY += origin.$2;
      }
    }

    String colorToCssHex(int argb) {
      final int a = (argb >>> 24) & 0xFF;
      final int r = (argb >>> 16) & 0xFF;
      final int g = (argb >>> 8) & 0xFF;
      final int b = argb & 0xFF;
      return '#${r.toRadixString(16).padLeft(2, '0')}'
          '${g.toRadixString(16).padLeft(2, '0')}'
          '${b.toRadixString(16).padLeft(2, '0')}'
          '${a.toRadixString(16).padLeft(2, '0')}';
    }

    int? curFillPaintId = fillPaintId;
    int? curStrokePaintId = strokePaintId;

    for (final _CssAnimationSpec spec in specs) {
      final List<_CssKeyframeStop>? rawStops = ctx.cssKeyframes[spec.name];
      if (rawStops == null || rawStops.isEmpty) continue;
      final List<_CssKeyframeStop> stops = <_CssKeyframeStop>[
        for (final _CssKeyframeStop s in rawStops)
          _CssKeyframeStop(
            s.offset,
            <String, String>{
              for (final MapEntry<String, String> e in s.declarations.entries)
                e.key: e.value.contains('var(')
                    ? _resolveCssVars(e.value, style.customProps)
                    : e.value,
            },
          ),
      ];

      final Set<String> props = <String>{};
      for (final _CssKeyframeStop s in stops) {
        props.addAll(s.declarations.keys);
      }

      final double beginF = spec.delaySec * ctx.fps;
      final double durF = spec.durSec * ctx.fps;
      final bool isInfinite = spec.infinite;
      final bool isZeroIter = !isInfinite && spec.iterationCount <= 0.0;
      if (isZeroIter && !spec.fillForwards && !spec.fillBackwards) continue;
      if (spec.paused && beginF > 1e-3 && !spec.fillBackwards) continue;

      void addCssTrack(
        IrTrack track,
        double cycleDurF,
        double activeDurF,
        IrKeyframe baseKf,
      ) {
        if (track.keyframes.isEmpty) return;

        // Zero iteration count (`animation-iteration-count: 0`)
        if (isZeroIter) {
          final IrKeyframe initKf = _cloneKeyframe(track.keyframes.first, 0.0)
            ..interpolation = InterpolationMode.hold;
          final List<IrKeyframe> zKfs = <IrKeyframe>[];
          if (beginF > 1e-3) {
            if (spec.fillBackwards && spec.fillForwards) {
              zKfs.add(initKf);
            } else if (spec.fillBackwards) {
              zKfs.add(initKf);
              zKfs.add(
                _cloneKeyframe(baseKf, beginF)
                  ..interpolation = InterpolationMode.hold,
              );
            } else if (spec.fillForwards) {
              zKfs.add(
                _cloneKeyframe(baseKf, 0.0)
                  ..interpolation = InterpolationMode.hold,
              );
              zKfs.add(
                _cloneKeyframe(initKf, beginF)
                  ..interpolation = InterpolationMode.hold,
              );
            }
          } else if (spec.fillForwards) {
            zKfs.add(initKf);
          }
          if (zKfs.isEmpty) return;
          track.keyframes
            ..clear()
            ..addAll(zKfs);
          ctx.anim.tracks.add(track);
          ctx.trackMeta[track] = _SmilTrackMeta(
            beginF,
            0.0,
            endFrame: beginF > 1e-3 ? beginF : 0.0,
            freeze: true,
          );
          ctx.nonRepeatingTracks.add(track);
          return;
        }

        // `animation-play-state: paused` -> sample static frame at t = 0
        if (spec.paused) {
          IrKeyframe pausedKf;
          if (beginF < -1e-3 && isInfinite && cycleDurF > 1e-3) {
            // Wrap negative delay into one repeating cycle `[beginF, beginF + cycleDurF]`.
            final double wrapped = ((-beginF) % cycleDurF) + beginF;
            pausedKf = _sampleKeyframesAt(track.keyframes, wrapped);
          } else {
            pausedKf = _sampleKeyframesAt(track.keyframes, 0.0);
          }
          pausedKf.frame = 0.0;
          pausedKf.interpolation = InterpolationMode.hold;
          track.keyframes
            ..clear()
            ..add(pausedKf);
          ctx.anim.tracks.add(track);
          ctx.trackMeta[track] = const _SmilTrackMeta(
            0.0,
            0.0,
            endFrame: 0.0,
            freeze: true,
          );
          ctx.nonRepeatingTracks.add(track);
          return;
        }

        // Positive delay + fill-mode: none|forwards -> hold base value during [0, beginF)
        if (beginF > 1e-3 &&
            !spec.fillBackwards &&
            track.keyframes.isNotEmpty) {
          final IrKeyframe holdStart = _cloneKeyframe(baseKf, 0.0)
            ..interpolation = InterpolationMode.hold;
          track.keyframes.insert(0, holdStart);
        }
        ctx.anim.tracks.add(track);
        ctx.trackMeta[track] = _SmilTrackMeta(
          beginF,
          cycleDurF,
          endFrame: !isInfinite ? beginF + activeDurF : null,
          freeze: spec.fillForwards,
          revertBase: !isInfinite && !spec.fillForwards ? baseKf : null,
        );
        if (!isInfinite) {
          ctx.nonRepeatingTracks.add(track);
        }
      }

      for (final String prop in props) {
        if (prop == 'animation-timing-function') continue;

        if (prop == 'transform') {
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            style.transform ?? 'none',
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          node.transform.affineMatrix = null;
          _emitCssTransformTracks(
            cycle.stops,
            node,
            beginF,
            cycle.cycleDurF,
            cycle.activeDurF,
            !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
            addCssTrack,
          );
        } else if (prop == 'opacity') {
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            style.opacity.toString(),
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          final List<IrKeyframe> rawKfs = <IrKeyframe>[
            for (final s in cycle.stops)
              _makeCssKeyframe(
                frame: beginF + s.offset * cycle.cycleDurF,
                valueType: KeyframeValueType.scalar,
                timing: s.timing,
                scalarValue: _parseOpacityValue(s.value, 1.0),
              ),
          ];
          final List<IrKeyframe> kfs = _finalizeCssKeyframes(
            rawKfs,
            <_CssTiming>[for (final s in cycle.stops) s.timing],
            truncateEndFrame:
                !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
          );
          addCssTrack(
            IrTrack(
              targetKind: TrackTargetKind.node,
              targetId: node.id,
              property: AnimatedProperty.opacity,
              valueType: KeyframeValueType.scalar,
              keyframes: kfs,
            ),
            cycle.cycleDurF,
            cycle.activeDurF,
            IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.scalar,
              scalarValue: style.opacity,
            ),
          );
        } else if (prop == 'fill' || prop == 'stroke') {
          int? targetPaint = prop == 'fill' ? curFillPaintId : curStrokePaintId;
          if (targetPaint == null) {
            targetPaint = _ensureAnimatedPaint(
              node,
              style,
              isFill: prop == 'fill',
              ctx: ctx,
            );
            if (prop == 'fill') {
              curFillPaintId = targetPaint;
            } else {
              curStrokePaintId = targetPaint;
            }
          }
          if (targetPaint == null) continue;
          final int baseColor = ctx.doc.paints[targetPaint].color;
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            colorToCssHex(baseColor),
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          final List<IrKeyframe> rawKfs = <IrKeyframe>[
            for (final s in cycle.stops)
              _makeCssKeyframe(
                frame: beginF + s.offset * cycle.cycleDurF,
                valueType: KeyframeValueType.color,
                timing: s.timing,
                colorValue: s.value.trim().toLowerCase() == 'none'
                    ? 0x00000000
                    : (_resolveCssColorValue(s.value, style.color) ??
                        0xFF000000),
              ),
          ];
          final List<IrKeyframe> kfs = _finalizeCssKeyframes(
            rawKfs,
            <_CssTiming>[for (final s in cycle.stops) s.timing],
            truncateEndFrame:
                !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
          );
          addCssTrack(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: targetPaint,
              property: AnimatedProperty.color,
              valueType: KeyframeValueType.color,
              keyframes: kfs,
            ),
            cycle.cycleDurF,
            cycle.activeDurF,
            IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.color,
              colorValue: baseColor,
            ),
          );
        } else if (prop == 'fill-opacity' && curFillPaintId != null) {
          final double baseVal = ctx.doc.paints[curFillPaintId].opacity;
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            baseVal.toString(),
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          final List<IrKeyframe> rawKfs = <IrKeyframe>[
            for (final s in cycle.stops)
              _makeCssKeyframe(
                frame: beginF + s.offset * cycle.cycleDurF,
                valueType: KeyframeValueType.scalar,
                timing: s.timing,
                scalarValue: _parseOpacityValue(s.value, 1.0),
              ),
          ];
          final List<IrKeyframe> kfs = _finalizeCssKeyframes(
            rawKfs,
            <_CssTiming>[for (final s in cycle.stops) s.timing],
            truncateEndFrame:
                !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
          );
          addCssTrack(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: curFillPaintId,
              property: AnimatedProperty.opacity,
              valueType: KeyframeValueType.scalar,
              keyframes: kfs,
            ),
            cycle.cycleDurF,
            cycle.activeDurF,
            IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.scalar,
              scalarValue: baseVal,
            ),
          );
        } else if (prop == 'stroke-opacity' && curStrokePaintId != null) {
          final double baseVal = ctx.doc.paints[curStrokePaintId].opacity;
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            baseVal.toString(),
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          final List<IrKeyframe> rawKfs = <IrKeyframe>[
            for (final s in cycle.stops)
              _makeCssKeyframe(
                frame: beginF + s.offset * cycle.cycleDurF,
                valueType: KeyframeValueType.scalar,
                timing: s.timing,
                scalarValue: _parseOpacityValue(s.value, 1.0),
              ),
          ];
          final List<IrKeyframe> kfs = _finalizeCssKeyframes(
            rawKfs,
            <_CssTiming>[for (final s in cycle.stops) s.timing],
            truncateEndFrame:
                !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
          );
          addCssTrack(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: curStrokePaintId,
              property: AnimatedProperty.opacity,
              valueType: KeyframeValueType.scalar,
              keyframes: kfs,
            ),
            cycle.cycleDurF,
            cycle.activeDurF,
            IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.scalar,
              scalarValue: baseVal,
            ),
          );
        } else if (prop == 'stroke-width' && curStrokePaintId != null) {
          final double baseVal = ctx.doc.paints[curStrokePaintId].strokeWidth;
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            baseVal.toString(),
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          final List<IrKeyframe> rawKfs = <IrKeyframe>[
            for (final s in cycle.stops)
              _makeCssKeyframe(
                frame: beginF + s.offset * cycle.cycleDurF,
                valueType: KeyframeValueType.scalar,
                timing: s.timing,
                scalarValue: _parseLength(s.value) ?? 1.0,
              ),
          ];
          final List<IrKeyframe> kfs = _finalizeCssKeyframes(
            rawKfs,
            <_CssTiming>[for (final s in cycle.stops) s.timing],
            truncateEndFrame:
                !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
          );
          addCssTrack(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: curStrokePaintId,
              property: AnimatedProperty.strokeWidth,
              valueType: KeyframeValueType.scalar,
              keyframes: kfs,
            ),
            cycle.cycleDurF,
            cycle.activeDurF,
            IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.scalar,
              scalarValue: baseVal,
            ),
          );
        } else if (prop == 'stroke-dashoffset' && curStrokePaintId != null) {
          final double baseVal = ctx.doc.paints[curStrokePaintId].dashOffset;
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            baseVal.toString(),
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          final List<IrKeyframe> rawKfs = <IrKeyframe>[
            for (final s in cycle.stops)
              _makeCssKeyframe(
                frame: beginF + s.offset * cycle.cycleDurF,
                valueType: KeyframeValueType.scalar,
                timing: s.timing,
                scalarValue: _parseLength(s.value) ?? 0.0,
              ),
          ];
          final List<IrKeyframe> kfs = _finalizeCssKeyframes(
            rawKfs,
            <_CssTiming>[for (final s in cycle.stops) s.timing],
            truncateEndFrame:
                !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
          );
          addCssTrack(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: curStrokePaintId,
              property: AnimatedProperty.dashOffset,
              valueType: KeyframeValueType.scalar,
              keyframes: kfs,
            ),
            cycle.cycleDurF,
            cycle.activeDurF,
            IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.scalar,
              scalarValue: baseVal,
            ),
          );
        } else if (prop == 'stroke-dasharray' && curStrokePaintId != null) {
          final List<double>? baseDash =
              ctx.doc.paints[curStrokePaintId].dashArray;
          final String? baseDashRaw = baseDash != null && baseDash.isNotEmpty
              ? baseDash.join(' ')
              : null;
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            baseDashRaw,
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          final List<List<double>> arrays = _harmonizeDashArrays(
            <String>[for (final s in cycle.stops) s.value],
          );
          final List<IrKeyframe> rawKfs = <IrKeyframe>[
            for (int i = 0; i < cycle.stops.length; i++)
              _makeCssKeyframe(
                frame: beginF + cycle.stops[i].offset * cycle.cycleDurF,
                valueType: KeyframeValueType.floatList,
                timing: cycle.stops[i].timing,
                floatListValue: arrays[i],
              ),
          ];
          final List<IrKeyframe> kfs = _finalizeCssKeyframes(
            rawKfs,
            <_CssTiming>[for (final s in cycle.stops) s.timing],
            truncateEndFrame:
                !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
          );
          addCssTrack(
            IrTrack(
              targetKind: TrackTargetKind.paint,
              targetId: curStrokePaintId,
              property: AnimatedProperty.dashArray,
              valueType: KeyframeValueType.floatList,
              keyframes: kfs,
            ),
            cycle.cycleDurF,
            cycle.activeDurF,
            IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.floatList,
              floatListValue: baseDash ?? arrays.first,
            ),
          );
        } else if (prop == 'd' && geomId != null) {
          final String basePathStr = style.pathData != null
              ? (style.pathData!.trim().toLowerCase() == 'none'
                  ? ''
                  : (_extractCssPathData(style.pathData!) ??
                      el.getAttribute('d') ??
                      ''))
              : (el.getAttribute('d') ?? '');
          final cycle = _buildCssPropCycle(
            stops,
            prop,
            basePathStr.isNotEmpty ? basePathStr : null,
            spec,
            durF,
          );
          if (cycle.stops.isEmpty || (!isZeroIter && cycle.stops.length < 2)) {
            continue;
          }
          final List<(List<int>, List<double>)> parsedStops =
              <(List<int>, List<double>)>[];
          bool allValid = true;
          for (final s in cycle.stops) {
            final String? pathStr = _extractCssPathData(s.value);
            if (pathStr == null) {
              allValid = false;
              break;
            }
            final (List<int> v, List<double> c) = parseSvgPathData(pathStr);
            if (v.isEmpty || c.isEmpty) {
              allValid = false;
              break;
            }
            parsedStops.add((v, c));
          }
          if (!allValid || parsedStops.isEmpty) continue;

          final IrGeometry g = ctx.doc.geometries[geomId];
          final bool hasBaseGeom =
              g.verbs.isNotEmpty && g.coordinates.isNotEmpty;
          final List<(List<int>, List<double>)> shapesToHarmonize =
              <(List<int>, List<double>)>[
            if (hasBaseGeom) (g.verbs, g.coordinates),
            ...parsedStops,
          ];
          final (List<int> uVerbs, List<List<double>> uCoords) =
              harmonizeMorphPaths(shapesToHarmonize);
          if (uVerbs.isEmpty || uCoords.isEmpty) continue;

          final List<double> baseCoords = List<double>.of(uCoords.first);
          final List<List<double>> stopCoords =
              hasBaseGeom ? uCoords.sublist(1) : uCoords;
          if (stopCoords.length != cycle.stops.length) continue;

          g.kind = GeometryKind.morphPath;
          g.verbs = uVerbs;
          g.coordinates = List<double>.of(baseCoords);

          final List<IrKeyframe> rawKfs = <IrKeyframe>[
            for (int i = 0; i < cycle.stops.length; i++)
              _makeCssKeyframe(
                frame: beginF + cycle.stops[i].offset * cycle.cycleDurF,
                valueType: KeyframeValueType.floatList,
                timing: cycle.stops[i].timing,
                floatListValue: stopCoords[i],
              ),
          ];
          final List<IrKeyframe> kfs = _finalizeCssKeyframes(
            rawKfs,
            <_CssTiming>[for (final s in cycle.stops) s.timing],
            truncateEndFrame:
                !isInfinite && !isZeroIter ? beginF + cycle.activeDurF : null,
          );
          addCssTrack(
            IrTrack(
              targetKind: TrackTargetKind.geometry,
              targetId: geomId,
              property: AnimatedProperty.pathVertices,
              valueType: KeyframeValueType.floatList,
              keyframes: kfs,
            ),
            cycle.cycleDurF,
            cycle.activeDurF,
            IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.floatList,
              floatListValue: List<double>.of(baseCoords),
            ),
          );
        }
      }
    }
  }

  void _emitCssTransformTracks(
    List<({double offset, String value, _CssTiming timing})> propStops,
    IrNode node,
    double beginF,
    double cycleDurF,
    double activeDurF,
    double? truncateEndFrame,
    void Function(IrTrack, double, double, IrKeyframe) addTrack,
  ) {
    final List<
        ({
          double offset,
          _CssTiming timing,
          double? rot,
          double? tx,
          double? ty,
          double? sx,
          double? sy,
          double? skewX,
          double? skewY,
        })> parsed = <({
      double offset,
      _CssTiming timing,
      double? rot,
      double? tx,
      double? ty,
      double? sx,
      double? sy,
      double? skewX,
      double? skewY,
    })>[];
    bool hasRot = false,
        hasTrans = false,
        hasScale = false,
        hasSkewX = false,
        hasSkewY = false;

    double parseAngleRad(String body, double val) => _parseAngleRad(body, val);

    final RegExp fnRe = RegExp(r'([a-zA-Z0-9]+)\s*\(([^)]*)\)');
    for (final s in propStops) {
      double? rot, tx, ty, sx, sy, skewX, skewY;
      for (final RegExpMatch m in fnRe.allMatches(s.value)) {
        final String fn = m.group(1)!.toLowerCase();
        final String body = m.group(2)!;
        final List<double> nums = _parseNumberList(body);
        switch (fn) {
          case 'rotate':
          case 'rotatez':
            if (nums.isNotEmpty) {
              rot = parseAngleRad(body, nums[0]);
              hasRot = true;
            }
          case 'translate':
          case 'translate3d':
            tx = nums.isNotEmpty ? nums[0] : 0.0;
            ty = nums.length > 1 ? nums[1] : 0.0;
            hasTrans = true;
          case 'translatex':
            tx = nums.isNotEmpty ? nums[0] : 0.0;
            ty ??= 0.0;
            hasTrans = true;
          case 'translatey':
            tx ??= 0.0;
            ty = nums.isNotEmpty ? nums[0] : 0.0;
            hasTrans = true;
          case 'scale':
            sx = nums.isNotEmpty ? nums[0] : 1.0;
            sy = nums.length > 1 ? nums[1] : sx;
            hasScale = true;
          case 'scale3d':
            sx = nums.isNotEmpty ? nums[0] : 1.0;
            sy = nums.length > 1 ? nums[1] : 1.0;
            hasScale = true;
          case 'scalex':
            sx = nums.isNotEmpty ? nums[0] : 1.0;
            sy ??= 1.0;
            hasScale = true;
          case 'scaley':
            sx ??= 1.0;
            sy = nums.isNotEmpty ? nums[0] : 1.0;
            hasScale = true;
          case 'skewx':
            if (nums.isNotEmpty) {
              skewX = parseAngleRad(body, nums[0]);
              hasSkewX = true;
            }
          case 'skewy':
            if (nums.isNotEmpty) {
              skewY = parseAngleRad(body, nums[0]);
              hasSkewY = true;
            }
          case 'skew':
            final List<String> parts = body.split(',');
            if (parts.isNotEmpty) {
              final List<double> n0 = _parseNumberList(parts[0]);
              if (n0.isNotEmpty) {
                skewX = parseAngleRad(parts[0], n0[0]);
                hasSkewX = true;
              }
            }
            if (parts.length > 1) {
              final List<double> n1 = _parseNumberList(parts[1]);
              if (n1.isNotEmpty) {
                final double ay = parseAngleRad(parts[1], n1[0]);
                skewY = ay;
                if (ay.abs() > 1e-6) hasSkewY = true;
              }
            }
        }
      }
      parsed.add((
        offset: s.offset,
        timing: s.timing,
        rot: rot,
        tx: tx,
        ty: ty,
        sx: sx,
        sy: sy,
        skewX: skewX,
        skewY: skewY,
      ));
    }

    final List<_CssTiming> timings = <_CssTiming>[
      for (final p in parsed) p.timing,
    ];

    // Exact QR decomposition when both `skewX` and `skewY` are animated
    // together (e.g. `skew(ax, ay)`) without conflicting explicit rotate/scale:
    // [[1, tan(ax)], [tan(ay), 1]] == R(ay) * SkewX(atan(c'/d')) * Scale(sx, d').
    if (hasSkewX && hasSkewY && !hasRot && !hasScale) {
      final List<IrKeyframe> rotKfs = <IrKeyframe>[];
      final List<IrKeyframe> skewKfs = <IrKeyframe>[];
      final List<IrKeyframe> scaleKfs = <IrKeyframe>[];
      for (final p in parsed) {
        final double ax = p.skewX ?? 0.0;
        final double ay = p.skewY ?? 0.0;
        final double tanX = math.tan(ax);
        final double tanY = math.tan(ay);
        final double cosY = math.cos(ay);
        final double sinY = math.sin(ay);
        final double sxVal = math.sqrt(1.0 + tanY * tanY);
        final double cPrime = tanX * cosY + sinY;
        final double dPrime = cosY - tanX * sinY;
        final double skewVal =
            dPrime.abs() > 1e-6 ? math.atan(cPrime / dPrime) : 0.0;
        final double f = beginF + p.offset * cycleDurF;
        rotKfs.add(
          _makeCssKeyframe(
            frame: f,
            valueType: KeyframeValueType.scalar,
            timing: p.timing,
            scalarValue: ay,
          ),
        );
        skewKfs.add(
          _makeCssKeyframe(
            frame: f,
            valueType: KeyframeValueType.scalar,
            timing: p.timing,
            scalarValue: skewVal,
          ),
        );
        scaleKfs.add(
          _makeCssKeyframe(
            frame: f,
            valueType: KeyframeValueType.vec2,
            timing: p.timing,
            vec2X: sxVal,
            vec2Y: dPrime,
          ),
        );
      }
      addTrack(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.rotation,
          valueType: KeyframeValueType.scalar,
          keyframes: _finalizeCssKeyframes(
            rotKfs,
            timings,
            truncateEndFrame: truncateEndFrame,
          ),
        ),
        cycleDurF,
        activeDurF,
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.scalar,
          scalarValue: node.transform.rotation,
        ),
      );
      addTrack(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.skew,
          valueType: KeyframeValueType.scalar,
          keyframes: _finalizeCssKeyframes(
            skewKfs,
            timings,
            truncateEndFrame: truncateEndFrame,
          ),
        ),
        cycleDurF,
        activeDurF,
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.scalar,
          scalarValue: node.transform.skew,
        ),
      );
      addTrack(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.scale,
          valueType: KeyframeValueType.vec2,
          keyframes: _finalizeCssKeyframes(
            scaleKfs,
            timings,
            truncateEndFrame: truncateEndFrame,
          ),
        ),
        cycleDurF,
        activeDurF,
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.vec2,
          vec2X: node.transform.scaleX,
          vec2Y: node.transform.scaleY,
        ),
      );
      hasSkewX = false;
      hasSkewY = false;
    }

    if (hasRot) {
      addTrack(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.rotation,
          valueType: KeyframeValueType.scalar,
          keyframes: _finalizeCssKeyframes(
            <IrKeyframe>[
              for (final p in parsed)
                _makeCssKeyframe(
                  frame: beginF + p.offset * cycleDurF,
                  valueType: KeyframeValueType.scalar,
                  timing: p.timing,
                  scalarValue: p.rot ?? 0.0,
                ),
            ],
            timings,
            truncateEndFrame: truncateEndFrame,
          ),
        ),
        cycleDurF,
        activeDurF,
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.scalar,
          scalarValue: node.transform.rotation,
        ),
      );
    }
    if (hasTrans) {
      addTrack(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.position,
          valueType: KeyframeValueType.vec2,
          keyframes: _finalizeCssKeyframes(
            <IrKeyframe>[
              for (final p in parsed)
                _makeCssKeyframe(
                  frame: beginF + p.offset * cycleDurF,
                  valueType: KeyframeValueType.vec2,
                  timing: p.timing,
                  vec2X: node.transform.posX + (p.tx ?? 0.0),
                  vec2Y: node.transform.posY + (p.ty ?? 0.0),
                ),
            ],
            timings,
            truncateEndFrame: truncateEndFrame,
          ),
        ),
        cycleDurF,
        activeDurF,
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.vec2,
          vec2X: node.transform.posX,
          vec2Y: node.transform.posY,
        ),
      );
    }
    if (hasScale) {
      addTrack(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.scale,
          valueType: KeyframeValueType.vec2,
          keyframes: _finalizeCssKeyframes(
            <IrKeyframe>[
              for (final p in parsed)
                _makeCssKeyframe(
                  frame: beginF + p.offset * cycleDurF,
                  valueType: KeyframeValueType.vec2,
                  timing: p.timing,
                  vec2X: p.sx ?? 1.0,
                  vec2Y: p.sy ?? 1.0,
                ),
            ],
            timings,
            truncateEndFrame: truncateEndFrame,
          ),
        ),
        cycleDurF,
        activeDurF,
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.vec2,
          vec2X: node.transform.scaleX,
          vec2Y: node.transform.scaleY,
        ),
      );
    }
    if (hasSkewX) {
      addTrack(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.skew,
          valueType: KeyframeValueType.scalar,
          keyframes: _finalizeCssKeyframes(
            <IrKeyframe>[
              for (final p in parsed)
                _makeCssKeyframe(
                  frame: beginF + p.offset * cycleDurF,
                  valueType: KeyframeValueType.scalar,
                  timing: p.timing,
                  scalarValue: p.skewX ?? 0.0,
                ),
            ],
            timings,
            truncateEndFrame: truncateEndFrame,
          ),
        ),
        cycleDurF,
        activeDurF,
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.scalar,
          scalarValue: node.transform.skew,
        ),
      );
    } else if (hasSkewY) {
      // With skewAxis = pi/2, the evaluator computes m10 = -tan(skew),
      // so negating the angle yields exact CSS skewY(angle) = [1, tan(angle); 0, 1].
      node.transform.skewAxis = math.pi / 2.0;
      addTrack(
        IrTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.skew,
          valueType: KeyframeValueType.scalar,
          keyframes: _finalizeCssKeyframes(
            <IrKeyframe>[
              for (final p in parsed)
                _makeCssKeyframe(
                  frame: beginF + p.offset * cycleDurF,
                  valueType: KeyframeValueType.scalar,
                  timing: p.timing,
                  scalarValue: -(p.skewY ?? 0.0),
                ),
            ],
            timings,
            truncateEndFrame: truncateEndFrame,
          ),
        ),
        cycleDurF,
        activeDurF,
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.scalar,
          scalarValue: node.transform.skew,
        ),
      );
    }
  }

  /// Expands a CSS `animation` shorthand into its comma-separated longhand
  /// declarations, matching CSS Cascade rules so later/more-specific
  /// `animation-delay`, `animation-duration`, etc. override only their own slot.
  static void _applyCssDeclaration(
    Map<String, String> target,
    String key,
    String val,
  ) {
    if (key != 'animation') {
      target[key] = val;
      return;
    }
    final String trimmed = val.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'none') {
      target['animation-name'] = 'none';
      target['animation-duration'] = '0s';
      target['animation-timing-function'] = 'ease';
      target['animation-delay'] = '0s';
      target['animation-iteration-count'] = '1';
      target['animation-direction'] = 'normal';
      target['animation-fill-mode'] = 'none';
      target['animation-play-state'] = 'running';
      return;
    }
    final List<String> names = <String>[];
    final List<String> durs = <String>[];
    final List<String> timings = <String>[];
    final List<String> delays = <String>[];
    final List<String> iters = <String>[];
    final List<String> dirs = <String>[];
    final List<String> fills = <String>[];
    final List<String> playStates = <String>[];

    for (final String item in _splitTopLevelComma(trimmed)) {
      final List<String> tokens = _tokenizeCssValue(item);
      if (tokens.isEmpty) continue;
      String name = 'none';
      String? dur;
      String delay = '0s';
      String timing = 'ease';
      String iter = '1';
      String dir = 'normal';
      String fill = 'none';
      String playState = 'running';

      for (final String tok in tokens) {
        final String low = tok.toLowerCase();
        if (low == 'infinite') {
          iter = 'infinite';
        } else if (low == 'linear' ||
            low == 'ease' ||
            low == 'ease-in' ||
            low == 'ease-out' ||
            low == 'ease-in-out' ||
            low.startsWith('cubic-bezier(') ||
            low.startsWith('steps(') ||
            low == 'step-start' ||
            low == 'step-end') {
          timing = low;
        } else if (low == 'normal' ||
            low == 'reverse' ||
            low == 'alternate' ||
            low == 'alternate-reverse') {
          dir = low;
        } else if (low == 'forwards' || low == 'backwards' || low == 'both') {
          fill = low;
        } else if (low == 'none') {
          // Could be fill-mode or animation-name; keep fill='none'
          continue;
        } else if (low == 'running' || low == 'paused') {
          playState = low;
        } else if (RegExp(r'^[-+]?[\d.]+(?:ms|s)$').hasMatch(low)) {
          if (dur == null) {
            dur = low;
          } else {
            delay = low;
          }
        } else if (double.tryParse(low) != null) {
          iter = low;
        } else if (name == 'none') {
          name = tok;
        }
      }
      names.add(name);
      durs.add(dur ?? '0s');
      timings.add(timing);
      delays.add(delay);
      iters.add(iter);
      dirs.add(dir);
      fills.add(fill);
      playStates.add(playState);
    }

    if (names.isEmpty) return;
    target['animation-name'] = names.join(', ');
    target['animation-duration'] = durs.join(', ');
    target['animation-timing-function'] = timings.join(', ');
    target['animation-delay'] = delays.join(', ');
    target['animation-iteration-count'] = iters.join(', ');
    target['animation-direction'] = dirs.join(', ');
    target['animation-fill-mode'] = fills.join(', ');
    target['animation-play-state'] = playStates.join(', ');
  }

  List<_CssAnimationSpec> _parseCssAnimations(_InheritedStyle style) {
    final List<_CssAnimationSpec> out = <_CssAnimationSpec>[];
    final String? nameRaw = style.animationName;
    if (nameRaw == null || nameRaw.isEmpty) return out;

    final List<String> names = _splitTopLevelComma(nameRaw);
    final List<String> durs =
        _splitTopLevelComma(style.animationDuration ?? '0s');
    final List<String> timings =
        _splitTopLevelComma(style.animationTimingFunction ?? 'ease');
    final List<String> delays =
        _splitTopLevelComma(style.animationDelay ?? '0s');
    final List<String> iters =
        _splitTopLevelComma(style.animationIterationCount ?? '1');
    final List<String> dirs =
        _splitTopLevelComma(style.animationDirection ?? 'normal');
    final List<String> fills =
        _splitTopLevelComma(style.animationFillMode ?? 'none');
    final List<String> playStates =
        _splitTopLevelComma(style.animationPlayState ?? 'running');

    String pick(List<String> list, int idx, String fallback) =>
        list.isEmpty ? fallback : list[idx % list.length].trim();

    for (int i = 0; i < names.length; i++) {
      final String name = names[i].trim();
      if (name.isEmpty || name.toLowerCase() == 'none') continue;
      final double dur = _parseTimeSeconds(pick(durs, i, '0s')) ?? 0.0;
      if (dur <= 1e-6) continue;
      final double delay = _parseTimeSeconds(pick(delays, i, '0s')) ?? 0.0;
      final String iterRaw = pick(iters, i, '1').toLowerCase();
      final bool inf = iterRaw == 'infinite';
      final double count = inf ? 1.0 : (double.tryParse(iterRaw) ?? 1.0);
      if (!inf && count < 0.0) continue;
      final _CssAnimDirection direction =
          switch (pick(dirs, i, 'normal').toLowerCase()) {
        'reverse' => _CssAnimDirection.reverse,
        'alternate' => _CssAnimDirection.alternate,
        'alternate-reverse' => _CssAnimDirection.alternateReverse,
        _ => _CssAnimDirection.normal,
      };
      final String fill = pick(fills, i, 'none').toLowerCase();
      final bool paused =
          pick(playStates, i, 'running').toLowerCase() == 'paused';
      out.add(
        _CssAnimationSpec(
          name: name,
          durSec: dur,
          delaySec: delay,
          timing: _parseCssTimingFunction(pick(timings, i, 'ease')),
          infinite: inf,
          iterationCount: count,
          direction: direction,
          fillForwards: fill == 'forwards' || fill == 'both',
          fillBackwards: fill == 'backwards' || fill == 'both',
          paused: paused,
        ),
      );
    }
    return out;
  }

  static _CssTiming _parseCssTimingFunction(String? raw) {
    if (raw == null) {
      return const _CssTiming.bezier(<double>[0.25, 0.1, 0.25, 1.0]);
    }
    final String s = raw.trim().toLowerCase();
    switch (s) {
      case 'linear':
        return const _CssTiming.linear();
      case 'ease':
        return const _CssTiming.bezier(<double>[0.25, 0.1, 0.25, 1.0]);
      case 'ease-in':
        return const _CssTiming.bezier(<double>[0.42, 0.0, 1.0, 1.0]);
      case 'ease-out':
        return const _CssTiming.bezier(<double>[0.0, 0.0, 0.58, 1.0]);
      case 'ease-in-out':
        return const _CssTiming.bezier(<double>[0.42, 0.0, 0.58, 1.0]);
      case 'step-start':
        return const _CssTiming.steps(1, _CssStepPosition.jumpStart);
      case 'step-end':
        return const _CssTiming.steps(1, _CssStepPosition.jumpEnd);
    }
    if (s.startsWith('cubic-bezier(')) {
      final List<double> nums = _parseNumberList(s);
      if (nums.length >= 4) return _CssTiming.bezier(nums.sublist(0, 4));
    }
    if (s.startsWith('steps(')) {
      final RegExpMatch? m = RegExp(
        r'^steps\(\s*(\d+)\s*(?:,\s*([a-z-]+)\s*)?\)$',
      ).firstMatch(s);
      if (m != null) {
        final int n = int.tryParse(m.group(1)!) ?? 1;
        if (n >= 1) {
          final String posStr = (m.group(2) ?? 'end').trim();
          final _CssStepPosition pos = switch (posStr) {
            'start' || 'jump-start' => _CssStepPosition.jumpStart,
            'end' || 'jump-end' => _CssStepPosition.jumpEnd,
            'jump-both' => _CssStepPosition.jumpBoth,
            'jump-none' => _CssStepPosition.jumpNone,
            _ => _CssStepPosition.jumpEnd,
          };
          return _CssTiming.steps(n, pos);
        }
      }
    }
    return const _CssTiming.bezier(<double>[0.25, 0.1, 0.25, 1.0]);
  }

  static IrKeyframe _makeCssKeyframe({
    required double frame,
    required KeyframeValueType valueType,
    _CssTiming? timing,
    double scalarValue = 0.0,
    double vec2X = 0.0,
    double vec2Y = 0.0,
    int colorValue = 0,
    List<double>? floatListValue,
  }) {
    final List<double>? bezier = timing?.bezier;
    final bool hasBezier = bezier != null && bezier.length >= 4;
    return IrKeyframe(
      frame: frame,
      valueType: valueType,
      interpolation:
          hasBezier ? InterpolationMode.cubicBezier : InterpolationMode.linear,
      easingX1: hasBezier ? bezier[0] : 0.0,
      easingY1: hasBezier ? bezier[1] : 0.0,
      easingX2: hasBezier ? bezier[2] : 1.0,
      easingY2: hasBezier ? bezier[3] : 1.0,
      scalarValue: scalarValue,
      vec2X: vec2X,
      vec2Y: vec2Y,
      colorValue: colorValue,
      floatListValue: floatListValue,
    );
  }

  static (double, double)? _parseTransformOrigin(
    String raw,
    (double, double, double, double)? bbox, {
    double fontSize = 16.0,
    double rootFontSize = 16.0,
  }) {
    final List<String> parts = raw
        .trim()
        .split(RegExp(r'\s+'))
        .where((String p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return null;

    double parseCoord(String tok, double origin, double size) {
      final String t = tok.toLowerCase();
      if (t == 'center') return origin + size * 0.5;
      if (t == 'left' || t == 'top') return origin;
      if (t == 'right' || t == 'bottom') return origin + size;
      if (t.endsWith('%')) {
        final double? pct = double.tryParse(t.substring(0, t.length - 1));
        if (pct != null) return origin + size * (pct / 100.0);
      }
      final double len = _parseCssLength(
            t,
            fontSize: fontSize,
            rootFontSize: rootFontSize,
            percentBase: size,
          ) ??
          0.0;
      return origin + len;
    }

    final double bx = bbox?.$1 ?? 0.0;
    final double by = bbox?.$2 ?? 0.0;
    final double bw = bbox?.$3 ?? 0.0;
    final double bh = bbox?.$4 ?? 0.0;

    final String p0 = parts[0].toLowerCase();
    // Single-keyword vertical `transform-origin: top` / `bottom` sets Y and
    // defaults X to `center` (50%), per CSS Transforms Level 1 §5.
    if (parts.length == 1) {
      if (p0 == 'top') return (bx + bw * 0.5, by);
      if (p0 == 'bottom') return (bx + bw * 0.5, by + bh);
      return (parseCoord(parts[0], bx, bw), by + bh * 0.5);
    }

    // Two-keyword pair with vertical keyword first (e.g. `top left`, `bottom center`).
    final String p1 = parts[1].toLowerCase();
    final bool p0Vert = p0 == 'top' || p0 == 'bottom';
    final bool p1Horiz = p1 == 'left' || p1 == 'right' || p1 == 'center';
    if (p0Vert && p1Horiz) {
      return (parseCoord(parts[1], bx, bw), parseCoord(parts[0], by, bh));
    }
    return (parseCoord(parts[0], bx, bw), parseCoord(parts[1], by, bh));
  }

  static List<String> _splitTopLevelComma(String s) {
    final List<String> out = <String>[];
    int depth = 0;
    int start = 0;
    for (int i = 0; i < s.length; i++) {
      final int c = s.codeUnitAt(i);
      if (c == 0x28) {
        depth++;
      } else if (c == 0x29) {
        depth = math.max(0, depth - 1);
      } else if (c == 0x2C && depth == 0) {
        out.add(s.substring(start, i).trim());
        start = i + 1;
      }
    }
    final String tail = s.substring(start).trim();
    if (tail.isNotEmpty) out.add(tail);
    return out;
  }

  static List<String> _tokenizeCssValue(String s) {
    final List<String> out = <String>[];
    final StringBuffer cur = StringBuffer();
    int depth = 0;
    for (int i = 0; i < s.length; i++) {
      final int c = s.codeUnitAt(i);
      if (c == 0x28) {
        depth++;
        cur.writeCharCode(c);
      } else if (c == 0x29) {
        depth = math.max(0, depth - 1);
        cur.writeCharCode(c);
      } else if (c <= 32 && depth == 0) {
        if (cur.isNotEmpty) {
          out.add(cur.toString());
          cur.clear();
        }
      } else {
        cur.writeCharCode(c);
      }
    }
    if (cur.isNotEmpty) out.add(cur.toString());
    return out;
  }

  int _attachSmilAnimations(
    XmlElement host,
    IrNode node,
    int? geomId,
    int? fillPaintId,
    int? strokePaintId,
    _SvgContext ctx, {
    bool skipAnimateTransform = false,
    _InheritedStyle style = const _InheritedStyle(),
  }) {
    int? curFillPaintId = fillPaintId;
    int? curStrokePaintId = strokePaintId;
    final List<XmlElement> animTfs = <XmlElement>[];
    for (final XmlElement child in host.childElements) {
      final int before = ctx.anim.tracks.length;
      switch (child.name.local) {
        case 'animate':
        case 'animateColor':
          final String attr =
              (child.getAttribute('attributeName') ?? '').trim();
          if (attr == 'fill' && curFillPaintId == null) {
            curFillPaintId = _ensureAnimatedPaint(
              node,
              style,
              isFill: true,
              ctx: ctx,
            );
          } else if (attr == 'stroke' && curStrokePaintId == null) {
            curStrokePaintId = _ensureAnimatedPaint(
              node,
              style,
              isFill: false,
              ctx: ctx,
            );
          }
          _compileAnimate(
            child,
            node,
            geomId,
            curFillPaintId,
            curStrokePaintId,
            ctx,
          );
          _recordSmilTrackMeta(child, before, ctx);
        case 'set':
          final String attr =
              (child.getAttribute('attributeName') ?? '').trim();
          if (attr == 'fill' && curFillPaintId == null) {
            curFillPaintId = _ensureAnimatedPaint(
              node,
              style,
              isFill: true,
              ctx: ctx,
            );
          } else if (attr == 'stroke' && curStrokePaintId == null) {
            curStrokePaintId = _ensureAnimatedPaint(
              node,
              style,
              isFill: false,
              ctx: ctx,
            );
          }
          _compileSet(
            child,
            node,
            geomId,
            curFillPaintId,
            curStrokePaintId,
            ctx,
          );
          _recordSmilTrackMeta(child, before, ctx);
        case 'animateTransform':
          if (!skipAnimateTransform &&
              _resolveSmilBeginSeconds(child, ctx) != null) {
            animTfs.add(child);
          }
        case 'animateMotion':
          _compileAnimateMotion(child, node, ctx);
          _recordSmilTrackMeta(child, before, ctx);
      }
    }

    int effectiveChildParent = node.id;
    if (animTfs.isNotEmpty) {
      final bool hasStaticMatrix = node.transform.affineMatrix != null;
      final bool hasAdditive = animTfs.any(
        (XmlElement c) =>
            (c.getAttribute('additive') ?? '').toLowerCase() == 'sum' ||
            (c.getAttribute('by') != null &&
                c.getAttribute('from') == null &&
                c.getAttribute('values') == null),
      );
      if (node.kind == NodeKind.group &&
          (animTfs.length > 1 || (hasStaticMatrix && hasAdditive))) {
        // Preserve static `transform` on `node` and chain each `<animateTransform>`
        // as a nested child group (`T_static * T_anim1 * T_anim2`).
        for (final XmlElement atf in animTfs) {
          final int wId = ctx.comp.nodes.length;
          final IrNode wNode = IrNode(
            id: wId,
            kind: NodeKind.group,
            parentId: effectiveChildParent,
          );
          ctx.comp.nodes.add(wNode);
          final int before = ctx.anim.tracks.length;
          _compileAnimateTransform(atf, wNode, ctx);
          _recordSmilTrackMeta(atf, before, ctx);
          effectiveChildParent = wId;
        }
      } else {
        for (final XmlElement atf in animTfs) {
          final int before = ctx.anim.tracks.length;
          _compileAnimateTransform(atf, node, ctx);
          _recordSmilTrackMeta(atf, before, ctx);
        }
      }
    }
    return effectiveChildParent;
  }

  static int _addRgbColors(int a, int b) {
    final int alpha = (a >>> 24) & 0xFF;
    final int r = (((a >>> 16) & 0xFF) + ((b >>> 16) & 0xFF)).clamp(0, 255);
    final int g = (((a >>> 8) & 0xFF) + ((b >>> 8) & 0xFF)).clamp(0, 255);
    final int bl = ((a & 0xFF) + (b & 0xFF)).clamp(0, 255);
    return (alpha << 24) | (r << 16) | (g << 8) | bl;
  }

  void _compileAnimate(
    XmlElement el,
    IrNode node,
    int? geomId,
    int? fillPaintId,
    int? strokePaintId,
    _SvgContext ctx,
  ) {
    final _SmilTiming? timing = _resolveSmilTiming(el, ctx);
    if (timing == null) return;
    final _SmilValueSpec? valSpec = _extractSmilValueSpec(el);
    if (valSpec == null) return;

    final String attr = (el.getAttribute('attributeName') ?? '').trim();
    final double beginSec = timing.beginSec;
    final double durSec = timing.durSec;
    final double? finiteReps = timing.finiteReps;

    final List<List<double>> keySplines = _parseKeySplines(el);
    final String calcMode =
        (el.getAttribute('calcMode') ?? 'linear').trim().toLowerCase();
    final bool isDiscrete = calcMode == 'discrete';
    final bool additiveSum =
        (el.getAttribute('additive') ?? '').trim().toLowerCase() == 'sum';
    final bool accumulateSum =
        (el.getAttribute('accumulate') ?? '').trim().toLowerCase() == 'sum';

    // Handle SVG path morphing (`attributeName="d"`)
    if (attr == 'd' && geomId != null) {
      final IrGeometry geom = ctx.doc.geometries[geomId];
      geom.kind = GeometryKind.morphPath;
      final bool hasBasePath =
          geom.verbs.isNotEmpty && geom.coordinates.isNotEmpty;
      final List<String> dValues = switch (valSpec.mode) {
        _SmilValueMode.valueList => valSpec.values,
        _SmilValueMode.fromTo => <String>[valSpec.from!, valSpec.to!],
        _SmilValueMode.toOnly => <String>[valSpec.to!],
        _ => const <String>[],
      };
      if (dValues.isEmpty) return;

      final List<(List<int>, List<double>)> shapesToHarmonize =
          <(List<int>, List<double>)>[
        if (hasBasePath) (geom.verbs, geom.coordinates),
        for (final String rv in dValues) parseSvgPathData(rv),
      ];
      final (List<int> unifiedVerbs, List<List<double>> unifiedCoords) =
          harmonizeMorphPaths(shapesToHarmonize);
      if (unifiedVerbs.isEmpty || unifiedCoords.isEmpty) return;

      final List<double> baseCoords = List<double>.of(unifiedCoords.first);
      geom.verbs = unifiedVerbs;
      geom.coordinates = List<double>.of(baseCoords);

      final List<List<double>> coordLists =
          valSpec.mode == _SmilValueMode.toOnly
              ? (hasBasePath
                  ? <List<double>>[unifiedCoords[0], unifiedCoords[1]]
                  : <List<double>>[unifiedCoords[0], unifiedCoords[0]])
              : (hasBasePath ? unifiedCoords.sublist(1) : unifiedCoords);
      if (coordLists.isEmpty) return;

      final List<double> keyTimes = calcMode == 'paced'
          ? _computePacedKeyTimesFloatList(coordLists)
          : _parseKeyTimes(el, coordLists.length, discrete: isDiscrete);
      final List<IrKeyframe> baseKfs = <IrKeyframe>[
        for (int i = 0; i < coordLists.length; i++)
          _makeKeyframe(
            frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
            valueType: KeyframeValueType.floatList,
            calcMode: calcMode == 'paced' ? 'linear' : calcMode,
            spline: i < keySplines.length ? keySplines[i] : null,
            floatListValue: coordLists[i],
          ),
      ];
      final List<IrKeyframe> unrolled = finiteReps != null
          ? _unrollFiniteRepeats(
              baseKfs: baseKfs,
              durFrame: durSec * ctx.fps,
              repeatCount: finiteReps,
              accumulateSum: accumulateSum,
            )
          : baseKfs;
      final List<IrKeyframe> kfs = <IrKeyframe>[
        if (beginSec > 1e-4)
          IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.floatList,
            interpolation: InterpolationMode.hold,
            floatListValue: List<double>.of(baseCoords),
          ),
        ...unrolled,
      ];
      final IrTrack tr = IrTrack(
        targetKind: TrackTargetKind.geometry,
        targetId: geomId,
        property: AnimatedProperty.pathVertices,
        valueType: KeyframeValueType.floatList,
        keyframes: kfs,
      );
      ctx.anim.tracks.add(tr);
      ctx.trackMeta[tr] = _SmilTrackMeta(
        beginSec * ctx.fps,
        durSec * ctx.fps,
        revertBase: IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.floatList,
          interpolation: InterpolationMode.hold,
          floatListValue: List<double>.of(baseCoords),
        ),
      );
      return;
    }

    // Animated stroke-dasharray (`H-SVG-6`)
    if (attr == 'stroke-dasharray' && strokePaintId != null) {
      final List<double>? baseDash = ctx.doc.paints[strokePaintId].dashArray;
      final String baseDashStr =
          baseDash != null && baseDash.isNotEmpty ? baseDash.join(' ') : 'none';
      final List<String> rawValues = switch (valSpec.mode) {
        _SmilValueMode.valueList => valSpec.values,
        _SmilValueMode.fromTo => <String>[valSpec.from!, valSpec.to!],
        _SmilValueMode.toOnly => <String>[baseDashStr, valSpec.to!],
        _ => const <String>[],
      };
      if (rawValues.isEmpty) return;

      final List<List<double>> dashLists = _harmonizeDashArrays(rawValues);
      final List<double> keyTimes = calcMode == 'paced'
          ? _computePacedKeyTimesFloatList(dashLists)
          : _parseKeyTimes(el, rawValues.length, discrete: isDiscrete);
      final List<IrKeyframe> baseKfs = <IrKeyframe>[
        for (int i = 0; i < dashLists.length; i++)
          _makeKeyframe(
            frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
            valueType: KeyframeValueType.floatList,
            calcMode: calcMode == 'paced' ? 'linear' : calcMode,
            spline: i < keySplines.length ? keySplines[i] : null,
            floatListValue: dashLists[i],
          ),
      ];
      final List<IrKeyframe> unrolled = finiteReps != null
          ? _unrollFiniteRepeats(
              baseKfs: baseKfs,
              durFrame: durSec * ctx.fps,
              repeatCount: finiteReps,
              accumulateSum: accumulateSum,
            )
          : baseKfs;
      final List<double> revertDash = (baseDash != null && baseDash.isNotEmpty)
          ? List<double>.of(baseDash)
          : <double>[1e5, 0.0];
      final List<IrKeyframe> kfs = <IrKeyframe>[
        if (beginSec > 1e-4 && baseDash != null && baseDash.isNotEmpty)
          IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.floatList,
            interpolation: InterpolationMode.hold,
            floatListValue: List<double>.of(baseDash),
          ),
        ...unrolled,
      ];
      final IrTrack tr = IrTrack(
        targetKind: TrackTargetKind.paint,
        targetId: strokePaintId,
        property: AnimatedProperty.dashArray,
        valueType: KeyframeValueType.floatList,
        keyframes: kfs,
      );
      ctx.anim.tracks.add(tr);
      ctx.trackMeta[tr] = _SmilTrackMeta(
        beginSec * ctx.fps,
        durSec * ctx.fps,
        revertBase: IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.floatList,
          interpolation: InterpolationMode.hold,
          floatListValue: revertDash,
        ),
      );
      return;
    }

    // Color animations (`fill`, `stroke`)
    if (attr == 'fill' || attr == 'stroke') {
      final int? targetPaint = attr == 'fill' ? fillPaintId : strokePaintId;
      if (targetPaint == null) return;
      final int baseColor = ctx.doc.paints[targetPaint].color;
      int parseAnimColor(String rv) => rv.trim().toLowerCase() == 'none'
          ? 0x00000000
          : (parseCssColor(rv) ?? 0xFF000000);

      final List<int> colors;
      switch (valSpec.mode) {
        case _SmilValueMode.valueList:
          colors = <int>[
            for (final String rv in valSpec.values) parseAnimColor(rv)
          ];
        case _SmilValueMode.fromTo:
          colors = <int>[
            parseAnimColor(valSpec.from!),
            parseAnimColor(valSpec.to!)
          ];
        case _SmilValueMode.toOnly:
          colors = <int>[baseColor, parseAnimColor(valSpec.to!)];
        case _SmilValueMode.fromBy:
          final int fc = parseAnimColor(valSpec.from!);
          final int bc = parseAnimColor(valSpec.by!);
          colors = <int>[fc, _addRgbColors(fc, bc)];
        case _SmilValueMode.byOnly:
          final int bc = parseAnimColor(valSpec.by!);
          colors = <int>[baseColor, _addRgbColors(baseColor, bc)];
      }
      final List<double> keyTimes = calcMode == 'paced'
          ? _computePacedKeyTimesColor(colors)
          : _parseKeyTimes(el, colors.length, discrete: isDiscrete);
      final List<IrKeyframe> baseKfs = <IrKeyframe>[
        for (int i = 0; i < colors.length; i++)
          _makeKeyframe(
            frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
            valueType: KeyframeValueType.color,
            calcMode: calcMode == 'paced' ? 'linear' : calcMode,
            spline: i < keySplines.length ? keySplines[i] : null,
            colorValue: colors[i],
          ),
      ];
      final List<IrKeyframe> unrolled = finiteReps != null
          ? _unrollFiniteRepeats(
              baseKfs: baseKfs,
              durFrame: durSec * ctx.fps,
              repeatCount: finiteReps,
              accumulateSum: false,
            )
          : baseKfs;
      final List<IrKeyframe> kfs = <IrKeyframe>[
        if (beginSec > 1e-4)
          IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.color,
            interpolation: InterpolationMode.hold,
            colorValue: baseColor,
          ),
        ...unrolled,
      ];
      final IrTrack tr = IrTrack(
        targetKind: TrackTargetKind.paint,
        targetId: targetPaint,
        property: AnimatedProperty.color,
        valueType: KeyframeValueType.color,
        keyframes: kfs,
      );
      ctx.anim.tracks.add(tr);
      ctx.trackMeta[tr] = _SmilTrackMeta(
        beginSec * ctx.fps,
        durSec * ctx.fps,
        revertBase: IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.color,
          interpolation: InterpolationMode.hold,
          colorValue: baseColor,
        ),
      );
      return;
    }

    // Scalar attributes
    TrackTargetKind targetKind = TrackTargetKind.node;
    int targetId = node.id;
    AnimatedProperty? prop;
    double? baseVal;
    switch (attr) {
      case 'opacity':
        prop = AnimatedProperty.opacity;
        baseVal = node.opacity;
      case 'fill-opacity':
        if (fillPaintId != null) {
          targetKind = TrackTargetKind.paint;
          targetId = fillPaintId;
          prop = AnimatedProperty.opacity;
          baseVal = ctx.doc.paints[fillPaintId].opacity;
        }
      case 'stroke-opacity':
        if (strokePaintId != null) {
          targetKind = TrackTargetKind.paint;
          targetId = strokePaintId;
          prop = AnimatedProperty.opacity;
          baseVal = ctx.doc.paints[strokePaintId].opacity;
        }
      case 'stroke-width':
        if (strokePaintId != null) {
          targetKind = TrackTargetKind.paint;
          targetId = strokePaintId;
          prop = AnimatedProperty.strokeWidth;
          baseVal = ctx.doc.paints[strokePaintId].strokeWidth;
        }
      case 'stroke-dashoffset':
        if (strokePaintId != null) {
          targetKind = TrackTargetKind.paint;
          targetId = strokePaintId;
          prop = AnimatedProperty.dashOffset;
          baseVal = ctx.doc.paints[strokePaintId].dashOffset;
        }
      case 'x':
      case 'cx':
        if (geomId != null && geomId < ctx.doc.geometries.length) {
          final IrGeometry g = ctx.doc.geometries[geomId];
          if ((g.kind == GeometryKind.rect || g.kind == GeometryKind.ellipse) &&
              g.params.isNotEmpty) {
            // `_visitElement` pre-shifts `g.params[0]` -> `node.transform.posX`
            // before baking OBB gradients; preserve fallback if called directly.
            if (g.params[0].abs() > 1e-6 && node.transform.posX.abs() < 1e-6) {
              node.transform.posX = g.params[0];
              g.params[0] = 0.0;
            }
            baseVal = node.transform.posX;
          }
        } else {
          baseVal = node.transform.posX;
        }
        prop = AnimatedProperty.positionX;
      case 'y':
      case 'cy':
        if (geomId != null && geomId < ctx.doc.geometries.length) {
          final IrGeometry g = ctx.doc.geometries[geomId];
          if ((g.kind == GeometryKind.rect || g.kind == GeometryKind.ellipse) &&
              g.params.length > 1) {
            if (g.params[1].abs() > 1e-6 && node.transform.posY.abs() < 1e-6) {
              node.transform.posY = g.params[1];
              g.params[1] = 0.0;
            }
            baseVal = node.transform.posY;
          }
        } else {
          baseVal = node.transform.posY;
        }
        prop = AnimatedProperty.positionY;
      case 'r':
        if (geomId != null) {
          final IrGeometry g = ctx.doc.geometries[geomId];
          final double? baseR = g.params.length > 2 ? g.params[2] : null;
          // Animate both sizeX and sizeY for circle radius
          _addScalarTrack(
            ctx,
            el,
            TrackTargetKind.geometry,
            geomId,
            AnimatedProperty.sizeX,
            valSpec,
            beginSec,
            durSec,
            keySplines,
            calcMode,
            baseVal: baseR,
            additiveSum: additiveSum,
            accumulateSum: accumulateSum,
            finiteReps: finiteReps,
          );
          _addScalarTrack(
            ctx,
            el,
            TrackTargetKind.geometry,
            geomId,
            AnimatedProperty.sizeY,
            valSpec,
            beginSec,
            durSec,
            keySplines,
            calcMode,
            baseVal: baseR,
            additiveSum: additiveSum,
            accumulateSum: accumulateSum,
            finiteReps: finiteReps,
          );
          return;
        }
      case 'rx':
        if (geomId != null) {
          targetKind = TrackTargetKind.geometry;
          targetId = geomId;
          final IrGeometry g = ctx.doc.geometries[geomId];
          prop = g.kind == GeometryKind.rect
              ? AnimatedProperty.cornerRadius
              : AnimatedProperty.sizeX;
          baseVal = g.kind == GeometryKind.rect
              ? (g.params.length > 4 ? g.params[4] : null)
              : (g.params.length > 2 ? g.params[2] : null);
        }
      case 'ry':
        if (geomId != null) {
          targetKind = TrackTargetKind.geometry;
          targetId = geomId;
          final IrGeometry g = ctx.doc.geometries[geomId];
          prop = g.kind == GeometryKind.rect
              ? AnimatedProperty.cornerRadius
              : AnimatedProperty.sizeY;
          baseVal = g.kind == GeometryKind.rect
              ? (g.params.length > 5 ? g.params[5] : null)
              : (g.params.length > 3 ? g.params[3] : null);
        }
      case 'width':
        if (geomId != null) {
          targetKind = TrackTargetKind.geometry;
          targetId = geomId;
          prop = AnimatedProperty.sizeX;
          final IrGeometry g = ctx.doc.geometries[geomId];
          baseVal = g.params.length > 2 ? g.params[2] : null;
        }
      case 'height':
        if (geomId != null) {
          targetKind = TrackTargetKind.geometry;
          targetId = geomId;
          prop = AnimatedProperty.sizeY;
          final IrGeometry g = ctx.doc.geometries[geomId];
          baseVal = g.params.length > 3 ? g.params[3] : null;
        }
    }

    if (prop != null) {
      _addScalarTrack(
        ctx,
        el,
        targetKind,
        targetId,
        prop,
        valSpec,
        beginSec,
        durSec,
        keySplines,
        calcMode,
        baseVal: baseVal,
        additiveSum: additiveSum,
        accumulateSum: accumulateSum,
        finiteReps: finiteReps,
      );
    }
  }

  void _addScalarTrack(
    _SvgContext ctx,
    XmlElement el,
    TrackTargetKind targetKind,
    int targetId,
    AnimatedProperty prop,
    _SmilValueSpec valSpec,
    double beginSec,
    double durSec,
    List<List<double>> keySplines,
    String calcMode, {
    double? baseVal,
    bool additiveSum = false,
    bool accumulateSum = false,
    double? finiteReps,
  }) {
    final bool isOpacity = prop == AnimatedProperty.opacity;
    double parseNum(String rv) =>
        isOpacity ? _parseOpacityValue(rv, 0.0) : (_parseLength(rv) ?? 0.0);

    // Resolve raw animation curve values WITHOUT baking `addBase` yet so
    // `accumulate="sum"` accumulates only the raw animation value `f(dur)` and
    // `additive="sum"` adds `baseVal` ONCE (no double-counting across cycles!).
    final List<double> rawVals;
    bool effectiveAdditiveSum = additiveSum;
    switch (valSpec.mode) {
      case _SmilValueMode.valueList:
        rawVals = <double>[
          for (final String rv in valSpec.values) parseNum(rv)
        ];
      case _SmilValueMode.fromTo:
        rawVals = <double>[parseNum(valSpec.from!), parseNum(valSpec.to!)];
      case _SmilValueMode.fromBy:
        final double f = parseNum(valSpec.from!);
        final double b = parseNum(valSpec.by!);
        rawVals = <double>[f, f + b];
      case _SmilValueMode.toOnly:
        // Per SMIL 3.0 §3.2.4, `to`-only animates from underlying value to `to`
        // (and is non-additive).
        rawVals = <double>[baseVal ?? 0.0, parseNum(valSpec.to!)];
        effectiveAdditiveSum = false;
      case _SmilValueMode.byOnly:
        // Per SMIL 3.0 §3.2.4, `by`-only is equivalent to `from="0" to="<by>"`
        // with `additive="sum"`.
        rawVals = <double>[0.0, parseNum(valSpec.by!)];
        effectiveAdditiveSum = true;
    }

    final double addBase =
        (effectiveAdditiveSum && baseVal != null) ? baseVal : 0.0;
    final bool isDiscrete = calcMode == 'discrete';
    final List<double> keyTimes = calcMode == 'paced'
        ? _computePacedKeyTimesScalar(rawVals)
        : _parseKeyTimes(el, rawVals.length, discrete: isDiscrete);

    final List<IrKeyframe> baseKfs = <IrKeyframe>[
      for (int i = 0; i < rawVals.length; i++)
        _makeKeyframe(
          frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
          valueType: KeyframeValueType.scalar,
          calcMode: calcMode == 'paced' ? 'linear' : calcMode,
          spline: i < keySplines.length ? keySplines[i] : null,
          scalarValue: rawVals[i],
        ),
    ];

    final List<IrKeyframe> unrolled = finiteReps != null
        ? _unrollFiniteRepeats(
            baseKfs: baseKfs,
            durFrame: durSec * ctx.fps,
            repeatCount: finiteReps,
            accumulateSum: accumulateSum,
          )
        : baseKfs;

    // Apply `additive="sum"` base offset ONCE after repeat accumulation.
    if (addBase.abs() > 1e-9) {
      for (final IrKeyframe kf in unrolled) {
        kf.scalarValue += addBase;
      }
    }

    final List<IrKeyframe> kfs = <IrKeyframe>[
      if (beginSec > 1e-4 && baseVal != null)
        IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.scalar,
          interpolation: InterpolationMode.hold,
          scalarValue: baseVal,
        ),
      ...unrolled,
    ];

    final IrTrack tr = IrTrack(
      targetKind: targetKind,
      targetId: targetId,
      property: prop,
      valueType: KeyframeValueType.scalar,
      keyframes: kfs,
    );
    ctx.anim.tracks.add(tr);
    if (baseVal != null) {
      ctx.trackMeta[tr] = _SmilTrackMeta(
        beginSec * ctx.fps,
        durSec * ctx.fps,
        revertBase: IrKeyframe(
          frame: 0.0,
          valueType: KeyframeValueType.scalar,
          interpolation: InterpolationMode.hold,
          scalarValue: baseVal,
        ),
      );
    }
  }

  /// Unrolls finite `repeatCount="N"` (including `< 1.0` and fractional counts
  /// such as `1.5` via terminal interpolation) and applies SMIL
  /// `accumulate="sum"` across iterations (`H-SVG-5`).
  static List<IrKeyframe> _unrollFiniteRepeats({
    required List<IrKeyframe> baseKfs,
    required double durFrame,
    required double repeatCount,
    required bool accumulateSum,
  }) {
    if (baseKfs.isEmpty || repeatCount <= 0.0) return baseKfs;
    if (baseKfs.length < 2) return baseKfs;
    if ((repeatCount - 1.0).abs() < 1e-6) return baseKfs;

    final int fullReps = repeatCount.ceil().clamp(1, 64);
    final double startFrame = baseKfs.first.frame;
    final double maxEndFrame = startFrame + repeatCount * durFrame;
    final IrKeyframe lastBase = baseKfs.last;
    final List<IrKeyframe> out = <IrKeyframe>[];
    bool truncated = false;

    for (int r = 0; r < fullReps && !truncated; r++) {
      final double fOff = r * durFrame;
      for (int k = 0; k < baseKfs.length; k++) {
        final IrKeyframe b = baseKfs[k];
        final double f = b.frame + fOff;
        final IrKeyframe kf = _cloneKeyframe(b, f);
        if (accumulateSum && r > 0) {
          switch (kf.valueType) {
            case KeyframeValueType.scalar:
              kf.scalarValue += r * lastBase.scalarValue;
            case KeyframeValueType.vec2:
              kf.vec2X += r * lastBase.vec2X;
              kf.vec2Y += r * lastBase.vec2Y;
            case KeyframeValueType.floatList:
              if (kf.floatListValue != null &&
                  lastBase.floatListValue != null) {
                final int n = math.min(
                  kf.floatListValue!.length,
                  lastBase.floatListValue!.length,
                );
                for (int j = 0; j < n; j++) {
                  kf.floatListValue![j] += r * lastBase.floatListValue![j];
                }
              }
            default:
              break;
          }
        }
        if (f > maxEndFrame + 1e-3) {
          if (out.isNotEmpty && out.last.frame < maxEndFrame - 1e-3) {
            out.add(_interpolateKeyframe(out.last, kf, maxEndFrame));
          }
          truncated = true;
          break;
        }
        if (r > 0 && k == 0 && out.isNotEmpty) {
          final IrKeyframe prev = out.last;
          if ((f - prev.frame).abs() < 1e-3) {
            if (_keyframesDiffer(prev, kf)) {
              prev.interpolation = InterpolationMode.hold;
              kf.frame = f + 1e-4;
              out.add(kf);
            } else {
              // Preserve the new cycle's outgoing interpolation/easing on the
              // shared seam keyframe so cycles 2+ retain spline/cubic easing.
              prev.interpolation = kf.interpolation;
              prev.easingX1 = kf.easingX1;
              prev.easingY1 = kf.easingY1;
              prev.easingX2 = kf.easingX2;
              prev.easingY2 = kf.easingY2;
            }
            continue;
          }
          // Otherwise `prev.frame < f` (e.g. `calcMode="discrete"`): `prev`
          // holds until `f` and the new iteration begins cleanly at exact `f`.
        }
        out.add(kf);
      }
    }
    return out;
  }

  static List<double> _computePacedKeyTimesScalar(List<double> vals) {
    if (vals.length <= 1) return <double>[0.0];
    final List<double> dists = <double>[
      for (int i = 1; i < vals.length; i++) (vals[i] - vals[i - 1]).abs(),
    ];
    return _normalizeCumulativeDists(dists);
  }

  static List<double> _computePacedKeyTimesVec2(List<(double, double)> vals) {
    if (vals.length <= 1) return <double>[0.0];
    final List<double> dists = <double>[
      for (int i = 1; i < vals.length; i++)
        math.sqrt(
          math.pow(vals[i].$1 - vals[i - 1].$1, 2) +
              math.pow(vals[i].$2 - vals[i - 1].$2, 2),
        ),
    ];
    return _normalizeCumulativeDists(dists);
  }

  static List<double> _computePacedKeyTimesColor(List<int> colors) {
    if (colors.length <= 1) return <double>[0.0];
    final List<double> dists = <double>[];
    for (int i = 1; i < colors.length; i++) {
      final int a = colors[i - 1], b = colors[i];
      final double dr = (((b >>> 16) & 0xFF) - ((a >>> 16) & 0xFF)).toDouble();
      final double dg = (((b >>> 8) & 0xFF) - ((a >>> 8) & 0xFF)).toDouble();
      final double db = ((b & 0xFF) - (a & 0xFF)).toDouble();
      final double da = (((b >>> 24) & 0xFF) - ((a >>> 24) & 0xFF)).toDouble();
      dists.add(math.sqrt(dr * dr + dg * dg + db * db + da * da));
    }
    return _normalizeCumulativeDists(dists);
  }

  static List<double> _computePacedKeyTimesFloatList(List<List<double>> lists) {
    if (lists.length <= 1) return <double>[0.0];
    final List<double> dists = <double>[];
    for (int i = 1; i < lists.length; i++) {
      final List<double> a = lists[i - 1], b = lists[i];
      final int n = math.min(a.length, b.length);
      double sumSq = 0.0;
      for (int j = 0; j < n; j++) {
        final double d = b[j] - a[j];
        sumSq += d * d;
      }
      dists.add(math.sqrt(sumSq));
    }
    return _normalizeCumulativeDists(dists);
  }

  static List<double> _normalizeCumulativeDists(List<double> dists) {
    double total = 0.0;
    for (final double d in dists) {
      total += d;
    }
    final int count = dists.length + 1;
    if (total <= 1e-9) {
      return List<double>.generate(count, (int i) => i / (count - 1));
    }
    final List<double> kt = <double>[0.0];
    double acc = 0.0;
    for (int i = 0; i < dists.length; i++) {
      acc += dists[i];
      kt.add(i == dists.length - 1 ? 1.0 : acc / total);
    }
    return kt;
  }

  /// Parses & harmonizes SVG `stroke-dasharray` keyframe lists so every keyframe
  /// has an identical even length (`H-SVG-6`).
  static List<List<double>> _harmonizeDashArrays(List<String> rawValues) {
    final List<List<double>> parsed = <List<double>>[];
    int maxLen = 2;
    for (final String rv in rawValues) {
      final String s = rv.trim().toLowerCase();
      List<double> nums = s == 'none' ? <double>[] : _parseNumberList(s);
      if (nums.isEmpty) {
        nums = <double>[1e5, 0.0];
      } else if (nums.length.isOdd) {
        nums = <double>[...nums, ...nums];
      }
      if (nums.length > maxLen) maxLen = nums.length;
      parsed.add(nums);
    }
    maxLen = maxLen.clamp(2, 16);
    if (maxLen.isOdd) maxLen++;
    return <List<double>>[
      for (final List<double> arr in parsed)
        if (arr.length == maxLen)
          arr
        else
          List<double>.generate(maxLen, (int i) => arr[i % arr.length]),
    ];
  }

  void _compileSet(
    XmlElement el,
    IrNode node,
    int? geomId,
    int? fillPaintId,
    int? strokePaintId,
    _SvgContext ctx,
  ) {
    final double? beginSec = _resolveSmilBeginSeconds(el, ctx);
    if (beginSec == null) return;
    final String attr = (el.getAttribute('attributeName') ?? '').trim();
    final String? toVal = el.getAttribute('to');
    if (toVal == null) return;

    final double? durSec = _parseTimeSeconds(el.getAttribute('dur'));
    final double? endSecAttr =
        _tryResolveTimeListSeconds(el.getAttribute('end'), ctx);
    double? activeEndSec;
    if (durSec != null && durSec.isFinite && durSec > 0.0) {
      activeEndSec = beginSec + durSec;
    }
    if (endSecAttr != null) {
      if (endSecAttr <= beginSec + 1e-6) return;
      if (activeEndSec == null || endSecAttr < activeEndSec) {
        activeEndSec = endSecAttr;
      }
    }

    final bool freeze =
        (el.getAttribute('fill') ?? '').trim().toLowerCase() == 'freeze';
    final double frame = beginSec * ctx.fps;
    final double? endFrame =
        activeEndSec != null ? activeEndSec * ctx.fps : null;

    void emitSetTrack({
      required TrackTargetKind targetKind,
      required int targetId,
      required AnimatedProperty property,
      required KeyframeValueType valueType,
      required IrKeyframe baseKf,
      required IrKeyframe setKf,
    }) {
      final List<IrKeyframe> kfs = <IrKeyframe>[
        if (frame > 1e-4)
          _cloneKeyframe(baseKf, 0.0)..interpolation = InterpolationMode.hold,
        _cloneKeyframe(setKf, frame)..interpolation = InterpolationMode.hold,
        if (!freeze && endFrame != null && endFrame > frame + 1e-4)
          _cloneKeyframe(baseKf, endFrame)
            ..interpolation = InterpolationMode.hold,
      ];
      final IrTrack tr = IrTrack(
        targetKind: targetKind,
        targetId: targetId,
        property: property,
        valueType: valueType,
        keyframes: kfs,
      );
      ctx.anim.tracks.add(tr);
      if (endFrame != null) {
        ctx.trackMeta[tr] = _SmilTrackMeta(
          frame,
          math.max(0.0, endFrame - frame),
          endFrame: endFrame,
          freeze: true,
        );
      }
    }

    switch (attr) {
      case 'visibility':
      case 'display':
        final String low = toVal.trim().toLowerCase();
        final bool vis = low != 'hidden' && low != 'none' && low != 'collapse';
        emitSetTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.visible,
          valueType: KeyframeValueType.boolVal,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.boolVal,
            boolValue: node.visible,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.boolVal,
            boolValue: vis,
          ),
        );
      case 'opacity':
        emitSetTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.opacity,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: node.opacity,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: _parseOpacityValue(toVal, 1.0),
          ),
        );
      case 'fill':
      case 'stroke':
        final int? targetPaint = attr == 'fill' ? fillPaintId : strokePaintId;
        if (targetPaint == null) return;
        final int? color = toVal.trim().toLowerCase() == 'none'
            ? 0x00000000
            : parseCssColor(toVal);
        if (color == null) return;
        final int baseColor = ctx.doc.paints[targetPaint].color;
        emitSetTrack(
          targetKind: TrackTargetKind.paint,
          targetId: targetPaint,
          property: AnimatedProperty.color,
          valueType: KeyframeValueType.color,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.color,
            colorValue: baseColor,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.color,
            colorValue: color,
          ),
        );
      case 'fill-opacity':
        if (fillPaintId == null) return;
        final double baseOp = ctx.doc.paints[fillPaintId].opacity;
        emitSetTrack(
          targetKind: TrackTargetKind.paint,
          targetId: fillPaintId,
          property: AnimatedProperty.opacity,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: baseOp,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: _parseOpacityValue(toVal, 1.0),
          ),
        );
      case 'stroke-opacity':
        if (strokePaintId == null) return;
        final double baseOp = ctx.doc.paints[strokePaintId].opacity;
        emitSetTrack(
          targetKind: TrackTargetKind.paint,
          targetId: strokePaintId,
          property: AnimatedProperty.opacity,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: baseOp,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: _parseOpacityValue(toVal, 1.0),
          ),
        );
      case 'stroke-width':
        if (strokePaintId == null) return;
        final double? v = _parseLength(toVal);
        if (v == null) return;
        final double baseSw = ctx.doc.paints[strokePaintId].strokeWidth;
        emitSetTrack(
          targetKind: TrackTargetKind.paint,
          targetId: strokePaintId,
          property: AnimatedProperty.strokeWidth,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: baseSw,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: v,
          ),
        );
      case 'stroke-dashoffset':
        if (strokePaintId == null) return;
        final double? v = _parseLength(toVal);
        if (v == null) return;
        final double baseOff = ctx.doc.paints[strokePaintId].dashOffset;
        emitSetTrack(
          targetKind: TrackTargetKind.paint,
          targetId: strokePaintId,
          property: AnimatedProperty.dashOffset,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: baseOff,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: v,
          ),
        );
      case 'stroke-dasharray':
        if (strokePaintId == null) return;
        final List<double>? baseDash = ctx.doc.paints[strokePaintId].dashArray;
        final String baseStr = baseDash != null && baseDash.isNotEmpty
            ? baseDash.join(' ')
            : 'none';
        final List<List<double>> arrays =
            _harmonizeDashArrays(<String>[baseStr, toVal]);
        emitSetTrack(
          targetKind: TrackTargetKind.paint,
          targetId: strokePaintId,
          property: AnimatedProperty.dashArray,
          valueType: KeyframeValueType.floatList,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.floatList,
            floatListValue: arrays[0],
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.floatList,
            floatListValue: arrays[1],
          ),
        );
      case 'x':
      case 'cx':
        final double? v = _parseLength(toVal);
        if (v == null) return;
        emitSetTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.positionX,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: node.transform.posX,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: v,
          ),
        );
      case 'y':
      case 'cy':
        final double? v = _parseLength(toVal);
        if (v == null) return;
        emitSetTrack(
          targetKind: TrackTargetKind.node,
          targetId: node.id,
          property: AnimatedProperty.positionY,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: node.transform.posY,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: v,
          ),
        );
      case 'r':
        if (geomId == null) return;
        final double? v = _parseLength(toVal);
        if (v == null) return;
        final IrGeometry g = ctx.doc.geometries[geomId];
        final double baseR = g.params.length > 2 ? g.params[2] : 0.0;
        for (final AnimatedProperty p in <AnimatedProperty>[
          AnimatedProperty.sizeX,
          AnimatedProperty.sizeY,
        ]) {
          emitSetTrack(
            targetKind: TrackTargetKind.geometry,
            targetId: geomId,
            property: p,
            valueType: KeyframeValueType.scalar,
            baseKf: IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.scalar,
              scalarValue: baseR,
            ),
            setKf: IrKeyframe(
              frame: frame,
              valueType: KeyframeValueType.scalar,
              scalarValue: v,
            ),
          );
        }
      case 'rx':
      case 'ry':
        if (geomId == null) return;
        final double? v = _parseLength(toVal);
        if (v == null) return;
        final IrGeometry g = ctx.doc.geometries[geomId];
        final bool isRect = g.kind == GeometryKind.rect;
        final AnimatedProperty p = isRect
            ? AnimatedProperty.cornerRadius
            : (attr == 'rx' ? AnimatedProperty.sizeX : AnimatedProperty.sizeY);
        final double baseV = isRect
            ? (g.params.length > (attr == 'rx' ? 4 : 5)
                ? g.params[attr == 'rx' ? 4 : 5]
                : 0.0)
            : (g.params.length > (attr == 'rx' ? 2 : 3)
                ? g.params[attr == 'rx' ? 2 : 3]
                : 0.0);
        emitSetTrack(
          targetKind: TrackTargetKind.geometry,
          targetId: geomId,
          property: p,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: baseV,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: v,
          ),
        );
      case 'width':
      case 'height':
        if (geomId == null) return;
        final double? v = _parseLength(toVal);
        if (v == null) return;
        final IrGeometry g = ctx.doc.geometries[geomId];
        final bool isW = attr == 'width';
        final double baseDim =
            g.params.length > (isW ? 2 : 3) ? g.params[isW ? 2 : 3] : 0.0;
        emitSetTrack(
          targetKind: TrackTargetKind.geometry,
          targetId: geomId,
          property: isW ? AnimatedProperty.sizeX : AnimatedProperty.sizeY,
          valueType: KeyframeValueType.scalar,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: baseDim,
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.scalar,
            scalarValue: v,
          ),
        );
      case 'd':
        if (geomId == null) return;
        final IrGeometry g = ctx.doc.geometries[geomId];
        g.kind = GeometryKind.morphPath;
        final (List<int> toVerbs, List<double> toCoords) =
            parseSvgPathData(toVal);
        final bool hasBase = g.verbs.isNotEmpty && g.coordinates.isNotEmpty;
        final (List<int> uVerbs, List<List<double>> uCoords) =
            harmonizeMorphPaths(<(List<int>, List<double>)>[
          if (hasBase) (g.verbs, g.coordinates),
          (toVerbs, toCoords),
        ]);
        if (uVerbs.isEmpty || uCoords.isEmpty) return;
        final List<double> baseC = uCoords.first;
        final List<double> setC = uCoords.last;
        g.verbs = uVerbs;
        g.coordinates = List<double>.of(baseC);
        emitSetTrack(
          targetKind: TrackTargetKind.geometry,
          targetId: geomId,
          property: AnimatedProperty.pathVertices,
          valueType: KeyframeValueType.floatList,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.floatList,
            floatListValue: List<double>.of(baseC),
          ),
          setKf: IrKeyframe(
            frame: frame,
            valueType: KeyframeValueType.floatList,
            floatListValue: List<double>.of(setC),
          ),
        );
    }
  }

  void _compileAnimateTransform(XmlElement el, IrNode node, _SvgContext ctx) {
    final _SmilTiming? timing = _resolveSmilTiming(el, ctx);
    if (timing == null) return;
    final _SmilValueSpec? valSpec = _extractSmilValueSpec(el);
    if (valSpec == null) return;

    final String type = (el.getAttribute('type') ?? 'translate').toLowerCase();
    final double beginSec = timing.beginSec;
    final double durSec = timing.durSec;
    final double? finiteReps = timing.finiteReps;

    final List<List<double>> keySplines = _parseKeySplines(el);
    final String calcMode =
        (el.getAttribute('calcMode') ?? 'linear').trim().toLowerCase();
    final bool isDiscrete = calcMode == 'discrete';
    final bool accumulateSum =
        (el.getAttribute('accumulate') ?? '').trim().toLowerCase() == 'sum';

    // Clear raw affineMatrix if animated via TRS so runtime composes cleanly.
    node.transform.affineMatrix = null;

    List<IrKeyframe> maybeUnroll(List<IrKeyframe> baseKfs) => finiteReps != null
        ? _unrollFiniteRepeats(
            baseKfs: baseKfs,
            durFrame: durSec * ctx.fps,
            repeatCount: finiteReps,
            accumulateSum: accumulateSum,
          )
        : baseKfs;

    void addTfTrack({
      required AnimatedProperty property,
      required KeyframeValueType valueType,
      required List<IrKeyframe> baseKfs,
      required IrKeyframe baseKf,
    }) {
      final List<IrKeyframe> unrolled = maybeUnroll(baseKfs);
      final List<IrKeyframe> kfs = <IrKeyframe>[
        if (beginSec > 1e-4)
          _cloneKeyframe(baseKf, 0.0)..interpolation = InterpolationMode.hold,
        ...unrolled,
      ];
      final IrTrack tr = IrTrack(
        targetKind: TrackTargetKind.node,
        targetId: node.id,
        property: property,
        valueType: valueType,
        keyframes: kfs,
      );
      ctx.anim.tracks.add(tr);
      ctx.trackMeta[tr] = _SmilTrackMeta(
        beginSec * ctx.fps,
        durSec * ctx.fps,
        revertBase: _cloneKeyframe(baseKf, 0.0)
          ..interpolation = InterpolationMode.hold,
      );
    }

    switch (type) {
      case 'translate':
        (double, double) parseTx(String rv) {
          final List<double> nums = _parseNumberList(rv);
          return (
            nums.isNotEmpty ? nums[0] : 0.0,
            nums.length > 1 ? nums[1] : 0.0,
          );
        }

        final List<(double, double)> pts;
        switch (valSpec.mode) {
          case _SmilValueMode.valueList:
            pts = <(double, double)>[
              for (final String rv in valSpec.values) parseTx(rv)
            ];
          case _SmilValueMode.fromTo:
            pts = <(double, double)>[
              parseTx(valSpec.from!),
              parseTx(valSpec.to!)
            ];
          case _SmilValueMode.fromBy:
            final (double fx, double fy) = parseTx(valSpec.from!);
            final (double bx, double by) = parseTx(valSpec.by!);
            pts = <(double, double)>[(fx, fy), (fx + bx, fy + by)];
          case _SmilValueMode.toOnly:
            pts = <(double, double)>[
              (node.transform.posX, node.transform.posY),
              parseTx(valSpec.to!),
            ];
          case _SmilValueMode.byOnly:
            pts = <(double, double)>[(0.0, 0.0), parseTx(valSpec.by!)];
        }
        final List<double> keyTimes = calcMode == 'paced'
            ? _computePacedKeyTimesVec2(pts)
            : _parseKeyTimes(el, pts.length, discrete: isDiscrete);
        final List<IrKeyframe> kfs = <IrKeyframe>[
          for (int i = 0; i < pts.length; i++)
            _makeKeyframe(
              frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
              valueType: KeyframeValueType.vec2,
              calcMode: calcMode == 'paced' ? 'linear' : calcMode,
              spline: i < keySplines.length ? keySplines[i] : null,
              vec2X: pts[i].$1,
              vec2Y: pts[i].$2,
            ),
        ];
        addTfTrack(
          property: AnimatedProperty.position,
          valueType: KeyframeValueType.vec2,
          baseKfs: kfs,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.vec2,
            vec2X: node.transform.posX,
            vec2Y: node.transform.posY,
          ),
        );
      case 'scale':
        (double, double) parseSc(String rv) {
          final List<double> nums = _parseNumberList(rv);
          final double sx = nums.isNotEmpty ? nums[0] : 1.0;
          return (sx, nums.length > 1 ? nums[1] : sx);
        }

        final List<(double, double)> pts;
        switch (valSpec.mode) {
          case _SmilValueMode.valueList:
            pts = <(double, double)>[
              for (final String rv in valSpec.values) parseSc(rv)
            ];
          case _SmilValueMode.fromTo:
            pts = <(double, double)>[
              parseSc(valSpec.from!),
              parseSc(valSpec.to!)
            ];
          case _SmilValueMode.fromBy:
            final (double fx, double fy) = parseSc(valSpec.from!);
            final (double bx, double by) = parseSc(valSpec.by!);
            pts = <(double, double)>[(fx, fy), (fx + bx, fy + by)];
          case _SmilValueMode.toOnly:
            pts = <(double, double)>[
              (node.transform.scaleX, node.transform.scaleY),
              parseSc(valSpec.to!),
            ];
          case _SmilValueMode.byOnly:
            final (double bx, double by) = parseSc(valSpec.by!);
            pts = <(double, double)>[
              (node.transform.scaleX, node.transform.scaleY),
              (node.transform.scaleX + bx, node.transform.scaleY + by),
            ];
        }
        final List<double> keyTimes = calcMode == 'paced'
            ? _computePacedKeyTimesVec2(pts)
            : _parseKeyTimes(el, pts.length, discrete: isDiscrete);
        final List<IrKeyframe> kfs = <IrKeyframe>[
          for (int i = 0; i < pts.length; i++)
            _makeKeyframe(
              frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
              valueType: KeyframeValueType.vec2,
              calcMode: calcMode == 'paced' ? 'linear' : calcMode,
              spline: i < keySplines.length ? keySplines[i] : null,
              vec2X: pts[i].$1,
              vec2Y: pts[i].$2,
            ),
        ];
        addTfTrack(
          property: AnimatedProperty.scale,
          valueType: KeyframeValueType.vec2,
          baseKfs: kfs,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.vec2,
            vec2X: node.transform.scaleX,
            vec2Y: node.transform.scaleY,
          ),
        );
      case 'rotate':
        bool pivotSet = false;
        void maybeSetPivot(List<double> nums) {
          if (!pivotSet && nums.length >= 3) {
            node.transform.anchorX = nums[1];
            node.transform.anchorY = nums[2];
            node.transform.posX += nums[1];
            node.transform.posY += nums[2];
            pivotSet = true;
          }
        }

        final List<double> rads = <double>[];
        switch (valSpec.mode) {
          case _SmilValueMode.valueList:
            for (final String rv in valSpec.values) {
              final List<double> nums = _parseNumberList(rv);
              maybeSetPivot(nums);
              rads.add((nums.isNotEmpty ? nums[0] : 0.0) * math.pi / 180.0);
            }
          case _SmilValueMode.fromTo:
            final List<double> fn = _parseNumberList(valSpec.from!);
            final List<double> tn = _parseNumberList(valSpec.to!);
            maybeSetPivot(fn);
            maybeSetPivot(tn);
            rads.add((fn.isNotEmpty ? fn[0] : 0.0) * math.pi / 180.0);
            rads.add((tn.isNotEmpty ? tn[0] : 0.0) * math.pi / 180.0);
          case _SmilValueMode.fromBy:
            final List<double> fn = _parseNumberList(valSpec.from!);
            final List<double> bn = _parseNumberList(valSpec.by!);
            maybeSetPivot(fn);
            maybeSetPivot(bn);
            final double fd = fn.isNotEmpty ? fn[0] : 0.0;
            final double bd = bn.isNotEmpty ? bn[0] : 0.0;
            rads.add(fd * math.pi / 180.0);
            rads.add((fd + bd) * math.pi / 180.0);
          case _SmilValueMode.toOnly:
            final List<double> tn = _parseNumberList(valSpec.to!);
            maybeSetPivot(tn);
            rads.add(node.transform.rotation);
            rads.add((tn.isNotEmpty ? tn[0] : 0.0) * math.pi / 180.0);
          case _SmilValueMode.byOnly:
            final List<double> bn = _parseNumberList(valSpec.by!);
            maybeSetPivot(bn);
            rads.add(0.0);
            rads.add((bn.isNotEmpty ? bn[0] : 0.0) * math.pi / 180.0);
        }
        final List<double> keyTimes = calcMode == 'paced'
            ? _computePacedKeyTimesScalar(rads)
            : _parseKeyTimes(el, rads.length, discrete: isDiscrete);
        final List<IrKeyframe> kfs = <IrKeyframe>[
          for (int i = 0; i < rads.length; i++)
            _makeKeyframe(
              frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
              valueType: KeyframeValueType.scalar,
              calcMode: calcMode == 'paced' ? 'linear' : calcMode,
              spline: i < keySplines.length ? keySplines[i] : null,
              scalarValue: rads[i],
            ),
        ];
        addTfTrack(
          property: AnimatedProperty.rotation,
          valueType: KeyframeValueType.scalar,
          baseKfs: kfs,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: node.transform.rotation,
          ),
        );
      case 'skewx':
      case 'skewy':
        final bool isY = type == 'skewy';
        if (isY) {
          // With skewAxis = pi/2, the runtime computes m10 = -tan(skew), so
          // negating the angle produces exact SVG skewY(angle) = [1, tan(a); 0, 1].
          node.transform.skewAxis = math.pi / 2.0;
        }
        final double sign = isY ? -1.0 : 1.0;
        double parseDeg(String rv) {
          final List<double> nums = _parseNumberList(rv);
          return sign * (nums.isNotEmpty ? nums[0] : 0.0) * math.pi / 180.0;
        }

        final List<double> rads;
        switch (valSpec.mode) {
          case _SmilValueMode.valueList:
            rads = <double>[
              for (final String rv in valSpec.values) parseDeg(rv)
            ];
          case _SmilValueMode.fromTo:
            rads = <double>[parseDeg(valSpec.from!), parseDeg(valSpec.to!)];
          case _SmilValueMode.fromBy:
            final double fr = parseDeg(valSpec.from!);
            final double br = parseDeg(valSpec.by!);
            rads = <double>[fr, fr + br];
          case _SmilValueMode.toOnly:
            rads = <double>[node.transform.skew, parseDeg(valSpec.to!)];
          case _SmilValueMode.byOnly:
            rads = <double>[0.0, parseDeg(valSpec.by!)];
        }
        final List<double> keyTimes = calcMode == 'paced'
            ? _computePacedKeyTimesScalar(rads)
            : _parseKeyTimes(el, rads.length, discrete: isDiscrete);
        final List<IrKeyframe> kfs = <IrKeyframe>[
          for (int i = 0; i < rads.length; i++)
            _makeKeyframe(
              frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
              valueType: KeyframeValueType.scalar,
              calcMode: calcMode == 'paced' ? 'linear' : calcMode,
              spline: i < keySplines.length ? keySplines[i] : null,
              scalarValue: rads[i],
            ),
        ];
        addTfTrack(
          property: AnimatedProperty.skew,
          valueType: KeyframeValueType.scalar,
          baseKfs: kfs,
          baseKf: IrKeyframe(
            frame: 0.0,
            valueType: KeyframeValueType.scalar,
            scalarValue: node.transform.skew,
          ),
        );
    }
  }

  void _compileAnimateMotion(XmlElement el, IrNode node, _SvgContext ctx) {
    final _SmilTiming? timing = _resolveSmilTiming(el, ctx);
    if (timing == null) return;

    // 1. Resolve motion path source: `<mpath>` > `path` attr > inline `values`/`from`/`to`/`by`.
    String? pathD;
    for (final XmlElement child in el.childElements) {
      if (child.name.local == 'mpath') {
        final String? href =
            child.getAttribute('href') ?? child.getAttribute('xlink:href');
        final String? refId =
            href != null && href.startsWith('#') ? href.substring(1) : null;
        if (refId != null) {
          pathD = ctx.elementsById[refId]?.getAttribute('d');
          if (pathD != null && pathD.isNotEmpty) break;
        }
      }
    }
    pathD ??= el.getAttribute('path');

    List<int> verbs = <int>[];
    List<double> coords = <double>[];
    List<double>? inlineProgressStops;
    if (pathD != null && pathD.trim().isNotEmpty) {
      (verbs, coords) = parseSvgPathData(pathD);
    } else {
      final _SmilValueSpec? valSpec = _extractSmilValueSpec(el);
      if (valSpec == null) return;
      (double, double) parsePt(String rv) {
        final List<double> nums = _parseNumberList(rv);
        return (
          nums.isNotEmpty ? nums[0] : 0.0,
          nums.length > 1 ? nums[1] : 0.0,
        );
      }

      final List<(double, double)> pts;
      switch (valSpec.mode) {
        case _SmilValueMode.valueList:
          pts = <(double, double)>[
            for (final String rv in valSpec.values) parsePt(rv)
          ];
        case _SmilValueMode.fromTo:
          pts = <(double, double)>[
            parsePt(valSpec.from!),
            parsePt(valSpec.to!)
          ];
        case _SmilValueMode.fromBy:
          final (double fx, double fy) = parsePt(valSpec.from!);
          final (double bx, double by) = parsePt(valSpec.by!);
          pts = <(double, double)>[(fx, fy), (fx + bx, fy + by)];
        case _SmilValueMode.toOnly:
          pts = <(double, double)>[(0.0, 0.0), parsePt(valSpec.to!)];
        case _SmilValueMode.byOnly:
          pts = <(double, double)>[(0.0, 0.0), parsePt(valSpec.by!)];
      }
      if (pts.isEmpty) return;
      verbs = <int>[PathVerb.moveTo];
      coords = <double>[pts.first.$1, pts.first.$2];
      for (int i = 1; i < pts.length; i++) {
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[pts[i].$1, pts[i].$2]);
      }
      if (pts.length == 1) {
        verbs.add(PathVerb.lineTo);
        coords.addAll(<double>[pts.first.$1, pts.first.$2]);
      }
      if (pts.length > 2) {
        inlineProgressStops = _computePacedKeyTimesVec2(pts);
      }
    }
    if (verbs.isEmpty || coords.isEmpty) return;

    final int motionGeomId = ctx.doc.geometries.length;
    ctx.doc.geometries.add(
      IrGeometry(
        kind: GeometryKind.staticPath,
        verbs: verbs,
        coordinates: coords,
      ),
    );
    node.motionPathGeometryId = motionGeomId;

    final double beginSec = timing.beginSec;
    final double durSec = timing.durSec;
    final double? finiteReps = timing.finiteReps;
    final bool freeze =
        (el.getAttribute('fill') ?? '').trim().toLowerCase() == 'freeze';

    // 2. Handle `rotate="auto" | "auto-reverse" | <angle>`.
    final String rotateRaw = (el.getAttribute('rotate') ?? '').trim();
    final String rotateLow = rotateRaw.toLowerCase();
    double? extraRotateRad;
    if (rotateLow == 'auto') {
      node.motionAutoOrient = true;
    } else if (rotateLow == 'auto-reverse') {
      node.motionAutoOrient = true;
      extraRotateRad = math.pi;
    } else if (rotateRaw.isNotEmpty) {
      node.motionAutoOrient = false;
      final List<double> nums = _parseNumberList(rotateRaw);
      if (nums.isNotEmpty) {
        extraRotateRad = _parseAngleRad(rotateRaw, nums[0]);
      }
    } else {
      node.motionAutoOrient = false;
    }

    if (extraRotateRad != null && extraRotateRad.abs() > 1e-6) {
      if (node.transform.affineMatrix != null &&
          node.transform.affineMatrix!.length >= 6) {
        final List<double> m = node.transform.affineMatrix!;
        final Affine2D cur = Affine2D(m[0], m[1], m[2], m[3], m[4], m[5]);
        node.transform.affineMatrix =
            Affine2D.rotate(extraRotateRad).multiply(cur).toList();
      } else {
        final double baseRot = node.transform.rotation;
        final double activeRot = baseRot + extraRotateRad;
        if (beginSec <= 1e-4 && (timing.isIndefinite || freeze)) {
          node.transform.rotation = activeRot;
        } else {
          if (beginSec <= 1e-4) {
            node.transform.rotation = activeRot;
          }
          final List<IrKeyframe> rotKfs = <IrKeyframe>[
            if (beginSec > 1e-4)
              IrKeyframe(
                frame: 0.0,
                valueType: KeyframeValueType.scalar,
                interpolation: InterpolationMode.hold,
                scalarValue: baseRot,
              ),
            IrKeyframe(
              frame: beginSec * ctx.fps,
              valueType: KeyframeValueType.scalar,
              interpolation: InterpolationMode.hold,
              scalarValue: activeRot,
            ),
          ];
          final IrTrack rotTr = IrTrack(
            targetKind: TrackTargetKind.node,
            targetId: node.id,
            property: AnimatedProperty.rotation,
            valueType: KeyframeValueType.scalar,
            keyframes: rotKfs,
          );
          ctx.anim.tracks.add(rotTr);
          ctx.trackMeta[rotTr] = _SmilTrackMeta(
            beginSec * ctx.fps,
            durSec * ctx.fps,
            revertBase: IrKeyframe(
              frame: 0.0,
              valueType: KeyframeValueType.scalar,
              interpolation: InterpolationMode.hold,
              scalarValue: baseRot,
            ),
          );
        }
      }
    }

    // 3. Resolve `calcMode` (default `paced` for `<animateMotion>`), `keyPoints`, `keyTimes`.
    final String calcMode =
        (el.getAttribute('calcMode') ?? 'paced').trim().toLowerCase();
    final bool isDiscrete = calcMode == 'discrete';
    final List<double>? explicitKeyPoints =
        _parseSemicolonNumbers(el.getAttribute('keyPoints'));
    final List<double> keyPoints = explicitKeyPoints ??
        (calcMode != 'paced' && inlineProgressStops != null
            ? inlineProgressStops
            : <double>[0.0, 1.0]);
    final List<double> keyTimes = calcMode == 'paced'
        ? _computePacedKeyTimesScalar(keyPoints)
        : _parseKeyTimes(el, keyPoints.length, discrete: isDiscrete);
    final List<List<double>> keySplines = _parseKeySplines(el);

    final List<IrKeyframe> baseKfs = <IrKeyframe>[
      for (int i = 0; i < keyPoints.length; i++)
        _makeKeyframe(
          frame: (beginSec + keyTimes[i] * durSec) * ctx.fps,
          valueType: KeyframeValueType.scalar,
          calcMode: calcMode == 'paced' ? 'linear' : calcMode,
          spline: i < keySplines.length ? keySplines[i] : null,
          scalarValue: keyPoints[i],
        ),
    ];

    final List<IrKeyframe> unrolled = finiteReps != null
        ? _unrollFiniteRepeats(
            baseKfs: baseKfs,
            durFrame: durSec * ctx.fps,
            repeatCount: finiteReps,
            accumulateSum: false,
          )
        : baseKfs;

    // `motionPathProgress = -1.0` disables motion path before `begin` and
    // after `end` when `fill="remove"`.
    final IrKeyframe inactiveMotionKf = IrKeyframe(
      frame: 0.0,
      valueType: KeyframeValueType.scalar,
      interpolation: InterpolationMode.hold,
      scalarValue: -1.0,
    );
    final List<IrKeyframe> kfs = <IrKeyframe>[
      if (beginSec > 1e-4) _cloneKeyframe(inactiveMotionKf, 0.0),
      ...unrolled,
    ];

    final IrTrack tr = IrTrack(
      targetKind: TrackTargetKind.node,
      targetId: node.id,
      property: AnimatedProperty.motionPathProgress,
      valueType: KeyframeValueType.scalar,
      keyframes: kfs,
    );
    ctx.anim.tracks.add(tr);
    ctx.trackMeta[tr] = _SmilTrackMeta(
      beginSec * ctx.fps,
      durSec * ctx.fps,
      revertBase: inactiveMotionKf,
    );
  }

  IrKeyframe _makeKeyframe({
    required double frame,
    required KeyframeValueType valueType,
    required String calcMode,
    List<double>? spline,
    double scalarValue = 0.0,
    double vec2X = 0.0,
    double vec2Y = 0.0,
    int colorValue = 0,
    List<double>? floatListValue,
  }) {
    InterpolationMode interp = InterpolationMode.linear;
    double x1 = 0.0, y1 = 0.0, x2 = 1.0, y2 = 1.0;
    if (calcMode == 'discrete') {
      interp = InterpolationMode.hold;
    } else if (calcMode == 'spline' && spline != null && spline.length >= 4) {
      interp = InterpolationMode.cubicBezier;
      x1 = spline[0];
      y1 = spline[1];
      x2 = spline[2];
      y2 = spline[3];
    }
    return IrKeyframe(
      frame: frame,
      valueType: valueType,
      interpolation: interp,
      easingX1: x1,
      easingY1: y1,
      easingX2: x2,
      easingY2: y2,
      scalarValue: scalarValue,
      vec2X: vec2X,
      vec2Y: vec2Y,
      colorValue: colorValue,
      floatListValue: floatListValue,
    );
  }

  _SmilValueSpec? _extractSmilValueSpec(XmlElement el) {
    final String? values = el.getAttribute('values');
    if (values != null && values.trim().isNotEmpty) {
      final List<String> list = values
          .split(';')
          .map((String s) => s.trim())
          .where((String s) => s.isNotEmpty)
          .toList();
      if (list.isNotEmpty) {
        return _SmilValueSpec(mode: _SmilValueMode.valueList, values: list);
      }
    }
    final String? from = el.getAttribute('from')?.trim();
    final String? to = el.getAttribute('to')?.trim();
    final String? by = el.getAttribute('by')?.trim();
    final bool hasFrom = from != null && from.isNotEmpty;
    final bool hasTo = to != null && to.isNotEmpty;
    final bool hasBy = by != null && by.isNotEmpty;
    if (hasFrom && hasTo) {
      return _SmilValueSpec(mode: _SmilValueMode.fromTo, from: from, to: to);
    }
    if (hasFrom && hasBy) {
      return _SmilValueSpec(mode: _SmilValueMode.fromBy, from: from, by: by);
    }
    if (hasTo) {
      return _SmilValueSpec(mode: _SmilValueMode.toOnly, to: to);
    }
    if (hasBy) {
      return _SmilValueSpec(mode: _SmilValueMode.byOnly, by: by);
    }
    return null;
  }

  List<double> _parseKeyTimes(
    XmlElement el,
    int count, {
    bool discrete = false,
  }) {
    final List<double>? parsed =
        _parseSemicolonNumbers(el.getAttribute('keyTimes'));
    if (parsed != null && parsed.length == count) return parsed;
    if (count <= 1) return <double>[0.0];
    if (discrete) {
      // Per SMIL 3.0 §3.9.2, discrete animations divide `dur` into `N` equal
      // intervals so the final value holds for its full `1/N` share.
      return List<double>.generate(count, (int i) => i / count);
    }
    return List<double>.generate(count, (int i) => i / (count - 1));
  }

  List<List<double>> _parseKeySplines(XmlElement el) {
    final String? raw = el.getAttribute('keySplines');
    if (raw == null || raw.trim().isEmpty) return const <List<double>>[];
    return raw
        .split(';')
        .map((String s) => _parseNumberList(s))
        .where((List<double> v) => v.length >= 4)
        .toList();
  }

  List<double>? _parseSemicolonNumbers(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final List<double> res = <double>[];
    for (final String part in raw.split(';')) {
      final double? v = double.tryParse(part.trim());
      if (v != null) res.add(v);
    }
    return res.isEmpty ? null : res;
  }

  /// Parses SMIL clock values: full (`hh:mm:ss(.fff)`), partial
  /// (`mm:ss(.fff)`), and timecount (`h`, `min`, `s`, `ms`, or bare seconds).
  double? _parseTimeSeconds(String? raw) {
    if (raw == null) return null;
    final String s = raw.trim().toLowerCase();
    if (s.isEmpty) return null;

    // Full or partial clock value: `[+-]?hh:mm:ss(.f)?` or `[+-]?mm:ss(.f)?`
    if (s.contains(':')) {
      double sign = 1.0;
      String body = s;
      if (body.startsWith('-')) {
        sign = -1.0;
        body = body.substring(1).trim();
      } else if (body.startsWith('+')) {
        body = body.substring(1).trim();
      }
      final List<String> parts = body.split(':');
      if (parts.length == 3) {
        final double? hh = double.tryParse(parts[0]);
        final double? mm = double.tryParse(parts[1]);
        final double? ss = double.tryParse(parts[2]);
        if (hh != null && mm != null && ss != null) {
          return sign * (hh * 3600.0 + mm * 60.0 + ss);
        }
      } else if (parts.length == 2) {
        final double? mm = double.tryParse(parts[0]);
        final double? ss = double.tryParse(parts[1]);
        if (mm != null && ss != null) {
          return sign * (mm * 60.0 + ss);
        }
      }
      return null;
    }

    if (s.endsWith('ms')) {
      final double? v = double.tryParse(s.substring(0, s.length - 2));
      return v == null ? null : v / 1000.0;
    }
    if (s.endsWith('min')) {
      final double? v = double.tryParse(s.substring(0, s.length - 3));
      return v == null ? null : v * 60.0;
    }
    if (s.endsWith('h')) {
      final double? v = double.tryParse(s.substring(0, s.length - 1));
      return v == null ? null : v * 3600.0;
    }
    if (s.endsWith('s')) {
      return double.tryParse(s.substring(0, s.length - 1));
    }
    return double.tryParse(s);
  }

  CodecTileMode _parseSpreadMethod(String? raw) => switch (raw) {
        'reflect' => CodecTileMode.mirror,
        'repeat' => CodecTileMode.repeated,
        _ => CodecTileMode.clamp,
      };

  static String? _extractUrlId(String? raw) {
    if (raw == null) return null;
    final RegExpMatch? m =
        RegExp('''url\\(\\s*['"]?#([^)'"\\s]+)['"]?\\s*\\)''').firstMatch(raw);
    return m?.group(1);
  }

  static double _parseAngleRad(String raw, double numVal) {
    final String low = raw.toLowerCase();
    if (low.contains('grad')) return numVal * math.pi / 200.0;
    if (low.contains('rad')) return numVal;
    if (low.contains('turn')) return numVal * 2.0 * math.pi;
    return numVal * math.pi / 180.0;
  }

  /// Parses a CSS/SVG length value into logical pixels at 96 DPI, supporting
  /// `px`, `pt`, `pc`, `in`, `cm`, `mm`, `q`, `em`, `rem`, and `%`.
  static double? _parseCssLength(
    String? raw, {
    double fontSize = 16.0,
    double rootFontSize = 16.0,
    double? percentBase,
  }) {
    if (raw == null) return null;
    final String s = raw.trim();
    if (s.isEmpty) return null;
    final RegExpMatch? m = RegExp(
      r'^([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)\s*(px|pt|pc|in|cm|mm|q|rem|em|%)?$',
      caseSensitive: false,
    ).firstMatch(s);
    if (m == null) return null;
    final double? v = double.tryParse(m.group(1)!);
    if (v == null) return null;
    final String unit = (m.group(2) ?? '').toLowerCase();
    return switch (unit) {
      '' || 'px' => v,
      'pt' => v * 96.0 / 72.0,
      'pc' => v * 16.0,
      'in' => v * 96.0,
      'cm' => v * 96.0 / 2.54,
      'mm' => v * 96.0 / 25.4,
      'q' => v * 96.0 / 101.6,
      'em' => v * fontSize,
      'rem' => v * rootFontSize,
      '%' => percentBase != null ? (v / 100.0) * percentBase : v,
      _ => v,
    };
  }

  static double? _parseLength(String? raw) => _parseCssLength(raw);

  /// Parses a CSS/SVG opacity value (`0..1` or `0%..100%`), clamped to `[0, 1]`.
  static double _parseOpacityValue(String? raw, double fallback) {
    if (raw == null) return fallback;
    final String s = raw.trim();
    if (s.isEmpty) return fallback;
    if (s.endsWith('%')) {
      final double? v = double.tryParse(s.substring(0, s.length - 1).trim());
      return v != null ? (v / 100.0).clamp(0.0, 1.0) : fallback;
    }
    final double? v = double.tryParse(s);
    return v != null ? v.clamp(0.0, 1.0) : fallback;
  }

  /// Resolves a CSS color string, substituting [currentColor] for `currentColor`.
  static int? _resolveCssColorValue(String? raw, int currentColor) {
    if (raw == null) return null;
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.toLowerCase() == 'currentcolor') return currentColor;
    return parseCssColor(trimmed);
  }

  /// Parses CSS `mix-blend-mode` into [CodecBlendMode].
  static CodecBlendMode _parseBlendMode(String? raw) {
    if (raw == null) return CodecBlendMode.srcOver;
    return switch (raw.trim().toLowerCase()) {
      'multiply' => CodecBlendMode.multiply,
      'screen' => CodecBlendMode.screen,
      'overlay' => CodecBlendMode.overlay,
      'darken' => CodecBlendMode.darken,
      'lighten' => CodecBlendMode.lighten,
      'color-dodge' => CodecBlendMode.colorDodge,
      'color-burn' => CodecBlendMode.colorBurn,
      'hard-light' => CodecBlendMode.hardLight,
      'soft-light' => CodecBlendMode.softLight,
      'difference' => CodecBlendMode.difference,
      'exclusion' => CodecBlendMode.exclusion,
      'hue' => CodecBlendMode.hue,
      'saturation' => CodecBlendMode.saturation,
      'color' => CodecBlendMode.color,
      'luminosity' => CodecBlendMode.luminosity,
      'plus-lighter' => CodecBlendMode.plus,
      _ => CodecBlendMode.srcOver,
    };
  }

  /// Parses a static `stroke-dasharray` list supporting CSS length units, `%`
  /// (relative to [viewportDiag]), and SVG spec odd-length doubling.
  static List<double>? _parseStaticDashArray(
    String raw, {
    required double fontSize,
    required double rootFontSize,
    required double viewportDiag,
  }) {
    final List<String> tokens = raw
        .trim()
        .split(RegExp(r'[\s,]+'))
        .where((String t) => t.isNotEmpty)
        .toList();
    final List<double> out = <double>[];
    for (final String tok in tokens) {
      final double? v = _parseCssLength(
        tok,
        fontSize: fontSize,
        rootFontSize: rootFontSize,
        percentBase: viewportDiag,
      );
      if (v != null && v >= 0.0) {
        out.add(v);
      }
    }
    if (out.isEmpty) return null;
    return out.length.isOdd ? <double>[...out, ...out] : out;
  }

  /// Computes cascaded stylesheet + inline CSS declarations for [el] with
  /// custom-property `var(...)` resolution BEFORE shorthand expansion.
  static Map<String, String> _computeElementCascadedCss(
    XmlElement el,
    Map<String, String> inheritedVars,
    _SvgContext ctx,
  ) {
    final List<_CssDecl> inlineDecls = _parseStyleAttrDecls(el);
    final List<_CssRule> matched = <_CssRule>[];
    if (ctx.cssRules.isNotEmpty) {
      for (final _CssRule rule in ctx.cssRules) {
        if (rule.selector.matches(el)) matched.add(rule);
      }
      if (matched.length > 1) {
        matched.sort((_CssRule a, _CssRule b) {
          final int sp =
              a.selector.specificity.compareTo(b.selector.specificity);
          return sp != 0 ? sp : a.order.compareTo(b.order);
        });
      }
    }
    final Map<String, String> mergedVars = <String, String>{...inheritedVars};
    void collectVarsPass({required bool important}) {
      for (final _CssRule r in matched) {
        for (final _CssDecl d in r.declarations) {
          if (d.important != important || !d.name.startsWith('--')) continue;
          mergedVars[d.name] = d.value;
        }
      }
      for (final _CssDecl d in inlineDecls) {
        if (d.important != important || !d.name.startsWith('--')) continue;
        mergedVars[d.name] = d.value;
      }
    }

    collectVarsPass(important: false);
    collectVarsPass(important: true);
    if (mergedVars.isNotEmpty) {
      mergedVars.updateAll(
        (String _, String v) =>
            v.contains('var(') ? _resolveCssVars(v, mergedVars) : v,
      );
    }

    final Map<String, String> cascaded = <String, String>{};
    void applyDeclsPass({required bool important}) {
      for (final _CssRule r in matched) {
        for (final _CssDecl d in r.declarations) {
          if (d.important != important || d.name.startsWith('--')) continue;
          final String val = d.value.contains('var(')
              ? _resolveCssVars(d.value, mergedVars)
              : d.value;
          _applyCssDeclaration(cascaded, d.name, val);
        }
      }
      for (final _CssDecl d in inlineDecls) {
        if (d.important != important || d.name.startsWith('--')) continue;
        final String val = d.value.contains('var(')
            ? _resolveCssVars(d.value, mergedVars)
            : d.value;
        _applyCssDeclaration(cascaded, d.name, val);
      }
    }

    applyDeclsPass(important: false);
    applyDeclsPass(important: true);
    return cascaded;
  }

  static double _parseGradientCoord(
    String? raw,
    double defaultFraction,
    double dimension,
    bool userSpace,
  ) {
    if (raw == null) return defaultFraction * dimension;
    final String s = raw.trim();
    if (s.endsWith('%')) {
      final double? v = double.tryParse(s.substring(0, s.length - 1));
      return v != null ? (v / 100.0) * dimension : defaultFraction * dimension;
    }
    final double? v = userSpace ? _parseCssLength(s) : double.tryParse(s);
    if (v == null) return defaultFraction * dimension;
    return userSpace ? v : v * dimension;
  }

  static double _parsePercentOrNumber(String? raw, double fallback) {
    if (raw == null) return fallback;
    final String s = raw.trim();
    if (s.endsWith('%')) {
      final double? v = double.tryParse(s.substring(0, s.length - 1));
      return v != null ? v / 100.0 : fallback;
    }
    return double.tryParse(s) ?? fallback;
  }

  static List<double> _parseNumberList(String raw) {
    final RegExp re = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');
    return re
        .allMatches(raw)
        .map((RegExpMatch m) => double.parse(m.group(0)!))
        .toList();
  }

  static List<_CssDecl> _parseStyleAttrDecls(XmlElement el) {
    final String? style = el.getAttribute('style');
    if (style == null || style.trim().isEmpty) return const <_CssDecl>[];
    try {
      final List<css_parser.Message> errors = <css_parser.Message>[];
      final css.StyleSheet sheet = css_parser.parse(
        '* { $style }',
        errors: errors,
        options: _cssOptions,
      );
      for (final css.TreeNode node in sheet.topLevels) {
        if (node is css.RuleSet) {
          return _extractCssDecls(node.declarationGroup);
        }
      }
    } on Object {
      // Guard against unhandled csslib 1.0.2 parser errors on malformed inline styles.
    }
    return const <_CssDecl>[];
  }

  static Map<String, String> _parseStyleAttr(XmlElement el) {
    final List<_CssDecl> decls = _parseStyleAttrDecls(el);
    if (decls.isEmpty) return const <String, String>{};
    final Map<String, String> map = <String, String>{};
    for (final _CssDecl d in decls) {
      map[d.name] = d.value;
    }
    return map;
  }
}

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
          viewportWidth * viewportWidth + viewportHeight * viewportHeight) /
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

/// `package:csslib` AST visitor that extracts the SVG path string argument
/// from a CSS `path([<fill-rule>,] <string>)` function value.
final class _CssPathFunctionVisitor extends css.Visitor {
  String? pathData;
  bool _inPathFunc = false;
  final List<css.Expression> _args = <css.Expression>[];

  @override
  void visitFunctionTerm(css.FunctionTerm node) {
    if (pathData != null) return;
    if (node.text.trim().toLowerCase() != 'path') return;
    _inPathFunc = true;
    _args.clear();
    super.visitFunctionTerm(node);
    _inPathFunc = false;

    int idx = 0;
    if (_args.length >= 2 &&
        _args[0] is css.LiteralTerm &&
        _args[1] is css.OperatorComma) {
      final String rule =
          (_args[0] as css.LiteralTerm).text.trim().toLowerCase();
      if (rule != 'nonzero' && rule != 'evenodd') return;
      idx = 2;
    }
    if (_args.length != idx + 1) return;
    final css.Expression arg = _args[idx];
    if (arg is! css.LiteralTerm) return;
    final String text = arg.text.trim();
    if (text.length < 2) return;
    final String quote = text[0];
    if ((quote != "'" && quote != '"') || text[text.length - 1] != quote) {
      return;
    }
    final String inner = text
        .substring(1, text.length - 1)
        .replaceAll(r"\'", "'")
        .replaceAll(r'\"', '"')
        .replaceAll(r'\\', r'\')
        .trim();
    if (inner.isNotEmpty) {
      pathData = inner;
    }
  }

  @override
  void visitExpressions(css.Expressions node) {
    if (_inPathFunc) {
      _args.addAll(node.expressions);
      return;
    }
    super.visitExpressions(node);
  }
}

/// Custom `csslib` printer that preserves color-named identifiers (e.g.,
/// `gold`, `red`, `cyan` in `animation: gold 1s;`) instead of printing the
/// synthesized `#rrggbb` hex that `csslib`'s parser creates for named colors.
final class _IdentPreservingCssPrinter extends css.CssPrinter {
  @override
  void visitHexColorTerm(css.HexColorTerm node) {
    final String? raw = node.span?.text.trim();
    if (raw != null &&
        raw.isNotEmpty &&
        !raw.startsWith('#') &&
        RegExp(r'^[A-Za-z_][\w-]*$').hasMatch(raw)) {
      emit(raw);
      return;
    }
    super.visitHexColorTerm(node);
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

/// `package:csslib` AST visitor that collects stylesheet [css.RuleSet]s,
/// `@font-face` rules, `@media screen`/`all` rules, and `@keyframes` directives
/// into [_SvgContext].
final class _SvgCssAstCollector extends css.Visitor {
  _SvgCssAstCollector(this.ctx);

  final _SvgContext ctx;
  List<_CssKeyframeStop>? _activeKeyframeStops;
  bool _inKeyframeBlock = false;
  bool _collectingBlockSelectors = false;
  bool _inFontFace = false;
  final List<double> _currentBlockOffsets = <double>[];
  final Map<String, String> _currentBlockDecls = <String, String>{};
  final Map<String, String> _currentFontFaceDecls = <String, String>{};

  @override
  void visitMediaDirective(css.MediaDirective node) {
    // Apply `@media screen`, `@media all`, `@media only screen`, and
    // `@media not print` blocks while skipping `@media print` and conditional
    // media-feature queries (such as `prefers-reduced-motion`).
    bool matches = node.mediaQueries.isEmpty;
    for (final css.MediaQuery q in node.mediaQueries) {
      if (q.expressions.isNotEmpty) continue;
      final String type =
          q.hasMediaType ? q.mediaType.trim().toLowerCase() : 'all';
      final bool isNot = q.hasUnary && q.unary.toLowerCase() == 'not';
      final bool baseMatch = type == 'all' || type == 'screen';
      if (isNot ? !baseMatch : baseMatch) {
        matches = true;
        break;
      }
    }
    if (!matches) return;
    for (final css.TreeNode rule in node.rules) {
      rule.visit(this);
    }
  }

  @override
  void visitSupportsDirective(css.SupportsDirective node) {}

  @override
  void visitFontFaceDirective(css.FontFaceDirective node) {
    _inFontFace = true;
    _currentFontFaceDecls.clear();
    super.visitFontFaceDirective(node);
    _inFontFace = false;
    final String? rawFamily = _currentFontFaceDecls['font-family'];
    final String? rawSrc = _currentFontFaceDecls['src'];
    if (rawFamily != null && rawSrc != null) {
      SvgAnimationFrontend._registerInlineFontFace(rawFamily, rawSrc, ctx);
    }
  }

  @override
  void visitKeyFrameDirective(css.KeyFrameDirective node) {
    final String name = (node.name?.name ?? '').trim();
    if (name.isEmpty) return;
    final List<_CssKeyframeStop> rawStops = <_CssKeyframeStop>[];
    _activeKeyframeStops = rawStops;
    super.visitKeyFrameDirective(node);
    _activeKeyframeStops = null;
    if (rawStops.isNotEmpty) {
      // Merge duplicate keyframe offsets in source order so properties from
      // earlier blocks at the same offset are preserved rather than overwritten.
      final List<_CssKeyframeStop> merged = <_CssKeyframeStop>[];
      for (final _CssKeyframeStop s in rawStops) {
        final int idx = merged.indexWhere(
          (_CssKeyframeStop m) => (m.offset - s.offset).abs() < 1e-6,
        );
        if (idx >= 0) {
          merged[idx].declarations.addAll(s.declarations);
        } else {
          merged.add(
            _CssKeyframeStop(s.offset, Map<String, String>.of(s.declarations)),
          );
        }
      }
      merged.sort(
        (_CssKeyframeStop a, _CssKeyframeStop b) =>
            a.offset.compareTo(b.offset),
      );
      ctx.cssKeyframes[name] = merged;
    }
  }

  @override
  void visitKeyFrameBlock(css.KeyFrameBlock node) {
    if (_activeKeyframeStops == null) return;
    _inKeyframeBlock = true;
    _collectingBlockSelectors = true;
    _currentBlockOffsets.clear();
    _currentBlockDecls.clear();
    super.visitKeyFrameBlock(node);
    _inKeyframeBlock = false;
    _collectingBlockSelectors = false;
    if (_currentBlockDecls.isNotEmpty) {
      for (final double off in _currentBlockOffsets) {
        _activeKeyframeStops!.add(
          _CssKeyframeStop(off, Map<String, String>.of(_currentBlockDecls)),
        );
      }
    }
  }

  @override
  void visitExpressions(css.Expressions node) {
    if (_inKeyframeBlock && _collectingBlockSelectors) {
      for (final css.Expression expr in node.expressions) {
        if (expr is css.PercentageTerm) {
          final Object v = expr.value;
          final double? pct =
              v is num ? v.toDouble() : double.tryParse(expr.text);
          if (pct != null) {
            _currentBlockOffsets.add((pct / 100.0).clamp(0.0, 1.0));
          }
        } else if (expr is css.LiteralTerm) {
          final String low = expr.text.trim().toLowerCase();
          if (low == 'from') {
            _currentBlockOffsets.add(0.0);
          } else if (low == 'to') {
            _currentBlockOffsets.add(1.0);
          }
        }
      }
      return;
    }
    super.visitExpressions(node);
  }

  @override
  void visitDeclarationGroup(css.DeclarationGroup node) {
    if (_inFontFace) {
      for (final _CssDecl d in SvgAnimationFrontend._extractCssDecls(node)) {
        _currentFontFaceDecls[d.name] = d.value;
      }
      return;
    }
    if (_inKeyframeBlock) {
      _collectingBlockSelectors = false;
      for (final _CssDecl d in SvgAnimationFrontend._extractCssDecls(node)) {
        _currentBlockDecls[d.name] = d.value;
      }
      return;
    }
    super.visitDeclarationGroup(node);
  }

  @override
  void visitRuleSet(css.RuleSet node) {
    final css.SelectorGroup? group = node.selectorGroup;
    if (group == null) return;
    final List<_CssDecl> decls =
        SvgAnimationFrontend._extractCssDecls(node.declarationGroup);
    if (decls.isEmpty) return;
    for (final css.Selector sel in group.selectors) {
      final _CssSelector? compiled = _CssSelector.fromAst(sel);
      if (compiled != null) {
        ctx.cssRules.add(
          _CssRule(
            selector: compiled,
            declarations: decls,
            order: ctx.cssRules.length,
          ),
        );
      }
    }
  }
}

enum _CssCombinator { descendant, child, adjacentSibling, generalSibling }

final class _CssSelector {
  const _CssSelector({
    required this.compounds,
    required this.combinators,
    required this.specificity,
  });

  final List<List<css.SimpleSelector>> compounds;
  // combinators[i] links compounds[i] to compounds[i + 1].
  final List<_CssCombinator> combinators;
  final int specificity;

  static _CssSelector? fromAst(css.Selector selector) {
    final List<css.SimpleSelectorSequence> seqs =
        selector.simpleSelectorSequences;
    if (seqs.isEmpty) return null;

    final List<List<css.SimpleSelector>> compounds =
        <List<css.SimpleSelector>>[];
    final List<_CssCombinator> combinators = <_CssCombinator>[];
    List<css.SimpleSelector> current = <css.SimpleSelector>[];
    int totalSpec = 0;

    for (int i = 0; i < seqs.length; i++) {
      final css.SimpleSelectorSequence seq = seqs[i];
      if (i > 0 && !seq.isCombinatorNone) {
        if (current.isEmpty) return null;
        compounds.add(current);
        current = <css.SimpleSelector>[];
        if (seq.isCombinatorGreater) {
          combinators.add(_CssCombinator.child);
        } else if (seq.isCombinatorPlus) {
          combinators.add(_CssCombinator.adjacentSibling);
        } else if (seq.isCombinatorTilde) {
          combinators.add(_CssCombinator.generalSibling);
        } else {
          combinators.add(_CssCombinator.descendant);
        }
      }
      current.add(seq.simpleSelector);
      totalSpec += _simpleSpecificity(seq.simpleSelector);
    }
    if (current.isEmpty) return null;
    compounds.add(current);
    if (combinators.length != compounds.length - 1) return null;

    return _CssSelector(
      compounds: compounds,
      combinators: combinators,
      specificity: totalSpec,
    );
  }

  static int _simpleSpecificity(css.SimpleSelector s) {
    if (s is css.IdSelector) return 10000;
    if (s is css.ClassSelector ||
        s is css.AttributeSelector ||
        s is css.PseudoClassSelector) {
      return 100;
    }
    if (s is css.NegationSelector) {
      return s.negationArg != null ? _simpleSpecificity(s.negationArg!) : 0;
    }
    if (s is css.NamespaceSelector) {
      final css.SimpleSelector? inner = s.nameAsSimpleSelector;
      return inner != null ? _simpleSpecificity(inner) : 0;
    }
    if (s is css.ElementSelector) {
      return s.isWildcard ? 0 : 1;
    }
    return 0;
  }

  static bool _matchesNthExpr(int index1Based, String exprRaw) {
    final String expr = exprRaw.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    if (expr == 'odd') return index1Based.isOdd;
    if (expr == 'even') return index1Based.isEven;
    final int? exact = int.tryParse(expr);
    if (exact != null) return index1Based == exact;
    final RegExpMatch? m = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(expr);
    if (m == null) return false;
    final String aStr = m.group(1)!;
    final int a =
        aStr.isEmpty || aStr == '+' ? 1 : (aStr == '-' ? -1 : int.parse(aStr));
    final int b = m.group(2) != null ? int.parse(m.group(2)!) : 0;
    if (a == 0) return index1Based == b;
    final int diff = index1Based - b;
    if (a > 0) return diff >= 0 && diff % a == 0;
    return diff <= 0 && (-diff) % (-a) == 0;
  }

  static bool _matchesAttribute(css.AttributeSelector sel, XmlElement el) {
    final String? attrVal = el.getAttribute(sel.name);
    if (attrVal == null) return false;
    final int op = sel.operatorKind;
    if (op == css_parser.TokenKind.NO_MATCH) return true;
    final Object? rawVal = sel.value;
    if (rawVal == null) return false;
    final String target =
        rawVal is css.Identifier ? rawVal.name : rawVal.toString();
    return switch (op) {
      css_parser.TokenKind.EQUALS => attrVal == target,
      css_parser.TokenKind.INCLUDES =>
        attrVal.trim().split(RegExp(r'\s+')).contains(target),
      css_parser.TokenKind.DASH_MATCH =>
        attrVal == target || attrVal.startsWith('$target-'),
      css_parser.TokenKind.PREFIX_MATCH =>
        target.isNotEmpty && attrVal.startsWith(target),
      css_parser.TokenKind.SUFFIX_MATCH =>
        target.isNotEmpty && attrVal.endsWith(target),
      css_parser.TokenKind.SUBSTRING_MATCH =>
        target.isNotEmpty && attrVal.contains(target),
      _ => false,
    };
  }

  static bool _matchesSimple(css.SimpleSelector s, XmlElement el) {
    if (s is css.ElementSelector) {
      if (s.isWildcard) return true;
      return el.name.local.toLowerCase() == s.name.toLowerCase();
    }
    if (s is css.NamespaceSelector) {
      final css.SimpleSelector? inner = s.nameAsSimpleSelector;
      return inner != null && _matchesSimple(inner, el);
    }
    if (s is css.IdSelector) {
      return el.getAttribute('id') == s.name;
    }
    if (s is css.ClassSelector) {
      final String? clsAttr = el.getAttribute('class');
      if (clsAttr == null || clsAttr.isEmpty) return false;
      return clsAttr.trim().split(RegExp(r'\s+')).contains(s.name);
    }
    if (s is css.AttributeSelector) {
      return _matchesAttribute(s, el);
    }
    if (s is css.NegationSelector) {
      final css.SimpleSelector? arg = s.negationArg;
      return arg != null && !_matchesSimple(arg, el);
    }
    if (s is css.PseudoClassFunctionSelector) {
      final String name = s.name.toLowerCase();
      final XmlElement? parent = el.parentElement;
      final List<XmlElement>? siblings = parent?.childElements.toList();
      if (siblings == null) return false;
      final String argStr = SvgAnimationFrontend._printCssNode(s.argument);
      if (name == 'nth-child') {
        final int idx0 = siblings.indexOf(el);
        return idx0 >= 0 && _matchesNthExpr(idx0 + 1, argStr);
      }
      if (name == 'nth-last-child') {
        final int idx0 = siblings.indexOf(el);
        return idx0 >= 0 && _matchesNthExpr(siblings.length - idx0, argStr);
      }
      if (name == 'nth-of-type') {
        final List<XmlElement> sameTag = siblings
            .where((XmlElement sib) => sib.name.local == el.name.local)
            .toList();
        final int tIdx = sameTag.indexOf(el);
        return tIdx >= 0 && _matchesNthExpr(tIdx + 1, argStr);
      }
      if (name == 'nth-last-of-type') {
        final List<XmlElement> sameTag = siblings
            .where((XmlElement sib) => sib.name.local == el.name.local)
            .toList();
        final int tIdx = sameTag.indexOf(el);
        return tIdx >= 0 && _matchesNthExpr(sameTag.length - tIdx, argStr);
      }
      return false;
    }
    if (s is css.PseudoClassSelector) {
      final String name = s.name.toLowerCase();
      if (name == 'root') return el.parentElement == null;
      if (name == 'empty') {
        for (final XmlNode child in el.nodes) {
          if (child is XmlElement) return false;
          if (child is XmlText && child.value.isNotEmpty) return false;
          if (child is XmlCDATA && child.value.isNotEmpty) return false;
        }
        return true;
      }
      final XmlElement? parent = el.parentElement;
      final List<XmlElement>? siblings = parent?.childElements.toList();
      final int idx0 = siblings?.indexOf(el) ?? -1;
      if (name == 'first-child') return idx0 == 0;
      if (name == 'last-child') {
        return siblings != null && idx0 == siblings.length - 1;
      }
      if (name == 'only-child') {
        return siblings != null && siblings.length == 1 && idx0 == 0;
      }
      if (name == 'first-of-type' ||
          name == 'last-of-type' ||
          name == 'only-of-type') {
        if (siblings == null) return false;
        final List<XmlElement> sameTag = siblings
            .where((XmlElement sib) => sib.name.local == el.name.local)
            .toList();
        if (sameTag.isEmpty) return false;
        if (name == 'first-of-type') return identical(sameTag.first, el);
        if (name == 'last-of-type') return identical(sameTag.last, el);
        return sameTag.length == 1 && identical(sameTag.first, el);
      }
      // Unsupported dynamic pseudo-class (e.g. :hover) does not match static
      return false;
    }
    return false;
  }

  static bool _matchesCompound(
      List<css.SimpleSelector> compound, XmlElement el) {
    for (final css.SimpleSelector s in compound) {
      if (!_matchesSimple(s, el)) return false;
    }
    return true;
  }

  bool _matchAt(XmlElement el, int idx) {
    if (!_matchesCompound(compounds[idx], el)) return false;
    if (idx == 0) return true;
    final _CssCombinator comb = combinators[idx - 1];
    switch (comb) {
      case _CssCombinator.child:
        final XmlElement? p = el.parentElement;
        return p != null && _matchAt(p, idx - 1);
      case _CssCombinator.descendant:
        XmlElement? p = el.parentElement;
        while (p != null) {
          if (_matchAt(p, idx - 1)) return true;
          p = p.parentElement;
        }
        return false;
      case _CssCombinator.adjacentSibling:
        final XmlElement? prev = _prevElementSibling(el);
        return prev != null && _matchAt(prev, idx - 1);
      case _CssCombinator.generalSibling:
        XmlElement? prev = _prevElementSibling(el);
        while (prev != null) {
          if (_matchAt(prev, idx - 1)) return true;
          prev = _prevElementSibling(prev);
        }
        return false;
    }
  }

  static XmlElement? _prevElementSibling(XmlElement el) {
    final XmlElement? parent = el.parentElement;
    if (parent == null) return null;
    XmlElement? prev;
    for (final XmlElement sib in parent.childElements) {
      if (identical(sib, el)) return prev;
      prev = sib;
    }
    return null;
  }

  bool matches(XmlElement el) => _matchAt(el, compounds.length - 1);
}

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

final class _InheritedStyle {
  const _InheritedStyle({
    this.fill,
    this.stroke,
    this.color = 0xFF000000,
    this.opacity = 1.0,
    this.parentOpacity = 1.0,
    this.fillOpacity = 1.0,
    this.strokeOpacity = 1.0,
    this.strokeWidth = 1.0,
    this.strokeCap = CodecStrokeCap.butt,
    this.strokeJoin = CodecStrokeJoin.miter,
    this.strokeMiterLimit = 4.0,
    this.dashArray,
    this.dashOffset = 0.0,
    this.fillRule = PathFillRule.nonZero,
    this.visible = true,
    this.displayNone = false,
    this.visibilityHidden = false,
    this.blendMode = CodecBlendMode.srcOver,
    this.paintOrder,
    this.dominantBaseline,
    this.overflow,
    this.markerStart,
    this.markerMid,
    this.markerEnd,
    this.fontFamily,
    this.fontSize = 16.0,
    this.fontWeight = 400,
    this.italic = false,
    this.letterSpacing = 0.0,
    this.textAlign = 0,
    this.customProps = const <String, String>{},
    this.mask,
    this.filter,
    this.clipPath,
    this.animationName,
    this.animationDuration,
    this.animationDelay,
    this.animationTimingFunction,
    this.animationIterationCount,
    this.animationDirection,
    this.animationFillMode,
    this.animationPlayState,
    this.transform,
    this.transformOrigin,
    this.transformBox,
    this.pathData,
  });

  final String? fill;
  final String? stroke;
  final int color;
  final double opacity;
  final double parentOpacity;
  final double fillOpacity;
  final double strokeOpacity;
  final double strokeWidth;
  final CodecStrokeCap strokeCap;
  final CodecStrokeJoin strokeJoin;
  final double strokeMiterLimit;
  final List<double>? dashArray;
  final double dashOffset;
  final PathFillRule fillRule;
  final bool visible;
  final bool displayNone;
  final bool visibilityHidden;
  final CodecBlendMode blendMode;
  final String? paintOrder;
  final String? dominantBaseline;
  final String? overflow;
  final String? markerStart;
  final String? markerMid;
  final String? markerEnd;
  final String? fontFamily;
  final double fontSize;
  final int fontWeight;
  final bool italic;
  final double letterSpacing;
  final int textAlign;
  final Map<String, String> customProps;
  // Non-inherited element-level CSS properties
  final String? mask;
  final String? filter;
  final String? clipPath;
  final String? animationName;
  final String? animationDuration;
  final String? animationDelay;
  final String? animationTimingFunction;
  final String? animationIterationCount;
  final String? animationDirection;
  final String? animationFillMode;
  final String? animationPlayState;
  final String? transform;
  final String? transformOrigin;
  final String? transformBox;
  final String? pathData;

  _InheritedStyle copyWith({
    String? fill,
    List<double>? dashArray,
    double? dashOffset,
  }) =>
      _InheritedStyle(
        fill: fill ?? this.fill,
        stroke: stroke,
        color: color,
        opacity: opacity,
        parentOpacity: parentOpacity,
        fillOpacity: fillOpacity,
        strokeOpacity: strokeOpacity,
        strokeWidth: strokeWidth,
        strokeCap: strokeCap,
        strokeJoin: strokeJoin,
        strokeMiterLimit: strokeMiterLimit,
        dashArray: dashArray ?? this.dashArray,
        dashOffset: dashOffset ?? this.dashOffset,
        fillRule: fillRule,
        visible: visible,
        displayNone: displayNone,
        visibilityHidden: visibilityHidden,
        blendMode: blendMode,
        paintOrder: paintOrder,
        dominantBaseline: dominantBaseline,
        overflow: overflow,
        markerStart: markerStart,
        markerMid: markerMid,
        markerEnd: markerEnd,
        fontFamily: fontFamily,
        fontSize: fontSize,
        fontWeight: fontWeight,
        italic: italic,
        letterSpacing: letterSpacing,
        textAlign: textAlign,
        customProps: customProps,
        mask: mask,
        filter: filter,
        clipPath: clipPath,
        animationName: animationName,
        animationDuration: animationDuration,
        animationDelay: animationDelay,
        animationTimingFunction: animationTimingFunction,
        animationIterationCount: animationIterationCount,
        animationDirection: animationDirection,
        animationFillMode: animationFillMode,
        animationPlayState: animationPlayState,
        transform: transform,
        transformOrigin: transformOrigin,
        transformBox: transformBox,
        pathData: pathData,
      );

  _InheritedStyle merge(XmlElement el, _SvgContext ctx) {
    final List<_CssDecl> inlineDecls =
        SvgAnimationFrontend._parseStyleAttrDecls(el);

    // Match stylesheet rules sorted by (specificity, source order) and apply
    // in exact W3C CSS Cascade priority:
    //   1. normal stylesheet declarations
    //   2. normal inline `style="..."` declarations
    //   3. `!important` stylesheet declarations
    //   4. `!important` inline `style="..."` declarations
    final List<_CssRule> matched = <_CssRule>[];
    if (ctx.cssRules.isNotEmpty) {
      for (final _CssRule rule in ctx.cssRules) {
        if (rule.selector.matches(el)) matched.add(rule);
      }
      if (matched.length > 1) {
        matched.sort((_CssRule a, _CssRule b) {
          final int sp =
              a.selector.specificity.compareTo(b.selector.specificity);
          return sp != 0 ? sp : a.order.compareTo(b.order);
        });
      }
    }

    // Phase 1: Collect inherited + element-level CSS custom properties (`--*`)
    // FIRST so `var(...)` resolves BEFORE `animation:` shorthand expansion.
    final Map<String, String> mergedVars = <String, String>{...customProps};
    void collectVarsPass({required bool important}) {
      for (final _CssRule r in matched) {
        for (final _CssDecl d in r.declarations) {
          if (d.important != important || !d.name.startsWith('--')) continue;
          mergedVars[d.name] = d.value;
        }
      }
      for (final _CssDecl d in inlineDecls) {
        if (d.important != important || !d.name.startsWith('--')) continue;
        mergedVars[d.name] = d.value;
      }
    }

    collectVarsPass(important: false);
    collectVarsPass(important: true);
    if (mergedVars.isNotEmpty) {
      mergedVars.updateAll(
        (String _, String v) => v.contains('var(')
            ? SvgAnimationFrontend._resolveCssVars(v, mergedVars)
            : v,
      );
    }

    // Phase 2: Resolve `var(...)` in regular declarations before applying
    // shorthands like `animation:`.
    final Map<String, String> cascadedCss = <String, String>{};
    void applyDeclsPass({required bool important}) {
      for (final _CssRule r in matched) {
        for (final _CssDecl d in r.declarations) {
          if (d.important != important || d.name.startsWith('--')) continue;
          final String val = d.value.contains('var(')
              ? SvgAnimationFrontend._resolveCssVars(d.value, mergedVars)
              : d.value;
          SvgAnimationFrontend._applyCssDeclaration(cascadedCss, d.name, val);
        }
      }
      for (final _CssDecl d in inlineDecls) {
        if (d.important != important || d.name.startsWith('--')) continue;
        final String val = d.value.contains('var(')
            ? SvgAnimationFrontend._resolveCssVars(d.value, mergedVars)
            : d.value;
        SvgAnimationFrontend._applyCssDeclaration(cascadedCss, d.name, val);
      }
    }

    applyDeclsPass(important: false);
    applyDeclsPass(important: true);

    // CSS cascade: inline/stylesheet (with !important) > presentation attribute
    String? get(String name) => cascadedCss[name] ?? el.getAttribute(name);
    bool isInherit(String? v) =>
        v != null && v.trim().toLowerCase() == 'inherit';

    // Resolve `font-size` first so `em` units on other properties use this
    // element's computed font size.
    final String? fSizeRaw = get('font-size');
    final double fSize = (fSizeRaw == null || isInherit(fSizeRaw))
        ? fontSize
        : (SvgAnimationFrontend._parseCssLength(
              fSizeRaw,
              fontSize: fontSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: fontSize,
            ) ??
            fontSize);

    // Resolve inherited `color` (for `currentColor`).
    final String? colorRaw = get('color');
    final int resolvedColor = (colorRaw == null ||
            isInherit(colorRaw) ||
            colorRaw.trim().toLowerCase() == 'currentcolor')
        ? color
        : (parseCssColor(colorRaw) ?? color);

    final String? fillRaw = get('fill');
    final String? fillVal =
        (fillRaw == null || isInherit(fillRaw)) ? fill : fillRaw;
    final String? strokeRaw = get('stroke');
    final String? strokeVal =
        (strokeRaw == null || isInherit(strokeRaw)) ? stroke : strokeRaw;

    final String? opRaw = get('opacity');
    final double op = isInherit(opRaw)
        ? parentOpacity
        : SvgAnimationFrontend._parseOpacityValue(opRaw, 1.0);
    final String? fillOpRaw = get('fill-opacity');
    final double fillOp = isInherit(fillOpRaw)
        ? fillOpacity
        : SvgAnimationFrontend._parseOpacityValue(fillOpRaw, fillOpacity);
    final String? strokeOpRaw = get('stroke-opacity');
    final double strokeOp = isInherit(strokeOpRaw)
        ? strokeOpacity
        : SvgAnimationFrontend._parseOpacityValue(strokeOpRaw, strokeOpacity);

    final String? swRaw = get('stroke-width');
    final double sw = (swRaw == null || isInherit(swRaw))
        ? strokeWidth
        : (SvgAnimationFrontend._parseCssLength(
              swRaw,
              fontSize: fSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportDiag,
            ) ??
            strokeWidth);

    final String? capRaw = get('stroke-linecap')?.trim().toLowerCase();
    final CodecStrokeCap cap = (capRaw == null || capRaw == 'inherit')
        ? strokeCap
        : switch (capRaw) {
            'round' => CodecStrokeCap.round,
            'square' => CodecStrokeCap.square,
            'butt' => CodecStrokeCap.butt,
            _ => strokeCap,
          };
    final String? joinRaw = get('stroke-linejoin')?.trim().toLowerCase();
    final CodecStrokeJoin join = (joinRaw == null || joinRaw == 'inherit')
        ? strokeJoin
        : switch (joinRaw) {
            'round' => CodecStrokeJoin.round,
            'bevel' => CodecStrokeJoin.bevel,
            'miter' => CodecStrokeJoin.miter,
            _ => strokeJoin,
          };
    final String? miterRaw = get('stroke-miterlimit');
    final double miter = (miterRaw == null || isInherit(miterRaw))
        ? strokeMiterLimit
        : (double.tryParse(miterRaw.trim()) ?? strokeMiterLimit);

    final String? dashRaw = get('stroke-dasharray');
    List<double>? dash = dashArray;
    if (dashRaw != null && !isInherit(dashRaw)) {
      final String lowDash = dashRaw.trim().toLowerCase();
      if (lowDash == 'none') {
        dash = null;
      } else {
        final List<double>? parsed = SvgAnimationFrontend._parseStaticDashArray(
          dashRaw,
          fontSize: fSize,
          rootFontSize: ctx.rootFontSize,
          viewportDiag: ctx.viewportDiag,
        );
        if (parsed != null) dash = parsed;
      }
    }
    final String? dashOffRaw = get('stroke-dashoffset');
    final double dashOff = (dashOffRaw == null || isInherit(dashOffRaw))
        ? dashOffset
        : (SvgAnimationFrontend._parseCssLength(
              dashOffRaw,
              fontSize: fSize,
              rootFontSize: ctx.rootFontSize,
              percentBase: ctx.viewportDiag,
            ) ??
            dashOffset);

    final String? ruleRaw = get('fill-rule')?.trim().toLowerCase();
    final PathFillRule rule = (ruleRaw == null || ruleRaw == 'inherit')
        ? fillRule
        : switch (ruleRaw) {
            'evenodd' => PathFillRule.evenOdd,
            'nonzero' => PathFillRule.nonZero,
            _ => fillRule,
          };

    final String? dispRaw = get('display')?.trim().toLowerCase();
    final bool nextDisplayNone = displayNone || dispRaw == 'none';
    final String? visRaw = get('visibility')?.trim().toLowerCase();
    final bool nextVisHidden;
    if (visRaw == null || visRaw == 'inherit') {
      nextVisHidden = visibilityHidden;
    } else if (visRaw == 'visible') {
      nextVisHidden = false;
    } else if (visRaw == 'hidden' || visRaw == 'collapse') {
      nextVisHidden = true;
    } else {
      nextVisHidden = visibilityHidden;
    }
    final bool vis = !nextDisplayNone && !nextVisHidden;

    final String? blendRaw = get('mix-blend-mode');
    final CodecBlendMode blend = isInherit(blendRaw)
        ? blendMode
        : SvgAnimationFrontend._parseBlendMode(blendRaw);

    final String? poRaw = get('paint-order');
    final String? nextPaintOrder =
        (poRaw == null || isInherit(poRaw)) ? paintOrder : poRaw;

    final String? dbRaw = get('dominant-baseline');
    final String? nextDomBaseline =
        (dbRaw == null || isInherit(dbRaw)) ? dominantBaseline : dbRaw;

    final String? markerAll = get('marker');
    String? resolveMarker(String prop, String? inheritedVal) {
      final String? v = get(prop) ?? markerAll;
      if (v == null || isInherit(v)) return inheritedVal;
      if (v.trim().toLowerCase() == 'none') return null;
      return v;
    }

    final String? mStart = resolveMarker('marker-start', markerStart);
    final String? mMid = resolveMarker('marker-mid', markerMid);
    final String? mEnd = resolveMarker('marker-end', markerEnd);

    final String? ffRaw = get('font-family');
    final String? nextFontFamily = (ffRaw == null || isInherit(ffRaw))
        ? fontFamily
        : ffRaw.trim().replaceAll(RegExp('''^['"]|['"]\$'''), '').trim();
    final String? fwRaw = get('font-weight')?.trim().toLowerCase();
    final int fw = (fwRaw == null || fwRaw == 'inherit')
        ? fontWeight
        : (fwRaw == 'bold'
            ? 700
            : (fwRaw == 'normal' ? 400 : (int.tryParse(fwRaw) ?? fontWeight)));
    final String? fsRaw = get('font-style')?.trim().toLowerCase();
    final bool isItalic = (fsRaw == null || fsRaw == 'inherit')
        ? italic
        : (fsRaw == 'italic' || fsRaw == 'oblique'
            ? true
            : (fsRaw == 'normal' ? false : italic));
    final String? lsRaw = get('letter-spacing');
    final double ls = (lsRaw == null || isInherit(lsRaw))
        ? letterSpacing
        : (SvgAnimationFrontend._parseCssLength(
              lsRaw,
              fontSize: fSize,
              rootFontSize: ctx.rootFontSize,
            ) ??
            letterSpacing);
    final String? taRaw = get('text-anchor')?.trim().toLowerCase();
    final int tAlign = (taRaw == null || taRaw == 'inherit')
        ? textAlign
        : switch (taRaw) {
            'middle' => 1,
            'end' => 2,
            'start' => 0,
            _ => textAlign,
          };

    return _InheritedStyle(
      fill: fillVal,
      stroke: strokeVal,
      color: resolvedColor,
      opacity: op,
      parentOpacity: op,
      fillOpacity: fillOp,
      strokeOpacity: strokeOp,
      strokeWidth: sw,
      strokeCap: cap,
      strokeJoin: join,
      strokeMiterLimit: miter,
      dashArray: dash,
      dashOffset: dashOff,
      fillRule: rule,
      visible: vis,
      displayNone: nextDisplayNone,
      visibilityHidden: nextVisHidden,
      blendMode: blend,
      paintOrder: nextPaintOrder,
      dominantBaseline: nextDomBaseline,
      overflow: get('overflow'),
      markerStart: mStart,
      markerMid: mMid,
      markerEnd: mEnd,
      fontFamily: nextFontFamily,
      fontSize: fSize,
      fontWeight: fw,
      italic: isItalic,
      letterSpacing: ls,
      textAlign: tAlign,
      customProps: mergedVars,
      mask: get('mask'),
      filter: get('filter'),
      clipPath: get('clip-path'),
      animationName: cascadedCss['animation-name'],
      animationDuration: cascadedCss['animation-duration'],
      animationDelay: cascadedCss['animation-delay'],
      animationTimingFunction: cascadedCss['animation-timing-function'],
      animationIterationCount: cascadedCss['animation-iteration-count'],
      animationDirection: cascadedCss['animation-direction'],
      animationFillMode: cascadedCss['animation-fill-mode'],
      animationPlayState: cascadedCss['animation-play-state'],
      transform: cascadedCss['transform'],
      transformOrigin: get('transform-origin'),
      transformBox: get('transform-box'),
      pathData: cascadedCss['d'],
    );
  }

  _InheritedStyle forChildren() => _InheritedStyle(
        fill: fill,
        stroke: stroke,
        color: color,
        opacity: 1.0, // group opacity applies at the group node itself
        parentOpacity: opacity,
        fillOpacity: fillOpacity,
        strokeOpacity: strokeOpacity,
        strokeWidth: strokeWidth,
        strokeCap: strokeCap,
        strokeJoin: strokeJoin,
        strokeMiterLimit: strokeMiterLimit,
        dashArray: dashArray,
        dashOffset: dashOffset,
        fillRule: fillRule,
        visible: visible,
        displayNone: displayNone,
        visibilityHidden: visibilityHidden,
        blendMode: CodecBlendMode.srcOver,
        paintOrder: paintOrder,
        dominantBaseline: dominantBaseline,
        markerStart: markerStart,
        markerMid: markerMid,
        markerEnd: markerEnd,
        fontFamily: fontFamily,
        fontSize: fontSize,
        fontWeight: fontWeight,
        italic: italic,
        letterSpacing: letterSpacing,
        textAlign: textAlign,
        customProps: customProps,
      );

  /// Canonical cache key capturing every inherited property propagated by
  /// [forChildren], ensuring shared `<use>` sub-compositions never bleed
  /// inherited styles across distinct instances.
  String inheritedStyleCacheKey() {
    final StringBuffer sb = StringBuffer()
      ..write(fill ?? '')
      ..write('|')
      ..write(stroke ?? '')
      ..write('|')
      ..write(color)
      ..write('|')
      ..write(parentOpacity.toStringAsFixed(4))
      ..write('|')
      ..write(fillOpacity.toStringAsFixed(4))
      ..write('|')
      ..write(strokeOpacity.toStringAsFixed(4))
      ..write('|')
      ..write(strokeWidth.toStringAsFixed(4))
      ..write('|')
      ..write(strokeCap.index)
      ..write('|')
      ..write(strokeJoin.index)
      ..write('|')
      ..write(strokeMiterLimit.toStringAsFixed(3))
      ..write('|');
    if (dashArray != null) {
      for (int i = 0; i < dashArray!.length; i++) {
        if (i > 0) sb.write(',');
        sb.write(dashArray![i].toStringAsFixed(3));
      }
    }
    sb
      ..write('|')
      ..write(dashOffset.toStringAsFixed(3))
      ..write('|')
      ..write(fillRule.index)
      ..write('|')
      ..write(visible ? '1' : '0')
      ..write(displayNone ? '1' : '0')
      ..write(visibilityHidden ? '1' : '0')
      ..write('|')
      ..write(paintOrder ?? '')
      ..write('|')
      ..write(dominantBaseline ?? '')
      ..write('|')
      ..write(markerStart ?? '')
      ..write('|')
      ..write(markerMid ?? '')
      ..write('|')
      ..write(markerEnd ?? '')
      ..write('|')
      ..write(fontFamily ?? '')
      ..write('|')
      ..write(fontSize.toStringAsFixed(3))
      ..write('|')
      ..write(fontWeight)
      ..write('|')
      ..write(italic ? '1' : '0')
      ..write('|')
      ..write(letterSpacing.toStringAsFixed(3))
      ..write('|')
      ..write(textAlign);
    if (customProps.isNotEmpty) {
      final List<String> keys = customProps.keys.toList()..sort();
      for (final String k in keys) {
        sb
          ..write('|')
          ..write(k)
          ..write('=')
          ..write(customProps[k]);
      }
    }
    return sb.toString();
  }
}
