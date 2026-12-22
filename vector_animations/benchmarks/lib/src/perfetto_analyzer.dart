// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Programmatic Perfetto trace analyzer backed by `package:sqlite3`.
///
/// Exports `.pftrace` protobuf traces once into SQLite via
/// `trace_processor_shell export sqlite`, then queries the exported SQLite
/// tables idiomatically in Dart using `package:sqlite3`.
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'process_runner.dart';

/// Default download URL for macOS arm64 Perfetto `trace_processor_shell`.
const String kDefaultTraceProcessorUrl =
    'https://commondatastorage.googleapis.com/perfetto-luci-artifacts/v59.1/mac-arm64/trace_processor_shell';

/// Single app lifecycle or benchmark slice row.
final class AppTraceSlice {
  /// Creates an [AppTraceSlice].
  const AppTraceSlice({
    required this.name,
    required this.durMs,
    required this.relStartMs,
  });

  /// Slice name (e.g. `a2a_cold_start`, `activityStart`).
  final String name;

  /// Slice duration in milliseconds.
  final double durMs;

  /// Start offset relative to `min(a2a_cold_start.ts)` in milliseconds.
  final double relStartMs;
}

/// Per-thread CPU execution summary during `a2a_steady_state`.
final class ThreadCpuRow {
  /// Creates a [ThreadCpuRow].
  const ThreadCpuRow({
    required this.threadName,
    required this.schedSlices,
    required this.cpuMs,
    required this.cpuPct1Core,
    required this.windowMs,
  });

  /// OS thread name.
  final String threadName;

  /// Number of `sched_slice` intervals overlapping the window.
  final int schedSlices;

  /// Total CPU time in milliseconds during the window.
  final double cpuMs;

  /// Percentage of one CPU core (`100 * cpuMs / windowMs`).
  final double cpuPct1Core;

  /// Steady-state window length in milliseconds.
  final double windowMs;
}

/// Aggregate process CPU summary during `a2a_steady_state`.
final class TotalCpuSummary {
  /// Creates a [TotalCpuSummary].
  const TotalCpuSummary({
    required this.processName,
    required this.totalCpuMs,
    required this.totalCpuPct1Core,
    required this.windowMs,
  });

  /// Android package name.
  final String processName;

  /// Sum of CPU time across all threads of the process in milliseconds.
  final double totalCpuMs;

  /// Percentage of one CPU core.
  final double totalCpuPct1Core;

  /// Steady-state window length in milliseconds.
  final double windowMs;
}

/// Frequency-normalized CPU cycle summary during `a2a_steady_state`.
final class CpuCyclesSummary {
  /// Creates a [CpuCyclesSummary].
  const CpuCyclesSummary({
    required this.processName,
    required this.freqCoveredCpuMs,
    required this.weightedAvgFreqMhz,
    required this.totalMcycles,
    required this.sfFrames,
    required this.mcyclesPerFrame,
  });

  /// Android package name.
  final String processName;

  /// CPU milliseconds covered by known `cpufreq` spans.
  final double freqCoveredCpuMs;

  /// Time-weighted average CPU frequency in MHz.
  final double weightedAvgFreqMhz;

  /// Total executed megacycles during the steady-state window.
  final double totalMcycles;

  /// Max SurfaceFlinger frame count across app layers in the window.
  final int sfFrames;

  /// Megacycles per SurfaceFlinger frame (null if `sfFrames == 0`).
  final double? mcyclesPerFrame;
}

/// Per-CPU idle transitions and wakeups during `a2a_steady_state`.
final class CpuIdleRow {
  /// Creates a [CpuIdleRow].
  const CpuIdleRow({
    required this.cpu,
    required this.idleTransitions,
    required this.wakeups,
  });

  /// Logical CPU index.
  final int cpu;

  /// Total `cpuidle` counter events during the window.
  final int idleTransitions;

  /// Count of idle exit / wakeup transitions (`value == 4294967295 || value < 0`).
  final int wakeups;
}

/// Per-layer SurfaceFlinger actual frame timeline metrics during `a2a_steady_state`.
final class SurfaceFlingerLayerRow {
  /// Creates a [SurfaceFlingerLayerRow].
  const SurfaceFlingerLayerRow({
    required this.layerName,
    required this.sfFrames,
    required this.avgDurMs,
    required this.maxDurMs,
    required this.jankFrames,
    required this.latePresents,
  });

  /// SurfaceFlinger layer name.
  final String layerName;

  /// Number of presented frames during the steady-state window.
  final int sfFrames;

  /// Mean actual frame duration in milliseconds.
  final double avgDurMs;

  /// Maximum actual frame duration in milliseconds.
  final double maxDurMs;

  /// Frames whose `Jank type` is not `'None'`.
  final int jankFrames;

  /// Frames whose `Present type` is `'Late Present'`.
  final int latePresents;
}

/// Process memory counter min/avg/max summary in MiB.
final class MemoryCounterRow {
  /// Creates a [MemoryCounterRow].
  const MemoryCounterRow({
    required this.counterName,
    required this.minMb,
    required this.avgMb,
    required this.maxMb,
  });

  /// Counter name (`mem.rss`, `mem.rss.anon`, `mem.rss.file`, `mem.rss.shmem`, `mem.swap`).
  final String counterName;

  /// Minimum observed value in MiB.
  final double minMb;

  /// Mean observed value in MiB.
  final double avgMb;

  /// Maximum observed value in MiB.
  final double maxMb;
}

/// Complete structured metrics extracted from an Android Perfetto trace.
final class PerfettoReport {
  /// Creates a [PerfettoReport].
  const PerfettoReport({
    required this.appSlices,
    required this.threadCpu,
    required this.totalCpu,
    required this.cpuCycles,
    required this.cpuIdle,
    required this.surfaceFlingerLayers,
    required this.memoryCounters,
  });

  /// Lifecycle and `a2a_*` app trace slices.
  final List<AppTraceSlice> appSlices;

  /// Per-thread CPU usage sorted descending by `cpuMs`.
  final List<ThreadCpuRow> threadCpu;

  /// Total process CPU usage during `a2a_steady_state`, or `null` if unavailable.
  final TotalCpuSummary? totalCpu;

  /// Frequency-normalized CPU cycles summary, or `null` if unavailable.
  final CpuCyclesSummary? cpuCycles;

  /// Per-CPU idle transitions and wakeups.
  final List<CpuIdleRow> cpuIdle;

  /// SurfaceFlinger actual frame timeline rows sorted descending by `sfFrames`.
  final List<SurfaceFlingerLayerRow> surfaceFlingerLayers;

  /// Process memory counter rows sorted by `counterName`.
  final List<MemoryCounterRow> memoryCounters;

  /// Formats all 7 sections in CSV-style report blocks matching the benchmark logs.
  String formatReport() {
    final StringBuffer buf = StringBuffer();

    buf
      ..writeln(
        '=== APP TRACE SLICES (a2a_*, activityStart, bindApplication, reportFullyDrawn) ===',
      )
      ..writeln('"name","dur_ms","rel_start_ms"');
    for (final AppTraceSlice s in appSlices) {
      buf.writeln(
        '${_csvStr(s.name)},${s.durMs.toStringAsFixed(6)},${s.relStartMs.toStringAsFixed(6)}',
      );
    }

    buf
      ..writeln('=== PER-THREAD CPU TIME DURING a2a_steady_state ===')
      ..writeln(
          '"thread_name","sched_slices","cpu_ms","cpu_pct_1core","window_ms"');
    for (final ThreadCpuRow r in threadCpu) {
      buf.writeln(
        '${_csvStr(r.threadName)},${r.schedSlices},${r.cpuMs.toStringAsFixed(6)},'
        '${r.cpuPct1Core.toStringAsFixed(6)},${r.windowMs.toStringAsFixed(6)}',
      );
    }

    buf
      ..writeln('=== TOTAL PROCESS CPU DURING a2a_steady_state ===')
      ..writeln(
          '"process_name","total_cpu_ms","total_cpu_pct_1core","window_ms"');
    if (totalCpu != null) {
      final TotalCpuSummary tc = totalCpu!;
      buf.writeln(
        '${_csvStr(tc.processName)},${tc.totalCpuMs.toStringAsFixed(6)},'
        '${tc.totalCpuPct1Core.toStringAsFixed(6)},${tc.windowMs.toStringAsFixed(6)}',
      );
    }

    buf
      ..writeln(
        '=== FREQUENCY-NORMALIZED CPU CYCLES (Mcycles/frame) DURING a2a_steady_state ===',
      )
      ..writeln(
        '"process_name","freq_covered_cpu_ms","weighted_avg_freq_mhz",'
        '"total_mcycles","sf_frames","mcycles_per_frame"',
      );
    if (cpuCycles != null) {
      final CpuCyclesSummary cc = cpuCycles!;
      final String mpf = cc.mcyclesPerFrame != null
          ? cc.mcyclesPerFrame!.toStringAsFixed(6)
          : '[NULL]';
      buf.writeln(
        '${_csvStr(cc.processName)},${cc.freqCoveredCpuMs.toStringAsFixed(6)},'
        '${cc.weightedAvgFreqMhz.toStringAsFixed(6)},'
        '${cc.totalMcycles.toStringAsFixed(6)},${cc.sfFrames},$mpf',
      );
    }

    buf
      ..writeln('=== CPU IDLE EVENTS DURING a2a_steady_state ===')
      ..writeln('"cpu","idle_transitions","wakeups"');
    for (final CpuIdleRow r in cpuIdle) {
      buf.writeln('${r.cpu},${r.idleTransitions},${r.wakeups}');
    }

    buf
      ..writeln(
          '=== SURFACEFLINGER ACTUAL FRAME TIMELINE DURING a2a_steady_state ===')
      ..writeln(
          '"layer_name","sf_frames","avg_dur_ms","max_dur_ms","jank_frames","late_presents"');
    for (final SurfaceFlingerLayerRow r in surfaceFlingerLayers) {
      buf.writeln(
        '${_csvStr(r.layerName)},${r.sfFrames},${r.avgDurMs.toStringAsFixed(6)},'
        '${r.maxDurMs.toStringAsFixed(6)},${r.jankFrames},${r.latePresents}',
      );
    }

    buf
      ..writeln('=== PROCESS MEMORY COUNTERS (Perfetto process_stats) ===')
      ..writeln('"counter_name","min_mb","avg_mb","max_mb"');
    for (final MemoryCounterRow r in memoryCounters) {
      buf.writeln(
        '${_csvStr(r.counterName)},${r.minMb.toStringAsFixed(6)},'
        '${r.avgMb.toStringAsFixed(6)},${r.maxMb.toStringAsFixed(6)}',
      );
    }

    return buf.toString();
  }

  static String _csvStr(String s) => '"${s.replaceAll('"', '""')}"';
}

/// Analyzes Perfetto traces via `trace_processor_shell export sqlite` and `package:sqlite3`.
final class PerfettoAnalyzer {
  /// Creates a [PerfettoAnalyzer].
  const PerfettoAnalyzer();

  /// Ensures `trace_processor_shell` exists and is executable, downloading it
  /// into [cacheDir] if necessary.
  Future<String> ensureTraceProcessor({
    required String cacheDir,
    required ProcessRunner processRunner,
    String? existingFallbackPath = '/tmp/trace_processor_shell',
    String downloadUrl = kDefaultTraceProcessorUrl,
    StringSink? logSink,
  }) async {
    final File cached = File(p.join(cacheDir, 'trace_processor_shell'));
    if (cached.existsSync()) {
      return cached.path;
    }
    if (existingFallbackPath != null &&
        File(existingFallbackPath).existsSync()) {
      return existingFallbackPath;
    }

    logSink?.writeln('Downloading Perfetto trace_processor_shell...');
    Directory(cacheDir).createSync(recursive: true);
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest req = await client.getUrl(Uri.parse(downloadUrl));
      final HttpClientResponse res = await req.close();
      if (res.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Failed to download trace_processor_shell (HTTP ${res.statusCode})',
          uri: Uri.parse(downloadUrl),
        );
      }
      final IOSink sink = cached.openWrite();
      await res.pipe(sink);
    } finally {
      client.close();
    }

    if (!Platform.isWindows) {
      await processRunner.run('chmod', <String>['+x', cached.path]);
    }
    return cached.path;
  }

  /// Exports [pftraceFile] to a temporary SQLite database via
  /// `trace_processor_shell export --quiet sqlite`, runs [analyzeDatabase],
  /// and deletes the temporary database on exit.
  Future<PerfettoReport> analyzeTraceFile(
    File pftraceFile, {
    required String packageName,
    required String traceProcessorPath,
    required ProcessRunner processRunner,
    Directory? tempDir,
  }) async {
    final Directory workDir =
        tempDir ?? Directory.systemTemp.createTempSync('vanim_pftrace_');
    final bool ownsWorkDir = tempDir == null;
    final File dbFile = File(
      p.join(
        workDir.path,
        '${p.basenameWithoutExtension(pftraceFile.path)}.sqlite',
      ),
    );
    try {
      if (dbFile.existsSync()) {
        dbFile.deleteSync();
      }
      final ProcessRunResult exportRes = await processRunner.run(
        traceProcessorPath,
        <String>[
          'export',
          '--quiet',
          'sqlite',
          '-o',
          dbFile.path,
          pftraceFile.path,
        ],
      );
      if (exportRes.exitCode != 0) {
        throw ProcessException(
          traceProcessorPath,
          <String>[
            'export',
            '--quiet',
            'sqlite',
            '-o',
            dbFile.path,
            pftraceFile.path
          ],
          exportRes.stderr,
          exportRes.exitCode,
        );
      }

      final Database db = sqlite3.open(dbFile.path, mode: OpenMode.readOnly);
      try {
        return analyzeDatabase(db, packageName: packageName);
      } finally {
        db.dispose();
      }
    } finally {
      if (dbFile.existsSync()) {
        dbFile.deleteSync();
      }
      if (ownsWorkDir && workDir.existsSync()) {
        workDir.deleteSync(recursive: true);
      }
    }
  }

  /// Executes all Perfetto metric queries against an opened SQLite [db]
  /// exported by Perfetto's `trace_processor_shell export sqlite`.
  PerfettoReport analyzeDatabase(
    Database db, {
    required String packageName,
  }) {
    final int? appUpid = _findAppUpid(db);
    final ({int t0, int t1, int dur})? window = _findSteadyStateWindow(db);
    final List<AppTraceSlice> appSlices = _queryAppSlices(db);
    final List<SurfaceFlingerLayerRow> sfLayers =
        (appUpid != null && window != null)
            ? _querySurfaceFlingerLayers(db, appUpid, window.t0, window.t1)
            : const <SurfaceFlingerLayerRow>[];

    final List<ThreadCpuRow> threadCpu;
    final TotalCpuSummary? totalCpu;
    final CpuCyclesSummary? cpuCycles;
    if (appUpid != null && window != null && window.dur > 0) {
      final _CpuQueryResult cpuRes = _queryProcessCpuAndCycles(
        db,
        packageName: packageName,
        upid: appUpid,
        t0: window.t0,
        t1: window.t1,
        winDur: window.dur,
        maxSfFrames: sfLayers.isEmpty
            ? 0
            : sfLayers
                .map((SurfaceFlingerLayerRow r) => r.sfFrames)
                .reduce(math.max),
      );
      threadCpu = cpuRes.threads;
      totalCpu = cpuRes.total;
      cpuCycles = cpuRes.cycles;
    } else {
      threadCpu = const <ThreadCpuRow>[];
      totalCpu = null;
      cpuCycles = null;
    }

    final List<CpuIdleRow> cpuIdle = window != null
        ? _queryCpuIdle(db, window.t0, window.t1)
        : const <CpuIdleRow>[];

    final List<MemoryCounterRow> memoryCounters = appUpid != null
        ? _queryMemoryCounters(db, appUpid)
        : const <MemoryCounterRow>[];

    return PerfettoReport(
      appSlices: appSlices,
      threadCpu: threadCpu,
      totalCpu: totalCpu,
      cpuCycles: cpuCycles,
      cpuIdle: cpuIdle,
      surfaceFlingerLayers: sfLayers,
      memoryCounters: memoryCounters,
    );
  }

  int? _findAppUpid(Database db) {
    final ResultSet rows = db.select('''
      SELECT a.int_value AS upid
      FROM __intrinsic_slice s
      JOIN __intrinsic_track t ON s.track_id = t.id
      JOIN __intrinsic_args a ON t.dimension_arg_set_id = a.arg_set_id
      WHERE s.name = 'a2a_cold_start'
        AND a.key = 'upid'
        AND a.int_value IS NOT NULL
      LIMIT 1
    ''');
    if (rows.isEmpty) return null;
    return (rows.first['upid'] as num).toInt();
  }

  ({int t0, int t1, int dur})? _findSteadyStateWindow(Database db) {
    final ResultSet rows = db.select('''
      SELECT ts, dur
      FROM __intrinsic_slice
      WHERE name = 'a2a_steady_state'
      LIMIT 1
    ''');
    if (rows.isEmpty) return null;
    final int t0 = (rows.first['ts'] as num).toInt();
    final int dur = (rows.first['dur'] as num).toInt();
    return (t0: t0, t1: t0 + dur, dur: dur);
  }

  List<AppTraceSlice> _queryAppSlices(Database db) {
    final ResultSet minRows = db.select('''
      SELECT min(ts) AS min_ts
      FROM __intrinsic_slice
      WHERE name = 'a2a_cold_start'
    ''');
    final int? baseTs = minRows.isNotEmpty && minRows.first['min_ts'] != null
        ? (minRows.first['min_ts'] as num).toInt()
        : null;

    final ResultSet rows = db.select('''
      SELECT name, dur, ts
      FROM __intrinsic_slice
      WHERE name LIKE 'a2a_%'
         OR name IN ('activityStart', 'bindApplication', 'reportFullyDrawn', 'inflate')
      ORDER BY ts
    ''');
    return <AppTraceSlice>[
      for (final Row r in rows)
        AppTraceSlice(
          name: r['name'] as String,
          durMs: _round((r['dur'] as num).toDouble() / 1e6, 3),
          relStartMs: baseTs == null
              ? 0.0
              : _round(((r['ts'] as num).toInt() - baseTs) / 1e6, 3),
        ),
    ];
  }

  _CpuQueryResult _queryProcessCpuAndCycles(
    Database db, {
    required String packageName,
    required int upid,
    required int t0,
    required int t1,
    required int winDur,
    required int maxSfFrames,
  }) {
    final ResultSet schedRows = db.select(
      '''
      SELECT
        COALESCE(th.name, 'thread_' || th.tid) AS thread_name,
        COALESCE(c.cpu, sc.ucpu) AS cpu,
        sc.ts AS ts,
        sc.dur AS dur
      FROM __intrinsic_sched_slice sc
      JOIN __intrinsic_thread th ON sc.utid = th.id
      LEFT JOIN __intrinsic_cpu c ON sc.ucpu = c.id
      WHERE th.upid = ?
        AND sc.ts < ?
        AND (sc.ts + sc.dur) > ?
      ''',
      <Object?>[upid, t1, t0],
    );

    final (
      :Map<String, ({int count, int ns})> byThread,
      :List<({int cpu, int s0, int s1})> clampedSpans,
      :int totalNs,
    ) = _collectClampedSchedSpans(schedRows, t0, t1);

    final double windowMs = _round(winDur / 1e6, 1);
    final List<ThreadCpuRow> threads = <ThreadCpuRow>[
      for (final MapEntry<String, ({int count, int ns})> e in byThread.entries)
        ThreadCpuRow(
          threadName: e.key,
          schedSlices: e.value.count,
          cpuMs: _round(e.value.ns / 1e6, 3),
          cpuPct1Core: _round(100.0 * e.value.ns / winDur, 2),
          windowMs: windowMs,
        ),
    ]..sort((ThreadCpuRow a, ThreadCpuRow b) {
        final int byCpu = b.cpuMs.compareTo(a.cpuMs);
        return byCpu != 0 ? byCpu : a.threadName.compareTo(b.threadName);
      });

    final TotalCpuSummary total = TotalCpuSummary(
      processName: packageName,
      totalCpuMs: _round(totalNs / 1e6, 3),
      totalCpuPct1Core: _round(100.0 * totalNs / winDur, 2),
      windowMs: windowMs,
    );

    final Map<int, List<({int f0, int f1, double freqKhz})>> freqByCpu =
        _loadCpuFreqSpans(db, t1);
    final (:int coveredNs, :double weightedNsKhz) =
        _integrateCpuCycles(clampedSpans, freqByCpu);

    final double totalMcycles = weightedNsKhz / 1e12;
    final CpuCyclesSummary cycles = CpuCyclesSummary(
      processName: packageName,
      freqCoveredCpuMs: _round(coveredNs / 1e6, 3),
      weightedAvgFreqMhz:
          coveredNs > 0 ? _round(weightedNsKhz / coveredNs / 1e3, 1) : 0.0,
      totalMcycles: _round(totalMcycles, 3),
      sfFrames: maxSfFrames,
      mcyclesPerFrame:
          maxSfFrames > 0 ? _round(totalMcycles / maxSfFrames, 3) : null,
    );

    return _CpuQueryResult(threads: threads, total: total, cycles: cycles);
  }

  static ({
    Map<String, ({int count, int ns})> byThread,
    List<({int cpu, int s0, int s1})> clampedSpans,
    int totalNs,
  }) _collectClampedSchedSpans(ResultSet schedRows, int t0, int t1) {
    final Map<String, ({int count, int ns})> byThread =
        <String, ({int count, int ns})>{};
    final List<({int cpu, int s0, int s1})> clampedSpans =
        <({int cpu, int s0, int s1})>[];
    int totalNs = 0;

    for (final Row r in schedRows) {
      final String name = r['thread_name'] as String;
      final int cpu = (r['cpu'] as num).toInt();
      final int rawStart = (r['ts'] as num).toInt();
      final int rawEnd = rawStart + (r['dur'] as num).toInt();
      final int s0 = math.max(rawStart, t0);
      final int s1 = math.min(rawEnd, t1);
      final int ov = s1 - s0;
      if (ov <= 0) continue;

      totalNs += ov;
      clampedSpans.add((cpu: cpu, s0: s0, s1: s1));
      final ({int count, int ns})? prev = byThread[name];
      byThread[name] = (
        count: (prev?.count ?? 0) + 1,
        ns: (prev?.ns ?? 0) + ov,
      );
    }
    return (byThread: byThread, clampedSpans: clampedSpans, totalNs: totalNs);
  }

  static Map<int, List<({int f0, int f1, double freqKhz})>> _loadCpuFreqSpans(
    Database db,
    int fallbackMaxEnd,
  ) {
    final ResultSet maxEndRows = db.select(
      'SELECT max(ts + dur) AS max_end FROM __intrinsic_sched_slice',
    );
    final int traceMaxEnd =
        (maxEndRows.isNotEmpty && maxEndRows.first['max_end'] != null)
            ? (maxEndRows.first['max_end'] as num).toInt()
            : fallbackMaxEnd;

    final ResultSet freqRows = db.select('''
      SELECT
        a.int_value AS cpu,
        c.ts AS ts,
        c.value AS freq_khz
      FROM __intrinsic_counter c
      JOIN __intrinsic_track t ON c.track_id = t.id
      JOIN __intrinsic_args a ON t.dimension_arg_set_id = a.arg_set_id
      WHERE t.type = 'cpu_frequency'
        AND a.key = 'cpu'
        AND a.int_value IS NOT NULL
      ORDER BY a.int_value, c.ts
    ''');

    final Map<int, List<({int ts, double freqKhz})>> rawFreqByCpu =
        <int, List<({int ts, double freqKhz})>>{};
    for (final Row r in freqRows) {
      final int cpu = (r['cpu'] as num).toInt();
      final int ts = (r['ts'] as num).toInt();
      final double freqKhz = (r['freq_khz'] as num).toDouble();
      (rawFreqByCpu[cpu] ??= <({int ts, double freqKhz})>[])
          .add((ts: ts, freqKhz: freqKhz));
    }

    final Map<int, List<({int f0, int f1, double freqKhz})>> freqByCpu =
        <int, List<({int f0, int f1, double freqKhz})>>{};
    for (final MapEntry<int, List<({int ts, double freqKhz})>> entry
        in rawFreqByCpu.entries) {
      freqByCpu[entry.key] = _buildFreqSpans(entry.value, traceMaxEnd);
    }
    return freqByCpu;
  }

  static List<({int f0, int f1, double freqKhz})> _buildFreqSpans(
    List<({int ts, double freqKhz})> pts,
    int traceMaxEnd,
  ) {
    final List<({int f0, int f1, double freqKhz})> spans =
        <({int f0, int f1, double freqKhz})>[];
    for (int i = 0; i < pts.length; i++) {
      final int f0 = pts[i].ts;
      final int f1 = i + 1 < pts.length ? pts[i + 1].ts : traceMaxEnd;
      if (f1 > f0) {
        spans.add((f0: f0, f1: f1, freqKhz: pts[i].freqKhz));
      }
    }
    return spans;
  }

  static int _lowerBoundFreqSpan(
    List<({int f0, int f1, double freqKhz})> fSpans,
    int startTs,
  ) {
    int lo = 0;
    int hi = fSpans.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (fSpans[mid].f1 <= startTs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  static ({int coveredNs, double weightedNsKhz}) _integrateCpuCycles(
    List<({int cpu, int s0, int s1})> clampedSpans,
    Map<int, List<({int f0, int f1, double freqKhz})>> freqByCpu,
  ) {
    int coveredNs = 0;
    double weightedNsKhz = 0.0;
    for (final ({int cpu, int s0, int s1}) span in clampedSpans) {
      final List<({int f0, int f1, double freqKhz})>? fSpans =
          freqByCpu[span.cpu];
      if (fSpans == null || fSpans.isEmpty) continue;
      final int lo = _lowerBoundFreqSpan(fSpans, span.s0);
      for (int i = lo; i < fSpans.length && fSpans[i].f0 < span.s1; i++) {
        final int ov =
            math.min(span.s1, fSpans[i].f1) - math.max(span.s0, fSpans[i].f0);
        if (ov > 0) {
          coveredNs += ov;
          weightedNsKhz += ov * fSpans[i].freqKhz;
        }
      }
    }
    return (coveredNs: coveredNs, weightedNsKhz: weightedNsKhz);
  }

  List<CpuIdleRow> _queryCpuIdle(Database db, int t0, int t1) {
    final ResultSet rows = db.select(
      '''
      SELECT
        a.int_value AS cpu,
        count(*) AS idle_transitions,
        sum(CASE WHEN c.value = 4294967295 OR c.value < 0 THEN 1 ELSE 0 END) AS wakeups
      FROM __intrinsic_counter c
      JOIN __intrinsic_track t ON c.track_id = t.id
      JOIN __intrinsic_args a ON t.dimension_arg_set_id = a.arg_set_id
      WHERE t.type = 'cpu_idle'
        AND a.key = 'cpu'
        AND a.int_value IS NOT NULL
        AND c.ts >= ?
        AND c.ts <= ?
      GROUP BY a.int_value
      ORDER BY a.int_value
      ''',
      <Object?>[t0, t1],
    );
    return <CpuIdleRow>[
      for (final Row r in rows)
        CpuIdleRow(
          cpu: (r['cpu'] as num).toInt(),
          idleTransitions: (r['idle_transitions'] as num).toInt(),
          wakeups: (r['wakeups'] as num).toInt(),
        ),
    ];
  }

  List<SurfaceFlingerLayerRow> _querySurfaceFlingerLayers(
    Database db,
    int upid,
    int t0,
    int t1,
  ) {
    final ResultSet rows = db.select(
      '''
      SELECT
        s.dur AS dur,
        layer_arg.string_value AS layer_name,
        jank_arg.string_value AS jank_type,
        present_arg.string_value AS present_type
      FROM __intrinsic_slice s
      JOIN __intrinsic_track t ON s.track_id = t.id
      JOIN __intrinsic_args dim ON t.dimension_arg_set_id = dim.arg_set_id
      LEFT JOIN __intrinsic_args layer_arg
        ON s.arg_set_id = layer_arg.arg_set_id AND layer_arg.key = 'Layer name'
      LEFT JOIN __intrinsic_args jank_arg
        ON s.arg_set_id = jank_arg.arg_set_id AND jank_arg.key = 'Jank type'
      LEFT JOIN __intrinsic_args present_arg
        ON s.arg_set_id = present_arg.arg_set_id AND present_arg.key = 'Present type'
      WHERE t.type = 'android_actual_frame_timeline'
        AND dim.key = 'upid'
        AND dim.int_value = ?
        AND s.ts >= ?
        AND s.ts <= ?
      ''',
      <Object?>[upid, t0, t1],
    );

    final Map<String, ({int count, int sumDur, int maxDur, int jank, int late})>
        byLayer =
        <String, ({int count, int sumDur, int maxDur, int jank, int late})>{};
    for (final Row r in rows) {
      final String layer = (r['layer_name'] as String?) ?? '(unknown)';
      final int dur = (r['dur'] as num).toInt();
      final String jankType = (r['jank_type'] as String?) ?? 'None';
      final String presentType = (r['present_type'] as String?) ?? '';
      final ({int count, int sumDur, int maxDur, int jank, int late})? prev =
          byLayer[layer];
      byLayer[layer] = (
        count: (prev?.count ?? 0) + 1,
        sumDur: (prev?.sumDur ?? 0) + dur,
        maxDur: math.max(prev?.maxDur ?? 0, dur),
        jank: (prev?.jank ?? 0) + (jankType != 'None' ? 1 : 0),
        late: (prev?.late ?? 0) + (presentType == 'Late Present' ? 1 : 0),
      );
    }

    return <SurfaceFlingerLayerRow>[
      for (final MapEntry<String,
              ({int count, int sumDur, int maxDur, int jank, int late})> e
          in byLayer.entries)
        SurfaceFlingerLayerRow(
          layerName: e.key,
          sfFrames: e.value.count,
          avgDurMs: _round((e.value.sumDur / e.value.count) / 1e6, 3),
          maxDurMs: _round(e.value.maxDur / 1e6, 3),
          jankFrames: e.value.jank,
          latePresents: e.value.late,
        ),
    ]..sort((SurfaceFlingerLayerRow a, SurfaceFlingerLayerRow b) {
        final int byFrames = b.sfFrames.compareTo(a.sfFrames);
        return byFrames != 0 ? byFrames : a.layerName.compareTo(b.layerName);
      });
  }

  List<MemoryCounterRow> _queryMemoryCounters(Database db, int upid) {
    final ResultSet rows = db.select(
      '''
      SELECT
        t.name AS counter_name,
        min(c.value) AS min_val,
        avg(c.value) AS avg_val,
        max(c.value) AS max_val
      FROM __intrinsic_counter c
      JOIN __intrinsic_track t ON c.track_id = t.id
      JOIN __intrinsic_args a ON t.dimension_arg_set_id = a.arg_set_id
      WHERE t.type = 'process_memory'
        AND a.key = 'upid'
        AND a.int_value = ?
        AND t.name IN ('mem.rss', 'mem.rss.anon', 'mem.rss.file', 'mem.rss.shmem', 'mem.swap')
      GROUP BY t.name
      ORDER BY t.name
      ''',
      <Object?>[upid],
    );
    return <MemoryCounterRow>[
      for (final Row r in rows)
        MemoryCounterRow(
          counterName: r['counter_name'] as String,
          minMb: _round((r['min_val'] as num).toDouble() / 1048576.0, 2),
          avgMb: _round((r['avg_val'] as num).toDouble() / 1048576.0, 2),
          maxMb: _round((r['max_val'] as num).toDouble() / 1048576.0, 2),
        ),
    ];
  }

  static double _round(double value, int decimals) {
    final double factor = math.pow(10, decimals).toDouble();
    return (value * factor).roundToDouble() / factor;
  }
}

final class _CpuQueryResult {
  const _CpuQueryResult({
    required this.threads,
    required this.total,
    required this.cycles,
  });

  final List<ThreadCpuRow> threads;
  final TotalCpuSummary total;
  final CpuCyclesSummary cycles;
}
