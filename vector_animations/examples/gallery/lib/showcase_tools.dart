// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:vector_animations_compiler/vector_animations_compiler.dart';

/// Formats a byte count into a compact human-readable label (e.g. `23.4 KB`).
String formatByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    final double kb = bytes / 1024.0;
    return '${kb >= 100 ? kb.toStringAsFixed(0) : kb.toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024.0 * 1024.0)).toStringAsFixed(2)} MB';
}

/// Cached compiled asset sizes loaded from [rootBundle] for one catalog item.
final class AssetSizeStats {
  const AssetSizeStats({
    required this.rawBytes,
    required this.noneBytes,
    required this.sizeBytes,
    required this.balancedBytes,
    required this.speedBytes,
    required this.vgpuBytes,
    this.glslBytes,
  });

  final int rawBytes;
  final int noneBytes;
  final int sizeBytes;
  final int balancedBytes;
  final int speedBytes;
  final int vgpuBytes;
  final int? glslBytes;

  double ratioOf(int compiled) =>
      rawBytes > 0 ? (compiled / rawBytes) * 100.0 : 0.0;
}

Future<int?> _tryLoadLength(String assetPath) async {
  try {
    final ByteData bd = await rootBundle.load(assetPath);
    return bd.lengthInBytes;
  } catch (_) {
    return null;
  }
}

/// Loads all bundled compiled asset lengths for one catalog entry.
Future<AssetSizeStats> loadAssetSizeStats({
  required String sourceAsset,
  required String noneAsset,
  required String sizeAsset,
  required String balancedAsset,
  required String speedAsset,
  required String vgpuAsset,
  String? glslAsset,
}) async {
  final List<int?> lengths = await Future.wait<int?>(<Future<int?>>[
    _tryLoadLength(sourceAsset),
    _tryLoadLength(noneAsset),
    _tryLoadLength(sizeAsset),
    _tryLoadLength(balancedAsset),
    _tryLoadLength(speedAsset),
    _tryLoadLength(vgpuAsset),
    if (glslAsset != null) _tryLoadLength(glslAsset),
  ]);
  return AssetSizeStats(
    rawBytes: lengths[0] ?? 0,
    noneBytes: lengths[1] ?? 0,
    sizeBytes: lengths[2] ?? 0,
    balancedBytes: lengths[3] ?? 0,
    speedBytes: lengths[4] ?? 0,
    vgpuBytes: lengths[5] ?? 0,
    glslBytes: glslAsset != null && lengths.length > 6 ? lengths[6] : null,
  );
}

/// Compact inline readout of raw vs compiled `.vanim` / `.vgpu` / `.frag` sizes.
class AssetSizeSummaryBar extends StatelessWidget {
  const AssetSizeSummaryBar({
    required this.stats,
    required this.activeGoal,
    super.key,
  });

  final AssetSizeStats stats;
  final OptimizationGoal activeGoal;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextStyle? baseStyle = Theme.of(context).textTheme.bodySmall;

    Widget chip(String label, {bool highlight = false}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: highlight ? cs.primaryContainer : cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: baseStyle?.copyWith(
            fontSize: 11,
            fontWeight: highlight ? FontWeight.w600 : FontWeight.normal,
            color: highlight ? cs.onPrimaryContainer : cs.onSurfaceVariant,
          ),
        ),
      );
    }

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: <Widget>[
        chip('Raw ${formatByteSize(stats.rawBytes)}'),
        chip(
          'None ${formatByteSize(stats.noneBytes)}',
          highlight: activeGoal == OptimizationGoal.none,
        ),
        chip(
          'Size ${formatByteSize(stats.sizeBytes)} (${stats.ratioOf(stats.sizeBytes).toStringAsFixed(0)}%)',
          highlight: activeGoal == OptimizationGoal.size,
        ),
        chip(
          'Bal ${formatByteSize(stats.balancedBytes)}',
          highlight: activeGoal == OptimizationGoal.balanced,
        ),
        chip(
          'Spd ${formatByteSize(stats.speedBytes)}',
          highlight: activeGoal == OptimizationGoal.speed,
        ),
        chip('VGPU ${formatByteSize(stats.vgpuBytes)}'),
        if (stats.glslBytes != null)
          chip('GLSL ${formatByteSize(stats.glslBytes!)}'),
      ],
    );
  }
}

/// Procedural high-contrast 64x64 override badge (`ui.Image` + raw RGBA bytes)
/// used for demonstrating runtime `setImage` overrides on VANIM, Flutter GPU,
/// and Canonical SVGA without requiring external image files.
final class ProceduralOverrideSwatch {
  const ProceduralOverrideSwatch({
    required this.image,
    required this.rgba,
    required this.width,
    required this.height,
  });

  final ui.Image image;
  final Uint8List rgba;
  final int width;
  final int height;
}

Future<ProceduralOverrideSwatch> createProceduralOverrideSwatch({
  int size = 64,
}) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final Canvas canvas = Canvas(rec);
  final double s = size.toDouble();
  final double cell = s / 4.0;
  final Paint bgA = Paint()..color = const Color(0xFF00E5FF);
  final Paint bgB = Paint()..color = const Color(0xFF1A237E);
  for (int y = 0; y < 4; y++) {
    for (int x = 0; x < 4; x++) {
      canvas.drawRect(
        Rect.fromLTWH(x * cell, y * cell, cell, cell),
        (x + y).isEven ? bgA : bgB,
      );
    }
  }

  // Crisp 5-point gold star in center
  final Path star = Path();
  final double cx = s * 0.5;
  final double cy = s * 0.5;
  final double outerR = s * 0.36;
  final double innerR = s * 0.16;
  for (int i = 0; i < 10; i++) {
    final double angle = -math.pi / 2 + i * math.pi / 5.0;
    final double r = i.isEven ? outerR : innerR;
    final double px = cx + math.cos(angle) * r;
    final double py = cy + math.sin(angle) * r;
    if (i == 0) {
      star.moveTo(px, py);
    } else {
      star.lineTo(px, py);
    }
  }
  star.close();
  canvas.drawPath(star, Paint()..color = const Color(0xFFFFD600));
  canvas.drawPath(
    star,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..color = const Color(0xFFFFFFFF),
  );

  // Border frame
  canvas.drawRect(
    Rect.fromLTWH(1.5, 1.5, s - 3.0, s - 3.0),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0
      ..color = const Color(0xFFFF4081),
  );

  final ui.Picture pic = rec.endRecording();
  final ui.Image image = await pic.toImage(size, size);
  pic.dispose();
  final ByteData? bd =
      await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final Uint8List rgba = bd == null
      ? Uint8List(size * size * 4)
      : Uint8List.fromList(bd.buffer.asUint8List());
  return ProceduralOverrideSwatch(
    image: image,
    rgba: rgba,
    width: size,
    height: size,
  );
}

/// Interactive `BackendSelector` (`--target=auto`) and compiled-size inspector
/// sheet showing Stage 1 disqualification reasons, Stage 2 `IrMetrics`, and
/// Stage 3 analytical cost scores across VANIM, GLSL, and Flutter GPU.
class AssetInspectorSheet extends StatefulWidget {
  const AssetInspectorSheet({
    required this.title,
    required this.assetKey,
    required this.sourceAsset,
    required this.sizeStats,
    required this.activeGoal,
    super.key,
  });

  final String title;
  final String assetKey;
  final String sourceAsset;
  final AssetSizeStats? sizeStats;
  final OptimizationGoal activeGoal;

  @override
  State<AssetInspectorSheet> createState() => _AssetInspectorSheetState();
}

class _AssetInspectorSheetState extends State<AssetInspectorSheet> {
  static final Map<String, BackendSelectionResult> _selectionCache =
      <String, BackendSelectionResult>{};

  DeviceTier _tier = DeviceTier.mixed;
  SelectionPriority _priority = SelectionPriority.balanced;
  int _instances = 1;

  Uint8List? _rawBytes;
  BackendSelectionResult? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAndAnalyze();
  }

  Future<void> _loadAndAnalyze() async {
    try {
      final ByteData bd = await rootBundle.load(widget.sourceAsset);
      final Uint8List bytes =
          bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      if (!mounted) return;
      _rawBytes = bytes;
      _recompute();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Failed to inspect asset: $e');
    }
  }

  void _recompute() {
    final Uint8List? raw = _rawBytes;
    if (raw == null) return;
    final String cacheKey =
        '${widget.assetKey}|${_tier.name}|${_priority.name}|$_instances';
    final BackendSelectionResult? cached = _selectionCache[cacheKey];
    if (cached != null) {
      setState(() => _result = cached);
      return;
    }
    try {
      final BackendSelectionResult res =
          const VectorAnimationCompiler().selectBackend(
        raw,
        filenameHint: widget.sourceAsset,
        context: SelectionContext(
          deviceTier: _tier,
          priority: _priority,
          concurrentInstances: _instances,
        ),
      );
      _selectionCache[cacheKey] = res;
      setState(() {
        _result = res;
        _error = null;
      });
    } catch (e) {
      setState(() => _error = 'BackendSelector error: $e');
    }
  }

  static String _formatLabel(OutputFormat fmt) => switch (fmt) {
        OutputFormat.vanim => 'VANIM',
        OutputFormat.glslShader => 'GLSL Shader',
        OutputFormat.flutterGpu => 'Flutter GPU',
      };

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextTheme tt = Theme.of(context).textTheme;

    return DraggableScrollableSheet(
      initialChildSize: 0.82,
      minChildSize: 0.5,
      maxChildSize: 0.96,
      expand: false,
      builder: (BuildContext context, ScrollController scrollCtrl) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: ListView(
            controller: scrollCtrl,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Inspector — ${widget.title}',
                      style: tt.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close inspector',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              if (widget.sizeStats != null) ...<Widget>[
                const SizedBox(height: 6),
                Text('Compiled Asset Sizes', style: tt.labelLarge),
                const SizedBox(height: 6),
                AssetSizeSummaryBar(
                  stats: widget.sizeStats!,
                  activeGoal: widget.activeGoal,
                ),
              ],
              const Divider(height: 20),
              Text('Auto-Backend Context (--target=auto)', style: tt.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  const Text('Device:'),
                  for (final (DeviceTier t, String lbl)
                      in const <(DeviceTier, String)>[
                    (DeviceTier.desktopMetal, 'Desktop Metal'),
                    (DeviceTier.mobileMidLow, 'Mobile Mid/Low'),
                    (DeviceTier.mixed, 'Mixed'),
                  ])
                    ChoiceChip(
                      label: Text(lbl),
                      visualDensity: VisualDensity.compact,
                      selected: _tier == t,
                      onSelected: (_) {
                        _tier = t;
                        _recompute();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  const Text('Priority:'),
                  for (final (SelectionPriority p, String lbl)
                      in const <(SelectionPriority, String)>[
                    (SelectionPriority.balanced, 'Balanced'),
                    (SelectionPriority.maxFps, 'Max FPS'),
                    (SelectionPriority.minColdStart, 'Min Cold Start'),
                    (SelectionPriority.minBundleSize, 'Min Size'),
                  ])
                    ChoiceChip(
                      label: Text(lbl),
                      visualDensity: VisualDensity.compact,
                      selected: _priority == p,
                      onSelected: (_) {
                        _priority = p;
                        _recompute();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  const Text('Instances (K):'),
                  for (final int k in const <int>[1, 10, 50])
                    ChoiceChip(
                      label: Text('${k}x'),
                      visualDensity: VisualDensity.compact,
                      selected: _instances == k,
                      onSelected: (_) {
                        _instances = k;
                        _recompute();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (_error != null)
                Card(
                  color: cs.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      _error!,
                      style: TextStyle(color: cs.onErrorContainer),
                    ),
                  ),
                )
              else if (_result == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else ...<Widget>[
                Card(
                  color: cs.primaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(
                              Icons.auto_fix_high,
                              color: cs.onPrimaryContainer,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Recommended: ${_formatLabel(_result!.selected)}',
                              style: tt.titleSmall?.copyWith(
                                color: cs.onPrimaryContainer,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _result!.rationale,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onPrimaryContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text('Stage 3 Cost Model', style: tt.labelLarge),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columnSpacing: 16,
                    horizontalMargin: 8,
                    columns: const <DataColumn>[
                      DataColumn(label: Text('Backend')),
                      DataColumn(label: Text('Status')),
                      DataColumn(label: Text('Cold Start'), numeric: true),
                      DataColumn(label: Text('CPU/frame'), numeric: true),
                      DataColumn(label: Text('GPU/frame'), numeric: true),
                      DataColumn(label: Text('Est Size'), numeric: true),
                      DataColumn(label: Text('Score'), numeric: true),
                    ],
                    rows: <DataRow>[
                      for (final OutputFormat fmt in OutputFormat.values)
                        _buildCostRow(fmt, _result!),
                    ],
                  ),
                ),
                if (_result!.disqualifiedReasons.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  Text('Stage 1 Disqualification Reasons', style: tt.labelLarge),
                  const SizedBox(height: 4),
                  for (final MapEntry<OutputFormat, List<String>> e
                      in _result!.disqualifiedReasons.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '• ${_formatLabel(e.key)}: ${e.value.join('; ')}',
                        style: tt.bodySmall,
                      ),
                    ),
                ],
                const SizedBox(height: 12),
                Text('Stage 2 Static IR Metrics', style: tt.labelLarge),
                const SizedBox(height: 6),
                _buildMetricsChips(_result!.metrics),
              ],
            ],
          ),
        );
      },
    );
  }

  DataRow _buildCostRow(OutputFormat fmt, BackendSelectionResult res) {
    final BackendCostEstimate? est = res.estimates[fmt];
    final bool isSelected = res.selected == fmt;
    final String status = isSelected
        ? 'Selected'
        : (res.eligible.contains(fmt) ? 'Eligible' : 'Disqualified');
    return DataRow(
      selected: isSelected,
      cells: <DataCell>[
        DataCell(Text(_formatLabel(fmt))),
        DataCell(Text(status)),
        DataCell(Text(est != null ? '${est.coldStartMs.toStringAsFixed(1)} ms' : '—')),
        DataCell(Text(est != null ? '${est.cpuUsPerFrame.toStringAsFixed(0)} µs' : '—')),
        DataCell(Text(est != null ? '${est.gpuUsPerFrame.toStringAsFixed(0)} µs' : '—')),
        DataCell(Text(est != null ? formatByteSize(est.estimatedBytes) : '—')),
        DataCell(Text(est != null ? est.totalScore.toStringAsFixed(1) : '—')),
      ],
    );
  }

  Widget _buildMetricsChips(IrMetrics m) {
    final List<String> entries = <String>[
      'Nodes: ${m.nodeCount}',
      'Shapes: ${m.shapeCount}',
      'Analytic: ${(m.analyticShapeRatio * 100).toStringAsFixed(0)}%',
      'Static: ${(m.staticSubtreeRatio * 100).toStringAsFixed(0)}%',
      'Segs: ${m.estimatedSegments}',
      'Tracks: ${m.trackCount}',
      'Keyframes: ${m.keyframeCount}',
      'Morphs: ${m.morphCount}',
      'VGPU Cmds: ${m.estimatedVgpuCmds}',
      'SaveLayers: ${m.estimatedSaveLayers}',
      if (m.hasImages) 'Images: ${m.imageCount}',
      if (m.hasTrackMattes) 'Track Mattes',
      if (m.hasPostEffects) 'Post Effects',
      if (m.hasAdvancedBlends) 'Adv Blends',
      if (m.hasText) 'Text',
      if (m.hasStateMachines) 'State Machines',
      if (m.clipMaskCount > 0) 'Masks: ${m.clipMaskCount}',
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: <Widget>[
        for (final String e in entries)
          Chip(
            label: Text(e, style: const TextStyle(fontSize: 11)),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
      ],
    );
  }
}

/// Compact 2D touch-drag pad driving paired Rive Joystick state-machine inputs
/// (`${joystickName}_x`, `${joystickName}_y` in `[-1.0, 1.0]`).
class JoystickControlPad extends StatelessWidget {
  const JoystickControlPad({
    required this.name,
    required this.x,
    required this.y,
    required this.onChanged,
    super.key,
  });

  final String name;
  final double x;
  final double y;
  final void Function(double x, double y) onChanged;

  static const double _padSize = 84.0;

  void _updateFromLocal(Offset local) {
    final double nx = ((local.dx / _padSize) * 2.0 - 1.0).clamp(-1.0, 1.0);
    final double ny = ((local.dy / _padSize) * 2.0 - 1.0).clamp(-1.0, 1.0);
    onChanged(nx, ny);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        GestureDetector(
          onPanDown: (DragDownDetails d) => _updateFromLocal(d.localPosition),
          onPanUpdate: (DragUpdateDetails d) =>
              _updateFromLocal(d.localPosition),
          onDoubleTap: () => onChanged(0.0, 0.0),
          child: Container(
            width: _padSize,
            height: _padSize,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: cs.outline),
            ),
            child: CustomPaint(
              painter: _JoystickPadPainter(
                x: x.clamp(-1.0, 1.0),
                y: y.clamp(-1.0, 1.0),
                accent: cs.primary,
                gridColor: cs.outlineVariant,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Joystick: $name',
                style: Theme.of(context).textTheme.labelMedium,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                'x=${x.toStringAsFixed(2)}, y=${y.toStringAsFixed(2)}',
                style: Theme.of(context).textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 24),
                ),
                onPressed: () => onChanged(0.0, 0.0),
                child: const Text('Center'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

final class _JoystickPadPainter extends CustomPainter {
  const _JoystickPadPainter({
    required this.x,
    required this.y,
    required this.accent,
    required this.gridColor,
  });

  final double x;
  final double y;
  final Color accent;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1.0;
    final double cx = size.width * 0.5;
    final double cy = size.height * 0.5;
    canvas.drawLine(Offset(cx, 4), Offset(cx, size.height - 4), gridPaint);
    canvas.drawLine(Offset(4, cy), Offset(size.width - 4, cy), gridPaint);

    final double kx = cx + x * (cx - 10.0);
    final double ky = cy + y * (cy - 10.0);
    canvas.drawLine(
      Offset(cx, cy),
      Offset(kx, ky),
      Paint()
        ..color = accent.withValues(alpha: 0.5)
        ..strokeWidth = 2.0,
    );
    canvas.drawCircle(Offset(kx, ky), 8.0, Paint()..color = accent);
    canvas.drawCircle(
      Offset(kx, ky),
      8.0,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant _JoystickPadPainter old) =>
      old.x != x || old.y != y;
}
