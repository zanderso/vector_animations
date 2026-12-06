// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:vector_graphics/vector_graphics.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

import 'bench_harness.dart';
import 'smil_svg_snapshot.dart';

const List<(String name, double cycleSec)> _kAssets = <(String, double)>[
  ('complex_svg', 3.0),
  ('svg_transforms_shapes', 2.0),
  ('svg_defs_clips_set', 2.0),
  ('svg_ball_triangle', 2.2),
  ('svg_spinner_12dots', 6.0),
  ('svg_hearts', 2.1),
];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    BenchGridApp(
      appLabel: 'SVG',
      implLabel: 'Canonical (vector_graphics + SMIL)',
      assetNames: <String>[for (final (String n, _) in _kAssets) n],
      tileBuilder: (BuildContext ctx, int idx, String name, VoidCallback onLoaded) {
        return _CanonicalSvgTile(
          assetPath: 'assets/canonical/$name.svg',
          cycleSeconds: _kAssets[idx].$2,
          onLoaded: onLoaded,
        );
      },
    ),
  );
}

final class _MemoryBytesLoader extends BytesLoader {
  const _MemoryBytesLoader(this._bytes);
  final Uint8List _bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) async =>
      ByteData.sublistView(_bytes);
}

class _CanonicalSvgTile extends StatefulWidget {
  const _CanonicalSvgTile({
    required this.assetPath,
    required this.cycleSeconds,
    required this.onLoaded,
  });

  final String assetPath;
  final double cycleSeconds;
  final VoidCallback onLoaded;

  @override
  State<_CanonicalSvgTile> createState() => _CanonicalSvgTileState();
}

class _CanonicalSvgTileState extends State<_CanonicalSvgTile>
    with SingleTickerProviderStateMixin {
  static const int _kSampleFrames = 24;

  late final AnimationController _anim;
  List<PictureInfo>? _frames;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: (widget.cycleSeconds * 1000).round()),
    )..repeat();
    _loadFrames();
  }

  Future<void> _loadFrames() async {
    final String svgSource = await rootBundle.loadString(widget.assetPath);
    final List<PictureInfo> compiled = <PictureInfo>[];
    for (int i = 0; i < _kSampleFrames; i++) {
      final double timeSec = (i / _kSampleFrames) * widget.cycleSeconds;
      final String staticSvg = evaluateSmilSvgSnapshot(svgSource, timeSec);
      final Uint8List vecBytes = vgc.encodeSvg(
        xml: staticSvg,
        debugName: '${widget.assetPath}_$i',
        enableClippingOptimizer: false,
        enableMaskingOptimizer: false,
        enableOverdrawOptimizer: false,
      );
      compiled.add(await vg.loadPicture(_MemoryBytesLoader(vecBytes), null));
    }
    if (!mounted) {
      for (final PictureInfo p in compiled) {
        p.picture.dispose();
      }
      return;
    }
    setState(() => _frames = compiled);
    widget.onLoaded();
  }

  @override
  void dispose() {
    _anim.dispose();
    if (_frames != null) {
      for (final PictureInfo p in _frames!) {
        p.picture.dispose();
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<PictureInfo>? frames = _frames;
    if (frames == null || frames.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    return AnimatedBuilder(
      animation: _anim,
      builder: (BuildContext context, Widget? child) {
        final int idx = (_anim.value.clamp(0.0, 0.9999) * frames.length)
            .floor()
            .clamp(0, frames.length - 1);
        return CustomPaint(
          painter: _PictureInfoPainter(frames[idx]),
          size: Size.infinite,
        );
      },
    );
  }
}

class _PictureInfoPainter extends CustomPainter {
  const _PictureInfoPainter(this.info);
  final PictureInfo info;

  @override
  void paint(Canvas canvas, Size size) {
    final Size src = info.size;
    if (src.width <= 0 || src.height <= 0) return;
    final FittedSizes fitted = applyBoxFit(BoxFit.contain, src, size);
    final double sx = fitted.destination.width / src.width;
    final double sy = fitted.destination.height / src.height;
    final double dx = (size.width - fitted.destination.width) * 0.5;
    final double dy = (size.height - fitted.destination.height) * 0.5;
    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(sx, sy);
    canvas.drawPicture(info.picture);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PictureInfoPainter oldDelegate) =>
      oldDelegate.info.picture != info.picture;
}
