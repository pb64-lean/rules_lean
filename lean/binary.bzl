# rules_lean/lean/binary.bzl
"""lean_binary rule implementation.

This module provides the lean_binary rule for building Lean 4 executables.
"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "CC_TOOLCHAIN_ATTRS", "find_cpp_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(":providers.bzl", "LeanInfo", "merge_lean_info")
load(":private/compile.bzl", "compile_lean_sources", "lean_runtime_runfiles", "link_lean_binary", "use_lean_static_runtime")

def _compile_env(ctx):
    location_targets = ctx.attr.data + ctx.attr.compile_tools
    return {
        key: ctx.expand_location(value, targets = location_targets)
        for key, value in ctx.attr.compile_env.items()
    }

def build_lean_executable(ctx):
    """Compile srcs and link a Lean executable (shared by lean_binary and lean_test).

    Returns a struct(executable, runfiles, lean_info).
    """
    toolchain = ctx.toolchains["@rules_lean//lean:toolchain_type"].lean_toolchain
    cc_toolchain = find_cpp_toolchain(ctx)
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    static_runtime = use_lean_static_runtime(ctx)
    
    # Compile all sources
    output_dir = ctx.label.name + ".bin"
    compile_result = compile_lean_sources(
        ctx = ctx,
        toolchain = toolchain,
        srcs = ctx.files.srcs,
        deps = ctx.attr.deps,
        output_dir = output_dir,
        emit_c = True,
        extra_inputs = ctx.files.data,
        extra_tools = ctx.files.compile_tools,
        compile_env = _compile_env(ctx),
    )
    
    # Link the binary
    output_name = ctx.attr.out if ctx.attr.out else ctx.label.name
    executable = link_lean_binary(
        ctx = ctx,
        toolchain = toolchain,
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        o_files = compile_result.o_files,
        deps = ctx.attr.deps,
        output_name = output_name,
        extra_libs = ctx.attr.linkopts,
        static_runtime = static_runtime,
    )
    
    # Collect runfiles
    runfiles_files = [executable] + lean_runtime_runfiles(toolchain, static_runtime)
    runfiles = ctx.runfiles(files = runfiles_files)
    
    # Merge runfiles from deps
    for dep in ctx.attr.deps:
        runfiles = runfiles.merge(dep[DefaultInfo].default_runfiles)
    for data in ctx.attr.data:
        runfiles = runfiles.merge(data[DefaultInfo].default_runfiles)
        runfiles = runfiles.merge(ctx.runfiles(files = data[DefaultInfo].files.to_list()))
    
    return struct(
        executable = executable,
        runfiles = runfiles,
        lean_info = compile_result.lean_info,
    )

# Attributes shared by lean_binary and lean_test (the lean_binary interface).
LEAN_EXECUTABLE_ATTRS = {
    "srcs": attr.label_list(
        doc = "Lean source files (.lean) to compile.",
        mandatory = True,
        allow_files = [".lean"],
    ),
    "deps": attr.label_list(
        doc = "Lean or C/C++ targets this target depends on.",
        providers = [[LeanInfo], [CcInfo]],
    ),
    "strip_module_prefix": attr.string(
        doc = "Workspace-relative package prefix to strip when deriving Lean module names.",
        default = "",
    ),
    "out": attr.string(
        doc = "Optional executable output filename. Defaults to the target name.",
    ),
    "linkopts": attr.string_list(
        doc = "Additional linker options.",
    ),
    "data": attr.label_list(
        doc = "Runtime data files.",
        allow_files = True,
    ),
    "compile_tools": attr.label_list(
        doc = "Tools made available to Lean elaborators during compilation.",
        allow_files = True,
        cfg = "exec",
    ),
    "compile_env": attr.string_dict(
        doc = "Environment variables for Lean compilation. Values may use $(location ...).",
    ),
} | CC_TOOLCHAIN_ATTRS

def _lean_binary_impl(ctx):
    """Implementation of the lean_binary rule."""
    result = build_lean_executable(ctx)
    return [
        DefaultInfo(
            files = depset([result.executable]),
            executable = result.executable,
            runfiles = result.runfiles,
        ),
        result.lean_info,
    ]

lean_binary = rule(
    implementation = _lean_binary_impl,
    doc = """Compiles a Lean 4 executable.
    
    A lean_binary compiles Lean source files and links them into an executable.
    The main entry point should be defined in one of the source files.
    
    Example:
        lean_binary(
            name = "myapp",
            srcs = ["Main.lean"],
            deps = [":mylib"],
        )
    """,
    attrs = LEAN_EXECUTABLE_ATTRS,
    executable = True,
    fragments = ["cpp"],
    toolchains = ["@rules_lean//lean:toolchain_type"] + use_cc_toolchain(),
    provides = [DefaultInfo, LeanInfo],
)
