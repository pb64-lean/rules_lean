# Keep the optional HTTP toolchain and its tests out of the default build.
{ system ? builtins.currentSystem }:
let
  pkgs = import ./. { inherit system; };
  lean = pkgs.lean4_upstream_std_http;
in
pkgs.runCommand "lean-std-http-tests" {
  nativeBuildInputs = [ lean pkgs.procps ];
  # Std.Time needs UTC when the upstream tests enable the HTTP Date header.
  TZDIR = "${pkgs.tzdata}/share/zoneinfo";
  LEAN_TEST_PRINTENV = "${pkgs.coreutils}/bin/printenv";
  inherit (lean) src;
} ''
  for test in "$src"/tests/elab/{async_http_*,async_signal_shared,libuv_signal*,inheritEnvFalse}.lean; do
    echo "Running $test"
    timeout 60 lean "$test"
  done
  touch "$out"
''
