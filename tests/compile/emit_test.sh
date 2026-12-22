#!/usr/bin/env bash
set -euo pipefail
test "$(cat "$1")" = 28
cmp "$2" "$3"
