# Keep the optional HTTP toolchain and its tests out of the default build.
{ system ? builtins.currentSystem }:
let
  pkgs = import ./. { inherit system; };
  lean = pkgs.lean4_upstream_std_http;
in
pkgs.runCommand "lean-std-http-tests" {
  nativeBuildInputs = [ lean pkgs.patch pkgs.procps ];
  # Std.Time needs UTC when the upstream tests enable the HTTP Date header.
  TZDIR = "${pkgs.tzdata}/share/zoneinfo";
  inherit (lean) src patches;
} ''
  # Apply the patches without fuzz, keeping their fixtures separate from upstream.
  mkdir -p src tests/elab
  cp -R "$src/src/Std" "$src/src/runtime" src/
  chmod -R u+w src
  for patchFile in $patches; do
    patch -p1 --fuzz=0 < "$patchFile"
  done
  for test in tests/elab/*.lean "$src"/tests/elab/{async_http_*,libuv_signal*}.lean; do
    echo "Running $test"
    timeout 60 lean "$test"
  done
  touch "$out"
''
