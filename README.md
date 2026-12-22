# rules_lean

[![CI](https://github.com/pb64-lean/rules_lean/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/pb64-lean/rules_lean/actions/workflows/ci.yml) [![Assurance](https://github.com/pb64-lean/rules_lean/actions/workflows/assurance.yml/badge.svg?branch=main)](https://github.com/pb64-lean/rules_lean/actions/workflows/assurance.yml)

Bazel build rules and Bzlmod toolchain configuration for Lean 4.

`rules_lean` compiles Lean modules, links native executables, runs Lean programs
as Bazel tests, and makes locked or prebuilt Lake packages available to Bazel
targets.

## Setup

Add the module and register the pinned Lean 4.35.0 Nix toolchain in
`MODULE.bazel`.

```starlark
bazel_dep(name = "rules_lean", version = "0.1.0")

lean = use_extension("@rules_lean//lean:extensions.bzl", "lean")
lean.nix_toolchain(
    name = "lean4",
    attr = "lean4_upstream_std",
    nix_file = "@rules_lean//nix:toolchain.nix",
    nix_file_deps = [
        "@rules_lean//nix:default.nix",
        "@rules_lean//nix:lean-overlay.nix",
        "@rules_lean//nix:sources.json",
    ],
)
use_repo(lean, "lean4_toolchain")

register_toolchains("@lean4_toolchain//:all")
```

The repository tests use `lean4_upstream_std`, which builds vanilla upstream
Lean from the sources pinned under [`nix/`](nix). Select
`attr = "lean4_upstream_std_http"` to build the
[pb64 Lean 4.35 runtime branch](https://github.com/pb64-lean/lean4/tree/pb64-v4.35.0)
with Std HTTP duplex, protocol upgrade, TCP retirement, and shared signal selectors.
This source also includes the upstream Darwin child-environment fix from
[leanprover/lean4#15663](https://github.com/leanprover/lean4/pull/15663).
Both toolchains report the original Lean 4.35 compiler revision for compatibility.
The HTTP toolchain uses the same `nix_file_deps` shown above.

`nix-build nix/test-http.nix --no-out-link` builds this optional toolchain and
runs the HTTP, signal, and child-environment regressions directly from its source.

For a local installation, register
`lean.local_toolchain(name = "lean4", expected_version = "4.35.0")`. Supply an
absolute `lean_home` to select the installation directory. By default the tag
resolves `lean` from `PATH`, asks that executable for its installation prefix,
and validates the version and complete Lean/Lake/header/runtime layout. When an
`expected_version` differs from the PATH installation, it may use the compiler
selected by `elan which lean`; it never reconstructs an Elan path from a version
string.

The `toolchain` tag downloads supported official releases with checked-in
SHA-256 digests and exact archive prefixes. A custom archive is accepted only
when `url`, `sha256`, and `strip_prefix` are all provided. CI exercises
v4.35.0 on linux-x86_64. All supported version and platform combinations are
listed in `_LEAN4_RELEASES` in [`lean/repositories.bzl`](lean/repositories.bzl).

Lean compilation tracks the standard library modules and compiler libraries
because the launchers can be byte-identical across Lean releases. It also
includes CaDiCaL and its bundled shared libraries for `bv_decide` when present.
C compilation and Lake builds track runtime headers, bundled Clang and its LLVM
libraries when present.
Lake builds include the installation's helper executables, such as `leanir`,
`llvm-ar` and `leantar`.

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
| `lean_generate` | Runs a Lean elaborator with declared file outputs. |
| `lean_test` | Compiles and links a Lean program and runs it with `bazel test`; its exit code is the test result. |
| `lean_prebuilt_lake_library` | Exposes an existing Lake cache as a Lean dependency, with optional lazy native linking. |
| `lean_lsp_server` | Runs the selected toolchain's Lean language server with the compiled, indexed, and source outputs of its dependency closure. |
| `lean_assurance_test` | Audits compiled Lean libraries for proof holes, axioms, and trust-boundary surface, with policy-driven failure. |

For example:

```starlark
load("@rules_lean//lean:defs.bzl", "lean_library", "lean_lsp_server", "lean_test")

lean_library(
    name = "hello",
    srcs = ["Hello.lean"],
)

lean_test(
    name = "hello_test",
    srcs = ["HelloTest.lean"],
    deps = [":hello"],
)

lean_lsp_server(
    name = "lean_lsp",
    deps = [":hello"],
)
```

Dependencies may provide Lean compilation information, C/C++ linking
information, or both. `lean_library` can also generate a C header with
`hdrs_out` and `c_declarations` for functions exported by Lean code.

Files in a library's `data` are available during compilation and in the runfiles
of dependent binaries and tests. Executables listed in `compile_tools` bring
their own runfiles into the compilation sandbox.

By default, `lean_library` builds a native archive. With `precompile = False`,
Lean still emits C alongside the compiled modules. Bazel defers C compilation
and archiving until a native consumer needs them, so ordinary Lean imports
and native linking both work.

### Generating files during elaboration

Use `lean_generate` when a Lean command needs the checked environment to emit
source or data for another rule. It uses the same compiler, imports, module
sidecars, `compile_tools`, `compile_env` and `data` as `lean_library`. The
driver is a single Lean file and needs no native link. Bazel checks that
every declared output exists.

```starlark
lean_generate(
    name = "emit",
    src = "Emit.lean",
    deps = [":hello"],
    outs = ["generated/hello.txt"],
)
```

Read `LEAN_OUTPUT_DIR` with `IO.getEnv` inside `run_cmd` or a command
elaborator. Write each file under its basename in that directory. The
outputs must share one directory. Set `out_dir_env` to use another variable
name. Downstream rules can address the files individually or use `:emit`
to consume them together. See the [two-file fixture](tests/compile/Emit.lean).

### Language server

`lean_lsp_server` is a no-argument executable entry point for editors and
remote-development hosts:

```console
bazel run //:lean_lsp
```

It executes `lean --server` from the caller's workspace directory with stdin,
stdout, and stderr unchanged. The executable and standard-library paths come
from Bazel's registered, platform-selected Lean toolchain; it never discovers a
compiler through `PATH` or reconstructs an Elan directory. `LEAN_PATH` and
`LEAN_SRC_PATH` are deterministic and cover the transitive `.olean`, `.ilean`,
source, and Lake import outputs of `deps`. Bazel stages the compiled files
into the same unified module overlay used by Lean compilation, including only
nonempty module sidecars (`.ir`, `.olean.private`, and `.olean.server`) because
ordinary Lean rules declare empty placeholders for modules that do not produce
them. The launcher therefore works from Bazel's runfiles tree as well as from
workspace output symlinks without exposing invalid sidecars or separating a
module from its transitive imports. `LEAN_SRC_PATH` points at a separate tree
of symlinks to the original source files, so go-to-definition opens the file in
your workspace instead of Bazel's normalized copy. Generated sources and sources
from external repositories open inside Bazel's output tree, where edits do not
persist, and a dependency whose provider records no original file falls back to
its normalized copy. Toolchain standard-library sources are used
when the distribution supplies `src/lean`; source-stripped toolchains continue
to work with the project source roots alone. Analysis fails when two source-built
roots claim the same logical module, because one language-server process cannot
serve two conflicting module families safely.

The launcher also disables Lean's implicit `lake setup-file` discovery. This
prevents a colocated lockfile or Lake manifest from replacing the Bazel-built
closure (or building into the source tree) when a buffer opens. Use `lake serve`
directly for a Lake-owned project; `lean_lsp_server` is the Bazel-owned entry
point.

### Generated Lean sources

Action-owning rules that generate `.lean` files should return the public
`LeanGeneratedSourceInfo` provider and expose the same direct source depset as
the `lean_srcs` output group:

```starlark
load("@rules_lean//lean:defs.bzl", "LeanGeneratedSourceInfo")

return [
    LeanGeneratedSourceInfo(lean_srcs = generated),
    OutputGroupInfo(lean_srcs = generated),
]
```

Because providers exist only after analysis, use `cquery` to discover and
build every such generator in the current workspace:

```console
set -o pipefail
bazel cquery 'kind(rule, //...)' \
  --output=starlark \
  --starlark:expr='str(target.label) if [key for key in providers(target) if key.endswith("//lean:providers.bzl%LeanGeneratedSourceInfo")] else ""' |
  sed '/^$/d' |
  sort -u |
  xargs -r bazel build --output_groups=lean_srcs
```

The provider is intentionally direct and belongs on the source-generating
target, not on a compiled `lean_library` wrapper. The provider-key suffix is
stable across Bzlmod canonical repository names; `sort -u` removes duplicate
labels reached in multiple configurations.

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
    policy_mode = "exact",
    principal_theorems = ["MyLib.main_theorem"],
    principal_theorem_types = {
        "MyLib.main_theorem": "∀ x : Nat, MyLib.normalize x = x",
    },
    allowed_axioms = ["propext", "Classical.choice", "Quot.sound"],
    module_prefixes = ["MyLib"],
    expected_unsafe_constants = [],
    expected_partial_definitions = [],
    expected_opaque_constants = [],
    expected_implemented_by = {},
    expected_extern_declarations = {},
    expected_native_targets = [],
)
```

`policy_mode` is required. Use `"exact"` to check the following conditions.

* Each theorem must occur exactly once in each of `principal_theorems` and
  `principal_theorem_types`. Lean names such as `double_add` and `«double_add»`
  count as the same name. The declared type must match up to definitional equality.
  Its expected type must elaborate independently. Lean generalizes universes
  such as `Type _` to rigid parameters. An unresolved term such as `_` or an
  ambiguous implicit argument fails the audit.
* The audit checks axiom permissions against the original Lean declaration
  names. A private or macro-generated declaration with the same display name
  as an allowed axiom gets no permission from that spelling. The audit
  always rejects `sorryAx`.
* The inventories of `unsafe`, `partial`, non-proof `opaque`, `@[implemented_by]`,
  `@[extern]` and native targets must match in both directions. The native
  inventory includes owners of merged linker inputs, even through custom
  rules. It excludes archives produced from the audited Lean source closure
  and the toolchain's own runtime inputs.
* A `partial def` normally appears under its declared name. The audit matches
  the wrapper's kernel value and its `_unsafe_rec` companion in the imported
  environment. When base LCNF is available, the audit also checks that Lean
  compiled the wrapper using that companion. If Lean's auxiliary proof
  cache reuses an unrelated proof for the inhabitant witness, exact mode
  conservatively lists the wrapper under `opaque` and its `._unsafe_rec`
  companion under `partial`. A bodyless `opaque` with the same compiled
  representation also counts as partial. If the wrapper has
  `@[extern]` or `@[implemented_by]`, the audit lists the wrapper and its
  companion separately. A total recursive `opaque` stays opaque, and its
  compiler helper is omitted. Standalone partial declarations must be
  inventoried even if named `_unsafe_rec`.
* Every imported module must be covered by `module_prefixes` (audited here),
  `unaudited_module_prefixes` (explicitly out of scope), the toolchain roots
  `Init`, `Std`, `Lean`, `Lake`, or the exact framework module
  `RulesLean.Assurance`. The rule cannot verify that another target covers
  an unaudited prefix. An empty `module_prefixes` list selects the direct
  dependencies' modules. Each prefix must be a nonempty Lean module name.
  Quoting a component with `«»` preserves literal dots and spaces. The two
  lists must be disjoint after parsing, so `Demo` overlaps `«Demo».Extra`.

An extern descriptor has the form `backend:kind:value` (for example,
`c:standard:my_symbol`). Join multiple entries with `|`. Within a field, escape
`\`, `:` and `|` as `\\`, `\:` and `\|`. Encode newline, carriage return and tab as
`\n`, `\r` and `\t`, and other control characters as `\xHH`. Separate backend
name components with dots. Within a component, escape `.`, `?` and `#` as
`\.`, `\?` and `\#`. Write an empty string component as `\e` and a numeric
component as `#` followed by its decimal digits. Use a raw Starlark string
or double the backslashes in a BUILD file.

Reports normalize private names to stable module-qualified names. A collision
fails if the name appears in an inventory or violation. Unreported
compiler-generated helpers may share a display name.

Every audit also defines `<name>_manifest`, which writes
`<name>.assurance.txt` and `<name>.assurance.json` after a passing audit.

The `legacy` mode is a deprecated, explicitly written opt-out: it is never the
default, and every target that declares `policy_mode = "legacy"` prints a
load-time deprecation warning in the build log, even on green runs. Its
checks, scoped to modules matching `module_prefixes` (default: the direct
deps' modules), are:

* Each principal theorem exists, is a theorem, and its axiom dependency
  closure (`Lean.collectAxioms`) stays within `allowed_axioms` (default:
  `propext`, `Classical.choice`, `Quot.sound`; `sorryAx` is never allowed).
* Constants whose dependency closure reaches `sorryAx` fail, as do axioms
  declared outside the allowed set and dependencies on disallowed axioms.
* `@[extern]` constants fail unless their module is covered by
  `allowed_extern_modules`; `unsafe` constants fail only with
  `fail_on_unsafe = True`; `opaque` constants and `partial` definitions are
  reported. As in exact mode, the reported `opaque` inventory covers only
  non-proof opaques: `Prop`-typed opaque constants are omitted.

See `//lean/assurance/testdata` for a green demo and automated negative
fixtures that pass only while their expected policy violations are detected.

### Portable static runtime

Shared runtime linking is the default: executables link `-lleanshared`,
carry the toolchain runtime path, and include `libleanshared` in runfiles.

Portable static mode targets GNU/Linux. For a relocatable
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
    libraries = {"batteries": "Batteries"},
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

Each package in the manifest must specify a Git commit as a 40-digit
hexadecimal `rev`. The build uses a path-only manifest for the fetched sources.
If a package requires a dependency missing from the lockfile, Lake fails
without fetching it.

`lean.deps` discovers a single `lean_lib` in a TOML package automatically. Packages
using `lakefile.lean` or TOML packages with zero or multiple libraries require
an explicit `libraries` entry. Its key can use the manifest spelling
(`«foo.bar»`) or the Bazel package name (`foo.bar`). Specify each package
only once. The build honors manifest `subDir` paths and
queries Lake for each selected library's `:static` path. Lake uses the declared
package name even when a dependency has an alias. Keep guillemets around
library names such as `«foo.bar»` to preserve a single dotted component.
Bazel queries each package's direct `:deps`, rejects cycles and passes archives
to the linker in topological order, with each package before its dependencies.
On Linux, the linker also searches the archives as a group.

After changing the lakefile, run `lake update` and commit the refreshed
manifest. When `lean_toolchain` is supplied, its version is checked against the
registered Bazel toolchain before the Lake action runs.

### Prebuilt Lake libraries

`lean_prebuilt_lake_library` is the generic bridge from an existing Lake cache
to Bazel-native Lean targets:

```starlark
load("@rules_lean//lean:defs.bzl", "lean_prebuilt_lake_library")

lean_prebuilt_lake_library(
    name = "prebuilt",
    srcs = glob([".lake/build/lib/lean/**"]),
    import_roots = [".lake/build/lib/lean/Package.olean"],
    native_srcs = glob([".lake/build/ir/**/*.c"]),
    expected_lean_version = "4.35.0",
)
```

Every `import_roots` file is a marker: its parent directory becomes one
`LEAN_PATH` root, and cache files under that parent are staged with their
relative paths intact, including `.ir.sig` signatures required to load module IR.
At least one marker is required. The registered Lean toolchain must match
`expected_lean_version` (with an optional leading `v`
ignored). Generated Lean C selected by `native_srcs` is compiled and archived
only when a consumer requests the native `CcInfo` closure or the `native`
output group; import-only default builds do not realize those outputs. Optional
`sources` and the original cache inputs are available through the
`prebuilt_sources` and `prebuilt_cache` output groups, respectively, and are not
added to dependent executables' runfiles.

### Mathlib cache

The `lean.mathlib` extension tag materializes an exactly locked Mathlib cache:

```starlark
lean.mathlib(
    name = "mathlib",
    manifest = "//:lake-manifest.json",
    lean_toolchain = "//:lean-toolchain",
    module_roots = ["Mathlib.Data.Nat.Factorial.Basic"],
    allow_source_fallback = False,
)
use_repo(lean, "mathlib")
```

The committed root manifest must pin Mathlib to a full 40-character Git commit
and contain every package in that checkout's own manifest. The manifest schema
and each inherited package's `type`, `url`, `rev`, `subDir`, `manifestFile`, and
`configFile` must match upstream exactly; dependency overrides fail.

The committed root `lean-toolchain` must match Mathlib's file byte-for-byte and
contain one exact `<origin>:v<version>` pin. Both the selected Lean and Lake
executables are checked against that version. Set `toolchain` to a registered
extension toolchain name when more than one is declared; it is inferred only
when exactly one exists. This selects the executables used during repository
materialization. Configured targets still use normal Bazel toolchain resolution
and fail the prebuilt version check if a different version is active, so only
one Lean version should be registered for a given target configuration.

`module_roots` contains dotted Lean module names. The official cache command
fetches those roots and their transitive imports. Every materialized module
must include its `.olean` and generated C file. The `.ilean`, `.ir`, `.ir.sig`,
`.olean.private` and `.olean.server` sidecars must be nonempty regular files.
The selected Lean executable follows imports recorded in
the `.olean` files to check for missing transitive dependencies, using only the
materialized directories and its standard library.

The rule bootstraps the cache client from the pinned checkout and discards
the helper build outputs before the copied client downloads the official
closure. This keeps helper modules out of the Mathlib dependency.
Cache command failures and incomplete transitive module families fail closed
by default. Setting `allow_source_fallback = True`
explicitly permits the same pinned, root-scoped library closure to be built from
source, which can be substantially more expensive.

Native executables whose Mathlib closure imports Lake also need the toolchain's
`lib/lean/libLake.a`. The factorial example declares this archive with
`cc_import` in its [BUILD file](examples/mathlib_deps/BUILD.bazel).

## Examples

Each example is a standalone Bzlmod workspace:

- [`examples/download_toolchain`](examples/download_toolchain) verifies the
  SHA-pinned official archive toolchain end to end.
- [`examples/basic_lean`](examples/basic_lean) builds a Lean library and runs
  Lean test programs.
- [`examples/lake_deps`](examples/lake_deps) consumes a direct Lake package.
- [`examples/lake_transitive`](examples/lake_transitive) consumes a Lake package
  with a transitive dependency.
- [`examples/mathlib_deps`](examples/mathlib_deps) consumes an exactly pinned
  subset of Mathlib through its official prebuilt cache and exercises native
  linking.
