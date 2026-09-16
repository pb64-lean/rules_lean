#!/usr/bin/env bash
set -euo pipefail

server="$TEST_SRCDIR/$1"
opened_source="$TEST_SRCDIR/$2"
output="$TEST_UNDECLARED_OUTPUTS_DIR/lsp.stdout"
errors="$TEST_UNDECLARED_OUTPUTS_DIR/lsp.stderr"
staged_modules="${server}.lsp_modules"

if [[ ! -d "$staged_modules" ]]; then
  printf '%s\n' "language-server staged module tree is missing: $staged_modules" >&2
  exit 1
fi

# Legacy modules produce declared zero-byte module-system placeholders. They
# must not reach the server, while real module-system sidecars must survive.
if find -L "$staged_modules" -type f \( \
    -name 'LspDependency.ir' -o \
    -name 'LspDependency.ir.sig' -o \
    -name 'LspDependency.olean.private' -o \
    -name 'LspDependency.olean.server' \
  \) -print -quit | grep -q .; then
  printf '%s\n' "language-server staged a zero-byte module sidecar" >&2
  exit 1
fi
for module in LspModuleDependency LspModuleLeaf; do
  for suffix in .olean.server .olean.private .ir .ir.sig; do
    if [[ ! -s "$staged_modules/${module}${suffix}" ]]; then
      printf '%s\n' "language-server omitted ${module}${suffix}" >&2
      exit 1
    fi
  done
done
for module in LspDependency LspModuleDependency LspModuleLeaf; do
  for suffix in .lean .olean .ilean; do
    if [[ ! -f "$staged_modules/${module}${suffix}" ]]; then
      printf '%s\n' "language-server omitted staged ${module}${suffix}" >&2
      exit 1
    fi
  done
done
if find -L "$staged_modules" -mindepth 1 -maxdepth 1 -type d -name 'root-*' -print -quit | grep -q .; then
  printf '%s\n' "language-server did not create a unified module overlay" >&2
  exit 1
fi

# The opened file deliberately lives below an invalid lakefile. Also inject a
# usable LAKE executable: the Bazel launcher must override it, or Lean's
# automatic setup-file hook will run this sentinel.
lake_sentinel="$TEST_TMPDIR/lake-was-run"
fake_lake="$TEST_TMPDIR/lake"
printf '%s\n' '#!/bin/sh' ': > "$RULES_LEAN_LAKE_SENTINEL"' 'exit 2' >"$fake_lake"
chmod +x "$fake_lake"
export RULES_LEAN_LAKE_SENTINEL="$lake_sentinel"
export LAKE="$fake_lake"

frame() {
  local payload=$1
  printf 'Content-Length: %d\r\n\r\n%s' "${#payload}" "$payload"
}

uri="file://$opened_source"
initialize='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":"'"$uri"'","capabilities":{}}}'
initialized='{"jsonrpc":"2.0","method":"initialized","params":{}}'
did_open='{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"'"$uri"'","languageId":"lean4","version":1,"text":"import LspDependency\nimport LspModuleDependency\ndef smoke : Nat := lspDependencyValue + lspModuleDependencyValue\n"}}}'
shutdown='{"jsonrpc":"2.0","id":2,"method":"shutdown","params":null}'
exit_notification='{"jsonrpc":"2.0","method":"exit","params":null}'

{
  frame "$initialize"
  frame "$initialized"
  frame "$did_open"
  # Let elaboration complete before asking the server to shut down.  This is a
  # real protocol smoke test, not merely a process-start check.
  sleep 3
  frame "$shutdown"
  frame "$exit_notification"
} | "$server" >"$output" 2>"$errors"

grep -Eq '"id"[[:space:]]*:[[:space:]]*1' "$output"
grep -q 'textDocument/publishDiagnostics' "$output"
if grep -Eq '"diagnostics"[[:space:]]*:[[:space:]]*\[[[:space:]]*\{' "$output"; then
  printf '%s\n' "language server published a nonempty diagnostic" >&2
  sed -n '1,240p' "$output" >&2
  sed -n '1,240p' "$errors" >&2
  exit 1
fi
if grep -Eq "unknown module.*Lsp(Dependency|ModuleDependency|ModuleLeaf)|unknown identifier.*lsp(Dependency|ModuleDependency|ModuleLeaf)Value|invalid header|object file .* does not exist" "$output" "$errors"; then
  printf '%s\n' "language server could not resolve the declared Lean dependency" >&2
  sed -n '1,240p' "$output" >&2
  sed -n '1,240p' "$errors" >&2
  exit 1
fi
if grep -Eq "RULES_LEAN_LSP_MUST_NOT_RUN_LAKE_SETUP_FILE|lake setup-file" "$output" "$errors"; then
  printf '%s\n' "language server bypassed the Bazel dependency closure through Lake" >&2
  sed -n '1,240p' "$output" >&2
  sed -n '1,240p' "$errors" >&2
  exit 1
fi
if [[ -e "$lake_sentinel" ]]; then
  printf '%s\n' "language server invoked LAKE instead of using the Bazel closure" >&2
  exit 1
fi
