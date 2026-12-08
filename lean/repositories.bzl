# rules_lean/lean/repositories.bzl
"""Repository rules for Lean 4 toolchain setup.

This module provides rules for downloading and configuring Lean 4 toolchains.
"""

# Lean 4 release URLs by version and platform
_LEAN4_RELEASES = {
    "v4.3.0": {
        "linux-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.3.0/lean-4.3.0-linux.tar.zst",
            "sha256": "9b9f4d27e1a2b91cfb216bcacde5001b8fde01bf90a907264b2a4d48b3967612",
            "strip_prefix": "lean-4.3.0-linux",
        },
        "darwin-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.3.0/lean-4.3.0-darwin.tar.zst",
            "sha256": "626b893a9e3d74ee58a24d13e43b5ef440897f6ae45aa9ea2a926438935e3e48",
            "strip_prefix": "lean-4.3.0-darwin",
        },
        "darwin-aarch64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.3.0/lean-4.3.0-darwin_aarch64.tar.zst",
            "sha256": "e6a212f41c9775dc3dc9c95144c6e8a66c016fa62fd696ee6312c45f955743b4",
            "strip_prefix": "lean-4.3.0-darwin_aarch64",
        },
    },
    "v4.14.0": {
        "linux-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.14.0/lean-4.14.0-linux.tar.zst",
            "sha256": "320f18e7d58271d95fced740522b5a5ed41b85b2af5bf0e8ab9a8dbc380e450a",
            "strip_prefix": "lean-4.14.0-linux",
        },
        "darwin-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.14.0/lean-4.14.0-darwin.tar.zst",
            "sha256": "183d70900bb39f74cba97002e1980419bd26e5f47a19b22e93176f122b2f7b7d",
            "strip_prefix": "lean-4.14.0-darwin",
        },
        "darwin-aarch64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.14.0/lean-4.14.0-darwin_aarch64.tar.zst",
            "sha256": "ec68b843ed1baf27a1908a51d930e3b272eedb4ce9c89414b7eac7692ba23597",
            "strip_prefix": "lean-4.14.0-darwin_aarch64",
        },
    },
    "v4.35.0": {
        "linux-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-linux.tar.zst",
            "sha256": "7289597a44543246c9227b8cae501767e095ce17f6d448b95fc4a8dc97268f6d",
            "strip_prefix": "lean-4.35.0-linux",
        },
        "linux-aarch64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-linux_aarch64.tar.zst",
            "sha256": "c8f0f8a3920e839718b1343e6781fd80a3e9b1024fbcd7078eb30f54e806b028",
            "strip_prefix": "lean-4.35.0-linux_aarch64",
        },
        "darwin-x86_64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-darwin.tar.zst",
            "sha256": "0b43be5c7ecfb36016566a41005ab62bdb04743e6bfd5837e45f796ef4750b4e",
            "strip_prefix": "lean-4.35.0-darwin",
        },
        "darwin-aarch64": {
            "url": "https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-darwin_aarch64.tar.zst",
            "sha256": "c0c6f34f35ba1dcc5c4a5fd106fefab9eb5e8469712624dd2c868d51b63177c2",
            "strip_prefix": "lean-4.35.0-darwin_aarch64",
        },
    },
}

_LEAN_STDLIB_SOURCE_PATH = "src/lean"

def lean_stdlib_source_path():
    """Repository-relative source root shipped by supported Lean distributions."""
    return _LEAN_STDLIB_SOURCE_PATH

def toolchain_required_paths(shared_lib_ext):
    """The filesystem contract shared by archive, local, and Nix toolchains."""
    return [
        "bin/lean",
        "bin/leanc",
        "bin/lake",
        "include/lean/lean.h",
        "lib/lean",
        "lib/lean/libleanshared.%s" % shared_lib_ext,
    ]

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

def _leanchecker_target(has_checker):
    if not has_checker:
        return ""
    return '''filegroup(
    name = "leanchecker_bin",
    srcs = ["bin/leanchecker"],
)

'''

def _leanchecker_attr(has_checker):
    return '    leanchecker = ":leanchecker_bin",\n' if has_checker else ""

def _leanc_source(repository_ctx, toolchain_root):
    """Prefer the real compiler over elan's PATH-dependent shell wrapper."""
    prefix = toolchain_root + "/" if toolchain_root else ""
    return "bin/leanc.orig" if repository_ctx.path(prefix + "bin/leanc.orig").exists else "bin/leanc"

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

def _shared_library_extension(repository_ctx):
    os_name = repository_ctx.os.name.lower()
    return "dylib" if "mac" in os_name or "darwin" in os_name else "so"

def _normalize_version(version):
    return version[1:] if version.startswith("v") else version

def _parse_lean_version(output):
    """Extract `4.x.y...` from Lean's stable `--version` output."""
    marker = "version "
    if marker not in output:
        fail("Could not parse Lean version output: %s" % output.strip())
    version = output.split(marker, 1)[1].split(",", 1)[0].split(")", 1)[0].strip()
    if not version:
        fail("Could not parse Lean version output: %s" % output.strip())
    return version

def _lean_version(repository_ctx, lean_executable):
    result = repository_ctx.execute([lean_executable, "--version"])
    if result.return_code != 0:
        fail("Failed to execute %s --version:\n%s" % (lean_executable, result.stderr))
    return _parse_lean_version(result.stdout)

def _validate_sha256(digest, context):
    hexdigits = "0123456789abcdefABCDEF"
    if len(digest) != 64 or any([c not in hexdigits for c in digest.elems()]):
        fail("%s must be a 64-character hexadecimal SHA-256 digest" % context)

def _validate_installation(repository_ctx, root, expected_version = ""):
    """Validate the common filesystem contract of every Lean toolchain kind."""
    prefix = root + "/" if root else ""
    required = toolchain_required_paths(_shared_library_extension(repository_ctx))
    missing = [p for p in required if not repository_ctx.path(prefix + p).exists]
    if missing:
        fail("Invalid Lean toolchain root %s; missing: %s" % (root or ".", ", ".join(missing)))
    actual = _lean_version(repository_ctx, prefix + "bin/lean")
    if expected_version and _normalize_version(actual) != _normalize_version(expected_version):
        fail("Lean toolchain version mismatch: expected %s, got %s" % (expected_version, actual))
    return actual

def _lean_toolchain_repository_impl(repository_ctx):
    """Implementation of lean_toolchain_repository."""
    
    version = repository_ctx.attr.version
    platform = _detect_platform(repository_ctx)

    custom = bool(repository_ctx.attr.url or repository_ctx.attr.sha256 or repository_ctx.attr.strip_prefix)
    if custom and not (repository_ctx.attr.url and repository_ctx.attr.sha256 and repository_ctx.attr.strip_prefix):
        fail("A custom Lean archive requires url, sha256, and strip_prefix together")
    if not custom:
        if version not in _LEAN4_RELEASES:
            fail("Unknown Lean version %s; provide url, sha256, and strip_prefix for a custom release" % version)
        releases = _LEAN4_RELEASES[version]
        if platform not in releases:
            fail("No release available for platform: " + platform)
        release = releases[platform]
    
    # Download and extract
    repository_ctx.report_progress("Downloading Lean %s for %s" % (version, platform))
    
    url = repository_ctx.attr.url if custom else release["url"]
    digest = repository_ctx.attr.sha256 if custom else release["sha256"]
    strip_prefix = repository_ctx.attr.strip_prefix if custom else release["strip_prefix"]
    _validate_sha256(digest, "Lean archive sha256")
    if not strip_prefix:
        fail("Lean archive strip_prefix must not be empty")

    repository_ctx.download_and_extract(
        url = url,
        sha256 = digest,
        type = "tar.zst",
        stripPrefix = strip_prefix,
        canonical_id = "%s-%s-%s" % (version, platform, digest),
    )
    actual_version = _validate_installation(repository_ctx, "", version)
    
    # Detect platform to determine shared library extension
    shared_lib_ext = _shared_library_extension(repository_ctx)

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
    srcs = ["{leanc_source}"],
)

{leanchecker_target}filegroup(
    name = "lake_bin",
    srcs = ["bin/lake"],
)

filegroup(
    name = "stdlib_oleans",
    srcs = glob(["lib/lean/**/*.olean"], allow_empty = True),
)

filegroup(
    name = "stdlib_sources",
    srcs = glob(["{lean_src_path}/**/*.lean"], allow_empty = True),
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
{leanchecker_attr}    lake = ":lake_bin",
    runtime_headers = ":runtime_headers",
    lean_path = "lib/lean",
    lean_src_path = "{lean_src_path}",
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

# Export paths for toolchain definition
exports_files(glob(["bin/*", "lib/**", "include/**", "src/**"], allow_empty = True))
'''.format(
        version = actual_version,
        shared_lib_ext = shared_lib_ext,
        toolchain_root = str(repository_ctx.path(".")),
        leanc_source = _leanc_source(repository_ctx, ""),
        leanchecker_target = _leanchecker_target(repository_ctx.path("bin/leanchecker").exists),
        leanchecker_attr = _leanchecker_attr(repository_ctx.path("bin/leanchecker").exists),
        portable_runtime_attr = _portable_runtime_attr(repository_ctx, ""),
        lean_src_path = _LEAN_STDLIB_SOURCE_PATH,
    )
    
    repository_ctx.file("BUILD.bazel", build_content)

lean_toolchain_repository = repository_rule(
    implementation = _lean_toolchain_repository_impl,
    doc = """Downloads and sets up a Lean 4 toolchain.
    
    Example:
        lean_toolchain_repository(
            name = "lean4_toolchain",
            version = "v4.35.0",
        )
    """,
    attrs = {
        "version": attr.string(
            doc = "Lean version to download (e.g., 'v4.35.0').",
            mandatory = True,
        ),
        "url": attr.string(
            doc = "Override URL for downloading (optional).",
        ),
        "sha256": attr.string(
            doc = "SHA256 checksum of the archive (optional).",
        ),
        "strip_prefix": attr.string(
            doc = "Top-level archive directory to strip; required with a custom URL.",
        ),
    },
)

def _lean_local_toolchain_repository_impl(repository_ctx):
    """Implementation for using a locally installed Lean toolchain."""

    lean_home = repository_ctx.attr.lean_home
    explicit_lean_home = bool(lean_home)
    if lean_home:
        if not lean_home.startswith("/"):
            fail("lean_home must be an absolute path, got: %s" % lean_home)
    else:
        lean_bin = repository_ctx.which("lean")
        if not lean_bin:
            fail("Could not find lean on PATH; install Lean 4 or specify lean_home")
        prefix = repository_ctx.execute([str(lean_bin), "--print-prefix"])
        lines = [line.strip() for line in prefix.stdout.split("\n") if line.strip()]
        if prefix.return_code == 0 and len(lines) == 1 and lines[0].startswith("/"):
            lean_home = lines[0]
        else:
            # Older Lean releases may not support --print-prefix. Ask elan for
            # the selected compiler, but only when elan actually exists; never
            # infer a toolchain directory from a proxy version string.
            elan = repository_ctx.which("elan")
            if not elan:
                fail("lean --print-prefix failed; specify lean_home explicitly")
            selected = repository_ctx.execute([str(elan), "which", "lean"])
            selected_lean = selected.stdout.strip()
            if selected.return_code != 0 or not selected_lean.endswith("/bin/lean"):
                fail("elan which lean failed to resolve a toolchain:\n%s" % selected.stderr)
            lean_home = selected_lean.rsplit("/bin/lean", 1)[0]

    version = _validate_installation(repository_ctx, lean_home)
    expected = repository_ctx.attr.expected_version
    if expected and _normalize_version(version) != _normalize_version(expected):
        # PATH may intentionally contain a system Lean while ELAN_TOOLCHAIN
        # selects the requested compiler.  An explicit expected_version is
        # permission to consult elan, but the resolved path and layout are
        # still validated rather than reconstructed from naming conventions.
        # An explicit lean_home is authoritative: silently replacing it would
        # make the repository resolve differently from its declaration.
        if not explicit_lean_home:
            elan = repository_ctx.which("elan")
            if elan:
                selected = repository_ctx.execute([str(elan), "which", "lean"])
                selected_lean = selected.stdout.strip()
                if selected.return_code == 0 and selected_lean.endswith("/bin/lean"):
                    candidate = selected_lean.rsplit("/bin/lean", 1)[0]
                    candidate_version = _validate_installation(repository_ctx, candidate)
                    if _normalize_version(candidate_version) == _normalize_version(expected):
                        lean_home = candidate
                        version = candidate_version
        if _normalize_version(version) != _normalize_version(expected):
            fail("Lean toolchain version mismatch: expected %s, got %s" % (expected, version))

    # Create symlinks to the local installation
    repository_ctx.symlink(lean_home + "/bin", "bin")
    repository_ctx.symlink(lean_home + "/lib", "lib")
    repository_ctx.symlink(lean_home + "/include", "include")
    if repository_ctx.path(lean_home + "/src").exists:
        repository_ctx.symlink(lean_home + "/src", "src")
    
    # Detect platform to determine shared library extension
    shared_lib_ext = _shared_library_extension(repository_ctx)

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
    srcs = ["{leanc_source}"],
)

{leanchecker_target}filegroup(
    name = "lake_bin",
    srcs = ["bin/lake"],
)

filegroup(
    name = "stdlib_oleans",
    srcs = glob(["lib/lean/**/*.olean"], allow_empty = True),
)

filegroup(
    name = "stdlib_sources",
    srcs = glob(["{lean_src_path}/**/*.lean"], allow_empty = True),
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
{leanchecker_attr}    lake = ":lake_bin",
    runtime_headers = ":runtime_headers",
    lean_path = "lib/lean",
    lean_src_path = "{lean_src_path}",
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

exports_files(glob(["bin/*", "lib/lean/libLake.a", "lib/lean/libleanshared.*", "lib/lean/libleanportable.a"], allow_empty = True))
'''.format(
        version = version,
        shared_lib_ext = shared_lib_ext,
        toolchain_root = lean_home,
        leanc_source = _leanc_source(repository_ctx, lean_home),
        leanchecker_target = _leanchecker_target(repository_ctx.path(lean_home + "/bin/leanchecker").exists),
        leanchecker_attr = _leanchecker_attr(repository_ctx.path(lean_home + "/bin/leanchecker").exists),
        portable_runtime_attr = _portable_runtime_attr(repository_ctx, lean_home),
        lean_src_path = _LEAN_STDLIB_SOURCE_PATH,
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
        "expected_version": attr.string(
            doc = "Optional Lean version required from the resolved installation.",
        ),
    },
    local = True,
    environ = ["PATH", "HOME", "ELAN_HOME", "ELAN_TOOLCHAIN"],
)

def _lean_nix_toolchain_repository_impl(repository_ctx):
    """Implementation for a Nix-provided Lean toolchain."""

    # Find nix-build
    nix_build = repository_ctx.which("nix-build")
    if not nix_build:
        fail("nix-build not found in PATH. Install Nix: https://nixos.org/download")

    # Resolving labels with path() does not track their contents. Explicitly
    # watch every declared Nix input so changing a pin refreshes the toolchain.
    nix_file = repository_ctx.path(repository_ctx.attr.nix_file)
    repository_ctx.watch(nix_file)
    for dep in repository_ctx.attr.nix_file_deps:
        repository_ctx.watch(repository_ctx.path(dep))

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

    version = _validate_installation(repository_ctx, lean_home)

    # Create symlinks to the Nix store output
    repository_ctx.symlink(lean_home + "/bin", "bin")
    repository_ctx.symlink(lean_home + "/lib", "lib")
    repository_ctx.symlink(lean_home + "/include", "include")
    if repository_ctx.path(lean_home + "/src").exists:
        repository_ctx.symlink(lean_home + "/src", "src")

    # Detect shared library extension
    shared_lib_ext = _shared_library_extension(repository_ctx)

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
    srcs = ["{leanc_source}"],
)

{leanchecker_target}filegroup(
    name = "lake_bin",
    srcs = ["bin/lake"],
)

filegroup(
    name = "stdlib_oleans",
    srcs = glob(["lib/lean/**/*.olean"], allow_empty = True),
)

filegroup(
    name = "stdlib_sources",
    srcs = glob(["{lean_src_path}/**/*.lean"], allow_empty = True),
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
{leanchecker_attr}    lake = ":lake_bin",
    runtime_headers = ":runtime_headers",
    lean_path = "lib/lean",
    lean_src_path = "{lean_src_path}",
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

exports_files(glob(["bin/*", "lib/lean/libLake.a", "lib/lean/libleanshared.*", "lib/lean/libleanportable.a"], allow_empty = True))
'''.format(
        version = version,
        shared_lib_ext = shared_lib_ext,
        toolchain_root = lean_home,
        leanc_source = _leanc_source(repository_ctx, lean_home),
        leanchecker_target = _leanchecker_target(repository_ctx.path(lean_home + "/bin/leanchecker").exists),
        leanchecker_attr = _leanchecker_attr(repository_ctx.path(lean_home + "/bin/leanchecker").exists),
        portable_runtime_attr = _portable_runtime_attr(repository_ctx, lean_home),
        lean_src_path = _LEAN_STDLIB_SOURCE_PATH,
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
            attr = "lean4_upstream_std",
            nix_file = "@rules_lean//nix:toolchain.nix",
            nix_file_deps = [
                "@rules_lean//nix:default.nix",
                "@rules_lean//nix:lean-overlay.nix",
                "@rules_lean//nix:sources.json",
            ],
        )
    """,
    attrs = {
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
            doc = "Nixpkgs attribute path for Lean 4 (default: lean4).",
            default = "lean4",
        ),
    },
)
