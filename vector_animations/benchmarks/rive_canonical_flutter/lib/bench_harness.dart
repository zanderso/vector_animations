// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// Bridge to `MainActivity.kt` Android `Trace.beginAsyncSection` /
/// `Trace.endAsyncSection` / `reportFullyDrawn()` so Perfetto traces capture
/// exact app startup and animation load spans even in 100% `--release` APKs.
final class A2aTrace {
  static const MethodChannel _ch = MethodChannel('a2a/trace');

  static Future<void> beginAsync(String name, int cookie) async {
    try {
      await _ch.invokeMethod<void>('beginAsync', <String, Object>{
        'name': name,
        'cookie': cookie,
      });
    } catch (_) {}
  }

  static Future<void> endAsync(String name, int cookie) async {
    try {
      await _ch.invokeMethod<void>('endAsync', <String, Object>{
        'name': name,
        'cookie': cookie,
      });
    } catch (_) {}
  }

  static Future<double> markFullyDrawn() async {
    try {
      final double? ms = await _ch.invokeMethod<double>('markFullyDrawn');
      return ms ?? -1.0;
    } catch (_) {
      return -1.0;
    }
  }

  static Future<double> getElapsedMs() async {
    try {
      final double? ms = await _ch.invokeMethod<double>('getElapsedMs');
      return ms ?? -1.0;
    } catch (_) {
      return -1.0;
    }
  }

  static Future<void> logLine(String line) async {
    try {
      await _ch.invokeMethod<void>('logLine', <String, Object>{'line': line});
    } catch (_) {}
  }

  static Future<void> notifyDone() async {
    try {
      await _ch.invokeMethod<void>('notifyDone');
    } catch (_) {}
  }

  static bool _collectingExternal = false;
  static final Map<int, int> _extFramesByTile = <int, int>{};

  static void recordExternalFrame(int tileIndex) {
    if (!_collectingExternal) return;
    _extFramesByTile[tileIndex] = (_extFramesByTile[tileIndex] ?? 0) + 1;
  }
}

typedef TileBuilder = Widget Function(
  BuildContext context,
  int index,
  String name,
  VoidCallback onLoaded,
);

/// Shared first-screen 2x3 animation grid + release-mode telemetry harness.
///
/// Measures:
/// - Per-animation load latency (`a2a_anim_load_<i>` Perfetto async spans + Dart Stopwatch)
/// - Total first-screen load latency until all 6 animations decode & paint their first frame (`a2a_anim_load_all`)
/// - Cold startup latency from `Activity.onCreate` to `reportFullyDrawn()` (`a2a_cold_start`)
/// - Steady-state Flutter `FrameTiming` (`buildDuration`, `rasterDuration`, `totalSpan`) over 240 frames
class BenchGridApp extends StatefulWidget {
  const BenchGridApp({
    required this.appLabel,
    required this.implLabel,
    required this.assetNames,
    required this.tileBuilder,
    this.initFuture,
    super.key,
  });

  final String appLabel;
  final String implLabel;
  final List<String> assetNames;
  final TileBuilder tileBuilder;
  final Future<void>? initFuture;

  @override
  State<BenchGridApp> createState() => _BenchGridAppState();
}

class _BenchGridAppState extends State<BenchGridApp> {
  final Stopwatch _loadAllSw = Stopwatch();
  final List<double?> _perItemLoadMs = <double?>[];
  final List<double> _buildMs = <double>[];
  final List<double> _rasterMs = <double>[];
  final List<double> _totalMs = <double>[];
  bool _initDone = false;
  double _initMs = 0.0;
  int _loadedCount = 0;
  bool _allReported = false;
  bool _collectingFrames = false;
  bool _framesReported = false;
  Timer? _steadyTimer;
  final Stopwatch _steadySw = Stopwatch();
  double _coldStartMs = -1.0;
  double _loadAllMs = -1.0;

  @override
  void initState() {
    super.initState();
    _perItemLoadMs.addAll(List<double?>.filled(widget.assetNames.length, null));
    _loadAllSw.start();
    A2aTrace.beginAsync('a2a_anim_load_all', 100);
    for (int i = 0; i < widget.assetNames.length; i++) {
      A2aTrace.beginAsync('a2a_anim_load_$i', 200 + i);
    }
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    if (widget.initFuture != null) {
      final Stopwatch initSw = Stopwatch()..start();
      A2aTrace.beginAsync('a2a_runtime_init', 101);
      widget.initFuture!.then((_) {
        initSw.stop();
        _initMs = initSw.elapsedMicroseconds / 1000.0;
        A2aTrace.endAsync('a2a_runtime_init', 101);
        if (mounted) {
          setState(() => _initDone = true);
        }
      });
    } else {
      _initDone = true;
    }
  }

  @override
  void dispose() {
    _steadyTimer?.cancel();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    super.dispose();
  }

  void _onTileLoaded(int index) {
    if (_perItemLoadMs[index] != null) return;
    _perItemLoadMs[index] = _loadAllSw.elapsedMicroseconds / 1000.0;
    A2aTrace.endAsync('a2a_anim_load_$index', 200 + index);
    _loadedCount++;
    if (_loadedCount == widget.assetNames.length && !_allReported) {
      _allReported = true;
      // Schedule a Flutter frame explicitly so addPostFrameCallback fires even
      // for native PlatformView players (like dotlottie_flutter) whose onLoad
      // callback does not itself trigger a Dart setState.
      WidgetsBinding.instance.scheduleFrame();
      // Wait for the painted frame that actually displays all 6 loaded animations.
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        _loadAllSw.stop();
        _loadAllMs = _loadAllSw.elapsedMicroseconds / 1000.0;
        await A2aTrace.endAsync('a2a_anim_load_all', 100);
        _coldStartMs = await A2aTrace.markFullyDrawn();
        final Map<String, Object?> payload = <String, Object?>{
          'app': widget.appLabel,
          'impl': widget.implLabel,
          'runtimeInitMs': double.parse(_initMs.toStringAsFixed(3)),
          'loadAllMs': double.parse(_loadAllMs.toStringAsFixed(3)),
          'coldStartMs': double.parse(_coldStartMs.toStringAsFixed(3)),
          'perAssetMs': <String, double>{
            for (int i = 0; i < widget.assetNames.length; i++)
              widget.assetNames[i]: double.parse(
                (_perItemLoadMs[i] ?? -1.0).toStringAsFixed(3),
              ),
          },
        };
        final String loadLine = 'A2A_LOAD ${jsonEncode(payload)}';
        if (!Platform.isMacOS && !Platform.isLinux) {
          // ignore: avoid_print
          print(loadLine);
        }
        await A2aTrace.logLine(loadLine);
        if (mounted) setState(() {});
        // Allow 1 second of warm-up playback, then measure a fixed 4.0s
        // steady-state window (works identically for both Flutter-driven
        // Canvas/Skia/Impeller animations and native PlatformView animations).
        Future<void>.delayed(const Duration(seconds: 1), () {
          if (!mounted) return;
          _steadySw.start();
          A2aTrace._extFramesByTile.clear();
          A2aTrace._collectingExternal = true;
          A2aTrace.beginAsync('a2a_steady_state', 300);
          _collectingFrames = true;
          _steadyTimer = Timer(const Duration(seconds: 4), () async {
            if (_framesReported) return;
            _framesReported = true;
            _collectingFrames = false;
            A2aTrace._collectingExternal = false;
            _steadySw.stop();
            await A2aTrace.endAsync('a2a_steady_state', 300);
            await _emitFrameSummary();
            await A2aTrace.notifyDone();
          });
        });
      });
    }
  }

  void _onTimings(List<ui.FrameTiming> timings) {
    if (!_collectingFrames || _framesReported) return;
    for (final ui.FrameTiming t in timings) {
      _buildMs.add(t.buildDuration.inMicroseconds / 1000.0);
      _rasterMs.add(t.rasterDuration.inMicroseconds / 1000.0);
      _totalMs.add(t.totalSpan.inMicroseconds / 1000.0);
    }
  }

  static Map<String, double> _stats(List<double> raw) {
    if (raw.isEmpty) {
      return <String, double>{
        'mean': 0.0,
        'p50': 0.0,
        'p90': 0.0,
        'p95': 0.0,
        'p99': 0.0,
        'max': 0.0,
      };
    }
    final List<double> sorted = List<double>.of(raw)..sort();
    double pct(double p) {
      final int idx =
          ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
      return double.parse(sorted[idx].toStringAsFixed(3));
    }

    final double mean =
        sorted.reduce((double a, double b) => a + b) / sorted.length;
    return <String, double>{
      'mean': double.parse(mean.toStringAsFixed(3)),
      'p50': pct(0.50),
      'p90': pct(0.90),
      'p95': pct(0.95),
      'p99': pct(0.99),
      'max': double.parse(sorted.last.toStringAsFixed(3)),
    };
  }

  Future<void> _emitFrameSummary() async {
    final double windowSec = _steadySw.elapsedMicroseconds / 1e6;
    final int jankBuild = _buildMs.where((double v) => v > 16.667).length;
    final int jankRaster = _rasterMs.where((double v) => v > 16.667).length;
    final int jankTotal = _totalMs.where((double v) => v > 16.667).length;
    final int extTiles = A2aTrace._extFramesByTile.length;
    final double extAvgFrames = extTiles > 0
        ? A2aTrace._extFramesByTile.values.reduce((int a, int b) => a + b) /
            extTiles
        : 0.0;
    final Map<String, Object?> payload = <String, Object?>{
      'app': widget.appLabel,
      'impl': widget.implLabel,
      'windowMs': double.parse((windowSec * 1000.0).toStringAsFixed(1)),
      'frames': _buildMs.length,
      'fps': windowSec > 0
          ? double.parse((_buildMs.length / windowSec).toStringAsFixed(2))
          : 0.0,
      'extAvgFrames': double.parse(extAvgFrames.toStringAsFixed(1)),
      'extFps': windowSec > 0
          ? double.parse((extAvgFrames / windowSec).toStringAsFixed(2))
          : 0.0,
      'buildMs': _stats(_buildMs),
      'rasterMs': _stats(_rasterMs),
      'totalMs': _stats(_totalMs),
      'jankBuild': jankBuild,
      'jankRaster': jankRaster,
      'jankTotal': jankTotal,
    };
    final String line = 'A2A_FRAMES ${jsonEncode(payload)}';
    if (!Platform.isMacOS && !Platform.isLinux) {
      // ignore: avoid_print
      print(line);
    }
    await A2aTrace.logLine(line);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E293B),
          title: Text(
            '${widget.appLabel} — ${widget.implLabel}',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          actions: <Widget>[
            if (_loadAllMs >= 0)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Center(
                  child: Text(
                    'Load: ${_loadAllMs.toStringAsFixed(1)}ms',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF38BDF8),
                    ),
                  ),
                ),
              ),
          ],
        ),
        body: !_initDone
            ? const Center(child: CircularProgressIndicator())
            : Padding(
                padding: const EdgeInsets.all(8),
                child: GridView.builder(
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: widget.assetNames.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    childAspectRatio: 0.92,
                  ),
                  itemBuilder: (BuildContext ctx, int idx) {
                    final String name = widget.assetNames[idx];
                    return DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Column(
                          children: <Widget>[
                            Expanded(
                              child: widget.tileBuilder(
                                ctx,
                                idx,
                                name,
                                () => _onTileLoaded(idx),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFFCBD5E1),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
      ),
    );
  }
}
