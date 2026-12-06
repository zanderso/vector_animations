// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:vector_animations_benchmarks/vector_animations_benchmarks.dart';

Database _createPerfettoSchemaDb() {
  final Database db = sqlite3.openInMemory();
  db.execute('''
    CREATE TABLE __intrinsic_slice (
      id INT,
      ts INT,
      dur INT,
      track_id INT,
      category TEXT,
      name TEXT,
      depth INT,
      parent_id INT,
      arg_set_id INT
    );
    CREATE TABLE __intrinsic_track (
      id INT,
      name TEXT,
      type TEXT,
      dimension_arg_set_id INT
    );
    CREATE TABLE __intrinsic_args (
      id INT,
      arg_set_id INT,
      key TEXT,
      int_value INT,
      string_value TEXT,
      real_value REAL
    );
    CREATE TABLE __intrinsic_sched_slice (
      id INT,
      ts INT,
      dur INT,
      utid INT,
      ucpu INT
    );
    CREATE TABLE __intrinsic_thread (
      id INT,
      tid INT,
      name TEXT,
      upid INT
    );
    CREATE TABLE __intrinsic_cpu (
      id INT,
      cpu INT
    );
    CREATE TABLE __intrinsic_counter (
      id INT,
      ts INT,
      track_id INT,
      value REAL
    );
  ''');
  return db;
}

void main() {
  group('PerfettoAnalyzer (sqlite3)', () {
    const PerfettoAnalyzer analyzer = PerfettoAnalyzer();

    test('computes all 7 benchmark metric tables accurately from SQLite', () {
      final Database db = _createPerfettoSchemaDb();
      addTearDown(db.dispose);

      // CPUs 0 and 1
      db.execute('''
        INSERT INTO __intrinsic_cpu (id, cpu) VALUES (0, 0), (1, 1);
      ''');

      // Tracks:
      // 1 = app async slice track (upid=42)
      // 2 = cpufreq cpu=0
      // 3 = cpufreq cpu=1
      // 4 = cpuidle cpu=0
      // 5 = android_actual_frame_timeline (upid=42)
      // 6 = process_memory mem.rss (upid=42)
      // 7 = process_memory mem.rss.anon (upid=42)
      db.execute('''
        INSERT INTO __intrinsic_track (id, name, type, dimension_arg_set_id) VALUES
          (1, 'a2a_cold_start', 'atrace_async_slice', 100),
          (2, 'cpufreq', 'cpu_frequency', 101),
          (3, 'cpufreq', 'cpu_frequency', 102),
          (4, 'cpuidle', 'cpu_idle', 103),
          (5, 'Actual Timeline', 'android_actual_frame_timeline', 104),
          (6, 'mem.rss', 'process_memory', 105),
          (7, 'mem.rss.anon', 'process_memory', 106);

        INSERT INTO __intrinsic_args (id, arg_set_id, key, int_value, string_value) VALUES
          (1, 100, 'upid', 42, NULL),
          (2, 101, 'cpu', 0, NULL),
          (3, 102, 'cpu', 1, NULL),
          (4, 103, 'cpu', 0, NULL),
          (5, 104, 'upid', 42, NULL),
          (6, 105, 'upid', 42, NULL),
          (7, 106, 'upid', 42, NULL);
      ''');

      // App slices:
      // - activityStart at 90ms (dur 10ms) -> relStartMs = -10.0
      // - a2a_cold_start at 100ms (dur 50ms) -> relStartMs = 0.0
      // - a2a_steady_state at 1000ms (dur 2000ms -> window [1000ms, 3000ms])
      const int ms = 1000000;
      db.execute('''
        INSERT INTO __intrinsic_slice (id, ts, dur, track_id, name, arg_set_id) VALUES
          (1, ${90 * ms}, ${10 * ms}, 1, 'activityStart', NULL),
          (2, ${100 * ms}, ${50 * ms}, 1, 'a2a_cold_start', NULL),
          (3, ${1000 * ms}, ${2000 * ms}, 1, 'a2a_steady_state', NULL);
      ''');

      // Threads belonging to app upid=42 (plus an unrelated process upid=99)
      db.execute('''
        INSERT INTO __intrinsic_thread (id, tid, name, upid) VALUES
          (10, 1000, '1.ui', 42),
          (11, 1001, '1.raster', 42),
          (12, 2000, 'other_app', 99);
      ''');

      // Scheduling slices:
      // - 1.ui on cpu 0: [900ms, 1500ms] -> clamped to [1000ms, 1500ms] = 500ms
      // - 1.raster on cpu 1: [1500ms, 2500ms] = 1000ms
      // - other_app on cpu 0: [1000ms, 2000ms] -> ignored (upid=99)
      db.execute('''
        INSERT INTO __intrinsic_sched_slice (id, ts, dur, utid, ucpu) VALUES
          (1, ${900 * ms}, ${600 * ms}, 10, 0),
          (2, ${1500 * ms}, ${1000 * ms}, 11, 1),
          (3, ${1000 * ms}, ${1000 * ms}, 12, 0);
      ''');

      // CPU frequencies:
      // - cpu 0: 1000 MHz (1,000,000 kHz) from 0ms -> 500ms * 1000MHz = 500 Mcycles
      // - cpu 1: 2000 MHz (2,000,000 kHz) from 0ms -> 1000ms * 2000MHz = 2000 Mcycles
      // Total covered = 1500ms, total Mcycles = 2500.0, weighted avg = 1666.7 MHz
      db.execute('''
        INSERT INTO __intrinsic_counter (id, ts, track_id, value) VALUES
          (1, 0, 2, 1000000.0),
          (2, 0, 3, 2000000.0);
      ''');

      // CPU idle events on cpu 0 inside [1000ms, 3000ms]: 3 events, 2 wakeups
      db.execute('''
        INSERT INTO __intrinsic_counter (id, ts, track_id, value) VALUES
          (10, ${1100 * ms}, 4, 0.0),
          (11, ${1200 * ms}, 4, 4294967295.0),
          (12, ${1300 * ms}, 4, -1.0),
          (13, ${3500 * ms}, 4, 4294967295.0);
      ''');

      // SurfaceFlinger actual frame timeline: 2 frames on layerA (1 jank + late), 1 frame on layerB
      db.execute('''
        INSERT INTO __intrinsic_slice (id, ts, dur, track_id, name, arg_set_id) VALUES
          (20, ${1100 * ms}, ${8 * ms}, 5, '100', 200),
          (21, ${1116 * ms}, ${12 * ms}, 5, '101', 201),
          (22, ${1100 * ms}, ${6 * ms}, 5, '100', 202);

        INSERT INTO __intrinsic_args (id, arg_set_id, key, string_value) VALUES
          (20, 200, 'Layer name', 'ImpellerSurface#1'),
          (21, 200, 'Jank type', 'None'),
          (22, 200, 'Present type', 'On-time Present'),
          (23, 201, 'Layer name', 'ImpellerSurface#1'),
          (24, 201, 'Jank type', 'App Deadline Missed'),
          (25, 201, 'Present type', 'Late Present'),
          (26, 202, 'Layer name', 'MainActivity#1'),
          (27, 202, 'Jank type', 'None'),
          (28, 202, 'Present type', 'Early Present');
      ''');

      // Process memory counters (in bytes; 1 MiB = 1048576)
      const int mb = 1048576;
      db.execute('''
        INSERT INTO __intrinsic_counter (id, ts, track_id, value) VALUES
          (30, ${1000 * ms}, 6, ${100 * mb}),
          (31, ${2000 * ms}, 6, ${140 * mb}),
          (32, ${1500 * ms}, 7, ${50 * mb});
      ''');

      final PerfettoReport report = analyzer.analyzeDatabase(
        db,
        packageName: 'com.example.bench_test',
      );

      // 1. App slices
      expect(report.appSlices.length, equals(3));
      expect(report.appSlices[0].name, equals('activityStart'));
      expect(report.appSlices[0].relStartMs, equals(-10.0));
      expect(report.appSlices[1].name, equals('a2a_cold_start'));
      expect(report.appSlices[1].durMs, equals(50.0));
      expect(report.appSlices[2].name, equals('a2a_steady_state'));

      // 2. Per-thread CPU (sorted descending by cpuMs)
      expect(report.threadCpu.length, equals(2));
      expect(report.threadCpu[0].threadName, equals('1.raster'));
      expect(report.threadCpu[0].cpuMs, equals(1000.0));
      expect(report.threadCpu[0].cpuPct1Core, equals(50.0));
      expect(report.threadCpu[1].threadName, equals('1.ui'));
      expect(report.threadCpu[1].cpuMs, equals(500.0));
      expect(report.threadCpu[1].cpuPct1Core, equals(25.0));

      // 3. Total CPU
      expect(report.totalCpu, isNotNull);
      expect(report.totalCpu!.totalCpuMs, equals(1500.0));
      expect(report.totalCpu!.totalCpuPct1Core, equals(75.0));

      // 4. Frequency-normalized CPU cycles
      expect(report.cpuCycles, isNotNull);
      expect(report.cpuCycles!.freqCoveredCpuMs, equals(1500.0));
      expect(report.cpuCycles!.weightedAvgFreqMhz, equals(1666.7));
      expect(report.cpuCycles!.totalMcycles, equals(2500.0));
      expect(report.cpuCycles!.sfFrames, equals(2));
      expect(report.cpuCycles!.mcyclesPerFrame, equals(1250.0));

      // 5. CPU idle
      expect(report.cpuIdle.length, equals(1));
      expect(report.cpuIdle[0].cpu, equals(0));
      expect(report.cpuIdle[0].idleTransitions, equals(3));
      expect(report.cpuIdle[0].wakeups, equals(2));

      // 6. SurfaceFlinger timeline
      expect(report.surfaceFlingerLayers.length, equals(2));
      expect(report.surfaceFlingerLayers[0].layerName, equals('ImpellerSurface#1'));
      expect(report.surfaceFlingerLayers[0].sfFrames, equals(2));
      expect(report.surfaceFlingerLayers[0].avgDurMs, equals(10.0));
      expect(report.surfaceFlingerLayers[0].maxDurMs, equals(12.0));
      expect(report.surfaceFlingerLayers[0].jankFrames, equals(1));
      expect(report.surfaceFlingerLayers[0].latePresents, equals(1));

      // 7. Process memory
      expect(report.memoryCounters.length, equals(2));
      expect(report.memoryCounters[0].counterName, equals('mem.rss'));
      expect(report.memoryCounters[0].minMb, equals(100.0));
      expect(report.memoryCounters[0].avgMb, equals(120.0));
      expect(report.memoryCounters[0].maxMb, equals(140.0));
      expect(report.memoryCounters[1].counterName, equals('mem.rss.anon'));
      expect(report.memoryCounters[1].avgMb, equals(50.0));

      // Verify formatted report includes all 7 sections cleanly
      final String formatted = report.formatReport();
      expect(formatted, contains('=== APP TRACE SLICES'));
      expect(formatted, contains('"1.raster",1,1000.000000,50.000000,2000.000000'));
      expect(formatted, contains('"com.example.bench_test",1500.000000,1666.700000,2500.000000,2,1250.000000'));
      expect(formatted, contains('"mem.rss",100.000000,120.000000,140.000000'));
    });

    test('handles empty database gracefully without throwing', () {
      final Database db = _createPerfettoSchemaDb();
      addTearDown(db.dispose);

      final PerfettoReport report = analyzer.analyzeDatabase(
        db,
        packageName: 'com.example.empty',
      );
      expect(report.appSlices, isEmpty);
      expect(report.threadCpu, isEmpty);
      expect(report.totalCpu, isNull);
      expect(report.cpuCycles, isNull);
      expect(report.cpuIdle, isEmpty);
      expect(report.surfaceFlingerLayers, isEmpty);
      expect(report.memoryCounters, isEmpty);
    });
  });
}
