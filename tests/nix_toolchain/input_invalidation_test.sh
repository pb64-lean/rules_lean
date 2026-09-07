#!/usr/bin/env bash
set -euo pipefail
exec python3 "${TEST_SRCDIR}/$1" "${TEST_SRCDIR}/$2"
