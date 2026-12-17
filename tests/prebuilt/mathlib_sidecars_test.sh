#!/usr/bin/env bash
set -euo pipefail

cd "$TEST_TMPDIR"
mkdir cache
for suffix in ilean ir ir.sig olean.private olean.server; do
  printf x >"cache/Valid.$suffix"
  : >"cache/Empty.$suffix"
  mkdir "cache/Directory.$suffix"
  printf '%s\n' "cache/Valid.$suffix" >>expected
done

# Run the repository rule's exact find predicates against the fixture.
find cache "$@" | sort >actual
sort -o expected expected
diff -u expected actual
