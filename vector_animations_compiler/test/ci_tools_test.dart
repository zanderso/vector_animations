// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:test/test.dart';

String _toolScriptPath(String scriptName) {
  final File fromPkg = File('../tool/$scriptName');
  if (fromPkg.existsSync()) {
    return fromPkg.absolute.path;
  }
  final File fromRoot = File('tool/$scriptName');
  if (fromRoot.existsSync()) {
    return fromRoot.absolute.path;
  }
  fail('Could not locate tool/$scriptName from ${Directory.current.path}');
}

ProcessResult _runDartScript(String scriptPath, List<String> args) {
  return Process.runSync(
    Platform.resolvedExecutable,
    <String>[scriptPath, ...args],
  );
}

void _runGit(Directory repoDir, List<String> args) {
  final ProcessResult res = Process.runSync(
    'git',
    args,
    workingDirectory: repoDir.path,
  );
  if (res.exitCode != 0) {
    fail(
      'git ${args.join(' ')} failed (exit ${res.exitCode}):\n'
      'stdout: ${res.stdout}\nstderr: ${res.stderr}',
    );
  }
}

void _writeFile(Directory root, String relativePath, String content) {
  final File file = File('${root.path}/$relativePath');
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
}

void main() {
  final String coverageSummaryScript = _toolScriptPath('coverage_summary.dart');
  final String diffCoverageScript = _toolScriptPath('diff_coverage.dart');

  group('tool/coverage_summary.dart', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('va_cov_summary_test_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
      'merges multiple packages, normalizes absolute and relative SF paths, '
      'and prints accurate per-package and total markdown table',
      () {
        final String rootPath = tmpDir.path.replaceAll('\\', '/');
        _writeFile(
          tmpDir,
          'pkg_a/coverage/lcov.info',
          'SF:$rootPath/pkg_a/lib/alpha.dart\n'
              'DA:1,3\n'
              'DA:2,1\n'
              'DA:3,0\n'
              'DA:4,2\n'
              'end_of_record\n'
              'SF:lib/beta.dart\n'
              'DA:10,1\n'
              'DA:11,5\n'
              'end_of_record\n',
        );
        _writeFile(
          tmpDir,
          'pkg_b/coverage/lcov.info',
          'SF:lib/gamma.dart\n'
              'DA:1,0\n'
              'DA:2,0\n'
              'DA:3,0\n'
              'DA:4,1\n'
              'end_of_record\n',
        );

        final ProcessResult res = _runDartScript(
          coverageSummaryScript,
          <String>[
            '--root',
            tmpDir.path,
            '--merge',
            'merged/all_lcov.info',
            'pkg_a',
            'pkg_b',
            'pkg_missing',
          ],
        );

        expect(res.exitCode, equals(0), reason: '${res.stderr}');
        final String out = res.stdout as String;
        expect(out, contains('### Unit Test Line Coverage'));
        expect(out, contains('| `pkg_a` | 5 | 6 | 83.3% |'));
        expect(out, contains('| `pkg_b` | 1 | 4 | 25.0% |'));
        expect(out, contains('| **Total** | **6** | **10** | **60.0%** |'));
        expect(out, isNot(contains('pkg_missing')));

        final File mergedFile = File('${tmpDir.path}/merged/all_lcov.info');
        expect(mergedFile.existsSync(), isTrue);
        final String mergedContent = mergedFile.readAsStringSync();
        expect(mergedContent, contains('SF:pkg_a/lib/alpha.dart'));
        expect(mergedContent, contains('SF:pkg_a/lib/beta.dart'));
        expect(mergedContent, contains('SF:pkg_b/lib/gamma.dart'));
        expect(mergedContent, isNot(contains(rootPath)));
      },
    );

    test(
      '--by-file sorts files ascending by coverage % and breaks ties '
      'alphabetically',
      () {
        _writeFile(
          tmpDir,
          'pkg_a/coverage/lcov.info',
          'SF:lib/full.dart\n'
              'DA:1,1\n'
              'DA:2,1\n'
              'end_of_record\n'
              'SF:lib/z_tie.dart\n'
              'DA:1,1\n'
              'DA:2,0\n'
              'end_of_record\n'
              'SF:lib/a_tie.dart\n'
              'DA:1,0\n'
              'DA:2,1\n'
              'end_of_record\n'
              'SF:lib/low.dart\n'
              'DA:1,1\n'
              'DA:2,0\n'
              'DA:3,0\n'
              'DA:4,0\n'
              'end_of_record\n',
        );

        final ProcessResult res = _runDartScript(
          coverageSummaryScript,
          <String>['--root', tmpDir.path, '--by-file', '--no-merge', 'pkg_a'],
        );

        expect(res.exitCode, equals(0), reason: '${res.stderr}');
        final String out = res.stdout as String;
        expect(out, contains('### Per-File Line Coverage (Lowest First)'));

        final int lowIdx =
            out.indexOf('| `pkg_a/lib/low.dart` | 1 | 4 | 25.0% |');
        final int aTieIdx =
            out.indexOf('| `pkg_a/lib/a_tie.dart` | 1 | 2 | 50.0% |');
        final int zTieIdx =
            out.indexOf('| `pkg_a/lib/z_tie.dart` | 1 | 2 | 50.0% |');
        final int fullIdx =
            out.indexOf('| `pkg_a/lib/full.dart` | 2 | 2 | 100.0% |');

        expect(lowIdx, greaterThan(-1));
        expect(aTieIdx, greaterThan(lowIdx));
        expect(zTieIdx, greaterThan(aTieIdx));
        expect(fullIdx, greaterThan(zTieIdx));
      },
    );

    test('--no-merge skips writing any merged LCOV file', () {
      _writeFile(
        tmpDir,
        'pkg_a/coverage/lcov.info',
        'SF:lib/only.dart\nDA:1,1\nend_of_record\n',
      );

      final ProcessResult res = _runDartScript(
        coverageSummaryScript,
        <String>['--root', tmpDir.path, '--no-merge', 'pkg_a'],
      );

      expect(res.exitCode, equals(0), reason: '${res.stderr}');
      expect(File('${tmpDir.path}/coverage/lcov.info').existsSync(), isFalse);
    });

    test('missing lcov.info reports no coverage reports found with exit 0', () {
      final ProcessResult res = _runDartScript(
        coverageSummaryScript,
        <String>['--root', tmpDir.path, '--no-merge'],
      );

      expect(res.exitCode, equals(0), reason: '${res.stderr}');
      expect(
        res.stdout as String,
        contains('| *(no coverage reports found)* | 0 | 0 | 0.0% |'),
      );
    });

    test('--help prints usage with exit 0 and missing flag args exit 2', () {
      final ProcessResult help = _runDartScript(
        coverageSummaryScript,
        <String>['--help'],
      );
      expect(help.exitCode, equals(0));
      expect(help.stdout as String, contains('Usage:'));
      expect(help.stdout as String, contains('--root <dir>'));

      final ProcessResult missingMerge = _runDartScript(
        coverageSummaryScript,
        <String>['--merge'],
      );
      expect(missingMerge.exitCode, equals(2));
      expect(missingMerge.stderr as String, contains('--merge'));

      final ProcessResult missingRoot = _runDartScript(
        coverageSummaryScript,
        <String>['--root'],
      );
      expect(missingRoot.exitCode, equals(2));
      expect(missingRoot.stderr as String, contains('--root'));
    });

    test('handles malformed DA lines and 0-found packages without crashing',
        () {
      _writeFile(
        tmpDir,
        'pkg_zero/coverage/lcov.info',
        'SF:lib/empty.dart\n'
            'DA:10\n'
            'DA:malformed_no_comma\n'
            'end_of_record\n',
      );
      _writeFile(
        tmpDir,
        'pkg_mixed/coverage/lcov.info',
        'SF:lib/partial.dart\n'
            'DA:1\n'
            'DA:2,not_an_int\n'
            'DA:3,4\n'
            'end_of_record\n',
      );

      final ProcessResult zeroOnly = _runDartScript(
        coverageSummaryScript,
        <String>['--root', tmpDir.path, '--no-merge', '--by-file', 'pkg_zero'],
      );
      expect(zeroOnly.exitCode, equals(0), reason: '${zeroOnly.stderr}');
      expect(
          zeroOnly.stdout as String, contains('| `pkg_zero` | 0 | 0 | 0.0% |'));
      expect(
        zeroOnly.stdout as String,
        contains('| **Total** | **0** | **0** | **0.0%** |'),
      );

      final ProcessResult mixed = _runDartScript(
        coverageSummaryScript,
        <String>[
          '--root',
          tmpDir.path,
          '--no-merge',
          '--by-file',
          'pkg_zero',
          'pkg_mixed',
        ],
      );
      expect(mixed.exitCode, equals(0), reason: '${mixed.stderr}');
      expect(
          mixed.stdout as String, contains('| `pkg_mixed` | 1 | 2 | 50.0% |'));
      expect(
        mixed.stdout as String,
        contains('| `pkg_mixed/lib/partial.dart` | 1 | 2 | 50.0% |'),
      );
    });
  });

  group('tool/diff_coverage.dart', () {
    late Directory repoDir;
    late Directory lcovDir;

    setUpAll(() {
      repoDir = Directory.systemTemp.createTempSync('va_diff_cov_repo_');
      lcovDir = Directory.systemTemp.createTempSync('va_diff_cov_lcov_');

      _runGit(repoDir, <String>['init']);
      _runGit(repoDir, <String>['checkout', '-b', 'main']);
      _runGit(repoDir, <String>['config', 'user.email', 'test@example.com']);
      _runGit(repoDir, <String>['config', 'user.name', 'Test User']);
      _runGit(repoDir, <String>['config', 'commit.gpgsign', 'false']);

      _writeFile(repoDir, 'README.md', '# Test Repo\n');
      _writeFile(
        repoDir,
        'pkg/lib/existing.dart',
        '// Header\n'
            'int existingA() {\n'
            '  return 1;\n'
            '}\n'
            'int existingB() {\n'
            '  return 2;\n'
            '}\n'
            '\n'
            'int removedBlock() {\n'
            '  final int x = 10;\n'
            '  final int y = 20;\n'
            '  return x + y;\n'
            '}\n'
            '\n'
            'int existingTail() => 99;\n',
      );
      _runGit(repoDir, <String>['add', '.']);
      _runGit(repoDir, <String>['commit', '-m', 'Initial commit']);

      // Branch 1: feature_mixed
      // - Modifies pkg/lib/existing.dart with:
      //   * single-line pure insertion hunk (@@ -4,0 +5 @@) at line 5
      //   * pure deletion hunk (@@ -9,5 +9,0 @@) deleting removedBlock
      //   * multi-line modification hunk (@@ -15 +11,4 @@) at lines 11..14
      // - Adds new file pkg/lib/added.dart with lines 1..3
      _runGit(repoDir, <String>['checkout', '-b', 'feature_mixed', 'main']);
      _writeFile(
        repoDir,
        'pkg/lib/existing.dart',
        '// Header\n'
            'int existingA() {\n'
            '  return 1;\n'
            '}\n'
            'int insertedOneLine() => 42;\n'
            'int existingB() {\n'
            '  return 2;\n'
            '}\n'
            '\n'
            '\n'
            'int existingTail() {\n'
            '  final int v = 99;\n'
            '  return v + 1;\n'
            '}\n',
      );
      _writeFile(
        repoDir,
        'pkg/lib/added.dart',
        'int addedOne() => 1;\n'
            'int addedTwo() => 2;\n'
            'int addedThree() => 3;\n',
      );
      _runGit(repoDir, <String>['add', '.']);
      _runGit(repoDir, <String>['commit', '-m', 'Mixed hunks and new file']);

      // Branch 2: feature_many_uncovered (20 new executable lines)
      _runGit(
        repoDir,
        <String>['checkout', '-b', 'feature_many_uncovered', 'main'],
      );
      final StringBuffer manyLines = StringBuffer();
      for (int i = 1; i <= 20; i++) {
        manyLines.writeln('int fn$i() => $i;');
      }
      _writeFile(repoDir, 'pkg/lib/many.dart', manyLines.toString());
      _runGit(repoDir, <String>['add', '.']);
      _runGit(repoDir, <String>['commit', '-m', 'Add 20-line file']);

      // Branch 3: feature_non_dart (only README.md changed)
      _runGit(repoDir, <String>['checkout', '-b', 'feature_non_dart', 'main']);
      _writeFile(repoDir, 'README.md', '# Test Repo\n\nUpdated docs.\n');
      _runGit(repoDir, <String>['add', '.']);
      _runGit(repoDir, <String>['commit', '-m', 'Docs only']);

      // Branch 4: feature_comments_only (only non-instrumented comment lines)
      _runGit(
        repoDir,
        <String>['checkout', '-b', 'feature_comments_only', 'main'],
      );
      _writeFile(
        repoDir,
        'pkg/lib/existing.dart',
        '// Header\n'
            '// Extra comment line 2\n'
            'int existingA() {\n'
            '  return 1;\n'
            '}\n'
            'int existingB() {\n'
            '  return 2;\n'
            '}\n'
            '\n'
            'int removedBlock() {\n'
            '  final int x = 10;\n'
            '  final int y = 20;\n'
            '  return x + y;\n'
            '}\n'
            '\n'
            'int existingTail() => 99;\n',
      );
      _runGit(repoDir, <String>['add', '.']);
      _runGit(repoDir, <String>['commit', '-m', 'Comment-only edit']);

      // Leave repo on feature_mixed as default HEAD.
      _runGit(repoDir, <String>['checkout', 'feature_mixed']);
    });

    tearDownAll(() {
      if (repoDir.existsSync()) {
        repoDir.deleteSync(recursive: true);
      }
      if (lcovDir.existsSync()) {
        lcovDir.deleteSync(recursive: true);
      }
    });

    test(
      'fixture diff contains single-line, multi-line, and pure-deletion hunks',
      () {
        final ProcessResult diff = Process.runSync(
          'git',
          <String>[
            'diff',
            '--unified=0',
            '--no-color',
            '--diff-filter=AM',
            'main...feature_mixed',
            '--',
            '*.dart',
          ],
          workingDirectory: repoDir.path,
        );
        expect(diff.exitCode, equals(0));
        final String diffText = diff.stdout as String;
        expect(diffText, contains('@@ -4,0 +5 @@'));
        expect(diffText, contains('@@ -9,5 +9,0 @@'));
        expect(diffText, contains('@@ -15 +11,4 @@'));
      },
    );

    test('exits 0 with PASS when diff coverage meets threshold', () {
      // Changed lines in feature_mixed:
      // - pkg/lib/existing.dart: 5, 11, 12, 13, 14 (line 9 was pure deletion)
      // - pkg/lib/added.dart: 1, 2, 3
      // Provide 6 executable changed lines (5 hit, 1 miss => 83.3% >= 75%) plus
      // an unhit DA on unchanged line 3 and deleted-hunk line 9 (must be ignored).
      final File lcov = File('${lcovDir.path}/pass.info')
        ..writeAsStringSync(
          'SF:pkg/lib/existing.dart\n'
          'DA:3,0\n'
          'DA:5,2\n'
          'DA:9,0\n'
          'DA:12,1\n'
          'DA:13,1\n'
          'end_of_record\n'
          'SF:pkg/lib/added.dart\n'
          'DA:1,1\n'
          'DA:2,1\n'
          'DA:3,0\n'
          'end_of_record\n',
        );

      final ProcessResult res = _runDartScript(
        diffCoverageScript,
        <String>[
          '--root',
          repoDir.path,
          '--base',
          'main',
          '--head',
          'feature_mixed',
          '--threshold',
          '75',
          lcov.path,
        ],
      );

      expect(res.exitCode, equals(0), reason: '${res.stderr}');
      final String out = res.stdout as String;
      expect(out, contains('### Diff Coverage Check (Threshold: 75%)'));
      expect(out, contains('| `pkg/lib/added.dart` | 2 | 3 | 66.7% | 3 |'));
      expect(out, contains('| `pkg/lib/existing.dart` | 3 | 3 | 100.0% | — |'));
      expect(out, contains('| **Total** | **5** | **6** | **83.3%** | |'));
      expect(out, contains('**Result: PASS** (83.3% >= 75%)'));
    });

    test('exits 1 with FAIL and uncovered lines when below threshold', () {
      final File lcov = File('${lcovDir.path}/fail.info')
        ..writeAsStringSync(
          'SF:pkg/lib/existing.dart\n'
          'DA:5,1\n'
          'DA:12,0\n'
          'DA:13,0\n'
          'end_of_record\n'
          'SF:pkg/lib/added.dart\n'
          'DA:1,1\n'
          'DA:2,0\n'
          'DA:3,0\n'
          'end_of_record\n',
        );

      final ProcessResult res = _runDartScript(
        diffCoverageScript,
        <String>[
          '--root',
          repoDir.path,
          '--base',
          'main',
          '--head',
          'feature_mixed',
          '--threshold',
          '75',
          lcov.path,
        ],
      );

      expect(res.exitCode, equals(1));
      final String out = res.stdout as String;
      expect(out, contains('| `pkg/lib/added.dart` | 1 | 3 | 33.3% | 2, 3 |'));
      expect(
        out,
        contains('| `pkg/lib/existing.dart` | 1 | 3 | 33.3% | 12, 13 |'),
      );
      expect(out, contains('| **Total** | **2** | **6** | **33.3%** | |'));
      expect(out, contains('**Result: FAIL** (33.3% < 75%)'));
    });

    test('truncates uncovered line list beyond 15 lines with … (+N more)', () {
      final StringBuffer lcovBuf = StringBuffer('SF:pkg/lib/many.dart\n');
      for (int i = 1; i <= 20; i++) {
        // Lines 1 and 2 hit; lines 3..20 (18 lines) uncovered.
        lcovBuf.writeln('DA:$i,${i <= 2 ? 1 : 0}');
      }
      lcovBuf.writeln('end_of_record');
      final File lcov = File('${lcovDir.path}/many.info')
        ..writeAsStringSync(lcovBuf.toString());

      final ProcessResult res = _runDartScript(
        diffCoverageScript,
        <String>[
          '--root',
          repoDir.path,
          '--base',
          'main',
          '--head',
          'feature_many_uncovered',
          '--threshold',
          '75',
          lcov.path,
        ],
      );

      expect(res.exitCode, equals(1));
      final String out = res.stdout as String;
      expect(
        out,
        contains(
          '3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, … (+3 more)',
        ),
      );
      expect(out, contains('**Result: FAIL** (10.0% < 75%)'));
    });

    test('sums line hits across multiple LCOV input files', () {
      final File lcov1 = File('${lcovDir.path}/part1.info')
        ..writeAsStringSync(
          'SF:pkg/lib/added.dart\n'
          'DA:1,2\n'
          'DA:2,0\n'
          'DA:3,0\n'
          'end_of_record\n',
        );
      final File lcov2 = File('${lcovDir.path}/part2.info')
        ..writeAsStringSync(
          'SF:pkg/lib/added.dart\n'
          'DA:1,0\n'
          'DA:2,4\n'
          'DA:3,1\n'
          'end_of_record\n',
        );

      final ProcessResult res = _runDartScript(
        diffCoverageScript,
        <String>[
          '--root',
          repoDir.path,
          '--base',
          'main',
          '--head',
          'feature_mixed',
          '--threshold',
          '100',
          lcov1.path,
          lcov2.path,
        ],
      );

      expect(res.exitCode, equals(0), reason: '${res.stderr}');
      final String out = res.stdout as String;
      expect(out, contains('| `pkg/lib/added.dart` | 3 | 3 | 100.0% | — |'));
      expect(out, contains('**Result: PASS** (100.0% >= 100%)'));
    });

    test('strips absolute SF:<root>/ paths and normalizes Windows backslashes',
        () {
      final String unixRoot = repoDir.path.replaceAll('\\', '/');
      final String winRoot = unixRoot.replaceAll('/', '\\');
      final File lcov = File('${lcovDir.path}/paths.info')
        ..writeAsStringSync(
          'SF:$unixRoot/pkg/lib/added.dart\n'
          'DA:1,1\n'
          'DA:2,1\n'
          'DA:3,1\n'
          'end_of_record\n'
          'SF:$winRoot\\pkg\\lib\\existing.dart\n'
          'DA:5,1\n'
          'DA:12,1\n'
          'DA:13,1\n'
          'end_of_record\n',
        );

      final ProcessResult res = _runDartScript(
        diffCoverageScript,
        <String>[
          '--root',
          repoDir.path,
          '--base',
          'main',
          '--head',
          'feature_mixed',
          '--threshold',
          '100',
          lcov.path,
        ],
      );

      expect(res.exitCode, equals(0), reason: '${res.stderr}');
      final String out = res.stdout as String;
      expect(out, contains('| `pkg/lib/added.dart` | 3 | 3 | 100.0% | — |'));
      expect(out, contains('| `pkg/lib/existing.dart` | 3 | 3 | 100.0% | — |'));
      expect(out, contains('**Result: PASS** (100.0% >= 100%)'));
    });

    test('exits 0 when diff has no instrumented Dart lines', () {
      final File lcov = File('${lcovDir.path}/non_instrumented.info')
        ..writeAsStringSync(
          'SF:pkg/lib/existing.dart\n'
          'DA:4,1\n'
          'DA:7,1\n'
          'end_of_record\n',
        );

      for (final String branch in <String>[
        'feature_non_dart',
        'feature_comments_only',
      ]) {
        final ProcessResult res = _runDartScript(
          diffCoverageScript,
          <String>[
            '--root',
            repoDir.path,
            '--base',
            'main',
            '--head',
            branch,
            lcov.path,
          ],
        );

        expect(res.exitCode, equals(0), reason: 'branch=$branch ${res.stderr}');
        final String out = res.stdout as String;
        expect(
          out,
          contains(
            'No instrumented library lines were added or modified in this diff.',
          ),
        );
        expect(out, contains('**Result: PASS**'));
      }
    });

    test('handles CLI errors, invalid thresholds, invalid git ref, and --help',
        () {
      final ProcessResult help = _runDartScript(
        diffCoverageScript,
        <String>['--help'],
      );
      expect(help.exitCode, equals(0));
      expect(help.stdout as String, contains('Usage:'));
      expect(help.stdout as String, contains('--root <dir>'));

      final ProcessResult missingLcov = _runDartScript(
        diffCoverageScript,
        <String>[
          '--root',
          repoDir.path,
          '${lcovDir.path}/does_not_exist.info',
        ],
      );
      expect(missingLcov.exitCode, equals(2));
      expect(missingLcov.stderr as String, contains('no LCOV files found'));

      for (final String badThreshold in <String>['-1', '101', 'abc']) {
        final ProcessResult res = _runDartScript(
          diffCoverageScript,
          <String>['--threshold', badThreshold],
        );
        expect(res.exitCode, equals(2), reason: 'threshold=$badThreshold');
        expect(res.stderr as String, contains('invalid --threshold'));
      }

      for (final String flag in <String>[
        '--base',
        '--head',
        '--threshold',
        '--root',
      ]) {
        final ProcessResult res = _runDartScript(
          diffCoverageScript,
          <String>[flag],
        );
        expect(res.exitCode, equals(2), reason: 'flag=$flag');
        expect(res.stderr as String, contains('$flag requires an argument'));
      }

      final File dummyLcov = File('${lcovDir.path}/dummy.info')
        ..writeAsStringSync('SF:pkg/lib/added.dart\nDA:1,1\nend_of_record\n');
      final ProcessResult badRef = _runDartScript(
        diffCoverageScript,
        <String>[
          '--root',
          repoDir.path,
          '--base',
          'nonexistent_ref_xyz',
          dummyLcov.path,
        ],
      );
      expect(badRef.exitCode, equals(2));
      expect(badRef.stderr as String, contains('git diff failed'));
    });
  });
}
