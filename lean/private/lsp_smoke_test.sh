#!/usr/bin/env bash
set -euo pipefail

server="$TEST_SRCDIR/$1"
opened_source="$TEST_SRCDIR/$2"
output="$TEST_UNDECLARED_OUTPUTS_DIR/lsp.stdout"
errors="$TEST_UNDECLARED_OUTPUTS_DIR/lsp.stderr"
staged_modules="${server}.lsp_modules"
staged_sources="${server}.lsp_sources"

# A Lake-only server has an empty staging manifest and still needs its overlay.
if [[ ! -f "$TEST_SRCDIR/$5.lsp_modules/.rules_lean_lsp_root" ]]; then
  printf '%s\n' "language-server omitted the import-only module overlay" >&2
  exit 1
fi

# Resolve every symlink in a file path without `readlink -f`, which older macOS
# releases do not provide.
physical_path() {
  local path=$1 target
  while [[ -L "$path" ]]; do
    target=$(readlink "$path")
    if [[ "$target" == /* ]]; then path=$target; else path="${path%/*}/$target"; fi
  done
  printf '%s/%s\n' "$(cd -P "${path%/*}" && pwd)" "${path##*/}"
}

# Poll the server's output, so the script does not depend on a fixed delay.
await_output() {
  local attempts=0
  until grep -Eq "$1" "$output" 2>/dev/null; do
    attempts=$((attempts + 1))
    if (( attempts > 600 )); then return 0; fi
    sleep 0.1
  done
}

original_dependency=$(physical_path "$TEST_SRCDIR/$3")
original_leaf=$(physical_path "$TEST_SRCDIR/$4")

for entry in "LspDependency.lean:$original_dependency" "LspModuleLeaf.lean:$original_leaf"; do
  source_link="$staged_sources/${entry%%:*}"
  if [[ ! -L "$source_link" || "$(physical_path "$source_link")" != "${entry#*:}" ]]; then
    printf '%s\n' "language-server source link does not resolve to its original file: $source_link" >&2
    exit 1
  fi
done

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
cat >"$fake_lake" <<'EOF'
#!/bin/sh
: > "$RULES_LEAN_LAKE_SENTINEL"
exit 2
EOF
chmod +x "$fake_lake"
export RULES_LEAN_LAKE_SENTINEL="$lake_sentinel"
export LAKE="$fake_lake"

frame() {
  local payload=$1
  printf 'Content-Length: %d\r\n\r\n%s' "${#payload}" "$payload"
}

uri="file://$opened_source"
initialize='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":"'"$uri"'","capabilities":{"textDocument":{"definition":{"linkSupport":true}}}}}'
initialized='{"jsonrpc":"2.0","method":"initialized","params":{}}'
did_open='{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"'"$uri"'","languageId":"lean4","version":1,"text":"import LspDependency\nimport LspModuleDependency\ndef smoke : Nat := lspDependencyValue + lspModuleDependencyValue\n"}}}'
# Line 2, character 23 is inside `lspDependencyValue` in the opened text.
definition='{"jsonrpc":"2.0","id":2,"method":"textDocument/definition","params":{"textDocument":{"uri":"'"$uri"'"},"position":{"line":2,"character":23}}}'
shutdown='{"jsonrpc":"2.0","id":3,"method":"shutdown","params":null}'
exit_notification='{"jsonrpc":"2.0","method":"exit","params":null}'

{
  frame "$initialize"
  frame "$initialized"
  frame "$did_open"
  # Let elaboration complete before asking the server to shut down.  This is a
  # real protocol smoke test, not merely a process-start check.
  await_output 'textDocument/publishDiagnostics'
  frame "$definition"
  await_output '"id"[[:space:]]*:[[:space:]]*2'
  sleep 1
  frame "$shutdown"
  frame "$exit_notification"
} | "$server" >"$output" 2>"$errors"

grep -Eq '"id"[[:space:]]*:[[:space:]]*1' "$output"
grep -q 'textDocument/publishDiagnostics' "$output"
if ! grep -Fq "file://$original_dependency" "$output"; then
  printf '%s\n' "language server did not navigate to the original dependency source" >&2
  cat "$output" "$errors" >&2
  exit 1
fi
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
