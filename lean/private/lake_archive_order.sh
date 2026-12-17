#!/usr/bin/env bash
# Run in the generated workspace. Lake :deps returns each direct dependency
# using its unescaped spelling. Query selectors need the original Lean Name.
set -euo pipefail
lake=$1
archive_dir=$2
shift 2

# Arguments are disk-name/output-stem/LeanName, or just a common name.
# Each row holds the package name, archive stem and direct dependencies.
for spec; do
  pkg=${spec%%/*}
  stem=${spec#*/}
  deps=$("$lake" --no-cache query "@${spec##*/}:deps")
  printf '%s\t%s' "$pkg" "${stem%%/*}"
  while IFS= read -r dep; do
    [[ -z $dep ]] || printf '\t%s' "$dep"
  done <<< "$deps"
  printf '\n'
done | LC_ALL=C awk -F '\t' -v dir="$archive_dir" '
  {
    pending[$1] = $2
    n++
    for (i = 3; i <= NF; i++) { deps[$1, ++count[$1]] = $i; incoming[$i]++ }
  }
  END {
    for (p in incoming) {
      if (!(p in pending)) {
        print "Lake dependency missing from lockfile: " p > "/dev/stderr"
        exit 1
      }
    }
    # Kahn topological sort, selecting the first available package by name.
    for (i = 0; i < n; i++) {
      pkg = ""
      for (p in pending)
        if (!incoming[p] && (pkg == "" || ("@" p) < ("@" pkg))) pkg = p
      if (pkg == "") {
        printf "Lake dependency cycle detected among:" > "/dev/stderr"
        for (p in pending) printf " %s", p > "/dev/stderr"
        print "" > "/dev/stderr"
        exit 1
      }
      printf "\"%s/%s.a\"\n", dir, pending[pkg]
      delete pending[pkg]
      for (j = 1; j <= count[pkg]; j++) incoming[deps[pkg, j]]--
    }
  }
'
