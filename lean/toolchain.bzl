# rules_lean/lean/toolchain.bzl
"""Lean 4 toolchain definitions.

This module provides rules for defining and registering Lean 4 toolchains.
"""

load(":private/compile.bzl", "create_lean_runtime_cc_info")
load(":providers.bzl", "LeanToolchainInfo")

def _lean_toolchain_impl(ctx):
    """Implementation of the lean_toolchain rule."""

    runtime_toolchain = struct(
        lean = ctx.executable.lean,
        lean_lib = ctx.attr.lean_lib,
        libleanshared = ctx.file.libleanshared,
        libleanportable = ctx.file.libleanportable if ctx.attr.libleanportable else None,
        toolchain_root = ctx.attr.toolchain_root,
    )
    shared_runtime_cc_info = create_lean_runtime_cc_info(
        ctx.label,
        runtime_toolchain,
    )
    static_runtime_cc_info = None
    if ctx.attr.libleanportable:
        static_runtime_cc_info = create_lean_runtime_cc_info(
            ctx.label,
            runtime_toolchain,
            static_runtime = True,
        )

    # Collect toolchain information
    toolchain_info = LeanToolchainInfo(
        lean = ctx.executable.lean,
        leanc = ctx.executable.leanc,
        leanchecker = ctx.executable.leanchecker if ctx.attr.leanchecker else None,
        lean_path = ctx.attr.lean_path,
        stdlib_files = depset(ctx.files.stdlib_files),
        compiler_libraries = depset([ctx.file.libleanshared] + ctx.files.compiler_libraries),
        cadical_files = depset(ctx.files.cadical_files),
        bundled_cc_files = depset(ctx.files.bundled_cc_files),
        lake_helpers = depset(ctx.files.lake_helpers),
        lean_src_path = ctx.attr.lean_src_path,
        lean_include = ctx.attr.lean_include,
        lean_lib = ctx.attr.lean_lib,
        libleanshared = ctx.file.libleanshared,
        libleanportable = ctx.file.libleanportable if ctx.attr.libleanportable else None,
        shared_runtime_cc_info = shared_runtime_cc_info,
        static_runtime_cc_info = static_runtime_cc_info,
        version = ctx.attr.version,
        cc_toolchain = None,
        toolchain_root = ctx.attr.toolchain_root,
        runtime_headers = ctx.files.runtime_headers,
        lake = ctx.executable.lake,
    )
    
    return [
        platform_common.ToolchainInfo(
            lean_toolchain = toolchain_info,
        ),
        toolchain_info,
    ]

_lean_toolchain = rule(
    implementation = _lean_toolchain_impl,
    doc = "Defines the Lean compiler, its standard library and native runtime.",
    attrs = {
        "lean": attr.label(
            doc = "The lean compiler executable.",
            mandatory = True,
            executable = True,
            cfg = "exec",
            allow_single_file = True,
        ),
        "leanc": attr.label(
            doc = "The leanc (C compiler wrapper) executable.",
            mandatory = True,
            executable = True,
            cfg = "exec",
            allow_single_file = True,
        ),
        "leanchecker": attr.label(
            doc = "The leanchecker executable (optional).",
            executable = True,
            cfg = "exec",
            allow_single_file = True,
        ),
        "lake": attr.label(
            doc = "The lake build tool / package manager executable (optional; required for lean_lake_library).",
            executable = True,
            cfg = "exec",
            allow_single_file = True,
        ),
        "lean_path": attr.string(
            doc = "Path to the Lean standard library olean files.",
            mandatory = True,
        ),
        "compiler_libraries": attr.label_list(
            doc = "Shared libraries loaded by lean, lake and leanc.",
            allow_files = True,
        ),
        "cadical_files": attr.label_list(
            doc = "CaDiCaL and its bundled shared libraries for bv_decide.",
            allow_files = True,
            cfg = "exec",
        ),
        "bundled_cc_files": attr.label_list(
            doc = "The bundled C compiler, shared libraries and Clang resources, when present.",
            allow_files = True,
            cfg = "exec",
        ),
        "lake_helpers": attr.label_list(
            doc = "Additional executables Lake locates relative to its installation.",
            allow_files = True,
            cfg = "exec",
        ),
        "stdlib_files": attr.label_list(
            doc = "Compiled standard library modules and module-system sidecars.",
            allow_files = True,
            mandatory = True,
        ),
        "lean_src_path": attr.string(
            doc = "Path to the Lean standard library source files.",
            default = "",
        ),
        "lean_include": attr.string(
            doc = "Path to Lean runtime header files.",
            mandatory = True,
        ),
        "lean_lib": attr.string(
            doc = "Path to Lean runtime library files.",
            mandatory = True,
        ),
        "libleanshared": attr.label(
            doc = "The libleanshared.so/.dylib shared library.",
            mandatory = True,
            allow_single_file = [".so", ".dylib"],
        ),
        "libleanportable": attr.label(
            doc = "A self-contained portable static Lean runtime archive. Required when lean_static_runtime is enabled.",
            allow_single_file = [".a"],
        ),
        "version": attr.string(
            doc = "Lean version string.",
            mandatory = True,
        ),
        "toolchain_root": attr.string(
            doc = "Absolute path to the toolchain root directory (for runtime rpath).",
            default = "",
        ),
        "runtime_headers": attr.label_list(
            doc = "Lean runtime header files (e.g. include/lean/lean.h) for downstream C/C++ compilation.",
            allow_files = True,
        ),
    },
    provides = [platform_common.ToolchainInfo, LeanToolchainInfo],
)

def lean_toolchain(
        name,
        lean_path,
        lean_include,
        lean_lib,
        stdlib_files = None,
        runtime_headers = None,
        bundled_cc_files = None,
        lake_helpers = None,
        cadical_files = None,
        **kwargs):
    """Declare a toolchain, including the files read through its search paths.

    Discover these at package loading time for downloaded, local, Nix and
    hand-written toolchains alike. Explicit labels also support generated files.
    """
    if stdlib_files == None:
        stdlib_files = native.glob([
            lean_path + "/**/*." + suffix
            for suffix in ["olean", "olean.private", "olean.server", "ilean", "ir", "ir.sig"]
        ], allow_empty = True)
        if not stdlib_files:
            fail("no compiled standard library under %s, supply stdlib_files explicitly" % lean_path)
    # Release archives ship Clang alongside Lean. Its LLVM and C++ runtime
    # dependencies have versioned names under lib/, outside lib/lean/.
    if bundled_cc_files == None:
        bundled_cc_files = native.glob([
            "bin/clang*",
            "bin/cc",
            "lib/*.so",
            "lib/*.so.*",
            "lib/*.dylib",
            "lib/clang/**",
        ], allow_empty = True)
    # bv_decide invokes CaDiCaL next to lean. On Linux the release binary
    # resolves these libraries relative to its own path, outside lib/lean/.
    if cadical_files == None:
        cadical_files = native.glob([
            "bin/cadical",
            "lib/libc++.so*",
            "lib/libc++abi.so*",
            "lib/libunwind.so*",
        ], allow_empty = True)
    # Lake finds leanir, llvm-ar, leantar and platform-specific wrappers in bin/.
    if lake_helpers == None:
        lake_helpers = native.glob(["bin/*"], allow_empty = True)
    _lean_toolchain(
        name = name,
        lean_path = lean_path,
        lean_lib = lean_lib,
        # Lean distributions can split the compiler across several libraries.
        compiler_libraries = native.glob([lean_lib + "/*.so", lean_lib + "/*.so.*", lean_lib + "/*.dylib"], allow_empty = True),
        cadical_files = cadical_files,
        bundled_cc_files = bundled_cc_files,
        lake_helpers = lake_helpers,
        lean_include = lean_include,
        stdlib_files = stdlib_files,
        runtime_headers = [runtime_headers] if runtime_headers != None else native.glob(
            [lean_include + "/**/*.h"],
            allow_empty = False,
        ),
        **kwargs
    )

# Toolchain type definition
LEAN_TOOLCHAIN_TYPE = "@rules_lean//lean:toolchain_type"

def _current_lean_toolchain_impl(ctx):
    """Implementation for accessing the current lean toolchain."""
    toolchain = ctx.toolchains[LEAN_TOOLCHAIN_TYPE]
    return [toolchain.lean_toolchain]

current_lean_toolchain = rule(
    implementation = _current_lean_toolchain_impl,
    doc = "Returns the current Lean toolchain.",
    toolchains = [LEAN_TOOLCHAIN_TYPE],
)
