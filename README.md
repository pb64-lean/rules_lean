# rules_lean

[![CI](https://github.com/pb64-lean/rules_lean/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/pb64-lean/rules_lean/actions/workflows/ci.yml) [![Assurance](https://github.com/pb64-lean/rules_lean/actions/workflows/assurance.yml/badge.svg?branch=main)](https://github.com/pb64-lean/rules_lean/actions/workflows/assurance.yml)

Bazel build rules and Bzlmod toolchain configuration for Lean 4.

`rules_lean` compiles Lean modules, links native executables, runs Lean programs
as Bazel tests, and makes locked Lake packages available to Bazel targets.

## Setup

Add the module and register a Lean toolchain in `MODULE.bazel`:

```starlark
bazel_dep(name = "rules_lean", version = "0.1.0")

lean = use_extension("@rules_lean//lean:extensions.bzl", "lean")
lean.local_toolchain(name = "lean4")
use_repo(lean, "lean4_toolchain")

register_toolchains("@lean4_toolchain//:all")
```

`local_toolchain` uses `lean_home` when provided; otherwise it resolves the
active Lean installation from `PATH`, including installations managed by elan.
The extension also supports archive and Nix-provided toolchains through its
`toolchain` and `nix_toolchain` tags. Their configuration is defined in
[`lean/extensions.bzl`](lean/extensions.bzl).

A `nix_toolchain` keeps its realized output rooted through
`.lean-toolchain-gc-root` in Bazel's generated repository. Removing that
repository releases the root; ordinary Nix garbage collection cannot leave a
still-cached Bazel toolchain pointing at a missing store path.

A C/C++ toolchain must be available because Lean sources are compiled to native
objects and linked through Bazel's C++ toolchain.

## Build rules

Load the rules from `@rules_lean//lean:defs.bzl`.

| Rule | Purpose |
| --- | --- |
| `lean_library` | Compiles Lean modules and produces compiled Lean outputs, a static archive, and `CcInfo`. |
| `lean_binary` | Compiles and links a Lean program as a native executable. |
| `lean_test` | Compiles and links a Lean program and runs it with `bazel test`; its exit code is the test result. |
| `lean_assurance_test` | Audits compiled Lean libraries for proof holes, axioms, and trust-boundary surface, with policy-driven failure. |

For example:

```starlark
load("@rules_lean//lean:defs.bzl", "lean_library", "lean_test")

lean_library(
    name = "hello",
    srcs = ["Hello.lean"],
)

lean_test(
    name = "hello_test",
    srcs = ["HelloTest.lean"],
    deps = [":hello"],
)
```

Dependencies may provide Lean compilation information, C/C++ linking
information, or both. `lean_library` can also generate a C header with
`hdrs_out` and `c_declarations` for functions exported by Lean code.

### Proof assurance

`lean_assurance_test` audits the compiled `Environment` of its `deps` while
the generated test binary is compiled, so policy violations fail the build of
the test target. A passing run prints a human-readable summary plus a JSON
block (visible with `--test_output=all`).

```starlark
load("@rules_lean//lean:defs.bzl", "lean_assurance_test")

lean_assurance_test(
    name = "mylib_assurance",
    deps = [":mylib"],
    principal_theorems = ["MyLib.main_theorem"],
)
```

Checks, scoped to modules matching `module_prefixes` (default: the direct
deps' modules):

* Each principal theorem exists, is a theorem, and its axiom dependency
  closure (`Lean.collectAxioms`) stays within `allowed_axioms` (default:
  `propext`, `Classical.choice`, `Quot.sound`; `sorryAx` is never allowed).
* Constants whose dependency closure reaches `sorryAx` fail, as do axioms
  declared outside the allowed set and dependencies on disallowed axioms.
* `@[extern]` constants fail unless their module is covered by
  `allowed_extern_modules`; `unsafe` constants fail only with
  `fail_on_unsafe = True`; `opaque` constants and `partial` definitions are
  reported.

See `//lean/assurance/testdata` for a green demo and an expected-to-fail
example.

### Portable static runtime

Shared runtime linking remains the default: executables link `-lleanshared`,
carry the toolchain runtime path, and include `libleanshared` in runfiles.

The current portable static mode targets GNU/Linux. For a relocatable
production executable, select it for the whole build:

```console
bazel build --features=lean_static_runtime //path/to:lean_binary
```

The selected Lean toolchain must supply `lib/lean/libleanportable.a` and pass it
as `libleanportable` to `lean_toolchain`. Generated archive, local, and Nix
toolchain repositories expose that attribute automatically when the archive is
present. Static mode enables linker `--as-needed`, then passes the same archive
followed by the baseline system `-lm` to native link actions. The as-needed
state prevents a C++ toolchain's later fallback `-lstdc++` from restoring a
shared runtime dependency after the archive resolved it. Static mode also
removes the `-lleanshared` option, Lean runtime RUNPATH, and shared runtime
runfiles from source-built libraries, binaries, tests, and Lake-built dependency
`CcInfo`. In either mode the toolchain owns one canonical runtime
`LinkerInput`; converging Lean/Lake/C++ dependency branches therefore emit the
runtime archive or shared-library flags exactly once, after all Lean archives.
Use the command-line feature (or an equivalent package-wide feature) so every
configured target in the transitive closure selects the same runtime mode.

## Lake dependencies

The `lean.deps` extension tag consumes a committed `lake-manifest.json`, fetches
each git package at its locked revision, builds the manifest's package closure
with Lake, and creates an `@<repository>//<package>` target for every package.

Using the extension from the setup above:

```starlark
lean.deps(
    name = "lean_deps",
    manifest = "//:lake-manifest.json",
    lakefile = "//:lakefile.toml",
    lean_toolchain = "//:lean-toolchain",
)
use_repo(lean, "lean_deps")
```

A first-party target can then depend on a locked package:

```starlark
load("@rules_lean//lean:defs.bzl", "lean_library")

lean_library(
    name = "uses_batteries",
    srcs = ["UsesBatteries.lean"],
    deps = ["@lean_deps//batteries"],
)
```

Only git packages in the Lake manifest are supported. After changing the
lakefile, run `lake update` and commit the refreshed manifest. The registered
Lean toolchain must match the version used by the locked packages.

## Examples

Each example is a standalone Bzlmod workspace:

- [`examples/basic_lean`](examples/basic_lean) builds a Lean library and runs
  Lean test programs.
- [`examples/lake_deps`](examples/lake_deps) consumes a direct Lake package.
- [`examples/lake_transitive`](examples/lake_transitive) consumes a Lake package
  with a transitive dependency.
