# rules_lean/lean/extensions.bzl
"""Bzlmod extension for Lean 4 toolchains and Lake dependencies."""

load(":lake_repositories.bzl", "lean_lake_hub_repository")
load(":repositories.bzl", "lean_local_toolchain_repository", "lean_nix_toolchain_repository", "lean_toolchain_repository")

def _lean_toolchain_impl(module_ctx):
    """Implementation of the lean toolchain extension."""

    # Collect all toolchain configurations from all modules
    registrations = {}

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

# Tag classes for the extension
_toolchain_tag = tag_class(
    doc = "Declares a Lean 4 toolchain to download.",
    attrs = {
        "name": attr.string(
            doc = "Name for the toolchain (will create {name}_toolchain repo).",
            mandatory = True,
        ),
        "version": attr.string(
            doc = "Lean version to download (e.g., 'v4.3.0').",
            default = "v4.3.0",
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
            doc = "Nix file that evaluates to a nixpkgs function (e.g., //:nixpkgs.nix).",
            mandatory = True,
            allow_single_file = True,
        ),
        "nix_file_deps": attr.label_list(
            doc = "Dependencies of nix_file (e.g., //:nixpkgs.json).",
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

lean = module_extension(
    implementation = _lean_toolchain_impl,
    tag_classes = {
        "toolchain": _toolchain_tag,
        "local_toolchain": _local_toolchain_tag,
        "nix_toolchain": _nix_toolchain_tag,
        "deps": _deps_tag,
    },
)
