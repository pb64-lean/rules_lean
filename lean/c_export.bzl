# rules_lean/lean/c_export.bzl
"""lean_c_library macro."""

load(":library.bzl", "lean_library")

def lean_c_library(name, srcs, lean_deps = [], deps = [], **kwargs):
    """Invokes lean_library with lean_deps included in deps."""
    lean_library(
        name = name,
        srcs = srcs,
        deps = deps + lean_deps,
        **kwargs
    )
