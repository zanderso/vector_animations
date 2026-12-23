#!/usr/bin/env bash
# Copyright 2026 The Flutter Authors.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BASE_REF="main"
HEAD_REF="HEAD"
THRESHOLD="75"
LCOV_FILES=()

usage() {
  cat <<'EOF'
Usage: tool/diff_coverage.sh [options] [lcov_file...]

Computes line coverage over Dart lines added or modified in git diff
(<base>...<head>) against one or more LCOV files, failing with exit code 1
when diff coverage is below --threshold.

Options:
  --base <ref>        Git base ref or SHA (default: main)
  --head <ref>        Git head ref or SHA (default: HEAD)
  --threshold <num>   Minimum required diff coverage percent (default: 75)
  -h, --help          Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --base)
      BASE_REF="$2"
      shift 2
      ;;
    --head)
      HEAD_REF="$2"
      shift 2
      ;;
    --threshold)
      THRESHOLD="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      LCOV_FILES+=("$1")
      shift
      ;;
  esac
done

if [ ${#LCOV_FILES[@]} -eq 0 ]; then
  LCOV_FILES=("$ROOT_DIR/coverage/lcov.info")
fi

EXISTING_LCOV=()
for f in "${LCOV_FILES[@]}"; do
  if [ -f "$f" ]; then
    EXISTING_LCOV+=("$f")
  fi
done

if [ ${#EXISTING_LCOV[@]} -eq 0 ]; then
  echo "Error: no LCOV files found (checked: ${LCOV_FILES[*]})" >&2
  exit 2
fi

cd "$ROOT_DIR"

# Collect added/modified Dart file:line pairs from git diff (<base>...<head>).
if git merge-base "$BASE_REF" "$HEAD_REF" >/dev/null 2>&1; then
  DIFF_RANGE="$BASE_REF...$HEAD_REF"
else
  DIFF_RANGE="$BASE_REF"
fi

TMP_DIFF_LINES="$(mktemp)"
trap 'rm -f "$TMP_DIFF_LINES"' EXIT

git diff --unified=0 --no-color --diff-filter=AM "$DIFF_RANGE" -- '*.dart' | awk '
  /^\+\+\+ b\// {
    file = substr($0, 7)
    next
  }
  /^@@ / {
    if (file == "") next
    # Extract "+start[,count]" from "@@ -a[,b] +start[,count] @@"
    plus = $3
    sub(/^\+/, "", plus)
    n = split(plus, parts, ",")
    start = parts[1] + 0
    count = (n >= 2) ? (parts[2] + 0) : 1
    for (i = 0; i < count; i++) {
      printf "%s:%d\n", file, start + i
    }
  }
' > "$TMP_DIFF_LINES"

awk -v root="$ROOT_DIR/" -v thresh="$THRESHOLD" '
  NR == FNR {
    changed[$0] = 1
    next
  }
  /^SF:/ {
    sf = substr($0, 4)
    if (index(sf, root) == 1) {
      sf = substr(sf, length(root) + 1)
    }
    next
  }
  /^DA:/ {
    split(substr($0, 4), kv, ",")
    line = kv[1] + 0
    hits = kv[2] + 0
    key = sf ":" line
    if (key in changed) {
      inst[key] = 1
      hit_count[key] += hits
      file_has_changed[sf] = 1
    }
    next
  }
  END {
    total_found = 0
    total_hit = 0
    for (key in inst) {
      split(key, p, ":")
      f = p[1]
      ln = p[2] + 0
      file_found[f]++
      total_found++
      if (hit_count[key] > 0) {
        file_hit[f]++
        total_hit++
      } else {
        uncov_count[f]++
        uncov_lines[f, uncov_count[f]] = ln
      }
    }

    print "### Diff Coverage Check (Threshold: " thresh "%)"
    print ""

    if (total_found == 0) {
      print "No instrumented library lines were added or modified in this diff."
      print ""
      print "**Result: PASS**"
      exit 0
    }

    print "| File | Lines Hit | Changed Executable Lines | Diff Coverage | Uncovered Lines |"
    print "| :--- | ---: | ---: | ---: | :--- |"

    # Sort file names deterministically.
    nf = 0
    for (f in file_found) {
      nf++
      files[nf] = f
    }
    for (i = 1; i <= nf; i++) {
      for (j = i + 1; j <= nf; j++) {
        if (files[i] > files[j]) {
          tmp = files[i]; files[i] = files[j]; files[j] = tmp
        }
      }
    }

    for (i = 1; i <= nf; i++) {
      f = files[i]
      fh = file_hit[f] + 0
      ff = file_found[f] + 0
      fpct = (100.0 * fh) / ff

      # Sort uncovered line numbers ascending and format compactly.
      uc = uncov_count[f] + 0
      for (a = 1; a <= uc; a++) {
        for (b = a + 1; b <= uc; b++) {
          if (uncov_lines[f, a] > uncov_lines[f, b]) {
            t = uncov_lines[f, a]
            uncov_lines[f, a] = uncov_lines[f, b]
            uncov_lines[f, b] = t
          }
        }
      }
      ulist = ""
      shown = (uc > 15) ? 15 : uc
      for (a = 1; a <= shown; a++) {
        ulist = ulist (a > 1 ? ", " : "") uncov_lines[f, a]
      }
      if (uc > 15) ulist = ulist ", … (+" (uc - 15) " more)"
      if (uc == 0) ulist = "—"

      printf "| `%s` | %d | %d | %.1f%% | %s |\n", f, fh, ff, fpct, ulist
    }

    total_pct = (100.0 * total_hit) / total_found
    printf "| **Total** | **%d** | **%d** | **%.1f%%** | |\n", total_hit, total_found, total_pct
    print ""

    if ((total_hit * 100.0) + 1e-9 >= (thresh + 0.0) * total_found) {
      printf "**Result: PASS** (%.1f%% >= %s%%)\n", total_pct, thresh
      exit 0
    } else {
      printf "**Result: FAIL** (%.1f%% < %s%%)\n", total_pct, thresh
      exit 1
    }
  }
' "$TMP_DIFF_LINES" "${EXISTING_LCOV[@]}"
