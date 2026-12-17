#!/bin/sh

set -eu

resolve_path() {
  path="$1"
  while [ -L "${path}" ]; do
    link="$(readlink "${path}")"
    case "${link}" in
      /*) path="${link}" ;;
      *) path="$(dirname "${path}")/${link}" ;;
    esac
  done

  directory="$(CDPATH='' cd -P "$(dirname "${path}")" && pwd)"
  printf '%s/%s\n' "${directory}" "$(basename "${path}")"
}

lean="$(resolve_path "${TEST_SRCDIR}/$1")"
lean_home="${lean%/bin/lean}"
repository_segment="${1%%/*}"

nix_store="$(command -v nix-store || true)"
if [ -z "${nix_store}" ]; then
  echo "nix-store is not available on PATH" >&2
  exit 1
fi

roots="$("${nix_store}" --query --roots "${lean_home}")"
root_found=false
while IFS= read -r line; do
  root="${line%% -> *}"
  if [ "$(basename "${root}")" = ".lean-toolchain-gc-root" ] &&
     [ "$(basename "$(dirname "${root}")")" = "${repository_segment}" ]; then
    root_found=true
    break
  fi
done <<EOF
${roots}
EOF

if [ "${root_found}" != true ]; then
  echo "Nix-backed Lean toolchain has no generated-repository GC root: ${lean_home}" >&2
  exit 1
fi
