# rules_lean/lean/extensions.bzl
"""Bzlmod extension for Lean 4 toolchains and Lake dependencies."""

load(":lake_repositories.bzl", "lean_lake_hub_repository")
load(":mathlib_repositories.bzl", "lean_mathlib_repository")
load(":repositories.bzl", "lean_local_toolchain_repository", "lean_nix_toolchain_repository", "lean_toolchain_repository")

def _lean_toolchain_impl(module_ctx):
    """Implementation of the lean toolchain extension."""

    # Collect all toolchain configurations from all modules
    registrations = {}
    mathlib_registrations = {}

    for mod in module_ctx.modules:
        for toolchain in mod.tags.toolchain:
            if toolchain.name in registrations:
                if not mod.is_root:
                    # Non-root modules cannot override root configurations
                    continue

            registrations[toolchain.name] = struct(
                kind = "local" if toolchain.local else "download",
                version = toolchain.version,
                url = toolchain.url,
                sha256 = toolchain.sha256,
                strip_prefix = toolchain.strip_prefix,
                lean_home = toolchain.lean_home,
                # The legacy local=True form predates version enforcement.
                expected_version = "",
            )

        for local_tc in mod.tags.local_toolchain:
            if local_tc.name in registrations:
                if not mod.is_root:
                    continue

            registrations[local_tc.name] = struct(
                kind = "local",
                lean_home = local_tc.lean_home,
                expected_version = local_tc.expected_version,
            )

        for nix_tc in mod.tags.nix_toolchain:
            if nix_tc.name in registrations:
                if not mod.is_root:
                    continue

            registrations[nix_tc.name] = struct(
                kind = "nix",
                nix_file = nix_tc.nix_file,
                nix_file_deps = nix_tc.nix_file_deps,
                attr = nix_tc.attr,
            )

        for mathlib in mod.tags.mathlib:
            if mathlib.name in mathlib_registrations and not mod.is_root:
                continue
            mathlib_registrations[mathlib.name] = struct(
                manifest = mathlib.manifest,
                lean_toolchain = mathlib.lean_toolchain,
                toolchain = mathlib.toolchain,
                module_roots = mathlib.module_roots,
                allow_source_fallback = mathlib.allow_source_fallback,
                execution_timeout = mathlib.execution_timeout,
            )

    # Create repositories for each registration
    for name, config in registrations.items():
        repo_name = name + "_toolchain"

        if config.kind == "nix":
            lean_nix_toolchain_repository(
                name = repo_name,
                nix_file = config.nix_file,
                nix_file_deps = config.nix_file_deps,
                attr = config.attr,
            )
        elif config.kind == "local":
            lean_local_toolchain_repository(
                name = repo_name,
                lean_home = config.lean_home if config.lean_home else "",
                expected_version = config.expected_version,
            )
        else:
            lean_toolchain_repository(
                name = repo_name,
                version = config.version,
                url = config.url if config.url else "",
                sha256 = config.sha256 if config.sha256 else "",
                strip_prefix = config.strip_prefix if config.strip_prefix else "",
            )

    # Create Lake dependency hub repositories (one per lean.deps tag).
    for mod in module_ctx.modules:
        for dep in mod.tags.deps:
            lean_lake_hub_repository(
                name = dep.name,
                manifest = dep.manifest,
                lakefile = dep.lakefile,
                lean_toolchain = dep.lean_toolchain,
                libraries = dep.libraries,
            )

    # Mathlib's official cache needs an exact Lean/Lake executable pair before
    # ordinary configured-target toolchain resolution is available. Link the
    # materializer repository directly to the selected generated toolchain
    # repository. The eventual @<name>//:Mathlib target independently resolves
    # the active registered toolchain and fails if its version differs.
    for name, config in mathlib_registrations.items():
        selected_toolchain = config.toolchain
        if not selected_toolchain:
            available = sorted(registrations.keys())
            if len(available) != 1:
                fail("lean.mathlib(name = %r) must select toolchain when %d toolchains are declared: %s" % (
                    name,
                    len(available),
                    available,
                ))
            selected_toolchain = available[0]
        if selected_toolchain not in registrations:
            fail("lean.mathlib(name = %r) selects unknown toolchain %r" % (name, selected_toolchain))

        toolchain_repo = selected_toolchain + "_toolchain"
        lean_mathlib_repository(
            name = name,
            manifest = config.manifest,
            lean_toolchain = config.lean_toolchain,
            # Keep these as apparent-label strings. Repositories generated by
            # one module extension see their siblings under the names used in
            # the repository-rule calls; eagerly wrapping them in Label would
            # instead resolve them in rules_lean's own repository mapping.
            lean = "@%s//:bin/lean" % toolchain_repo,
            lake = "@%s//:bin/lake" % toolchain_repo,
            module_roots = config.module_roots,
            allow_source_fallback = config.allow_source_fallback,
            execution_timeout = config.execution_timeout,
        )

# Tag classes for the extension
_toolchain_tag = tag_class(
    doc = "Declares a Lean 4 toolchain to download.",
    attrs = {
        "name": attr.string(
            doc = "Name for the toolchain (will create {name}_toolchain repo).",
            mandatory = True,
        ),
        "version": attr.string(
            doc = "Lean version to download.",
            default = "v4.35.0",
        ),
        "url": attr.string(
            doc = "Override URL for downloading (optional).",
        ),
        "sha256": attr.string(
            doc = "SHA256 checksum of the archive (optional).",
        ),
        "strip_prefix": attr.string(
            doc = "Top-level directory to strip from a custom archive.",
        ),
        "local": attr.bool(
            doc = "Use local toolchain instead of downloading.",
            default = False,
        ),
        "lean_home": attr.string(
            doc = "Path to local Lean installation (only used if local=True).",
        ),
    },
)

_local_toolchain_tag = tag_class(
    doc = "Uses a locally installed Lean 4 toolchain.",
    attrs = {
        "name": attr.string(
            doc = "Name for the toolchain (will create {name}_toolchain repo).",
            mandatory = True,
        ),
        "lean_home": attr.string(
            doc = "Path to Lean installation. If empty, finds via elan/PATH.",
        ),
        "expected_version": attr.string(
            doc = "Optional Lean version required from the resolved installation.",
        ),
    },
)

_nix_toolchain_tag = tag_class(
    doc = "Uses a Lean 4 toolchain from Nixpkgs.",
    attrs = {
        "name": attr.string(
            doc = "Name for the toolchain (will create {name}_toolchain repo).",
            mandatory = True,
        ),
        "nix_file": attr.label(
            doc = "Nix file that evaluates to a nixpkgs function (e.g., @rules_lean//nix:toolchain.nix).",
            mandatory = True,
            allow_single_file = True,
        ),
        "nix_file_deps": attr.label_list(
            doc = "Source files imported or read by the selected Nix attribute, including its pins and patches.",
            allow_files = True,
        ),
        "attr": attr.string(
            doc = "Nixpkgs attribute path for Lean 4.",
            default = "lean4",
        ),
    },
)

_deps_tag = tag_class(
    doc = "Declares external Lean package dependencies, built via Lake from a lake-manifest.json lockfile.",
    attrs = {
        "name": attr.string(
            doc = "Hub repository name; depend on packages as @<name>//<package>.",
            mandatory = True,
        ),
        "manifest": attr.label(
            doc = "The committed lake-manifest.json (lockfile, from `lake update`).",
            mandatory = True,
            allow_single_file = True,
        ),
        "lakefile": attr.label(
            doc = "The workspace lakefile (lakefile.toml or lakefile.lean).",
            mandatory = True,
            allow_single_file = True,
        ),
        "lean_toolchain": attr.label(
            doc = "Optional lean-toolchain file to vendor into the Lake workspace.",
            allow_single_file = True,
        ),
        "libraries": attr.string_dict(
            doc = "Explicit manifest-package to lean_lib mapping. Required for lakefile.lean or ambiguous TOML packages.",
        ),
    },
)

_mathlib_tag = tag_class(
    doc = "Materializes an exactly locked subset of Mathlib through its official prebuilt cache.",
    attrs = {
        "name": attr.string(
            doc = "Generated repository name; consume it as @<name>//:Mathlib.",
            mandatory = True,
        ),
        "manifest": attr.label(
            doc = "Committed root lake-manifest.json containing the exact Mathlib and inherited dependency pins.",
            mandatory = True,
            allow_single_file = True,
        ),
        "lean_toolchain": attr.label(
            doc = "Committed lean-toolchain file; it must match Mathlib's pin byte-for-byte.",
            mandatory = True,
            allow_single_file = True,
        ),
        "toolchain": attr.string(
            doc = "Name of the lean.toolchain/local_toolchain/nix_toolchain registration used to materialize the cache. Inferred only when exactly one exists; the active configured-target toolchain must resolve to the same version.",
        ),
        "module_roots": attr.string_list(
            doc = "Mathlib module roots to fetch, including their complete transitive import closures.",
            default = ["Mathlib"],
        ),
        "allow_source_fallback": attr.bool(
            doc = "Explicitly permit a potentially expensive source build when the official cache is unavailable.",
            default = False,
        ),
        "execution_timeout": attr.int(
            doc = "Timeout in seconds for cache materialization or an explicitly permitted source build.",
            default = 3600,
        ),
    },
)

lean = module_extension(
    implementation = _lean_toolchain_impl,
    tag_classes = {
        "toolchain": _toolchain_tag,
        "local_toolchain": _local_toolchain_tag,
        "nix_toolchain": _nix_toolchain_tag,
        "deps": _deps_tag,
        "mathlib": _mathlib_tag,
    },
)
