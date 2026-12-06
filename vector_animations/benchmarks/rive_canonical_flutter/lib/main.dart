// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:rive/rive.dart' as rive;

import 'bench_harness.dart';

const List<String> _kAssets = <String>[
  'vehicles',
  'rive_little_machine',
  'rive_off_road_car',
  'rive_rating',
  'rive_rocket',
  'rive_bone_length_skills',
];

const String _kFactoryName = 'flutter';

rive.Factory _selectFactory() {
  if (_kFactoryName == 'flutter') return rive.Factory.flutter;
  return rive.Factory.rive.isSupported
      ? rive.Factory.rive
      : rive.Factory.flutter;
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final Future<void> riveInit = rive.RiveNative.init();
  final String label = _kFactoryName == 'flutter'
      ? 'Canonical (rive 0.14 Factory.flutter)'
      : 'Canonical (rive 0.14 Factory.rive)';
  runApp(
    BenchGridApp(
      appLabel: 'Rive',
      implLabel: label,
      assetNames: _kAssets,
      initFuture: riveInit,
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return _CanonicalRiveTile(
          assetPath: 'assets/canonical/$name.riv',
          onLoaded: onLoaded,
        );
      },
    ),
  );
}

base class _FirstClipPainter extends rive.BasicArtboardPainter {
  _FirstClipPainter() : super(fit: rive.Fit.contain);

  rive.Animation? _anim;

  @override
  void artboardChanged(rive.Artboard artboard) {
    super.artboardChanged(artboard);
    _anim?.dispose();
    _anim = artboard.animationCount() > 0 ? artboard.animationAt(0) : null;
    notifyListeners();
  }

  @override
  bool advance(double elapsedSeconds) {
    final rive.Animation? a = _anim;
    if (a == null) return false;
    a.advanceAndApply(elapsedSeconds);
    return true;
  }

  @override
  void dispose() {
    _anim?.dispose();
    super.dispose();
  }
}

class _CanonicalRiveTile extends StatefulWidget {
  const _CanonicalRiveTile({
    required this.assetPath,
    required this.onLoaded,
  });

  final String assetPath;
  final VoidCallback onLoaded;

  @override
  State<_CanonicalRiveTile> createState() => _CanonicalRiveTileState();
}

class _CanonicalRiveTileState extends State<_CanonicalRiveTile> {
  rive.File? _file;
  rive.Artboard? _artboard;
  _FirstClipPainter? _painter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rive.Factory factory = _selectFactory();
    final rive.File? file = await rive.File.asset(
      widget.assetPath,
      riveFactory: factory,
    );
    if (!mounted) {
      file?.dispose();
      return;
    }
    if (file == null) {
      // ignore: avoid_print
      print('A2A_ERROR rive file null: ${widget.assetPath}');
      widget.onLoaded();
      return;
    }
    final rive.Artboard? ab = file.defaultArtboard();
    if (ab == null) {
      // ignore: avoid_print
      print('A2A_ERROR rive artboard null: ${widget.assetPath}');
      file.dispose();
      widget.onLoaded();
      return;
    }
    final _FirstClipPainter painter = _FirstClipPainter();
    setState(() {
      _file = file;
      _artboard = ab;
      _painter = painter;
    });
    widget.onLoaded();
  }

  @override
  void dispose() {
    _painter?.dispose();
    _artboard?.dispose();
    _file?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rive.Artboard? ab = _artboard;
    final _FirstClipPainter? painter = _painter;
    if (ab == null || painter == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    return rive.RiveArtboardWidget(artboard: ab, painter: painter);
  }
}
