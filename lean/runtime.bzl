"""C/C++ integration with the active Lean runtime."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

_LEAN_TOOLCHAIN_TYPE = "@rules_lean//lean:toolchain_type"

def _toolchain_root(toolchain):
    """Return the execroot-visible directory containing the Lean toolchain."""
    lean_path = toolchain.lean.path
    if "/bin/lean" in lean_path:
        return lean_path.rsplit("/bin/lean", 1)[0]
    return lean_path.rsplit("/", 1)[0]

def _lean_runtime_headers_impl(ctx):
    toolchain = ctx.toolchains[_LEAN_TOOLCHAIN_TYPE].lean_toolchain
    return [
        CcInfo(
            compilation_context = cc_common.create_compilation_context(
                headers = depset(toolchain.runtime_headers),
                includes = depset([
                    _toolchain_root(toolchain) + "/" + toolchain.lean_include,
                ]),
            ),
        ),
    ]

lean_runtime_headers = rule(
    implementation = _lean_runtime_headers_impl,
    doc = "Exposes the active Lean toolchain's runtime headers as CcInfo for FFI libraries.",
    toolchains = [_LEAN_TOOLCHAIN_TYPE],
    provides = [CcInfo],
)
