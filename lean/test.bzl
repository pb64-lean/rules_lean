# rules_lean/lean/test.bzl
"""lean_test rule implementation.

lean_test builds a Lean 4 executable and runs it as a Bazel test, so it works with
`bazel test //pkg:target`. The program's exit code decides the result: 0 means the
test passed, any non-zero exit means it failed.

It accepts the lean_binary attributes. Bazel also provides the standard test
attributes, and this rule adds env / env_inherit to control the test's runtime
environment.
"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "use_cc_toolchain")
load(":binary.bzl", "LEAN_EXECUTABLE_ATTRS", "build_lean_executable")
load(":providers.bzl", "LeanInfo")

def _lean_test_impl(ctx):
    """Implementation of the lean_test rule."""
    result = build_lean_executable(ctx)
    toolchain = ctx.toolchains["@rules_lean//lean:toolchain_type"].lean_toolchain
    environment = {}
    if toolchain.toolchain_root:
        environment["LEAN_SYSROOT"] = toolchain.toolchain_root
    environment.update(ctx.attr.env)
    return [
        DefaultInfo(
            files = depset([result.executable]),
            executable = result.executable,
            runfiles = result.runfiles,
        ),
        result.lean_info,
        # Wire the env / env_inherit attributes into the test's runtime environment.
        RunEnvironmentInfo(
            environment = environment,
            inherited_environment = ctx.attr.env_inherit,
        ),
    ]

lean_test = rule(
    implementation = _lean_test_impl,
    doc = """Builds a Lean 4 executable and runs it as a Bazel test.

    The compiled program is executed by `bazel test`; exit code 0 means pass and
    any non-zero exit code means fail. Write assertions in Lean and call
    `IO.Process.exit 1` (or throw) to fail.

    Example:
        lean_test(
            name = "mylib_test",
            srcs = ["MyLibTest.lean"],
            deps = [":mylib"],
        )

        # bazel test //pkg:mylib_test
    """,
    attrs = LEAN_EXECUTABLE_ATTRS | {
        "env": attr.string_dict(
            doc = "Environment variables to set when the test is executed.",
        ),
        "env_inherit": attr.string_list(
            doc = "Environment variables to inherit from the external environment.",
        ),
    },
    test = True,
    fragments = ["cpp"],
    toolchains = ["@rules_lean//lean:toolchain_type"] + use_cc_toolchain(),
    provides = [DefaultInfo, LeanInfo],
)
