# rules_lean/lean/library.bzl
"""lean_library rule implementation.

This module provides the lean_library rule for building Lean 4 libraries.
"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "CC_TOOLCHAIN_ATTRS", "find_cpp_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(":providers.bzl", "LeanCExportInfo", "LeanInfo", "LeanLibraryInfo")
load(":private/compile.bzl", "compile_lean_sources", "create_lean_cc_info", "create_static_library", "declare_lean_archive", "lean_runtime_linkopts", "lean_runtime_runfiles", "use_lean_static_runtime")

def _compile_env(ctx):
    location_targets = ctx.attr.data + ctx.attr.compile_tools
    return {
        key: ctx.expand_location(value, targets = location_targets)
        for key, value in ctx.attr.compile_env.items()
    }

def _generate_export_header(ctx):
    if not ctx.attr.hdrs_out:
        return None

    header = ctx.actions.declare_file(ctx.attr.hdrs_out)
    header_content = """/* Auto-generated Lean 4 C exports header */
#ifndef {guard}
#define {guard}

#include <lean/lean.h>

#ifdef __cplusplus
extern "C" {{
#endif

{declarations}

#ifdef __cplusplus
}}
#endif

#endif /* {guard} */
""".format(
        guard = ctx.label.name.upper().replace("-", "_") + "_H",
        declarations = ctx.attr.c_declarations if ctx.attr.c_declarations else "/* Add your declarations here */",
    )

    ctx.actions.write(
        output = header,
        content = header_content,
    )
    return header

def _lean_library_impl(ctx):
    """Implementation of the lean_library rule."""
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
    output_dir = ctx.label.name + ".lib"
    static_lib = declare_lean_archive(ctx)
    compile_result = compile_lean_sources(
        ctx = ctx,
        toolchain = toolchain,
        srcs = ctx.files.srcs,
        deps = ctx.attr.deps,
        output_dir = output_dir,
        archive = static_lib,
        emit_c = True,
        extra_inputs = ctx.files.data,
        extra_tools = ctx.files.compile_tools,
        compile_env = _compile_env(ctx),
    )
    
    # Create static library from object files
    if static_lib:
        create_static_library(
            ctx = ctx,
            cc_toolchain = cc_toolchain,
            feature_configuration = feature_configuration,
            o_files = compile_result.o_files,
            static_lib = static_lib,
        )

    header = _generate_export_header(ctx)

    cc_info = create_lean_cc_info(
        ctx = ctx,
        toolchain = toolchain,
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        static_lib = static_lib,
        header = header,
        lean_headers = toolchain.runtime_headers,
        deps = ctx.attr.deps,
        linkopts = ctx.attr.linkopts,
        static_runtime = static_runtime,
    )
    
    # Build providers
    default_outputs = compile_result.oleans + compile_result.ileans
    # CcInfo still requests the archive on demand when a native consumer
    # needs module initializers. Import-only builds can skip leanc and ar.
    if static_lib and ctx.attr.precompile:
        default_outputs.append(static_lib)
    if header:
        default_outputs.append(header)
    
    library_info = LeanLibraryInfo(
        static_lib = static_lib,
        shared_lib = None,
        link_flags = lean_runtime_linkopts(toolchain, static_runtime) + list(ctx.attr.linkopts),
        runtime_deps = [],
    )

    c_export_info = LeanCExportInfo(
        static_lib = static_lib,
        header = header,
        includes = [toolchain.lean_include],
        defines = [],
        linkopts = lean_runtime_linkopts(toolchain, static_runtime) + list(ctx.attr.linkopts),
    )

    runfiles = ctx.runfiles(files = default_outputs + lean_runtime_runfiles(toolchain, static_runtime))
    for dep in ctx.attr.deps:
        runfiles = runfiles.merge(dep[DefaultInfo].default_runfiles)
    for data in ctx.attr.data:
        runfiles = runfiles.merge(data[DefaultInfo].default_runfiles)
    
    return [
        DefaultInfo(
            files = depset(default_outputs),
            runfiles = runfiles,
        ),
        compile_result.lean_info,
        library_info,
        c_export_info,
        cc_info,
    ]

lean_library = rule(
    implementation = _lean_library_impl,
    doc = """Compiles a Lean 4 library.
    
    A lean_library compiles Lean source files into .olean files (compiled modules),
    extracts them to C code, and creates a static library. The resulting library
    can be used as a dependency for other lean_library or lean_binary targets.
    
    Example:
        lean_library(
            name = "mylib",
            srcs = glob(["src/**/*.lean"]),
            deps = ["//other:lib"],
        )
    """,
    attrs = {
        "srcs": attr.label_list(
            doc = "Lean source files (.lean) to compile.",
            mandatory = True,
            allow_files = [".lean"],
        ),
        "deps": attr.label_list(
            doc = "Other Lean or C/C++ targets this library depends on.",
            providers = [[LeanInfo], [CcInfo]],
        ),
        "strip_module_prefix": attr.string(
            doc = "Workspace-relative package prefix to strip when deriving Lean module names.",
            default = "",
        ),
        "precompile": attr.bool(
            doc = "Build the native archive by default. If false, compile generated C only when needed for linking.",
            default = True,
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
        "hdrs_out": attr.string(
            doc = "Name of the generated C header file for exported Lean functions.",
        ),
        "c_declarations": attr.string(
            doc = "C function declarations to include in the generated header.",
        ),
        "linkopts": attr.string_list(
            doc = "Additional linker options propagated to binaries.",
        ),
    } | CC_TOOLCHAIN_ATTRS,
    fragments = ["cpp"],
    toolchains = ["@rules_lean//lean:toolchain_type"] + use_cc_toolchain(),
    provides = [DefaultInfo, LeanInfo, LeanLibraryInfo, LeanCExportInfo, CcInfo],
)
