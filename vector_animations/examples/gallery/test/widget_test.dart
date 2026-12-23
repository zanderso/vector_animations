// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_animations/vector_animations.dart';
import 'package:vector_animations_example/main.dart';
import 'package:vector_animations_glsl/vector_animations_glsl.dart';

void main() {
  setUp(() {
    // Mock platform_views channel so `DotLottieView` mounts cleanly inside
    // headless `flutter_tester` widget tests.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, (
          MethodCall call,
        ) async {
          if (call.method == 'create') return 0;
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, null);
  });
  test('Example app catalog exposes every bundled asset and GLSL shader', () {
    const Set<String> sourceExts = <String>{
      '.riv',
      '.json',
      '.svga',
      '.svg',
      '.lottie',
      '.tgs',
    };
    final Set<String> diskSources = Directory('assets')
        .listSync()
        .whereType<File>()
        .map((File f) => f.path.replaceAll('\\', '/'))
        .where((String p) => sourceExts.any(p.endsWith))
        .toSet();

    final Set<String> catalogSources = exampleCatalogSourceAssets.toSet();
    expect(
      catalogSources.length,
      equals(exampleCatalogSourceAssets.length),
      reason: 'Catalog must not contain duplicate asset entries',
    );
    expect(
      catalogSources,
      equals(diskSources),
      reason:
          'Every source asset in assets/ must be viewable in the example app',
    );

    // Every dotdart copy under assets/dotdart_lotties/ must also be wired up.
    final Set<String> dotdartDiskKeys = Directory('assets/dotdart_lotties')
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.json'))
        .map((File f) => f.uri.pathSegments.last.replaceAll('.json', ''))
        .toSet();
    expect(
      exampleCatalogDotdartKeys.toSet(),
      equals(dotdartDiskKeys),
      reason:
          'Every dotdart Lottie under assets/dotdart_lotties/ must be exposed',
    );

    // Every compiled GLSL shader under shaders/ must be wired into the catalog.
    final Set<String> diskShaders = Directory('shaders')
        .listSync()
        .whereType<File>()
        .map((File f) => f.path.replaceAll('\\', '/'))
        .where((String p) => p.endsWith('.frag'))
        .toSet();
    expect(
      exampleCatalogGlslShaders.toSet(),
      equals(diskShaders),
      reason:
          'Every .frag shader in shaders/ must be viewable in the example app',
    );

    // Every catalog item must have its compiled .vanim and .vgpu assets on disk.
    for (final String src in catalogSources) {
      final String base = src.substring(0, src.lastIndexOf('.'));
      expect(
        File('$base.vgpu').existsSync(),
        isTrue,
        reason: 'Missing $base.vgpu',
      );
      for (final String goal in const <String>[
        'none',
        'size',
        'balanced',
        'speed',
      ]) {
        expect(
          File('${base}_$goal.vanim').existsSync(),
          isTrue,
          reason: 'Missing ${base}_$goal.vanim',
        );
      }
    }
  });

  testWidgets(
    'Desktop layout renders NavigationRail, sidebar, VANIM, Canonical, Flutter GPU & GLSL',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.text('Showcase'), findsOneWidget);
      expect(find.text('Compare'), findsOneWidget);
      expect(find.text('Benchmarks'), findsOneWidget);
      expect(find.textContaining('Test Inputs'), findsOneWidget);
      expect(find.text('Rive: Vehicles'), findsOneWidget);
      expect(find.text('Flutter GPU (.vgpu)'), findsOneWidget);

      // Selecting Rive: Star Rating mounts GLSL shader + Flutter GPU synchronized
      // to the shared VectorAnimationController.
      await tester.tap(find.text('Rive: Star Rating'));
      await tester.pump();
      expect(find.text('Flutter GPU (.vgpu)'), findsOneWidget);
      final VectorAnimationShader shaderWidget = tester
          .widget<VectorAnimationShader>(find.byType(VectorAnimationShader));
      expect(shaderWidget.shaderAsset, equals('shaders/rive_rating.frag'));
      expect(shaderWidget.outPoint, equals(360.0));
      expect(shaderWidget.duration, equals(const Duration(milliseconds: 6000)));
      expect(shaderWidget.controller, isNotNull);

      // Pause control stops the shared controller driving all 4 renderers.
      expect(shaderWidget.controller!.isPlaying, isTrue);
      await tester.tap(find.byTooltip('Pause'));
      await tester.pump();
      expect(shaderWidget.controller!.isPlaying, isFalse);
    },
  );

  testWidgets(
    'Mobile portrait layout (360x800) uses NavigationBar, bottom-sheet picker & 2x2 grid with zero overflow',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await tester.pump();

      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.text('Flutter GPU (.vgpu)'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Open the mobile catalog bottom sheet and pick an animation with GLSL.
      await tester.tap(
        find.byKey(const ValueKey<String>('open_catalog_sheet')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Test Inputs'), findsOneWidget);
      await tester.tap(find.text('Rive: Little Machine [Stress]'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('GLSL Shader (.frag)'), findsOneWidget);
      expect(find.text('Flutter GPU (.vgpu)'), findsOneWidget);

      // Switch to Compare tab and Benchmarks tab on mobile — zero layout errors.
      await tester.tap(find.text('Compare'));
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Benchmarks'));
      await tester.pump();
      expect(find.text('Run Benchmarks'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Mobile landscape layout (820x360) adapts cleanly with zero overflow',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(820, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await tester.pump();
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('open_catalog_sheet')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Showcase interactive controls: artboard, clip, state machine, overrides, inspector, cache & stress grid',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      // Let bundled vehicles .vanim decode asynchronously
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 1. Artboard selector & Clip selector on Vehicles (multi-artboard, multi-clip)
      expect(
        find.byKey(const ValueKey<String>('artboard_dropdown')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('clip_dropdown')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('mode_sm_chip')),
        findsOneWidget,
      );

      // Switch artboard from Truck -> Jeep
      await tester.tap(find.byKey(const ValueKey<String>('artboard_dropdown')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Jeep').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);

      // 2. Toggle State Machine mode & verify controls appear
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('State:'), findsOneWidget);

      // Return to Timeline mode
      await tester.tap(
        find.byKey(const ValueKey<String>('mode_timeline_chip')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('clip_dropdown')),
        findsOneWidget,
      );

      // 3. Static Cache toggle (E-CTL-1)
      await tester.tap(find.byKey(const ValueKey<String>('static_cache_chip')));
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 4. Single-renderer mode + 4x Stress Grid toggle (E-CTL-3)
      await tester.tap(find.widgetWithText(ChoiceChip, 'VANIM'));
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('stress_4x_chip')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('stress_4x_chip')));
      await tester.pump();
      expect(find.textContaining('4x Stress Grid'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Grid'));
      await tester.pump();

      // 5. Inspector / BackendSelector modal sheet (E-INS-1 & E-INS-2)
      await tester.tap(
        find.byKey(const ValueKey<String>('inspect_asset_chip')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('Recommended:'), findsOneWidget);
      expect(find.text('Stage 3 Cost Model'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, '50x'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Close inspector'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 6. Overrides panel on bitmap-bearing SVGA asset (E-OVR-1 & E-OVR-2)
      final Finder svgaItem = find.text('SVGA: Embedded Bitmaps');
      await tester.scrollUntilVisible(
        svgaItem,
        300.0,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(svgaItem);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.byKey(const ValueKey<String>('overrides_toggle_chip')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('overrides_toggle_chip')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('hide_checker_png')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('hide_checker_png')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('reset_overrides_btn')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('reset_overrides_btn')),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Mobile portrait exposes compact speed selector (E-CTL-2) and interactive controls with zero overflow',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Compact speed selector pill ('1x') should be accessible on 360dp phone
      expect(find.byTooltip('Playback speed'), findsOneWidget);
      await tester.tap(find.byTooltip('Playback speed'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('2.0x'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('2x'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Cluster 8 promoted formats: dotLottie v2 themes, SVGA 1.x fallback, and Rive 2D Joystick pad',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await tester.pump();

      final Finder catalogScroll = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;

      // 1. dotLottie v2 multi-theme switcher (E-PROM-1)
      final Finder dotLottieItem = find.text('dotLottie v2: Multi-Themes');
      await tester.scrollUntilVisible(
        dotLottieItem,
        400.0,
        scrollable: catalogScroll,
      );
      await tester.tap(dotLottieItem);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('dotlottie_theme_dropdown')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('dotlottie_theme_dropdown')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('dark').last);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();
      expect(find.textContaining('• dark'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. Rive 2D Joystick pad (E-PROM-14)
      final Finder coyoteItem = find.text('Rive: Coyote (2D Joystick Rig)');
      await tester.scrollUntilVisible(
        coyoteItem,
        -400.0,
        scrollable: catalogScroll,
      );
      await tester.tap(coyoteItem);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('Joystick:'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Grid implementation chooser, resizable right-side desktop SM controls column with Checkboxes, and Rive Marketplace catalog',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 1. Grid implementation selector: default shows VANIM, Canonical, and GPU.
      expect(
        find.byKey(const ValueKey<String>('grid_impl_vanim')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('grid_impl_canonical')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('grid_impl_flutterGpu')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey<String>('panel_vanim')), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('panel_canonical')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey<String>('panel_vgpu')), findsOneWidget);

      // Uncheck GPU -> Grid compares only VANIM and Canonical side-by-side!
      await tester.tap(
        find.byKey(const ValueKey<String>('grid_impl_flutterGpu')),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('panel_vanim')), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('panel_canonical')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey<String>('panel_vgpu')), findsNothing);

      // Re-check GPU and uncheck VANIM -> Canonical + GPU stay live while offstage driver ticks.
      await tester.tap(
        find.byKey(const ValueKey<String>('grid_impl_flutterGpu')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('grid_impl_vanim')));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('panel_vanim')), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('panel_canonical')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey<String>('panel_vgpu')), findsOneWidget);

      // Restore VANIM for subsequent checks.
      await tester.tap(find.byKey(const ValueKey<String>('grid_impl_vanim')));
      await tester.pump();

      // 2. Desktop right-side resizable State Machine column with Checkboxes for toggles.
      expect(
        find.byKey(const ValueKey<String>('sm_right_panel')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey<String>('artboard_dropdown')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Jeep').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final Finder rightPanel = find.byKey(
        const ValueKey<String>('sm_right_panel'),
      );
      expect(rightPanel, findsOneWidget);
      // Verify boolean toggle is rendered as a Checkbox inside the right-side column.
      final Finder rainingBox = find.descendant(
        of: rightPanel,
        matching: find.byKey(const ValueKey<String>('sm_bool_Raining')),
      );
      expect(rainingBox, findsOneWidget);
      expect(tester.widget<Checkbox>(rainingBox).value, isFalse);
      await tester.tap(rainingBox);
      await tester.pump();
      expect(tester.widget<Checkbox>(rainingBox).value, isTrue);

      // Drag resize handle left by 80px -> right SM column widens by ~80px.
      final double widthBefore = tester.getSize(rightPanel).width;
      final Finder handle = find.byKey(
        const ValueKey<String>('sm_panel_resize_handle'),
      );
      expect(handle, findsOneWidget);
      await tester.drag(handle, const Offset(-80, 0));
      await tester.pump();
      final double widthAfterWiden = tester.getSize(rightPanel).width;
      expect(widthAfterWiden, greaterThan(widthBefore + 40.0));

      // Drag resize handle right by 100px -> right SM column narrows.
      await tester.drag(handle, const Offset(100, 0));
      await tester.pump();
      final double widthAfterNarrow = tester.getSize(rightPanel).width;
      expect(widthAfterNarrow, lessThan(widthAfterWiden - 40.0));

      // 3. Rive Marketplace example is selectable in the catalog sidebar.
      final Finder catalogScroll = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      final Finder mpItem = find.text('Rive Marketplace: Glass Battery');
      await tester.scrollUntilVisible(mpItem, 400.0, scrollable: catalogScroll);
      await tester.tap(mpItem);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(find.text('Rive Marketplace: Glass Battery'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'VANIM audio controls appear for audio-bearing gallery assets and hide when VANIM is unselected',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await tester.pump();

      final Finder catalogScroll = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;

      // Select SVGA: Audio Biling which embeds an MP3 audio cue in VANIM.
      final Finder audioBiling = find.text('SVGA: Audio Biling');
      await tester.scrollUntilVisible(
        audioBiling,
        300.0,
        scrollable: catalogScroll,
      );
      await tester.tap(audioBiling);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.byKey(const ValueKey<String>('vanim_audio_mute_chip')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('vanim_audio_clips_chip')),
        findsOneWidget,
      );

      // Expand clips bar and verify preview chip renders without overflow.
      await tester.tap(
        find.byKey(const ValueKey<String>('vanim_audio_clips_chip')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('vanim_audio_bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('preview_audio_0')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('preview_audio_0')));
      await tester.pump();

      // Toggle mute chip.
      await tester.tap(
        find.byKey(const ValueKey<String>('vanim_audio_mute_chip')),
      );
      await tester.pump();
      expect(find.text('Muted'), findsOneWidget);

      // Uncheck VANIM in Grid -> VANIM audio controls hide (only VANIM plays audio).
      await tester.tap(find.byKey(const ValueKey<String>('grid_impl_vanim')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('vanim_audio_mute_chip')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Jazz Manouche VANIM state transitions toggle playAudio and stopAudio cleanly',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const VectorAnimationsExampleApp());
      await tester.pump();

      final Finder catalogScroll = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;

      final Finder jazzItem = find.text(
        'Rive Marketplace: Jazz Manouche Character',
      );
      await tester.scrollUntilVisible(
        jazzItem,
        300.0,
        scrollable: catalogScroll,
      );
      await tester.tap(jazzItem);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Switch to VANIM single-renderer view and activate State Machine mode.
      await tester.tap(find.widgetWithText(ChoiceChip, 'VANIM'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('mode_sm_chip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.textContaining('stopAudio'), findsOneWidget);

      // Tap musician -> enters playAudio state (triggers gallery SoLoud playback).
      final Finder vanimWidget = find.byType(VectorAnimation).first;
      await tester.tap(vanimWidget);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('playAudio'), findsOneWidget);

      // Tap musician again -> returns to stopAudio state (stops playback).
      await tester.tap(vanimWidget);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('stopAudio'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
