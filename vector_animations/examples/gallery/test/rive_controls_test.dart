// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations_example/main.dart';
import 'package:vector_animations_example/showcase_tools.dart';

Future<void> _settleAsync(WidgetTester tester, {int ms = 350}) async {
  await tester.runAsync(
    () => Future<void>.delayed(Duration(milliseconds: ms)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _selectCatalogItem(WidgetTester tester, String title) async {
  final Finder scrollable = find
      .descendant(
        of: find.byType(ListView).first,
        matching: find.byType(Scrollable),
      )
      .first;
  final Finder target = find.text(title);
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(target, 300.0, scrollable: scrollable);
  }
  await tester.tap(target.first);
  await tester.pump();
  await _settleAsync(tester, ms: 600);
}

Future<Uint8List> _capturePanelRgba(WidgetTester tester, String panelKey) async {
  final Finder finder = find.byKey(ValueKey<String>(panelKey));
  expect(finder, findsOneWidget, reason: 'Panel $panelKey not found');
  final RenderRepaintBoundary boundary =
      tester.renderObject<RenderRepaintBoundary>(finder);
  return (await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final ByteData? bd =
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return bd!.buffer.asUint8List();
  }))!;
}

double _rmsDiff(Uint8List a, Uint8List b) {
  final int len = math.min(a.length, b.length);
  if (len == 0) return 0.0;
  double sumSq = 0.0;
  for (int i = 0; i < len; i++) {
    final double d = (a[i] - b[i]).toDouble();
    sumSq += d * d;
  }
  return math.sqrt(sumSq / len) / 255.0;
}

Future<void> _pumpSteps(WidgetTester tester, int count, {int stepMs = 50}) async {
  for (int i = 0; i < count; i++) {
    await tester.pump(Duration(milliseconds: stepMs));
  }
}

void main() {
  testWidgets(
    'Rive State Machine controls: booleans, triggers, multi-layer state display, and reset update BOTH VANIM and Canonical',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await _settleAsync(tester, ms: 400);

      // 1. Default asset is Rive: Vehicles (Truck artboard -> "bumpy" SM with "bump" trigger)
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const ValueKey<String>('sm_trigger_bump')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('sm_state_chip')), findsOneWidget);

      // Fire trigger "bump" and verify multi-layer active state displays "bounce"
      await tester.tap(find.byKey(const ValueKey<String>('sm_trigger_bump')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.textContaining('bounce'),
        findsOneWidget,
        reason: 'Multi-layer State chip should surface Layer 1 "bounce" state',
      );

      // 2. Switch Artboard dropdown to Jeep while in SM mode -> stays in SM mode ("weather")
      await tester.tap(find.byKey(const ValueKey<String>('artboard_dropdown')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Jeep').last);
      await tester.pump();
      await _pumpSteps(tester, 4);

      expect(
        find.byKey(const ValueKey<String>('sm_bool_Raining')),
        findsOneWidget,
        reason: 'Switching artboard to Jeep in SM mode should activate Jeep weather SM',
      );
      expect(find.textContaining('sunny'), findsOneWidget);

      final Uint8List vanimSunny = await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List canonSunny = await _capturePanelRgba(tester, 'panel_canonical');

      // Toggle Raining boolean ON -> both VANIM and Canonical transition sunny -> rainy
      await tester.tap(find.byKey(const ValueKey<String>('sm_bool_Raining')));
      await _pumpSteps(tester, 14);
      expect(find.textContaining('rainy'), findsOneWidget);

      final Uint8List vanimRainy = await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List canonRainy = await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _rmsDiff(vanimSunny, vanimRainy),
        greaterThan(0.02),
        reason: 'VANIM pixels must visibly change when toggling Jeep Raining ON',
      );
      expect(
        _rmsDiff(canonSunny, canonRainy),
        greaterThan(0.02),
        reason: 'Canonical pixels must visibly change when toggling Jeep Raining ON',
      );

      // Reset button in SM mode resets BOTH VANIM and Canonical back to sunny
      await tester.tap(find.byTooltip('Reset'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('sunny'), findsOneWidget);
      final Checkbox rainingCheckbox = tester.widget<Checkbox>(
        find.byKey(const ValueKey<String>('sm_bool_Raining')),
      );
      expect(rainingCheckbox.value, isFalse);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Rive State Machine discrete number sliders snap cleanly (rive_rating 0..5 & rive_bone_length_skills Level/SM switch) and drive BOTH VANIM and Canonical',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await _settleAsync(tester, ms: 350);

      // 1. Rive: Star Rating ("rating" 0..5 integer slider)
      await _selectCatalogItem(tester, 'Rive: Star Rating');
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await _pumpSteps(tester, 4);

      final Finder ratingSliderFinder =
          find.byKey(const ValueKey<String>('sm_number_rating'));
      expect(ratingSliderFinder, findsOneWidget);
      final Slider ratingSlider = tester.widget<Slider>(ratingSliderFinder);
      expect(
        ratingSlider.divisions,
        equals(5),
        reason: 'Discrete integer rating input (0..5) must have 5 slider divisions',
      );

      final Uint8List vanim0 = await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List canon0 = await _capturePanelRgba(tester, 'panel_canonical');

      // Drag slider to rating = 5
      final Offset center = tester.getCenter(ratingSliderFinder);
      final Size sliderSize = tester.getSize(ratingSliderFinder);
      await tester.tapAt(Offset(center.dx + sliderSize.width * 0.45, center.dy));
      await _pumpSteps(tester, 8);

      expect(find.textContaining('5_stars'), findsOneWidget);
      final Uint8List vanim5 = await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List canon5 = await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _rmsDiff(vanim0, vanim5),
        greaterThan(0.02),
        reason: 'VANIM pixels must update from 0 stars to 5 stars',
      );
      expect(
        _rmsDiff(canon0, canon5),
        greaterThan(0.02),
        reason: 'Canonical pixels must update from 0 stars to 5 stars',
      );

      // 2. Rive: Skills (Animated BoneLength) — multiple SMs on single artboard
      await _selectCatalogItem(tester, 'Rive: Skills (Animated BoneLength)');
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await _pumpSteps(tester, 4);

      expect(find.byKey(const ValueKey<String>('sm_dropdown')), findsOneWidget);
      final Finder levelSliderFinder =
          find.byKey(const ValueKey<String>('sm_number_Level'));
      expect(levelSliderFinder, findsOneWidget);
      expect(tester.widget<Slider>(levelSliderFinder).divisions, equals(2));

      // Switch SM dropdown to "State Machine 1" (bool inputs)
      await tester.tap(find.byKey(const ValueKey<String>('sm_dropdown')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('State Machine 1').last);
      await tester.pump();
      await _pumpSteps(tester, 4);

      expect(find.byKey(const ValueKey<String>('sm_bool_Expert')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('sm_bool_Expert')));
      await _pumpSteps(tester, 6);
      expect(find.textContaining('Expert'), findsWidgets);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Canonical-only view mode keeps Rive State Machine controls live and visibly drives Canonical pixels',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await _settleAsync(tester, ms: 350);

      // Select Rive: Rocket (Hover + Press booleans)
      await _selectCatalogItem(tester, 'Rive: Rocket');

      // Switch view mode to Canonical ONLY (unmounts visible VANIM card!)
      await tester.tap(find.widgetWithText(ChoiceChip, 'Canon'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const ValueKey<String>('panel_canonical')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('panel_vanim')), findsNothing);

      // Activate State Machine mode while in Canonical-only view!
      expect(find.byKey(const ValueKey<String>('mode_sm_chip')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await _pumpSteps(tester, 4);

      expect(find.byKey(const ValueKey<String>('sm_bool_Hover')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('sm_bool_Press')), findsOneWidget);
      expect(find.textContaining('idle'), findsOneWidget);

      final Uint8List canonIdle = await _capturePanelRgba(tester, 'panel_canonical');

      // Toggle Press ON in Canonical-only mode and verify Canonical pixels actually animate!
      await tester.tap(find.byKey(const ValueKey<String>('sm_bool_Press')));
      await _pumpSteps(tester, 10);

      expect(find.textContaining('Press'), findsWidgets);
      final Uint8List canonPressed =
          await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _rmsDiff(canonIdle, canonPressed),
        greaterThan(0.01),
        reason:
            'Canonical-only view must actively animate when State Machine controls are toggled',
      );

      // Switching Canon -> GPU -> VANIM preserves active SM and Press=true state!
      await tester.tap(find.widgetWithText(ChoiceChip, 'GPU'));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('panel_vgpu')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('sm_bool_Press')), findsOneWidget);
      expect(
        tester.widget<Checkbox>(find.byKey(const ValueKey<String>('sm_bool_Press'))).value,
        isTrue,
      );

      await tester.tap(find.widgetWithText(ChoiceChip, 'VANIM'));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('panel_vanim')), findsOneWidget);
      expect(
        tester.widget<Checkbox>(find.byKey(const ValueKey<String>('sm_bool_Press'))).value,
        isTrue,
      );

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Multi-artboard Rive: Centaur activates correct Character SM and exposes JoystickControlPad on Coyote',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await _settleAsync(tester, ms: 350);

      // 1. Rive: Centaur — switch to Character artboard, then activate SM -> must pick "Character: Motion", NOT "Apple: State Machine 1"
      await _selectCatalogItem(tester, 'Rive: Centaur');
      await tester.tap(find.byKey(const ValueKey<String>('artboard_dropdown')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Character').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await _pumpSteps(tester, 4);

      expect(
        find.byKey(const ValueKey<String>('sm_trigger_Fire')),
        findsOneWidget,
        reason: 'Activating SM on Character artboard must select Motion SM (Fire + Move)',
      );
      expect(find.byKey(const ValueKey<String>('sm_number_Move')), findsOneWidget);
      final Finder moveSliderFinder = find.byKey(const ValueKey<String>('sm_number_Move'));
      expect(tester.widget<Slider>(moveSliderFinder).divisions, equals(2));
      expect(tester.widget<Slider>(moveSliderFinder).min, equals(-1.0));
      expect(tester.widget<Slider>(moveSliderFinder).max, equals(1.0));

      // Move = +1 -> transitions into Walk; Move = -1 -> transitions into WalkBack
      final Slider moveSlider = tester.widget<Slider>(moveSliderFinder);
      moveSlider.onChanged!(1.0);
      await tester.pump();
      await _pumpSteps(tester, 4);
      expect(find.textContaining('Walk'), findsWidgets);

      tester.widget<Slider>(moveSliderFinder).onChanged!(-1.0);
      await tester.pump();
      await _pumpSteps(tester, 4);
      expect(find.textContaining('WalkBack'), findsWidgets);

      // 2. Rive: Coyote — activating SM displays JoystickControlPad, uses [-1, 1]
      //    slider bounds, and visibly steers VANIM, Canonical, and Flutter GPU!
      await _selectCatalogItem(tester, 'Rive: Coyote (2D Joystick Rig)');
      // Wait for Flutter GPU async .vgpu + texture upload to finish before capturing.
      for (int wait = 0; wait < 20; wait++) {
        if (find
            .descendant(
              of: find.byKey(const ValueKey<String>('panel_vgpu')),
              matching: find.byType(CircularProgressIndicator),
            )
            .evaluate()
            .isEmpty) {
          break;
        }
        await _settleAsync(tester, ms: 100);
      }
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await _pumpSteps(tester, 4);

      expect(find.byType(JoystickControlPad), findsOneWidget);
      final Finder joyXSlider =
          find.byKey(const ValueKey<String>('sm_number_joystick_1_x'));
      final Finder joyYSlider =
          find.byKey(const ValueKey<String>('sm_number_joystick_1_y'));
      expect(joyXSlider, findsOneWidget);
      expect(joyYSlider, findsOneWidget);
      expect(tester.widget<Slider>(joyXSlider).min, equals(-1.0));
      expect(tester.widget<Slider>(joyXSlider).max, equals(1.0));
      expect(tester.widget<Slider>(joyYSlider).min, equals(-1.0));
      expect(tester.widget<Slider>(joyYSlider).max, equals(1.0));

      // Pause playback so any pixel delta comes strictly from joystick steering.
      await tester.tap(find.byIcon(Icons.pause));
      await tester.pump();

      // Steer joystick hard left-up (-1, -1)
      tester.widget<Slider>(joyXSlider).onChanged!(-1.0);
      tester.widget<Slider>(joyYSlider).onChanged!(-1.0);
      await tester.pump();
      await _pumpSteps(tester, 2);
      final Uint8List vanimLeft = await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List canonLeft =
          await _capturePanelRgba(tester, 'panel_canonical');
      final Uint8List gpuLeft = await _capturePanelRgba(tester, 'panel_vgpu');

      // Steer joystick hard right-down (+1, +1)
      tester.widget<Slider>(joyXSlider).onChanged!(1.0);
      tester.widget<Slider>(joyYSlider).onChanged!(1.0);
      await tester.pump();
      await _pumpSteps(tester, 2);
      final Uint8List vanimRight =
          await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List canonRight =
          await _capturePanelRgba(tester, 'panel_canonical');
      final Uint8List gpuRight = await _capturePanelRgba(tester, 'panel_vgpu');

      final double vanimMove = _rmsDiff(vanimLeft, vanimRight);
      final double canonMove = _rmsDiff(canonLeft, canonRight);
      final double gpuMove = _rmsDiff(gpuLeft, gpuRight);

      expect(
        vanimMove,
        greaterThan(0.05),
        reason: 'Coyote VANIM pixels must visibly steer when joystick moves (-1,-1) -> (+1,+1)',
      );
      expect(
        canonMove,
        greaterThan(0.05),
        reason: 'Coyote Canonical pixels must visibly steer when joystick moves (-1,-1) -> (+1,+1)',
      );
      expect(
        gpuMove,
        greaterThan(0.05),
        reason: 'Coyote Flutter GPU pixels must visibly steer when joystick moves (-1,-1) -> (+1,+1)',
      );

      await tester.drag(find.byType(JoystickControlPad), const Offset(30, -20));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Rive Rewards: Main, Chest (Idle -> Open), Button, and Lives 2 render rich pixels and respond to SM triggers',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await _settleAsync(tester, ms: 350);

      await _selectCatalogItem(tester, 'Rive: Rewards (Joystick + FollowPath)');
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await _pumpSteps(tester, 2);

      // Main artboard must render non-empty colorful content in BOTH VANIM and Canonical rive 0.14
      final Uint8List mainVanim = await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List mainCanon = await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _countNonUniformPixels(mainVanim),
        greaterThan(2000),
        reason: 'Rewards Main artboard must render chest, header bar, and button in VANIM',
      );
      expect(
        _countNonUniformPixels(mainCanon),
        greaterThan(2000),
        reason: 'Rewards Main artboard must render chest, header bar, and button in Canonical rive 0.14',
      );

      Future<void> switchArtboard(String name) async {
        await tester.tap(find.byKey(const ValueKey<String>('artboard_dropdown')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text(name).last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await _pumpSteps(tester, 2);
      }

      // Switch to Chest artboard -> Chest State Machine
      await switchArtboard('Chest');
      final Uint8List chestIdle = await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List chestCanon = await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _countNonUniformPixels(chestIdle),
        greaterThan(1500),
        reason: 'Rewards Chest Idle state must render the treasure chest in VANIM',
      );
      expect(
        _countNonUniformPixels(chestCanon),
        greaterThan(1500),
        reason: 'Rewards Chest Idle state must render the treasure chest in Canonical rive 0.14',
      );

      // Fire the real ViewModel "Button/Pressed" trigger and verify visible change
      final Finder openChip =
          find.byKey(const ValueKey<String>('vm_trigger_Button/Pressed'));
      expect(openChip, findsOneWidget);
      await tester.ensureVisible(openChip);
      await tester.tap(openChip);
      await tester.pump();
      await _pumpSteps(tester, 12);
      final Uint8List chestOpen = await _capturePanelRgba(tester, 'panel_vanim');
      final Uint8List chestCanonOpen =
          await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _rmsDiff(chestIdle, chestOpen),
        greaterThan(0.02),
        reason: 'Firing Button/Pressed VM trigger on Rewards Chest must visibly open chest in VANIM',
      );
      expect(
        _rmsDiff(chestCanon, chestCanonOpen),
        greaterThan(0.02),
        reason: 'Firing Button/Pressed VM trigger on Rewards Chest must visibly open chest in Canonical',
      );

      // Switch to Button artboard, click the button in BOTH VANIM & Canonical,
      // and verify "You win 15 Gems" renders crisp white text and bounces!
      await switchArtboard('Button');
      final Uint8List btnPxBefore = await _capturePanelRgba(tester, 'panel_vanim');
      expect(
        _countNonUniformPixels(btnPxBefore),
        greaterThan(1500),
        reason: 'Rewards Button artboard must render pill button + label',
      );
      final Finder vanimBtnPanel =
          find.byKey(const ValueKey<String>('panel_vanim'));
      await tester.ensureVisible(vanimBtnPanel);
      await tester.tap(vanimBtnPanel);
      await tester.pump();
      await _pumpSteps(tester, 4, stepMs: 25);
      final Uint8List btnAfterPhaseA =
          await _capturePanelRgba(tester, 'panel_vanim');
      await _pumpSteps(tester, 8, stepMs: 25);
      final Uint8List btnAfterPhaseB =
          await _capturePanelRgba(tester, 'panel_vanim');
      int countBrightWhite(Uint8List px) {
        int n = 0;
        for (int i = 0; i < px.length; i += 4) {
          if (px[i] >= 235 &&
              px[i + 1] >= 235 &&
              px[i + 2] >= 235 &&
              px[i + 3] >= 240) {
            n++;
          }
        }
        return n;
      }
      expect(
        countBrightWhite(btnAfterPhaseB),
        greaterThan(250),
        reason:
            'After clicking Rewards Button in VANIM, "You win 15 Gems" white text must remain visible (never clipped away)',
      );
      expect(
        _rmsDiff(btnPxBefore, btnAfterPhaseB),
        greaterThan(0.01),
        reason: 'Clicking Rewards Button in VANIM must transition label from Continue to You win 15 Gems',
      );
      expect(
        _rmsDiff(btnAfterPhaseA, btnAfterPhaseB),
        greaterThan(0.002),
        reason: 'Clicking Rewards Button in VANIM must keep bouncing number animated across post-click frames',
      );

      await switchArtboard('Lives 2');
      final Uint8List livesPx = await _capturePanelRgba(tester, 'panel_vanim');
      expect(
        _countNonUniformPixels(livesPx),
        greaterThan(1000),
        reason: 'Rewards Lives 2 artboard must render heart + energy progress bar',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 0 Canonical Rive Rewards: Timeline advances nested SMs, pointer taps fire listeners, Item sliders work cleanly, and ViewModel controls drive Canonical',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await _settleAsync(tester, ms: 350);

      await _selectCatalogItem(tester, 'Rive: Rewards (Joystick + FollowPath)');

      // Task 0.2 (BUG A3): Canonical Main in Timeline mode must advance nested
      // state machines (Chest idle bounce) instead of staying frozen.
      final Uint8List tlFrame0 =
          await _capturePanelRgba(tester, 'panel_canonical');
      await _pumpSteps(tester, 12, stepMs: 40);
      final Uint8List tlFrame1 =
          await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _rmsDiff(tlFrame0, tlFrame1),
        greaterThan(0.005),
        reason:
            'Canonical Rewards Main must animate smoothly in Timeline mode (nested Chest SM)',
      );

      // Switch to State Machine mode.
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await _pumpSteps(tester, 4);

      // Task 0.3 (BUG A2): ViewModel controls card should surface real VM properties.
      expect(
        find.byKey(const ValueKey<String>('vm_controls_card')),
        findsOneWidget,
        reason: 'Rewards Main must surface Canonical ViewModel controls card',
      );
      final Finder gemChoice =
          find.byKey(const ValueKey<String>('vm_enum_Item_Selection_Gem'));
      if (gemChoice.evaluate().isNotEmpty) {
        final Uint8List mainBeforeEnum =
            await _capturePanelRgba(tester, 'panel_canonical');
        await tester.ensureVisible(gemChoice);
        await tester.tap(gemChoice);
        await _pumpSteps(tester, 8);
        final Uint8List mainAfterEnum =
            await _capturePanelRgba(tester, 'panel_canonical');
        expect(
          _rmsDiff(mainBeforeEnum, mainAfterEnum),
          greaterThan(0.002),
          reason: 'Switching VM enum Item_Selection to Gem must update Canonical Main',
        );
      }

      Future<void> switchArtboard(String name) async {
        final Finder dd = find.byKey(const ValueKey<String>('artboard_dropdown'));
        await tester.ensureVisible(dd);
        await tester.tap(dd);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text(name).last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await _pumpSteps(tester, 4);
      }

      // Task 0.1 (BUG A1): Pointer tap on Canonical Button fires native SMListener.
      await switchArtboard('Button');
      final Uint8List btnBeforeTap =
          await _capturePanelRgba(tester, 'panel_canonical');
      final Finder canonPanel =
          find.byKey(const ValueKey<String>('panel_canonical'));
      await tester.ensureVisible(canonPanel);
      await tester.tap(canonPanel);
      await _pumpSteps(tester, 14);
      final Uint8List btnAfterTap =
          await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _rmsDiff(btnBeforeTap, btnAfterTap),
        greaterThan(0.01),
        reason:
            'Tapping Canonical Rewards Button must forward pointer events and trigger press animation',
      );

      // Task 0.2 (BUG A4): Item artboard native Horizontal/Vertical sliders steer
      // Canonical smoothly without rebuilding/resetting mid-interaction.
      await switchArtboard('Item');
      final Finder horizSlider =
          find.byKey(const ValueKey<String>('sm_number_Horizontal'));
      final Finder vertSlider =
          find.byKey(const ValueKey<String>('sm_number_Vertical'));
      expect(horizSlider, findsOneWidget);
      expect(vertSlider, findsOneWidget);

      tester.widget<Slider>(horizSlider).onChanged!(0.0);
      tester.widget<Slider>(vertSlider).onChanged!(0.0);
      await _pumpSteps(tester, 4);
      final Uint8List itemLeft =
          await _capturePanelRgba(tester, 'panel_canonical');

      tester.widget<Slider>(horizSlider).onChanged!(100.0);
      tester.widget<Slider>(vertSlider).onChanged!(100.0);
      await _pumpSteps(tester, 4);
      final Uint8List itemRight =
          await _capturePanelRgba(tester, 'panel_canonical');
      expect(
        _rmsDiff(itemLeft, itemRight),
        greaterThan(0.02),
        reason:
            'Item Horizontal/Vertical sliders must smoothly steer Canonical without resetting state',
      );

      // Task 0.3 (BUG A2): Lives 2 Energy_Bar VM number slider updates Canonical.
      await switchArtboard('Lives 2');
      final Finder energySlider =
          find.byKey(const ValueKey<String>('vm_number_Energy_Bar'));
      if (energySlider.evaluate().isNotEmpty) {
        final Uint8List livesBefore =
            await _capturePanelRgba(tester, 'panel_canonical');
        tester.widget<Slider>(energySlider).onChanged!(100.0);
        await _pumpSteps(tester, 6);
        final Uint8List livesAfter =
            await _capturePanelRgba(tester, 'panel_canonical');
        expect(
          _rmsDiff(livesBefore, livesAfter),
          greaterThan(0.005),
          reason: 'Adjusting Energy_Bar VM slider must update Canonical Lives 2',
        );
      }

      expect(tester.takeException(), isNull);
    },
  );
}

int _countNonUniformPixels(Uint8List rgba) {
  if (rgba.length < 4) return 0;
  final int r0 = rgba[0], g0 = rgba[1], b0 = rgba[2];
  int count = 0;
  for (int i = 0; i < rgba.length; i += 4) {
    if ((rgba[i] - r0).abs() > 10 ||
        (rgba[i + 1] - g0).abs() > 10 ||
        (rgba[i + 2] - b0).abs() > 10) {
      count++;
    }
  }
  return count;
}
