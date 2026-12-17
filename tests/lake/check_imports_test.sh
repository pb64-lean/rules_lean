#!/usr/bin/env bash
set -euo pipefail

lean="$TEST_SRCDIR/$1"
check="$TEST_SRCDIR/$2"
shift 2
for output in "$@"; do
  case "$output" in
    */foo) foo="$TEST_SRCDIR/$output" ;;
    */binary) binary="$TEST_SRCDIR/$output" ;;
  esac
done

# My_Lib and its direct import My_Lib.Middle remain intact. Withhold the
# entire Binary family to reproduce a silent transitive cache miss.
LEAN_PATH="$foo:$binary" "$lean" --run "$check" My_Lib
if LEAN_PATH="$foo" "$lean" --run "$check" My_Lib >"$TEST_TMPDIR/error" 2>&1; then
  echo "accepted a missing transitive import" >&2
  exit 1
fi
grep -Fq "Binary" "$TEST_TMPDIR/error" || { cat "$TEST_TMPDIR/error" >&2; exit 1; }
