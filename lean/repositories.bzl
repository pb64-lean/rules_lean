# rules_lean/lean/repositories.bzl
"""Repository rules for Lean 4 toolchain setup.

This module provides rules for downloading and configuring Lean 4 toolchains.
"""

# Lean 4 release URLs by version and platform
_LEAN4_RELEASES = {
    "v4.3.0": {
        "linux-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.3.0/lean-4.3.0-linux.tar.zst",
            "sha256": "",  # Fill in actual SHA256
        },
        "darwin-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.3.0/lean-4.3.0-darwin.tar.zst",
            "sha256": "",
        },
        "darwin-aarch64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.3.0/lean-4.3.0-darwin-arm64.tar.zst",
            "sha256": "",
        },
    },
    "v4.14.0": {
        "linux-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.14.0/lean-4.14.0-linux.tar.zst",
            "sha256": "",
        },
        "darwin-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.14.0/lean-4.14.0-darwin.tar.zst",
            "sha256": "",
        },
        "darwin-aarch64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.14.0/lean-4.14.0-darwin-arm64.tar.zst",
            "sha256": "",
        },
    },
}

def render_portable_runtime_attr(has_archive):
    """Render the generated lean_toolchain attribute for a portable archive."""
    relative_path = "lib/lean/libleanportable.a"
    if has_archive:
        return '    libleanportable = "%s",\n' % relative_path
    return ""

def _portable_runtime_attr(repository_ctx, toolchain_root):
    """BUILD attribute for a toolchain-supplied portable runtime, when present."""
    relative_path = "lib/lean/libleanportable.a"
    path = toolchain_root + "/" + relative_path if toolchain_root else relative_path
    return render_portable_runtime_attr(repository_ctx.path(path).exists)

def _detect_platform(repository_ctx):
    """Detect the current platform."""
    os_name = repository_ctx.os.name.lower()
    
    if "linux" in os_name:
        os_type = "linux"
    elif "mac" in os_name or "darwin" in os_name:
        os_type = "darwin"
    else:
        fail("Unsupported operating system: " + os_name)
    
    # Detect architecture
    result = repository_ctx.execute(["uname", "-m"])
    if result.return_code != 0:
        fail("Failed to detect architecture")
    
    arch = result.stdout.strip()
    if arch in ["x86_64", "amd64"]:
        arch_type = "x86_64"
    elif arch in ["arm64", "aarch64"]:
        arch_type = "aarch64"
    else:
        fail("Unsupported architecture: " + arch)
    
    return os_type + "-" + arch_type

def _lean_toolchain_repository_impl(repository_ctx):
    """Implementation of lean_toolchain_repository."""
    
    version = repository_ctx.attr.version
    platform = _detect_platform(repository_ctx)
    
    # Get release info
    if version not in _LEAN4_RELEASES:
        fail("Unknown Lean version: " + version)
    
    releases = _LEAN4_RELEASES[version]
    if platform not in releases:
        fail("No release available for platform: " + platform)
    
    release = releases[platform]
    
    # Download and extract
    repository_ctx.report_progress("Downloading Lean %s for %s" % (version, platform))
    
    if repository_ctx.attr.url:
        url = repository_ctx.attr.url
    else:
        url = release["url"]
    
    # Handle .tar.zst format (Lean uses zstd compression)
    archive_name = "lean.tar.zst"
    repository_ctx.download(
        url = url,
        output = archive_name,
        sha256 = repository_ctx.attr.sha256 if repository_ctx.attr.sha256 else release.get("sha256", ""),
    )
    
    # Extract (requires zstd to be installed)
    repository_ctx.execute(["zstd", "-d", archive_name])
    repository_ctx.execute(["tar", "-xf", "lean.tar"])
    
    # Find the extracted directory
    result = repository_ctx.execute(["ls"])
    dirs = [d for d in result.stdout.strip().split("\n") if d.startswith("lean-")]
    if not dirs:
        fail("Could not find extracted Lean directory")
    
    lean_dir = dirs[0]
    
    # Move contents to repository root
    repository_ctx.execute(["sh", "-c", "mv %s/* ." % lean_dir])
    repository_ctx.execute(["rm", "-rf", lean_dir, archive_name, "lean.tar"])
    
    # Detect platform to determine shared library extension
    if "darwin" in platform or "macos" in platform:
        shared_lib_ext = "dylib"
    else:
        shared_lib_ext = "so"

    # Create BUILD file
    build_content = '''# Auto-generated BUILD file for Lean toolchain

load("@rules_lean//lean:defs.bzl", "lean_toolchain")
# Load cc_library for the generated Lean runtime header target.
load("@rules_cc//cc:defs.bzl", "cc_library")

package(default_visibility = ["//visibility:public"])

filegroup(
    name = "lean_bin",
    srcs = ["bin/lean"],
)

filegroup(
    name = "leanc_bin",
    srcs = ["bin/leanc"],
)

filegroup(
    name = "leanchecker_bin",
    srcs = ["bin/leanchecker"],
)

filegroup(
    name = "lake_bin",
    srcs = ["bin/lake"],
)

filegroup(
    name = "stdlib_oleans",
    srcs = glob(["lib/lean/**/*.olean"], allow_empty = True),
)

filegroup(
    name = "stdlib_sources",
    srcs = glob(["lib/lean/**/*.lean"], allow_empty = True),
)

filegroup(
    name = "runtime_headers",
    srcs = glob(["include/**/*.h"], allow_empty = True),
)

# C/C++ library exposing the Lean runtime headers (lean/lean.h et al.) with the
# include path set so that FFI shims can `#include <lean/lean.h>`. Depend on
# this from a cc_library that marshals between Lean's boxed representation and a
# native library, then feed that cc_library to a lean_library via `deps`.
cc_library(
    name = "lean_runtime_headers",
    hdrs = glob(["include/**/*.h"], allow_empty = True),
    includes = ["include"],
    visibility = ["//visibility:public"],
)

filegroup(
    name = "runtime_libs",
    srcs = glob(["lib/lean/*.a", "lib/lean/*.so", "lib/lean/*.dylib"], allow_empty = True),
)

# Toolchain implementation
lean_toolchain(
    name = "lean4_toolchain_impl",
    lean = ":lean_bin",
    leanc = ":leanc_bin",
    leanchecker = ":leanchecker_bin",
    lake = ":lake_bin",
    runtime_headers = ":runtime_headers",
    lean_path = "lib/lean",
    lean_src_path = "lib/lean",
    lean_include = "include",
    lean_lib = "lib/lean",
    libleanshared = "lib/lean/libleanshared.{shared_lib_ext}",
{portable_runtime_attr}    version = "{version}",
)

# Linux x86_64 toolchain
toolchain(
    name = "lean4_linux_x86_64",
    exec_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    target_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# Linux aarch64 toolchain
toolchain(
    name = "lean4_linux_aarch64",
    exec_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:aarch64",
    ],
    target_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:aarch64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# macOS x86_64 toolchain
toolchain(
    name = "lean4_macos_x86_64",
    exec_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:x86_64",
    ],
    target_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# macOS aarch64 (Apple Silicon) toolchain
toolchain(
    name = "lean4_macos_aarch64",
    exec_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:aarch64",
    ],
    target_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:aarch64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# Export paths for toolchain definition
exports_files(glob(["bin/*", "lib/**", "include/**"], allow_empty = True))
'''.format(
        version = version,
        shared_lib_ext = shared_lib_ext,
        portable_runtime_attr = _portable_runtime_attr(repository_ctx, ""),
    )
    
    repository_ctx.file("BUILD.bazel", build_content)

lean_toolchain_repository = repository_rule(
    implementation = _lean_toolchain_repository_impl,
    doc = """Downloads and sets up a Lean 4 toolchain.
    
    Example:
        lean_toolchain_repository(
            name = "lean4_toolchain",
            version = "v4.3.0",
        )
    """,
    attrs = {
        "version": attr.string(
            doc = "Lean version to download (e.g., 'v4.3.0').",
            mandatory = True,
        ),
        "url": attr.string(
            doc = "Override URL for downloading (optional).",
        ),
        "sha256": attr.string(
            doc = "SHA256 checksum of the archive (optional).",
        ),
    },
)

def _lean_local_toolchain_repository_impl(repository_ctx):
    """Implementation for using a locally installed Lean toolchain."""

    # Find lean in PATH or use provided path
    lean_home = repository_ctx.attr.lean_home
    version = "unknown"

    if not lean_home:
        # Try to find via elan - first get the version to determine the toolchain
        result = repository_ctx.execute(["lean", "--version"])
        if result.return_code != 0:
            fail("Could not find lean. Please install Lean 4 or specify lean_home.")

        # Parse version from output like "Lean (version 4.3.0, commit abc123, Release)"
        version_line = result.stdout.strip()
        if "version " in version_line:
            version = version_line.split("version ")[1].split(",")[0].split(")")[0]

        # Check for elan installation
        result = repository_ctx.execute(["which", "elan"])
        if result.return_code == 0:
            # Using elan - find the active toolchain directory
            elan_home = repository_ctx.os.environ.get("ELAN_HOME", "")
            if not elan_home:
                # Default elan home
                result = repository_ctx.execute(["sh", "-c", "echo $HOME"])
                home = result.stdout.strip()
                elan_home = home + "/.elan"

            # The toolchain directory uses a specific naming convention
            # e.g., leanprover--lean4---v4.3.0
            toolchain_name = "leanprover--lean4---v" + version
            lean_home = elan_home + "/toolchains/" + toolchain_name

            # Verify the directory exists
            result = repository_ctx.execute(["test", "-d", lean_home])
            if result.return_code != 0:
                fail("Could not find elan toolchain at: " + lean_home +
                     ". Please specify lean_home explicitly or ensure elan is properly configured.")
        else:
            # Not using elan - try to derive from lean binary path
            result = repository_ctx.execute(["which", "lean"])
            if result.return_code != 0:
                fail("Could not find lean. Please install Lean 4 or specify lean_home.")

            lean_bin = result.stdout.strip()
            # Follow symlinks to find the real path
            result = repository_ctx.execute(["realpath", lean_bin])
            if result.return_code == 0:
                lean_bin = result.stdout.strip()

            # Derive lean_home from bin/lean path
            lean_home = lean_bin.rsplit("/bin/lean", 1)[0]
    else:
        # Use provided lean_home, get version from it
        result = repository_ctx.execute([lean_home + "/bin/lean", "--version"])
        if result.return_code == 0:
            version_line = result.stdout.strip()
            if "version " in version_line:
                version = version_line.split("version ")[1].split(",")[0].split(")")[0]

    # Verify lean_home has the expected structure
    result = repository_ctx.execute(["test", "-f", lean_home + "/bin/lean"])
    if result.return_code != 0:
        fail("Invalid lean_home: " + lean_home + " (bin/lean not found)")

    # Create symlinks to the local installation
    repository_ctx.symlink(lean_home + "/bin", "bin")
    repository_ctx.symlink(lean_home + "/lib", "lib")
    repository_ctx.symlink(lean_home + "/include", "include")
    
    # Detect platform to determine shared library extension
    os_name = repository_ctx.os.name.lower()
    if "mac" in os_name or "darwin" in os_name:
        shared_lib_ext = "dylib"
    else:
        shared_lib_ext = "so"

    # Create BUILD file
    build_content = '''# Auto-generated BUILD file for local Lean toolchain

load("@rules_lean//lean:defs.bzl", "lean_toolchain")
# Load cc_library for the generated Lean runtime header target.
load("@rules_cc//cc:defs.bzl", "cc_library")

package(default_visibility = ["//visibility:public"])

filegroup(
    name = "lean_bin",
    srcs = ["bin/lean"],
)

filegroup(
    name = "leanc_bin",
    srcs = ["bin/leanc"],
)

filegroup(
    name = "leanchecker_bin",
    srcs = ["bin/leanchecker"],
)

filegroup(
    name = "lake_bin",
    srcs = ["bin/lake"],
)

filegroup(
    name = "runtime_headers",
    srcs = glob(["include/**/*.h"], allow_empty = True),
)

# C/C++ library exposing the Lean runtime headers (lean/lean.h et al.) with the
# include path set so that FFI shims can `#include <lean/lean.h>`. Depend on
# this from a cc_library that marshals between Lean's boxed representation and a
# native library, then feed that cc_library to a lean_library via `deps`.
cc_library(
    name = "lean_runtime_headers",
    hdrs = glob(["include/**/*.h"], allow_empty = True),
    includes = ["include"],
    visibility = ["//visibility:public"],
)

# Toolchain implementation
lean_toolchain(
    name = "lean4_toolchain_impl",
    lean = ":lean_bin",
    leanc = ":leanc_bin",
    leanchecker = ":leanchecker_bin",
    lake = ":lake_bin",
    runtime_headers = ":runtime_headers",
    lean_path = "lib/lean",
    lean_src_path = "lib/lean",
    lean_include = "include",
    lean_lib = "lib/lean",
    libleanshared = "lib/lean/libleanshared.{shared_lib_ext}",
{portable_runtime_attr}    version = "{version}",
    toolchain_root = "{toolchain_root}",
)

# Linux x86_64 toolchain
toolchain(
    name = "lean4_linux_x86_64",
    exec_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    target_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# Linux aarch64 toolchain
toolchain(
    name = "lean4_linux_aarch64",
    exec_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:aarch64",
    ],
    target_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:aarch64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# macOS x86_64 toolchain
toolchain(
    name = "lean4_macos_x86_64",
    exec_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:x86_64",
    ],
    target_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# macOS aarch64 (Apple Silicon) toolchain
toolchain(
    name = "lean4_macos_aarch64",
    exec_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:aarch64",
    ],
    target_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:aarch64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

exports_files(glob(["bin/*", "lib/lean/libleanshared.*", "lib/lean/libleanportable.a"], allow_empty = True))
'''.format(
        version = version,
        shared_lib_ext = shared_lib_ext,
        toolchain_root = lean_home,
        portable_runtime_attr = _portable_runtime_attr(repository_ctx, lean_home),
    )
    
    repository_ctx.file("BUILD.bazel", build_content)

lean_local_toolchain_repository = repository_rule(
    implementation = _lean_local_toolchain_repository_impl,
    doc = """Uses a locally installed Lean 4 toolchain.

    This is useful for development when you want to use your system's
    Lean installation (e.g., installed via elan).

    Example:
        lean_local_toolchain_repository(
            name = "lean4_toolchain",
        )
    """,
    attrs = {
        "lean_home": attr.string(
            doc = "Path to Lean installation. If not provided, will try to find via elan/PATH.",
        ),
    },
    local = True,
)

def _lean_nix_toolchain_repository_impl(repository_ctx):
    """Implementation for a Nix-provided Lean toolchain."""

    # Find nix-build
    nix_build = repository_ctx.which("nix-build")
    if not nix_build:
        fail("nix-build not found in PATH. Install Nix: https://nixos.org/download")

    # Register nix_file and its dependencies as inputs so Bazel
    # re-fetches when they change
    nix_file = repository_ctx.path(repository_ctx.attr.nix_file)
    for dep in repository_ctx.attr.nix_file_deps:
        repository_ctx.path(dep)

    attr = repository_ctx.attr.attr

    # Build the Lean derivation via nix-build. Keep the result link inside the
    # generated repository: ordinary symlinks into the Nix store are not GC roots,
    # so --no-out-link lets a later `nix-store --gc` invalidate an otherwise
    # cached Bazel repository. The out-link protects the toolchain for exactly
    # as long as this generated repository exists.
    # The nix_file returns `import nixpkgs`, a function; we call it with
    # default args and select the requested attribute.
    gc_root = repository_ctx.path(".lean-toolchain-gc-root")
    repository_ctx.report_progress("Building Lean 4 via Nix (attribute: %s)" % attr)
    result = repository_ctx.execute(
        [
            nix_build,
            "-I",
            "nixpkgs=" + str(nix_file),
            "-E",
            "import <nixpkgs> { config = {}; overlays = []; }",
            "-A",
            attr,
            "--out-link",
            str(gc_root),
        ],
        timeout = 8640000,
        quiet = False,
    )
    if result.return_code != 0:
        fail("nix-build failed for attribute '%s':\n%s" % (attr, result.stderr))

    lean_home = result.stdout.strip().split("\n")[-1]

    # Get version
    version = "unknown"
    result = repository_ctx.execute([lean_home + "/bin/lean", "--version"])
    if result.return_code == 0:
        version_line = result.stdout.strip()
        if "version " in version_line:
            version = version_line.split("version ")[1].split(",")[0].split(")")[0]

    # Create symlinks to the Nix store output
    repository_ctx.symlink(lean_home + "/bin", "bin")
    repository_ctx.symlink(lean_home + "/lib", "lib")
    repository_ctx.symlink(lean_home + "/include", "include")

    # Detect shared library extension
    os_name = repository_ctx.os.name.lower()
    if "mac" in os_name or "darwin" in os_name:
        shared_lib_ext = "dylib"
    else:
        shared_lib_ext = "so"

    # Generate BUILD file - same structure as local toolchain, with
    # toolchain_root set to the Nix store path for correct runtime rpath
    build_content = '''# Auto-generated BUILD file for Nix-provided Lean toolchain

load("@rules_lean//lean:defs.bzl", "lean_toolchain")
# Load cc_library for the generated Lean runtime header target.
load("@rules_cc//cc:defs.bzl", "cc_library")

package(default_visibility = ["//visibility:public"])

filegroup(
    name = "lean_bin",
    srcs = ["bin/lean"],
)

filegroup(
    name = "leanc_bin",
    srcs = ["bin/leanc"],
)

filegroup(
    name = "leanchecker_bin",
    srcs = ["bin/leanchecker"],
)

filegroup(
    name = "lake_bin",
    srcs = ["bin/lake"],
)

filegroup(
    name = "runtime_headers",
    srcs = glob(["include/**/*.h"], allow_empty = True),
)

# C/C++ library exposing the Lean runtime headers (lean/lean.h et al.) with the
# include path set so that FFI shims can `#include <lean/lean.h>`. Depend on
# this from a cc_library that marshals between Lean's boxed representation and a
# native library, then feed that cc_library to a lean_library via `deps`.
cc_library(
    name = "lean_runtime_headers",
    hdrs = glob(["include/**/*.h"], allow_empty = True),
    includes = ["include"],
    visibility = ["//visibility:public"],
)

# Toolchain implementation
lean_toolchain(
    name = "lean4_toolchain_impl",
    lean = ":lean_bin",
    leanc = ":leanc_bin",
    leanchecker = ":leanchecker_bin",
    lake = ":lake_bin",
    runtime_headers = ":runtime_headers",
    lean_path = "lib/lean",
    lean_src_path = "lib/lean",
    lean_include = "include",
    lean_lib = "lib/lean",
    libleanshared = "lib/lean/libleanshared.{shared_lib_ext}",
{portable_runtime_attr}    version = "{version}",
    toolchain_root = "{toolchain_root}",
)

# Linux x86_64 toolchain
toolchain(
    name = "lean4_linux_x86_64",
    exec_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    target_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# Linux aarch64 toolchain
toolchain(
    name = "lean4_linux_aarch64",
    exec_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:aarch64",
    ],
    target_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:aarch64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# macOS x86_64 toolchain
toolchain(
    name = "lean4_macos_x86_64",
    exec_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:x86_64",
    ],
    target_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

# macOS aarch64 (Apple Silicon) toolchain
toolchain(
    name = "lean4_macos_aarch64",
    exec_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:aarch64",
    ],
    target_compatible_with = [
        "@platforms//os:macos",
        "@platforms//cpu:aarch64",
    ],
    toolchain = ":lean4_toolchain_impl",
    toolchain_type = "@rules_lean//lean:toolchain_type",
)

exports_files(glob(["bin/*", "lib/lean/libleanshared.*", "lib/lean/libleanportable.a"], allow_empty = True))
'''.format(
        version = version,
        shared_lib_ext = shared_lib_ext,
        toolchain_root = lean_home,
        portable_runtime_attr = _portable_runtime_attr(repository_ctx, lean_home),
    )

    repository_ctx.file("BUILD.bazel", build_content)

lean_nix_toolchain_repository = repository_rule(
    implementation = _lean_nix_toolchain_repository_impl,
    doc = """Provides a Lean 4 toolchain from Nixpkgs.

    Builds lean4 via nix-build and creates a toolchain repository from the
    Nix store output. Requires Nix to be installed.

    Example:
        lean_nix_toolchain_repository(
            name = "lean4_toolchain",
            nix_file = "//:nixpkgs.nix",
            nix_file_deps = ["//:nixpkgs.json"],
        )
    """,
    attrs = {
        "nix_file": attr.label(
            doc = "Nix file that evaluates to a nixpkgs function (e.g., nixpkgs.nix).",
            mandatory = True,
            allow_single_file = True,
        ),
        "nix_file_deps": attr.label_list(
            doc = "Dependencies of nix_file (e.g., nixpkgs.json).",
            allow_files = True,
        ),
        "attr": attr.string(
            doc = "Nixpkgs attribute path for Lean 4 (default: lean4).",
            default = "lean4",
        ),
    },
)
