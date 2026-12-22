// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rive/rive.dart' as rive;
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_example/canonical_rive.dart';

import 'canonical_rive_test_utils.dart';

const int _kSize = 384;
final Directory _outDir = Directory('test/comparison_screenshots');

final class _MpAssetSpec {
  const _MpAssetSpec({
    required this.key,
    required this.shortName,
    this.hasLuau = false,
    this.t0MaxRms = 0.025,
    this.maxRms = 0.025,
    this.maxLivenessFails = 0,
    this.notes,
  });

  final String key;
  final String shortName;
  final bool hasLuau;
  final double t0MaxRms;
  final double maxRms;
  final int maxLivenessFails;
  final String? notes;
}

const List<_MpAssetSpec> _allMarketplaceAssets = <_MpAssetSpec>[
  _MpAssetSpec(
    key: 'rive_mp_glass_battery',
    shortName: 'glass_battery',
    hasLuau: true,
    t0MaxRms: 0.062,
    maxRms: 0.075,
    maxLivenessFails: 0,
    notes: 'Luau fluid particles + Canonical Factory.flutter ignoring Rive Feather; non-Luau pills/glass/text match',
  ),
  _MpAssetSpec(
    key: 'rive_mp_dashboard',
    shortName: 'dashboard',
    t0MaxRms: 0.023,
    maxRms: 0.030,
    maxLivenessFails: 0,
    notes: 'Residual delta is Canonical Factory.flutter ignoring Rive Feather on stove/warning glow; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_interactive_icon_set',
    shortName: 'icon_set',
    t0MaxRms: 0.008,
    maxRms: 0.010,
    maxLivenessFails: 0,
  ),
  _MpAssetSpec(
    key: 'rive_mp_interactive_sasquatich',
    shortName: 'sasquatich',
    hasLuau: true,
    t0MaxRms: 0.005,
    maxRms: 0.045,
    maxLivenessFails: 10,
    notes: 't0=0.0017; Luau pendulum cameras & scripted eyes; non-Luau NestedArtboardLeaf/trees/joystick match',
  ),
  _MpAssetSpec(
    key: 'rive_mp_raivu_website_hero',
    shortName: 'raivu',
    t0MaxRms: 0.010,
    maxRms: 0.040,
    maxLivenessFails: 0,
    notes: 't0=0.0059; live IK/constraintStrength/inverseLocal portal clip match; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_cloner_scripted_path_effect',
    shortName: 'cloner',
    hasLuau: true,
    t0MaxRms: 0.005,
    maxRms: 0.155,
    maxLivenessFails: 3,
    notes: 'Luau ScriptedPathEffect (640) PathCloner radial clones; base scene t0=0.0000',
  ),
  _MpAssetSpec(
    key: 'rive_mp_character_selection_menu',
    shortName: 'char_select',
    t0MaxRms: 0.026,
    maxRms: 0.058,
    maxLivenessFails: 0,
    notes: 't0=0.0218; multi-layer additive Flexbox & multi-clip mattes match; residual fast Transition Exit vertical delta; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_maasai_inspired_event_hero_banner_concept',
    shortName: 'maasai',
    t0MaxRms: 0.030,
    maxRms: 0.032,
    maxLivenessFails: 0,
    notes: 'NestedArtboard.speed (907) & hug-width text alignment fixed; residual SkParagraph-vs-HarfBuzz font rasterization; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_vintage_bike',
    shortName: 'vintage_bike',
    t0MaxRms: 0.008,
    maxRms: 0.022,
    maxLivenessFails: 0,
    notes: 't0=0.0055, maxRMS=0.0181; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_auto_wrapping_pill_menu',
    shortName: 'pill_menu',
    t0MaxRms: 0.035,
    maxRms: 0.052,
    maxLivenessFails: 1,
    notes: 'Discrete layoutDisplay hold snapping & hidden marginTop fixed (vm_bool3/4 <=0.034); residual macOS CoreText white-on-dark Inter stem dilation & borderline ptr0_exit (0.0153 vs 0.0226)',
  ),
  _MpAssetSpec(
    key: 'rive_mp_interactive_aquarium',
    shortName: 'aquarium',
    hasLuau: true,
    t0MaxRms: 0.075,
    maxRms: 0.090,
    maxLivenessFails: 30,
    notes: 'Luau scriptAquarium/scriptBubbles random fish & food (non-deterministic RNG variance up to ~0.085); non-Luau 6-bone fern/coral/sunbeams/helmet match',
  ),
  _MpAssetSpec(
    key: 'rive_mp_kuzu_kuzu_mee',
    shortName: 'kuzu',
    t0MaxRms: 0.005,
    maxRms: 0.020,
    maxLivenessFails: 0,
    notes: 't0=0.0022, maxRMS=0.0165; Star parametric morph & channel-selective constraint baking fixed; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_interactive_character_follow',
    shortName: 'char_follow',
    t0MaxRms: 0.003,
    maxRms: 0.010,
    maxLivenessFails: 0,
    notes: 't0=0.0005, maxRMS=0.0054; exact ElasticInterpolator transitions & live IK; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_treasure_valley_interactive_map',
    shortName: 'treasure_valley',
    t0MaxRms: 0.003,
    maxRms: 0.036,
    maxLivenessFails: 0,
    notes: 't0=0.0001; map/plane/boat/compass pixel-exact; residual Amiri/Pinyon MapName line-box metrics (~0.0295); 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_snake_raster_animation',
    shortName: 'snake',
    t0MaxRms: 0.010,
    maxRms: 0.012,
    maxLivenessFails: 0,
    notes: 'All idle/interactive steps <=0.0083 RMS; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_sobo',
    shortName: 'sobo',
    t0MaxRms: 0.020,
    maxRms: 0.024,
    maxLivenessFails: 0,
    notes: 'Residual delta is Canonical Factory.flutter ignoring Rive Feather; 0 liveness fails',
  ),
  _MpAssetSpec(
    key: 'rive_mp_jazz_manouche_character',
    shortName: 'jazz_manouche',
    hasLuau: true,
    t0MaxRms: 0.032,
    maxRms: 0.038,
    maxLivenessFails: 0,
    notes: 'Luau FX_Smoke plume; non-Luau VerticalTextAlign & character rigging match (t0=0.0287); 0 liveness fails',
  ),
];

final class _Mat2 {
  const _Mat2(this.a, this.b, this.c, this.d, this.tx, this.ty);
  static const _Mat2 identity = _Mat2(1, 0, 0, 1, 0, 0);

  final double a, b, c, d, tx, ty;

  _Mat2 mul(_Mat2 o) => _Mat2(
        a * o.a + c * o.b,
        b * o.a + d * o.b,
        a * o.c + c * o.d,
        b * o.c + d * o.d,
        a * o.tx + c * o.ty + tx,
        b * o.tx + d * o.ty + ty,
      );

  ui.Offset map(double x, double y) =>
      ui.Offset(a * x + c * y + tx, b * x + d * y + ty);

  static _Mat2 fromNodeState(EvaluatedNodeState st) {
    final Float32List? m = st.affineMatrix;
    if (m != null && m.length == 6) {
      return _Mat2(m[0], m[1], m[2], m[3], m[4], m[5]);
    }
    final double cs = math.cos(st.rotation);
    final double sn = math.sin(st.rotation);
    final double a = cs * st.scaleX;
    final double b = sn * st.scaleX;
    final double c = -sn * st.scaleY;
    final double d = cs * st.scaleY;
    final double tx = st.posX - (a * st.anchorX + c * st.anchorY);
    final double ty = st.posY - (b * st.anchorX + d * st.anchorY);
    return _Mat2(a, b, c, d, tx, ty);
  }
}

final class _DiscoveredTarget {
  const _DiscoveredTarget({
    required this.x,
    required this.y,
    required this.areaRatio,
    required this.label,
    required this.hasHover,
    required this.hasClick,
    required this.hasMove,
  });

  final double x;
  final double y;
  final double areaRatio;
  final String label;
  final bool hasHover;
  final bool hasClick;
  final bool hasMove;
}

final class _StepRecord {
  const _StepRecord({
    required this.asset,
    required this.hasLuau,
    required this.step,
    required this.kind,
    required this.rms,
    required this.maxCh,
    required this.diffRatio,
    required this.canonDelta,
    required this.vanimDelta,
    required this.diffBox,
    this.detail = '',
  });

  final String asset;
  final bool hasLuau;
  final String step;
  final String kind;
  final double rms;
  final int maxCh;
  final double diffRatio;
  final double canonDelta;
  final double vanimDelta;
  final String diffBox;
  final String detail;

  bool get livenessMismatch {
    if (canonDelta <= 0.015) return false;
    final double relErr = (vanimDelta - canonDelta).abs() / canonDelta;
    return relErr > 0.30;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'asset': asset,
        'hasLuau': hasLuau,
        'step': step,
        'kind': kind,
        'rms': double.parse(rms.toStringAsFixed(5)),
        'maxCh': maxCh,
        'diffRatio': double.parse(diffRatio.toStringAsFixed(5)),
        'canonDelta': double.parse(canonDelta.toStringAsFixed(5)),
        'vanimDelta': double.parse(vanimDelta.toStringAsFixed(5)),
        'livenessMismatch': livenessMismatch,
        'diffBox': diffBox,
        'detail': detail,
      };
}

List<_DiscoveredTarget> _discoverPointerTargets(
  CompiledAnimation anim,
  AnimationEvaluator rootEval,
  StateMachineRunner rootRunner,
  int rootCompIdx,
) {
  final CompositionData rootComp = anim.data.compositions[rootCompIdx];
  final double rootW = rootComp.width > 0 ? rootComp.width : 1.0;
  final double rootH = rootComp.height > 0 ? rootComp.height : 1.0;
  final double rootArea = rootW * rootH;
  final List<_DiscoveredTarget> raw = <_DiscoveredTarget>[];

  void collectFromComp(
    AnimationEvaluator eval,
    StateMachineRunner runner,
    int compIdx,
    _Mat2 compToRoot,
    String prefix,
    int depth,
  ) {
    if (depth > 4 || compIdx < 0 || compIdx >= anim.data.compositions.length) {
      return;
    }
    final CompositionData comp = anim.data.compositions[compIdx];
    final List<EvaluatedNodeState> states = eval.nodeStatesByComp[compIdx];

    _Mat2 nodeToComp(int nid) {
      final List<int> chain = <int>[];
      int cur = nid;
      while (cur >= 0 && cur < comp.nodes.length) {
        chain.add(cur);
        cur = comp.nodes[cur].parentIndex;
      }
      _Mat2 m = _Mat2.identity;
      for (int i = chain.length - 1; i >= 0; i--) {
        m = m.mul(_Mat2.fromNodeState(states[chain[i]]));
      }
      return m;
    }

    bool isVisibleChain(int nid) {
      int cur = nid;
      while (cur >= 0 && cur < comp.nodes.length) {
        if (!states[cur].visible) return false;
        cur = comp.nodes[cur].parentIndex;
      }
      return true;
    }

    ui.Rect? computeSubtreeWorldBounds(int nid) {
      if (!states[nid].visible) return null;
      ui.Rect? bounds;
      void addRect(ui.Rect r, _Mat2 m) {
        if (r.isEmpty && r.width == 0 && r.height == 0) return;
        final List<ui.Offset> pts = <ui.Offset>[
          m.map(r.left, r.top),
          m.map(r.right, r.top),
          m.map(r.right, r.bottom),
          m.map(r.left, r.bottom),
        ];
        double minX = pts.first.dx, maxX = pts.first.dx;
        double minY = pts.first.dy, maxY = pts.first.dy;
        for (int i = 1; i < pts.length; i++) {
          if (pts[i].dx < minX) minX = pts[i].dx;
          if (pts[i].dx > maxX) maxX = pts[i].dx;
          if (pts[i].dy < minY) minY = pts[i].dy;
          if (pts[i].dy > maxY) maxY = pts[i].dy;
        }
        final ui.Rect wr = ui.Rect.fromLTRB(minX, minY, maxX, maxY);
        bounds = bounds == null ? wr : bounds!.expandToInclude(wr);
      }

      void walk(int cur) {
        if (!states[cur].visible) return;
        final NodeData node = comp.nodes[cur];
        final _Mat2 wm = compToRoot.mul(nodeToComp(cur));
        for (final int gid in node.geometryIds) {
          if (gid >= 0 && gid < anim.data.geometries.length) {
            final ui.Path p = buildPathFromGeometry(
              anim.data.geometries[gid],
              overrideCoords: eval.geometryCoordOverrides[gid],
              overrideParams: eval.geometryParamOverrides[gid],
            );
            addRect(p.getBounds(), wm);
          }
        }
        if (node.geometryIds.isEmpty) {
          for (final MaskData mask in node.masks) {
            final int gid = mask.geometryId;
            if (gid >= 0 && gid < anim.data.geometries.length) {
              final ui.Path p = buildPathFromGeometry(
                anim.data.geometries[gid],
                overrideCoords: eval.geometryCoordOverrides[gid],
                overrideParams: eval.geometryParamOverrides[gid],
              );
              addRect(p.getBounds(), wm);
            }
          }
        }
        if (node.kind == NodeKind.image &&
            node.imageWidth > 0 &&
            node.imageHeight > 0) {
          addRect(ui.Rect.fromLTWH(0, 0, node.imageWidth, node.imageHeight), wm);
        }
        if (node.kind == NodeKind.precomp &&
            node.precompIndex < anim.data.compositions.length) {
          final CompositionData sub = anim.data.compositions[node.precompIndex];
          addRect(ui.Rect.fromLTWH(0, 0, sub.width, sub.height), wm);
        }
        for (final int ch in anim.childrenByComp[compIdx][cur]) {
          walk(ch);
        }
      }

      walk(nid);
      return bounds;
    }

    // Collect listener targets + event capabilities
    final Map<int, ({bool hover, bool click, bool move})> targets =
        <int, ({bool hover, bool click, bool move})>{};
    void addTarget(int nid, PointerListenerEvent ev) {
      if (nid < 0 || nid >= comp.nodes.length) return;
      final prev = targets[nid] ?? (hover: false, click: false, move: false);
      targets[nid] = (
        hover: prev.hover ||
            ev == PointerListenerEvent.pointerEnter ||
            ev == PointerListenerEvent.pointerExit,
        click: prev.click ||
            ev == PointerListenerEvent.pointerDown ||
            ev == PointerListenerEvent.pointerUp,
        move: prev.move || ev == PointerListenerEvent.pointerMove,
      );
    }

    for (final StateMachineListenerData l in runner.machine.listeners) {
      if (l.listenEventNameId != kNoResourceId) continue;
      addTarget(l.targetNodeIndex, l.event);
    }
    for (final VmListenerActionData va in anim.data.vmListenerActions) {
      if (va.triggerKind == VmActionTriggerKind.pointer &&
          va.stateMachineIndex == runner.stateMachineIndex &&
          va.targetNodeIndex != kNoResourceId) {
        addTarget(va.targetNodeIndex, va.pointerEvent);
      }
    }

    for (final MapEntry<int, ({bool hover, bool click, bool move})> e
        in targets.entries) {
      final int nid = e.key;
      if (!isVisibleChain(nid)) continue;
      ui.Rect? b = computeSubtreeWorldBounds(nid);
      if ((b == null || b.width < 1 || b.height < 1) && nid == 0) {
        final ui.Offset tl = compToRoot.map(0, 0);
        final ui.Offset br = compToRoot.map(comp.width, comp.height);
        b = ui.Rect.fromPoints(tl, br);
      }
      if (b == null || b.width < 1 || b.height < 1) continue;
      // Clip to root artboard bounds
      final ui.Rect clipped =
          b.intersect(ui.Rect.fromLTWH(0, 0, rootW, rootH));
      if (clipped.isEmpty || clipped.width < 2 || clipped.height < 2) continue;
      final ui.Offset center = clipped.center;
      final double areaRatio =
          (clipped.width * clipped.height) / math.max(1.0, rootArea);
      final String nodeName = anim.data.stringAt(comp.nodes[nid].nameId) ?? 'n$nid';
      raw.add(
        _DiscoveredTarget(
          x: center.dx,
          y: center.dy,
          areaRatio: areaRatio,
          label: prefix.isEmpty ? nodeName : '$prefix/$nodeName',
          hasHover: e.value.hover,
          hasClick: e.value.click,
          hasMove: e.value.move,
        ),
      );
    }

    // Recurse into visible nested precomps
    for (int nid = 0; nid < comp.nodes.length; nid++) {
      if (comp.nodes[nid].kind != NodeKind.precomp) continue;
      if (!isVisibleChain(nid)) continue;
      final NestedPrecompRuntime? nested =
          eval.nestedInstanceFor(compIdx, nid);
      if (nested == null) continue;
      final _Mat2 subMat = compToRoot.mul(nodeToComp(nid));
      final String subName =
          anim.data.stringAt(anim.data.compositions[nested.targetCompositionIndex].nameId) ??
              'p$nid';
      collectFromComp(
        nested.evaluator,
        nested.runner,
        nested.targetCompositionIndex,
        subMat,
        prefix.isEmpty ? subName : '$prefix/$subName',
        depth + 1,
      );
    }
  }

  collectFromComp(rootEval, rootRunner, rootCompIdx, _Mat2.identity, '', 0);

  // Filter out full-artboard backdrops when smaller targets exist
  final List<_DiscoveredTarget> nonBackdrop = raw
      .where((_DiscoveredTarget t) => t.areaRatio < 0.85)
      .toList();
  final List<_DiscoveredTarget> pool =
      nonBackdrop.isNotEmpty ? nonBackdrop : raw;

  // Sort deterministically by (y bucket, x) so sampling covers the whole canvas
  pool.sort((_DiscoveredTarget a, _DiscoveredTarget b) {
    final int ya = (a.y / math.max(1.0, rootH * 0.15)).floor();
    final int yb = (b.y / math.max(1.0, rootH * 0.15)).floor();
    if (ya != yb) return ya.compareTo(yb);
    return a.x.compareTo(b.x);
  });

  // Deduplicate centers within 3% of artboard diagonal
  final double minDist = math.sqrt(rootW * rootW + rootH * rootH) * 0.03;
  final List<_DiscoveredTarget> deduped = <_DiscoveredTarget>[];
  for (final _DiscoveredTarget t in pool) {
    final bool dup = deduped.any(
      (_DiscoveredTarget o) =>
          math.sqrt((o.x - t.x) * (o.x - t.x) + (o.y - t.y) * (o.y - t.y)) <
          minDist,
    );
    if (!dup) deduped.add(t);
  }

  // Pick up to 5 evenly-spaced spatially diverse targets
  const int maxTargets = 5;
  if (deduped.length <= maxTargets) return deduped;
  final List<_DiscoveredTarget> sampled = <_DiscoveredTarget>[];
  for (int i = 0; i < maxTargets; i++) {
    final int idx = (i * (deduped.length - 1)) ~/ (maxTargets - 1);
    sampled.add(deduped[idx]);
  }
  return sampled;
}

bool _hasPointerMoveOrAlignListener(CompiledAnimation anim) {
  for (final StateMachineData sm in anim.data.stateMachines) {
    for (final StateMachineListenerData l in sm.listeners) {
      if (l.listenEventNameId != kNoResourceId) continue;
      if (l.alignTargetNodeIndex != kNoResourceId ||
          l.event == PointerListenerEvent.pointerMove) {
        return true;
      }
    }
  }
  return false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!_outDir.existsSync()) {
    _outDir.createSync(recursive: true);
  }

  final bool auditOnly = Platform.environment['MP_AUDIT_ONLY'] == '1';
  final List<String> onlyFilters = (Platform.environment['MP_ONLY'] ?? '')
      .split(',')
      .map((String s) => s.trim().toLowerCase())
      .where((String s) => s.isNotEmpty)
      .toList();

  final List<_MpAssetSpec> activeSpecs = _allMarketplaceAssets
      .where(
        (_MpAssetSpec s) =>
            onlyFilters.isEmpty ||
            onlyFilters.any(
              (String f) =>
                  s.shortName.toLowerCase().contains(f) ||
                  s.key.toLowerCase().contains(f),
            ),
      )
      .toList();

  testWidgets(
    'Rive Marketplace 17-Asset Canonical-vs-VANIM Visual & Interactive Parity Suite',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final List<_StepRecord> allRecords = <_StepRecord>[];

        for (final _MpAssetSpec spec in activeSpecs) {
          final Uint8List rivBytes =
              File('assets/${spec.key}.riv').readAsBytesSync();
          final Uint8List vanimBytes =
              File('assets/${spec.key}_balanced.vanim').readAsBytesSync();

          final rive.File? rivFile = await decodeCanonicalRiveFile(
            rivBytes,
            factory: rive.Factory.flutter,
          );
          expect(rivFile, isNotNull, reason: 'Failed to decode ${spec.key}.riv');
          final CompiledAnimation vanim =
              await CompiledAnimation.fromBytes(vanimBytes);

          final int defaultCompIdx = vanim.data.defaultCompositionIndex;
          final CompositionData defaultComp =
              vanim.data.compositions[defaultCompIdx];
          final String? defaultAbName = vanim.data.stringAt(defaultComp.nameId);

          // Find authored state machine for default composition
          int defaultSmIdx = -1;
          for (int i = 0; i < vanim.data.stateMachines.length; i++) {
            final StateMachineData sm = vanim.data.stateMachines[i];
            final String nm = vanim.data.stringAt(sm.nameId) ?? '';
            if (sm.compositionIndex == defaultCompIdx &&
                !nm.startsWith('__nested_simple_')) {
              defaultSmIdx = i;
              break;
            }
          }
          if (defaultSmIdx < 0 && vanim.data.stateMachines.isNotEmpty) {
            defaultSmIdx = 0;
          }
          final String? smName = defaultSmIdx >= 0
              ? vanim.data.stringAt(vanim.data.stateMachines[defaultSmIdx].nameId)
              : null;

          Future<
              ({
                rive.Artboard canonAb,
                rive.StateMachine? canonSm,
                rive.ViewModelInstance? canonVmi,
                AnimationEvaluator eval,
                StateMachineRunner? runner,
                AnimationRenderer renderer,
                int compIdx,
              })> createPair() async {
            final rive.Artboard canonAb = (defaultAbName != null
                    ? rivFile!.artboard(defaultAbName)
                    : null) ??
                rivFile!.defaultArtboard()!;
            final rive.StateMachine? canonSm = (smName != null
                    ? canonAb.stateMachine(smName)
                    : null) ??
                canonAb.defaultStateMachine();
            final rive.ViewModelInstance? canonVmi =
                bindDefaultViewModel(rivFile!, canonAb, sm: canonSm);
            if (canonSm != null) {
              canonSm.advanceAndApply(0.0);
              canonVmi?.handleCallbacks();
            } else {
              advanceCanonicalArtboard(canonAb, 0.0);
            }

            final AnimationEvaluator eval = AnimationEvaluator(vanim);
            StateMachineRunner? runner;
            int compIdx = defaultCompIdx;
            if (defaultSmIdx >= 0) {
              runner = eval.createStateMachineRunner(defaultSmIdx);
              eval.stateMachine = runner;
              compIdx = runner.machine.compositionIndex;
              eval.advanceStateMachine(0.0);
            } else if (vanim.data.animations.isNotEmpty) {
              eval.evaluateClip(0, 0.0);
              compIdx = vanim.data.animations.first.compositionIndex;
            }
            final AnimationRenderer renderer = AnimationRenderer(
              animation: vanim,
              evaluator: eval,
            );
            return (
              canonAb: canonAb,
              canonSm: canonSm,
              canonVmi: canonVmi,
              eval: eval,
              runner: runner,
              renderer: renderer,
              compIdx: compIdx,
            );
          }

          void stepBoth(
            rive.Artboard canonAb,
            rive.StateMachine? canonSm,
            rive.ViewModelInstance? canonVmi,
            AnimationEvaluator eval,
            double totalSec, {
            double dt = 0.05,
          }) {
            final int n = math.max(1, (totalSec / dt).round());
            final double stepDt = totalSec / n;
            for (int i = 0; i < n; i++) {
              if (canonSm != null) {
                canonSm.advanceAndApply(stepDt);
                canonVmi?.handleCallbacks();
                eval.advanceStateMachine(stepDt);
              } else {
                advanceCanonicalArtboard(canonAb, stepDt);
              }
            }
          }

          Future<Uint8List> renderCanon(rive.Artboard ab) => _renderToRgba(
                _kSize,
                _kSize,
                (ui.Canvas canvas) {
                  drawCanonicalArtboardToCanvas(
                    canvas,
                    ab,
                    ui.Size(_kSize.toDouble(), _kSize.toDouble()),
                  );
                },
              );

          Future<Uint8List> renderVanim(
            AnimationRenderer renderer,
            int compIdx,
          ) {
            final CompositionData c = vanim.data.compositions[compIdx];
            return _renderToRgba(
              _kSize,
              _kSize,
              (ui.Canvas canvas) {
                _fitViewBox(
                  canvas,
                  ui.Size(c.width, c.height),
                  ui.Size(_kSize.toDouble(), _kSize.toDouble()),
                );
                renderer.paint(
                  canvas,
                  compositionIndex: compIdx,
                  currentFrame: 0.0,
                );
              },
            );
          }

          Future<_StepRecord> recordStep({
            required String stepTag,
            required String kind,
            required Uint8List cRgba,
            required Uint8List vRgba,
            Uint8List? prevCRgba,
            Uint8List? prevVRgba,
            bool alwaysSave = false,
            String detail = '',
          }) async {
            final _DiffStats s = _computeDiffStats(cRgba, vRgba);
            final double cDelta =
                prevCRgba != null ? _computeDiffStats(prevCRgba, cRgba).rms : 0.0;
            final double vDelta =
                prevVRgba != null ? _computeDiffStats(prevVRgba, vRgba).rms : 0.0;
            final _StepRecord rec = _StepRecord(
              asset: spec.shortName,
              hasLuau: spec.hasLuau,
              step: stepTag,
              kind: kind,
              rms: s.rms,
              maxCh: s.maxChannelDiff,
              diffRatio: s.diffPixelRatio,
              canonDelta: cDelta,
              vanimDelta: vDelta,
              diffBox: s.diffBox,
              detail: detail,
            );
            allRecords.add(rec);
            if (alwaysSave || s.rms > 0.015 || rec.livenessMismatch) {
              await _saveComparisonPng(
                'mp_${spec.shortName}_$stepTag',
                cRgba,
                vRgba,
              );
            }
            final String flag = rec.livenessMismatch
                ? ' [LIVENESS!]'
                : (s.rms > spec.maxRms ? ' [HIGH_RMS]' : '');
            print(
              '[MP] ${spec.shortName.padRight(16)} ${stepTag.padRight(22)} '
              'RMS=${s.rms.toStringAsFixed(4)} '
              'cΔ=${cDelta.toStringAsFixed(4)} vΔ=${vDelta.toStringAsFixed(4)} '
              'box=${s.diffBox}$flag${detail.isNotEmpty ? ' ($detail)' : ''}',
            );
            return rec;
          }

          try {
            // -----------------------------------------------------------------
            // PHASE A: Idle / Loop progression (t = 0.0s, 0.3s, 0.8s, 1.5s)
            // -----------------------------------------------------------------
            final pairA = await createPair();
            List<_DiscoveredTarget> discoveredTargets = const <_DiscoveredTarget>[];
            List<CanonicalViewModelProp> discoveredVmProps =
                const <CanonicalViewModelProp>[];
            try {
              final Uint8List c0 = await renderCanon(pairA.canonAb);
              final Uint8List v0 =
                  await renderVanim(pairA.renderer, pairA.compIdx);
              await recordStep(
                stepTag: 'idle_t00',
                kind: 'idle',
                cRgba: c0,
                vRgba: v0,
                alwaysSave: true,
              );

              if (pairA.runner != null) {
                discoveredTargets = _discoverPointerTargets(
                  vanim,
                  pairA.eval,
                  pairA.runner!,
                  pairA.compIdx,
                );
              }
              discoveredVmProps =
                  collectViewModelProperties(rivFile!, pairA.canonVmi);

              if (pairA.canonSm != null) {
                stepBoth(pairA.canonAb, pairA.canonSm, pairA.canonVmi, pairA.eval, 0.3);
                await recordStep(
                  stepTag: 'idle_t03',
                  kind: 'idle',
                  cRgba: await renderCanon(pairA.canonAb),
                  vRgba: await renderVanim(pairA.renderer, pairA.compIdx),
                  prevCRgba: c0,
                  prevVRgba: v0,
                );
                stepBoth(pairA.canonAb, pairA.canonSm, pairA.canonVmi, pairA.eval, 0.5);
                await recordStep(
                  stepTag: 'idle_t08',
                  kind: 'idle',
                  cRgba: await renderCanon(pairA.canonAb),
                  vRgba: await renderVanim(pairA.renderer, pairA.compIdx),
                  prevCRgba: c0,
                  prevVRgba: v0,
                  alwaysSave: true,
                );
                stepBoth(pairA.canonAb, pairA.canonSm, pairA.canonVmi, pairA.eval, 0.7);
                await recordStep(
                  stepTag: 'idle_t15',
                  kind: 'idle',
                  cRgba: await renderCanon(pairA.canonAb),
                  vRgba: await renderVanim(pairA.renderer, pairA.compIdx),
                  prevCRgba: c0,
                  prevVRgba: v0,
                );
              }
            } finally {
              pairA.canonSm?.dispose();
              pairA.canonVmi?.dispose();
              pairA.canonAb.dispose();
            }

            // -----------------------------------------------------------------
            // PHASE B: Auto-discovered Pointer Targets (hover -> click -> exit)
            // -----------------------------------------------------------------
            for (int ti = 0; ti < discoveredTargets.length; ti++) {
              final _DiscoveredTarget t = discoveredTargets[ti];
              final pairB = await createPair();
              try {
                if (pairB.canonSm == null || pairB.runner == null) continue;
                // Settle 0.1s before interaction
                stepBoth(pairB.canonAb, pairB.canonSm, pairB.canonVmi, pairB.eval, 0.1);
                final Uint8List preC = await renderCanon(pairB.canonAb);
                final Uint8List preV =
                    await renderVanim(pairB.renderer, pairB.compIdx);

                // Hover Enter + dwell 0.25s
                final rive.Vec2D pt = rive.Vec2D.fromValues(t.x, t.y);
                final ui.Offset off = ui.Offset(t.x, t.y);
                pairB.canonSm!.pointerMove(pt);
                pairB.renderer.dispatchPointerEvent(
                  PointerListenerEvent.pointerMove,
                  off,
                  pairB.runner!,
                  compositionIndex: pairB.compIdx,
                );
                stepBoth(pairB.canonAb, pairB.canonSm, pairB.canonVmi, pairB.eval, 0.25);
                final Uint8List hovC = await renderCanon(pairB.canonAb);
                final Uint8List hovV =
                    await renderVanim(pairB.renderer, pairB.compIdx);
                await recordStep(
                  stepTag: 'ptr${ti}_hover',
                  kind: 'hover',
                  cRgba: hovC,
                  vRgba: hovV,
                  prevCRgba: preC,
                  prevVRgba: preV,
                  detail: '${t.label}@(${t.x.round()},${t.y.round()})',
                );

                // Click (Down + 0.05s + Up + 0.30s)
                pairB.canonSm!.pointerDown(pt);
                pairB.renderer.dispatchPointerEvent(
                  PointerListenerEvent.pointerDown,
                  off,
                  pairB.runner!,
                  compositionIndex: pairB.compIdx,
                );
                stepBoth(pairB.canonAb, pairB.canonSm, pairB.canonVmi, pairB.eval, 0.05);
                pairB.canonSm!.pointerUp(pt);
                pairB.renderer.dispatchPointerEvent(
                  PointerListenerEvent.pointerUp,
                  off,
                  pairB.runner!,
                  compositionIndex: pairB.compIdx,
                );
                stepBoth(pairB.canonAb, pairB.canonSm, pairB.canonVmi, pairB.eval, 0.30);
                final Uint8List clkC = await renderCanon(pairB.canonAb);
                final Uint8List clkV =
                    await renderVanim(pairB.renderer, pairB.compIdx);
                await recordStep(
                  stepTag: 'ptr${ti}_click',
                  kind: 'click',
                  cRgba: clkC,
                  vRgba: clkV,
                  prevCRgba: hovC,
                  prevVRgba: hovV,
                  detail: '${t.label}@(${t.x.round()},${t.y.round()})',
                );

                // Hover Exit (move pointer outside artboard + 0.25s)
                final rive.Vec2D outPt = rive.Vec2D.fromValues(-1000, -1000);
                const ui.Offset outOff = ui.Offset(-1000, -1000);
                pairB.canonSm!.pointerMove(outPt);
                pairB.renderer.dispatchPointerEvent(
                  PointerListenerEvent.pointerMove,
                  outOff,
                  pairB.runner!,
                  compositionIndex: pairB.compIdx,
                );
                stepBoth(pairB.canonAb, pairB.canonSm, pairB.canonVmi, pairB.eval, 0.25);
                await recordStep(
                  stepTag: 'ptr${ti}_exit',
                  kind: 'exit',
                  cRgba: await renderCanon(pairB.canonAb),
                  vRgba: await renderVanim(pairB.renderer, pairB.compIdx),
                  prevCRgba: clkC,
                  prevVRgba: clkV,
                  detail: t.label,
                );
              } finally {
                pairB.canonSm?.dispose();
                pairB.canonVmi?.dispose();
                pairB.canonAb.dispose();
              }
            }

            // Pointer sweep for pointerMove / ListenerAlignTarget scenes
            if (_hasPointerMoveOrAlignListener(vanim)) {
              final pairSw = await createPair();
              try {
                if (pairSw.canonSm != null && pairSw.runner != null) {
                  final CompositionData c =
                      vanim.data.compositions[pairSw.compIdx];
                  final Uint8List preC = await renderCanon(pairSw.canonAb);
                  final Uint8List preV =
                      await renderVanim(pairSw.renderer, pairSw.compIdx);
                  final List<(String, double, double)> pts =
                      <(String, double, double)>[
                    ('tl', c.width * 0.2, c.height * 0.25),
                    ('br', c.width * 0.8, c.height * 0.72),
                  ];
                  Uint8List prevC = preC;
                  Uint8List prevV = preV;
                  for (final (String pTag, double px, double py) in pts) {
                    pairSw.canonSm!.pointerMove(rive.Vec2D.fromValues(px, py));
                    pairSw.renderer.dispatchPointerEvent(
                      PointerListenerEvent.pointerMove,
                      ui.Offset(px, py),
                      pairSw.runner!,
                      compositionIndex: pairSw.compIdx,
                    );
                    stepBoth(
                      pairSw.canonAb,
                      pairSw.canonSm,
                      pairSw.canonVmi,
                      pairSw.eval,
                      0.25,
                    );
                    final Uint8List curC = await renderCanon(pairSw.canonAb);
                    final Uint8List curV =
                        await renderVanim(pairSw.renderer, pairSw.compIdx);
                    await recordStep(
                      stepTag: 'sweep_$pTag',
                      kind: 'sweep',
                      cRgba: curC,
                      vRgba: curV,
                      prevCRgba: prevC,
                      prevVRgba: prevV,
                      detail: '(${px.round()},${py.round()})',
                    );
                    prevC = curC;
                    prevV = curV;
                  }
                }
              } finally {
                pairSw.canonSm?.dispose();
                pairSw.canonVmi?.dispose();
                pairSw.canonAb.dispose();
              }
            }

            // -----------------------------------------------------------------
            // PHASE C1: State Machine Inputs (bools, numbers, triggers)
            // -----------------------------------------------------------------
            if (defaultSmIdx >= 0) {
              final StateMachineData smData =
                  vanim.data.stateMachines[defaultSmIdx];
              for (int ii = 0; ii < smData.inputs.length; ii++) {
                final StateMachineInputData inp = smData.inputs[ii];
                final String inName = vanim.data.stringAt(inp.nameId) ?? 'in$ii';
                final String safeTag =
                    inName.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
                final pairIn = await createPair();
                try {
                  if (pairIn.canonSm == null || pairIn.runner == null) continue;
                  final Uint8List preC = await renderCanon(pairIn.canonAb);
                  final Uint8List preV =
                      await renderVanim(pairIn.renderer, pairIn.compIdx);
                  switch (inp.kind) {
                    case StateMachineInputKind.boolean:
                      final bool targetVal = !inp.defaultBool;
                      // ignore: deprecated_member_use
                      pairIn.canonSm!.boolean(inName)?.value = targetVal;
                      pairIn.runner!.setBool(inName, targetVal);
                    case StateMachineInputKind.number:
                      final double targetVal =
                          inp.defaultNumber == 0.0 ? 1.0 : 0.0;
                      // ignore: deprecated_member_use
                      pairIn.canonSm!.number(inName)?.value = targetVal;
                      pairIn.runner!.setNumber(inName, targetVal);
                    case StateMachineInputKind.trigger:
                      // ignore: deprecated_member_use
                      pairIn.canonSm!.trigger(inName)?.fire();
                      pairIn.runner!.fireTrigger(inName);
                  }
                  stepBoth(
                    pairIn.canonAb,
                    pairIn.canonSm,
                    pairIn.canonVmi,
                    pairIn.eval,
                    0.35,
                  );
                  await recordStep(
                    stepTag: 'sm_$safeTag',
                    kind: 'sminput',
                    cRgba: await renderCanon(pairIn.canonAb),
                    vRgba: await renderVanim(pairIn.renderer, pairIn.compIdx),
                    prevCRgba: preC,
                    prevVRgba: preV,
                    detail: '${inp.kind.name} $inName',
                  );
                } finally {
                  pairIn.canonSm?.dispose();
                  pairIn.canonVmi?.dispose();
                  pairIn.canonAb.dispose();
                }
              }
            }

            // -----------------------------------------------------------------
            // PHASE C2: ViewModel Properties (bools, numbers, enums, triggers)
            // -----------------------------------------------------------------
            final int maxVmProps = math.min(discoveredVmProps.length, 8);
            for (int vi = 0; vi < maxVmProps; vi++) {
              final CanonicalViewModelProp p = discoveredVmProps[vi];
              final String safeTag =
                  p.path.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
              final pairVm = await createPair();
              try {
                if (pairVm.canonSm == null || pairVm.canonVmi == null) continue;
                final Uint8List preC = await renderCanon(pairVm.canonAb);
                final Uint8List preV =
                    await renderVanim(pairVm.renderer, pairVm.compIdx);
                bool applied = false;
                String valDesc = '';
                switch (p.type) {
                  case rive.DataType.boolean:
                    final rive.ViewModelInstanceBoolean? cb =
                        findViewModelBoolean(pairVm.canonVmi, p.path);
                    if (cb != null) {
                      final bool nv = !cb.value;
                      cb.value = nv;
                      pairVm.eval.viewModelRuntime
                          ?.setPropertyByName(pairVm.compIdx, p.path, nv);
                      applied = true;
                      valDesc = '$nv';
                    }
                  case rive.DataType.number:
                    final rive.ViewModelInstanceNumber? cn =
                        findViewModelNumber(pairVm.canonVmi, p.path);
                    if (cn != null) {
                      final double nv =
                          (cn.value - 75.0).abs() > 1.0 ? 75.0 : 25.0;
                      cn.value = nv;
                      pairVm.eval.viewModelRuntime
                          ?.setPropertyByName(pairVm.compIdx, p.path, nv);
                      applied = true;
                      valDesc = '$nv';
                    }
                  case rive.DataType.enumType:
                    final rive.ViewModelInstanceEnum? ce =
                        findViewModelEnum(pairVm.canonVmi, p.path);
                    if (ce != null && p.enumValues.length > 1) {
                      final int curIdx = p.enumValues.indexOf(ce.value);
                      final String nv =
                          p.enumValues[(curIdx + 1) % p.enumValues.length];
                      ce.value = nv;
                      pairVm.eval.viewModelRuntime
                          ?.setPropertyByName(pairVm.compIdx, p.path, nv);
                      applied = true;
                      valDesc = nv;
                    }
                  case rive.DataType.trigger:
                    final rive.ViewModelInstanceTrigger? ct =
                        findViewModelTrigger(pairVm.canonVmi, p.path);
                    if (ct != null) {
                      ct.trigger();
                      pairVm.eval.viewModelRuntime
                          ?.fireTriggerByName(pairVm.compIdx, p.path);
                      applied = true;
                      valDesc = 'fired';
                    }
                  default:
                    break;
                }
                if (!applied) continue;
                stepBoth(
                  pairVm.canonAb,
                  pairVm.canonSm,
                  pairVm.canonVmi,
                  pairVm.eval,
                  0.35,
                );
                await recordStep(
                  stepTag: 'vm_$safeTag',
                  kind: 'vm',
                  cRgba: await renderCanon(pairVm.canonAb),
                  vRgba: await renderVanim(pairVm.renderer, pairVm.compIdx),
                  prevCRgba: preC,
                  prevVRgba: preV,
                  detail: '${p.path}=$valDesc',
                );
              } finally {
                pairVm.canonSm?.dispose();
                pairVm.canonVmi?.dispose();
                pairVm.canonAb.dispose();
              }
            }
          } finally {
            rivFile!.dispose();
            vanim.dispose();
          }
        }

        // ---------------------------------------------------------------------
        // Print Ranked Scoreboard & Persist JSON
        // ---------------------------------------------------------------------
        final List<_StepRecord> ranked = List<_StepRecord>.of(allRecords)
          ..sort((_StepRecord a, _StepRecord b) => b.rms.compareTo(a.rms));

        final Map<String, ({double maxRms, double t0Rms, int liveFails, bool luau})>
            perAsset =
            <String, ({double maxRms, double t0Rms, int liveFails, bool luau})>{};
        for (final _StepRecord r in allRecords) {
          final prev = perAsset[r.asset];
          perAsset[r.asset] = (
            maxRms: prev == null ? r.rms : math.max(prev.maxRms, r.rms),
            t0Rms: r.step == 'idle_t00' ? r.rms : (prev?.t0Rms ?? r.rms),
            liveFails: (prev?.liveFails ?? 0) + (r.livenessMismatch ? 1 : 0),
            luau: r.hasLuau,
          );
        }

        print('\n================ MARKETPLACE PARITY SCOREBOARD ================');
        final List<MapEntry<String, ({double maxRms, double t0Rms, int liveFails, bool luau})>>
            assetEntries = perAsset.entries.toList()
              ..sort((a, b) => b.value.maxRms.compareTo(a.value.maxRms));
        for (final e in assetEntries) {
          final String tag = e.value.luau ? ' [LUAU]' : '';
          print(
            '  ${e.key.padRight(18)} t0=${e.value.t0Rms.toStringAsFixed(4)} '
            'maxRMS=${e.value.maxRms.toStringAsFixed(4)} '
            'livenessFails=${e.value.liveFails}$tag',
          );
        }
        print('--- Top 25 Worst Steps ---');
        for (int i = 0; i < math.min(25, ranked.length); i++) {
          final _StepRecord r = ranked[i];
          print(
            '  #${(i + 1).toString().padLeft(2)} ${r.asset.padRight(16)} '
            '${r.step.padRight(22)} RMS=${r.rms.toStringAsFixed(4)} '
            'cΔ=${r.canonDelta.toStringAsFixed(4)} vΔ=${r.vanimDelta.toStringAsFixed(4)} '
            'box=${r.diffBox}${r.hasLuau ? ' [LUAU]' : ''}${r.livenessMismatch ? ' [LIVENESS!]' : ''}',
          );
        }
        print('===============================================================\n');

        File('${_outDir.path}/mp_scoreboard.json').writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(<String, Object?>{
            'totalSteps': allRecords.length,
            'perAsset': <String, Object?>{
              for (final e in assetEntries)
                e.key: <String, Object?>{
                  't0Rms': double.parse(e.value.t0Rms.toStringAsFixed(5)),
                  'maxRms': double.parse(e.value.maxRms.toStringAsFixed(5)),
                  'livenessFails': e.value.liveFails,
                  'hasLuau': e.value.luau,
                },
            },
            'steps': ranked.map((_StepRecord r) => r.toJson()).toList(),
          }),
        );

        if (!auditOnly) {
          final List<String> failures = <String>[];
          for (final _StepRecord r in allRecords) {
            final _MpAssetSpec spec = _allMarketplaceAssets
                .firstWhere((_MpAssetSpec s) => s.shortName == r.asset);
            final double limit = r.step == 'idle_t00' ? spec.t0MaxRms : spec.maxRms;
            if (r.rms > limit) {
              failures.add(
                '${r.asset}/${r.step}: RMS ${r.rms.toStringAsFixed(4)} > $limit',
              );
            }
          }
          for (final e in assetEntries) {
            final _MpAssetSpec spec = _allMarketplaceAssets
                .firstWhere((_MpAssetSpec s) => s.shortName == e.key);
            if (e.value.liveFails > spec.maxLivenessFails) {
              failures.add(
                '${e.key}: livenessFails ${e.value.liveFails} > ${spec.maxLivenessFails}',
              );
            }
          }
          expect(
            failures,
            isEmpty,
            reason: 'Marketplace parity failures:\n${failures.join('\n')}',
          );
        }
      });
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

void _fitViewBox(ui.Canvas canvas, ui.Size src, ui.Size dst) {
  if (src.width <= 0 || src.height <= 0) return;
  final FittedSizes fitted = applyBoxFit(BoxFit.contain, src, dst);
  final double sx = fitted.destination.width / fitted.source.width;
  final double sy = fitted.destination.height / fitted.source.height;
  final double dx = (dst.width - src.width * sx) / 2.0;
  final double dy = (dst.height - src.height * sy) / 2.0;
  canvas.translate(dx, dy);
  canvas.scale(sx, sy);
}

Future<Uint8List> _renderToRgba(
  int width,
  int height,
  void Function(ui.Canvas canvas) drawFn,
) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    rec,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  canvas.clipRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
  drawFn(canvas);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = await pic.toImage(width, height);
  pic.dispose();
  final ByteData? bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return bd!.buffer.asUint8List();
}

final class _DiffStats {
  const _DiffStats(
    this.rms,
    this.maxChannelDiff,
    this.diffPixelRatio,
    this.diffBox,
  );
  final double rms;
  final int maxChannelDiff;
  final double diffPixelRatio;
  final String diffBox;
}

_DiffStats _computeDiffStats(Uint8List a, Uint8List b) {
  final int len = math.min(a.length, b.length);
  double sumSq = 0.0;
  int maxCh = 0;
  int diffPixels = 0;
  int minX = _kSize, minY = _kSize, maxX = -1, maxY = -1;
  for (int i = 0; i < len; i += 4) {
    bool pxDiff = false;
    for (int c = 0; c < 4; c++) {
      final int d = (a[i + c] - b[i + c]).abs();
      sumSq += d * d;
      if (d > maxCh) maxCh = d;
      if (d > 12) pxDiff = true;
    }
    if (pxDiff) {
      diffPixels++;
      final int p = i ~/ 4;
      final int x = p % _kSize;
      final int y = p ~/ _kSize;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
  }
  final double rms = math.sqrt(sumSq / len) / 255.0;
  final String box =
      maxX >= 0 ? '[$minX,$minY..$maxX,$maxY]' : '[none]';
  return _DiffStats(rms, maxCh, diffPixels / (len / 4), box);
}

Future<void> _saveComparisonPng(
  String baseName,
  Uint8List refRgba,
  Uint8List implRgba,
) async {
  const int w = _kSize;
  const int h = _kSize;
  final int outW = w * 3;
  final Uint8List outRgba = Uint8List(outW * h * 4);

  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int srcOff = (y * w + x) * 4;
      final int dstRef = (y * outW + x) * 4;
      final int dstImpl = (y * outW + w + x) * 4;
      final int dstDiff = (y * outW + w * 2 + x) * 4;

      for (int c = 0; c < 4; c++) {
        outRgba[dstRef + c] = refRgba[srcOff + c];
        outRgba[dstImpl + c] = implRgba[srcOff + c];
      }
      final int dr = (refRgba[srcOff] - implRgba[srcOff]).abs();
      final int dg = (refRgba[srcOff + 1] - implRgba[srcOff + 1]).abs();
      final int db = (refRgba[srcOff + 2] - implRgba[srcOff + 2]).abs();
      final int da = (refRgba[srcOff + 3] - implRgba[srcOff + 3]).abs();
      final int amp = math.max(math.max(dr, dg), math.max(db, da));
      outRgba[dstDiff] = (dr * 4).clamp(0, 255);
      outRgba[dstDiff + 1] = (dg * 4).clamp(0, 255);
      outRgba[dstDiff + 2] = (db * 4).clamp(0, 255);
      outRgba[dstDiff + 3] = 255;
      if (amp == 0) {
        outRgba[dstDiff] = 16;
        outRgba[dstDiff + 1] = 20;
        outRgba[dstDiff + 2] = 28;
      }
    }
  }

  final ui.ImmutableBuffer buf = await ui.ImmutableBuffer.fromUint8List(outRgba);
  final ui.ImageDescriptor desc = ui.ImageDescriptor.raw(
    buf,
    width: outW,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final ui.Codec codec = await desc.instantiateCodec();
  final ui.FrameInfo frame = await codec.getNextFrame();
  final ByteData? png =
      await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  codec.dispose();
  desc.dispose();
  buf.dispose();

  File('${_outDir.path}/$baseName.png')
      .writeAsBytesSync(png!.buffer.asUint8List());
}
