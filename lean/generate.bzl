"""Declared artifacts produced by Lean commands during elaboration."""

load(":private/compile.bzl", "compile_lean_generator")
load(":providers.bzl", "LeanInfo")
load(":toolchain.bzl", "LEAN_TOOLCHAIN_TYPE")

def _lean_generate_impl(ctx):
    outs = ctx.outputs.outs
    directory = outs[0].dirname
    if any([out.dirname != directory for out in outs]):
        fail("lean_generate outs must share an output directory")
    key = ctx.attr.out_dir_env
    if not key or key in ctx.attr.compile_env or key == "LEAN_PATH":
        fail("out_dir_env must name a distinct output directory variable")
    env = {
        k: ctx.expand_location(v, targets = ctx.attr.data + ctx.attr.compile_tools)
        for k, v in ctx.attr.compile_env.items()
    }
    env[key] = directory
    compile_lean_generator(ctx, ctx.toolchains[LEAN_TOOLCHAIN_TYPE].lean_toolchain, env)
    return [DefaultInfo(files = depset(outs))]

lean_generate = rule(
    implementation = _lean_generate_impl,
    doc = """Elaborate one Lean source and publish only its declared generated files.

    The driver can use run_cmd or a custom command elaborator. The output
    directory is passed through an environment variable. No native executable
    or library is built for the driver.
    """,
    attrs = {
        "src": attr.label(allow_single_file = [".lean"], mandatory = True),
        "deps": attr.label_list(providers = [LeanInfo]),
        "outs": attr.output_list(mandatory = True, allow_empty = False),
        "out_dir_env": attr.string(default = "LEAN_OUTPUT_DIR"),
        "compile_env": attr.string_dict(),
        "compile_tools": attr.label_list(allow_files = True, cfg = "exec"),
        "data": attr.label_list(allow_files = True),
        "strip_module_prefix": attr.string(),
    },
    toolchains = [LEAN_TOOLCHAIN_TYPE],
)
