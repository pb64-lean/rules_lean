#!/usr/bin/env bash
set -euo pipefail
lake="$TEST_SRCDIR/$1"
order="$TEST_SRCDIR/$2"
src=$(dirname "$TEST_SRCDIR/$3")
shift 3

# Check the actual response file used by the fixture's link action.
for output in "$@"; do
  case "$output" in
    *.rsp) rsp="$TEST_SRCDIR/$output" ;;
  esac
done
diff -u <(printf 'foo.a\nbinary.a\n') <(sed 's|.*/||;s/"$//' "$rsp")

# Exercise both root manifest orders with the same real Lake package graph.
cd "$TEST_TMPDIR"
cp "$src"/lake{file.toml,-manifest.json} .
cp -RL "$src/packages" .
chmod -R u+w packages
printf '"out/foo.a"\n"out/binary.a"\n' > expected
bash "$order" "$lake" out binary foo > actual
diff -u expected actual
cat > lake-manifest.json <<'JSON'
{"version":"1.3.0", "name":"rules_lean_deps", "packages":[
  {"type":"path","name":"foo","dir":"packages/foo","inherited":false},
  {"type":"path","name":"binary","dir":"packages/binary","inherited":false}
]}
JSON
bash "$order" "$lake" out foo binary > actual
diff -u expected actual

check_cycle() {
  if bash "$order" "$lake" out "$@" >actual 2>error; then
    echo "accepted a Lake dependency cycle" >&2
    exit 1
  fi
  for message in 'cycle detected' "$@"; do
    grep -Fwq "$message" error || { cat error >&2; exit 1; }
  done
}

# Supply just the direct edges. Lake can resolve each package even in a cycle.
write_package() {
  local pkg=$1
  mkdir -p "packages/$pkg"
  {
    printf 'name = "%s"\n' "$pkg"
    if [[ $# == 2 ]]; then
      printf '[[require]]\nname = "%s"\npath = "../%s"\n' "$2" "$2"
    fi
  } > "packages/$pkg/lakefile.toml"
}

write_package binary foo
check_cycle foo binary

# A flat :transDeps result can lose edges when the root names every package.
printf 'name = "rules_lean_deps"\n' > lakefile.toml
for pkg in a b c d; do
  printf '[[require]]\nname = "%s"\npath = "packages/%s"\n' "$pkg" "$pkg" >> lakefile.toml
done
cat > lake-manifest.json <<'JSON'
{"version":"1.3.0", "name":"rules_lean_deps", "packages":[
  {"type":"path","name":"a","dir":"packages/a","inherited":false},
  {"type":"path","name":"b","dir":"packages/b","inherited":false},
  {"type":"path","name":"c","dir":"packages/c","inherited":false},
  {"type":"path","name":"d","dir":"packages/d","inherited":false}
]}
JSON

# d -> a -> c -> b
write_package d a
write_package a c
write_package c b
write_package b
printf '"out/%s.a"\n' d a c b > expected
bash "$order" "$lake" out a b c d > actual
diff -u expected actual

# c -> a -> b -> c
write_package c a
write_package a b
write_package b c
check_cycle c a b
