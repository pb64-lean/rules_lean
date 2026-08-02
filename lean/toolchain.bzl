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

lean_toolchain = rule(
    implementation = _lean_toolchain_impl,
    doc = """Defines a Lean 4 toolchain.
    
    This rule should be used to define a Lean toolchain that can be registered
    and selected based on execution and target platform constraints.
    
    Example:
        lean_toolchain(
            name = "lean4_linux_x86_64",
            lean = "@lean4_toolchain//:bin/lean",
            leanc = "@lean4_toolchain//:bin/leanc",
            lean_path = "@lean4_toolchain//:lib/lean",
            version = "4.3.0",
        )
    """,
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
        "runtime_headers": attr.label(
            doc = "Lean runtime header files (e.g. include/lean/lean.h) for downstream C/C++ compilation.",
            allow_files = True,
        ),
    },
    provides = [platform_common.ToolchainInfo, LeanToolchainInfo],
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
