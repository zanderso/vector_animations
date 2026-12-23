#!/usr/bin/env bash
# Copyright 2026 The Flutter Authors.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SHOW_FILES=0
MERGE_OUT="$ROOT_DIR/coverage/lcov.info"
PACKAGES=()

while [ $# -gt 0 ]; do
  case "$1" in
    --by-file)
      SHOW_FILES=1
      shift
      ;;
    --merge)
      MERGE_OUT="$2"
      shift 2
      ;;
    --no-merge)
      MERGE_OUT=""
      shift
      ;;
    *)
      PACKAGES+=("$1")
      shift
      ;;
  esac
done

if [ ${#PACKAGES[@]} -eq 0 ]; then
  PACKAGES=(
    vector_animations_codec
    vector_animations_compiler
    vector_animations
    vector_animations_gpu
    vector_animations_glsl
    vector_animations/examples/basic
    vector_animations/examples/gallery
    vector_animations/benchmarks
  )
fi

if [ -n "$MERGE_OUT" ]; then
  mkdir -p "$(dirname "$MERGE_OUT")"
  : > "$MERGE_OUT"
fi

total_hit=0
total_found=0
found_any=0

echo "### Unit Test Line Coverage"
echo ""
echo "| Package | Lines Hit | Total Lines | Coverage |"
echo "| :--- | ---: | ---: | ---: |"

for pkg in "${PACKAGES[@]}"; do
  lcov="$ROOT_DIR/$pkg/coverage/lcov.info"
  if [ ! -f "$lcov" ]; then
    continue
  fi
  found_any=1

  read -r hit found < <(
    awk -F'[:,]' '
      /^DA:/ {
        f++
        if ($3 + 0 > 0) h++
      }
      END { printf "%d %d\n", h + 0, f + 0 }
    ' "$lcov"
  )

  total_hit=$((total_hit + hit))
  total_found=$((total_found + found))
  pct=$(awk -v h="$hit" -v f="$found" 'BEGIN { if (f == 0) printf "0.0%%"; else printf "%.1f%%", (100.0 * h) / f }')
  echo "| \`$pkg\` | $hit | $found | $pct |"

  if [ -n "$MERGE_OUT" ]; then
    awk -v root="$ROOT_DIR/" -v pkg="$pkg/" '
      /^SF:/ {
        p = substr($0, 4)
        if (index(p, root) == 1) {
          p = substr(p, length(root) + 1)
        } else if (substr(p, 1, 1) != "/" && index(p, pkg) != 1) {
          p = pkg p
        }
        print "SF:" p
        next
      }
      { print }
    ' "$lcov" >> "$MERGE_OUT"
  fi
done

if [ "$found_any" -eq 0 ]; then
  echo "| *(no coverage reports found)* | 0 | 0 | 0.0% |"
  exit 0
fi

total_pct=$(awk -v h="$total_hit" -v f="$total_found" 'BEGIN { if (f == 0) printf "0.0%%"; else printf "%.1f%%", (100.0 * h) / f }')
echo "| **Total** | **$total_hit** | **$total_found** | **$total_pct** |"

if [ "$SHOW_FILES" -eq 1 ] && [ -n "$MERGE_OUT" ] && [ -s "$MERGE_OUT" ]; then
  echo ""
  echo "### Per-File Line Coverage (Lowest First)"
  echo ""
  echo "| File | Lines Hit | Total Lines | Coverage |"
  echo "| :--- | ---: | ---: | ---: |"
  awk -F'[:,]' '
    /^SF:/ {
      sf = substr($0, 4)
      next
    }
    /^DA:/ {
      f[sf]++
      if ($3 + 0 > 0) h[sf]++
      next
    }
    END {
      for (k in f) {
        hit = h[k] + 0
        tot = f[k] + 0
        pct = (tot == 0) ? 0.0 : (100.0 * hit) / tot
        printf "%06.2f\t%s\t%d\t%d\t%.1f%%\n", pct, k, hit, tot, pct
      }
    }
  ' "$MERGE_OUT" | sort -n | awk -F'\t' '{ printf "| `%s` | %s | %s | %s |\n", $2, $3, $4, $5 }'
fi
