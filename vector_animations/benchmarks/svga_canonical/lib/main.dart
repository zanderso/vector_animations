// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:flutter_svga/flutter_svga.dart';

import 'bench_harness.dart';

const List<String> _kAssets = <String>[
  'complex_svga',
  'svga_empty_state',
  'svga_pin_jump',
  'svga_posche',
  'svga_angel',
  'svga_heartbeat',
];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SVGACache.shared.setEnabled(false);
  runApp(
    BenchGridApp(
      appLabel: 'SVGA',
      implLabel: 'Canonical (flutter_svga)',
      assetNames: _kAssets,
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return _CanonicalSvgaTile(
          assetPath: 'assets/canonical/$name.svga',
          onLoaded: onLoaded,
        );
      },
    ),
  );
}

class _CanonicalSvgaTile extends StatefulWidget {
  const _CanonicalSvgaTile({
    required this.assetPath,
    required this.onLoaded,
  });

  final String assetPath;
  final VoidCallback onLoaded;

  @override
  State<_CanonicalSvgaTile> createState() => _CanonicalSvgaTileState();
}

class _CanonicalSvgaTileState extends State<_CanonicalSvgaTile>
    with SingleTickerProviderStateMixin {
  late final SVGAAnimationController _controller;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _controller = SVGAAnimationController(vsync: this);
    _load();
  }

  Future<void> _load() async {
    final MovieEntity item =
        await SVGAParser.shared.decodeFromAssets(widget.assetPath);
    if (!mounted) return;
    _controller.videoItem = item;
    _controller.repeat();
    setState(() => _ready = true);
    widget.onLoaded();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    return SVGAImage(
      _controller,
      fit: BoxFit.contain,
      allowDrawingOverflow: false,
      filterQuality: FilterQuality.medium,
    );
  }
}
