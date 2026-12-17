"""Focused analysis tests for Lean runtime link selection."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//lean:providers.bzl", "LeanToolchainInfo")
load("//lean:test.bzl", "lean_test")
load(
    "//lean:repositories.bzl",
    "lean_stdlib_source_path",
    "render_portable_runtime_attr",
    "toolchain_required_paths",
)
load(
    "//lean:private/compile.bzl",
    "compile_lean_sources",
    "lean_runtime_inputs",
    "lean_runtime_linkopts",
    "lean_runtime_runfiles",
    "use_lean_static_runtime",
)

_RUNTIME_BASENAMES = ["libleanshared.so", "libleanportable.a"]

def _runtime_link_probe_impl(ctx):
    toolchain = struct(
        lean = ctx.file.lean,
        lean_lib = "lib/lean",
        libleanshared = ctx.file.libleanshared,
        libleanportable = ctx.file.libleanportable if ctx.attr.libleanportable else None,
        toolchain_root = "/opt/lean-runtime-test",
    )
    static_runtime = use_lean_static_runtime(ctx)
    linkopts = lean_runtime_linkopts(toolchain, static_runtime)
    runtime_inputs = lean_runtime_inputs(toolchain, static_runtime)
    executable = ctx.actions.declare_file(ctx.label.name)

    # This models the way the selected runtime is handed to a native link action:
    # the path is an argv entry and the corresponding artifact is an action input.
    ctx.actions.run_shell(
        arguments = [executable.path] + linkopts,
        command = 'touch "$1"',
        inputs = runtime_inputs,
        mnemonic = "LeanRuntimeLinkProbe",
        outputs = [executable],
    )

    return [DefaultInfo(
        files = depset([executable]),
        runfiles = ctx.runfiles(files = lean_runtime_runfiles(toolchain, static_runtime)),
    )]

_runtime_link_probe = rule(
    implementation = _runtime_link_probe_impl,
    attrs = {
        "lean": attr.label(mandatory = True, allow_single_file = True),
        "libleanshared": attr.label(mandatory = True, allow_single_file = True),
        "libleanportable": attr.label(allow_single_file = True),
    },
)

def _link_action(env):
    actions = [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == "LeanRuntimeLinkProbe"
    ]
    asserts.equals(env, 1, len(actions), "expected exactly one runtime link action")
    return actions[0] if actions else None

def _runtime_input_basenames(action):
    return sorted([
        file.basename
        for file in action.inputs.to_list()
        if file.basename in _RUNTIME_BASENAMES
    ])

def _cpp_link_action(env):
    actions = [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == "CppLink"
    ]
    asserts.equals(env, 1, len(actions), "expected exactly one native link action")
    return actions[0] if actions else None

def _args_equal(argv, expected):
    return [arg for arg in argv if arg == expected]

def _portable_args(argv):
    return [arg for arg in argv if arg.endswith("libleanportable.a")]

def _leaf_archive_args(argv):
    return [
        arg
        for arg in argv
        if arg.endswith("libruntime_link_leaf_a.a") or
           arg.endswith("libruntime_link_leaf_b.a")
    ]

def _runfile_basenames(env):
    target = analysistest.target_under_test(env)
    return sorted([
        file.basename
        for file in target[DefaultInfo].default_runfiles.files.to_list()
        if file.basename in _RUNTIME_BASENAMES
    ])

def _shared_runtime_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _link_action(env)
    if action:
        argv = action.argv
        asserts.true(env, "-lleanshared" in argv)
        asserts.true(env, any([arg.startswith("-L") for arg in argv]))
        asserts.true(env, "-Wl,-rpath,/opt/lean-runtime-test/lib/lean" in argv)
        asserts.false(env, any([arg.endswith("libleanportable.a") for arg in argv]))
        asserts.equals(env, ["libleanshared.so"], _runtime_input_basenames(action))
    asserts.equals(env, ["libleanshared.so"], _runfile_basenames(env))
    return analysistest.end(env)

def _static_runtime_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _link_action(env)
    if action:
        argv = action.argv
        portable_args = [arg for arg in argv if arg.endswith("libleanportable.a")]
        asserts.equals(env, 1, len(portable_args))
        portable_index = argv.index(portable_args[0]) if portable_args else -1
        asserts.true(env, portable_index > 0 and argv[portable_index - 1] == "-Wl,--as-needed")
        asserts.true(env, portable_index >= 0 and argv[portable_index + 1] == "-lm")
        asserts.false(env, "-lleanshared" in argv)
        asserts.false(env, any([arg.startswith("-L") for arg in argv]))
        asserts.false(env, any(["rpath" in arg for arg in argv]))
        asserts.equals(env, ["libleanportable.a"], _runtime_input_basenames(action))
    asserts.equals(env, [], _runfile_basenames(env))
    return analysistest.end(env)

_shared_runtime_test = analysistest.make(_shared_runtime_test_impl)
_static_runtime_test = analysistest.make(
    _static_runtime_test_impl,
    config_settings = {
        "//command_line_option:features": ["lean_static_runtime"],
    },
)

def _branched_shared_runtime_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _cpp_link_action(env)
    if action:
        argv = action.argv
        shared_args = _args_equal(argv, "-lleanshared")
        rpath_args = _args_equal(
            argv,
            "-Wl,-rpath,/opt/lean-runtime-test/lib/lean",
        )
        leaf_args = _leaf_archive_args(argv)
        asserts.equals(env, 1, len(shared_args))
        asserts.equals(env, 1, len(rpath_args))
        asserts.equals(env, 0, len(_portable_args(argv)))
        asserts.equals(env, 2, len(leaf_args))
        if shared_args and len(leaf_args) == 2:
            shared_index = argv.index(shared_args[0])
            asserts.true(
                env,
                all([argv.index(arg) < shared_index for arg in leaf_args]),
                "the shared runtime must follow every Lean archive",
            )
        asserts.equals(env, ["libleanshared.so"], _runtime_input_basenames(action))
    return analysistest.end(env)

def _branched_static_runtime_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _cpp_link_action(env)
    if action:
        argv = action.argv
        portable_args = _portable_args(argv)
        leaf_args = _leaf_archive_args(argv)
        asserts.equals(env, 1, len(portable_args))
        asserts.equals(env, 0, len(_args_equal(argv, "-lleanshared")))
        asserts.equals(env, 2, len(leaf_args))
        if portable_args:
            portable_index = argv.index(portable_args[0])
            asserts.true(
                env,
                portable_index > 0 and argv[portable_index - 1] == "-Wl,--as-needed",
            )
            asserts.true(
                env,
                portable_index + 1 < len(argv) and argv[portable_index + 1] == "-lm",
            )
            if len(leaf_args) == 2:
                asserts.true(
                    env,
                    all([argv.index(arg) < portable_index for arg in leaf_args]),
                    "the portable runtime must follow every Lean archive",
                )
        asserts.equals(env, ["libleanportable.a"], _runtime_input_basenames(action))
    return analysistest.end(env)

_branched_shared_runtime_test = analysistest.make(
    _branched_shared_runtime_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
    },
)

_branched_static_runtime_test = analysistest.make(
    _branched_static_runtime_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
        "//command_line_option:features": ["lean_static_runtime"],
    },
)

def _missing_static_runtime_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(
        env,
        "requires the selected Lean toolchain to provide libleanportable",
    )
    return analysistest.end(env)

_missing_static_runtime_test = analysistest.make(
    _missing_static_runtime_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:features": ["lean_static_runtime"],
    },
)

def _archive_tool_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == "LeanArchive"
    ]
    asserts.equals(env, 1, len(actions), "expected exactly one Lean archive action")
    if actions:
        argv = actions[0].argv
        asserts.true(env, len(argv) > 0, "archive action must have an executable")
        if argv:
            asserts.false(
                env,
                argv[0] == "ar",
                "archive action must use the configured C++ toolchain archiver",
            )
    return analysistest.end(env)

_archive_tool_test = analysistest.make(_archive_tool_test_impl)

def _repository_template_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "src/lean", lean_stdlib_source_path())
    required = toolchain_required_paths("so")
    asserts.false(env, "src/lean" in required)
    asserts.equals(env, "", render_portable_runtime_attr(False))
    asserts.equals(
        env,
        '    libleanportable = "lib/lean/libleanportable.a",\n',
        render_portable_runtime_attr(True),
    )
    return unittest.end(env)

_repository_template_test = unittest.make(_repository_template_test_impl)

def _custom_toolchain_test_impl(ctx):
    env = unittest.begin(ctx)
    # A third-party provider predating cadical_files must still be usable.
    toolchain = LeanToolchainInfo(
        lean = ctx.file.lean,
        lean_path = "lib/lean",
        stdlib_files = depset(),
        compiler_libraries = depset(),
    )
    result = compile_lean_sources(ctx, toolchain, ctx.files.srcs, [], ctx.label.name + ".lib", emit_c = False)
    asserts.equals(env, 1, len(result.oleans))
    return unittest.end(env)

_custom_toolchain_test = unittest.make(
    _custom_toolchain_test_impl,
    attrs = {
        "lean": attr.label(allow_single_file = True),
        "srcs": attr.label_list(allow_files = [".lean"]),
    },
)

def _cadical_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [action for action in analysistest.target_actions(env) if action.mnemonic == "LeanCompile"]
    asserts.equals(env, 1, len(actions))
    for action in actions:
        inputs = [file.basename for file in action.inputs.to_list()]
        asserts.true(env, "cadical" in inputs)
        if "libleanshared.so" in inputs:
            for library in ["libc++", "libc++abi", "libunwind"]:
                for suffix in [".so", ".so.1", ".so.1.0"]:
                    asserts.true(env, library + suffix in inputs, "missing CaDiCaL dependency " + library + suffix)
    return analysistest.end(env)

cadical_inputs_test = analysistest.make(_cadical_inputs_test_impl)

def _test_environment_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    runtime = target[RunEnvironmentInfo]
    asserts.equals(env, ctx.attr.expected_root, runtime.environment.get("LEAN_SYSROOT"))
    asserts.equals(env, "kept", runtime.environment.get("CUSTOM_VALUE"))
    asserts.equals(env, ctx.attr.expected_inherited, runtime.inherited_environment)
    return analysistest.end(env)

_test_environment_test = analysistest.make(
    _test_environment_test_impl,
    attrs = {
        "expected_root": attr.string(mandatory = True),
        "expected_inherited": attr.string_list(),
    },
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
    },
)

def runtime_link_test_suite(name):
    probe = name + "_probe"
    missing_probe = name + "_missing_probe"
    _runtime_link_probe(
        name = probe,
        lean = "//lean:private/testdata/lean",
        libleanshared = "//lean:private/testdata/libleanshared.so",
        libleanportable = "//lean:private/testdata/libleanportable.a",
    )
    _runtime_link_probe(
        name = missing_probe,
        lean = "//lean:private/testdata/lean",
        libleanshared = "//lean:private/testdata/libleanshared.so",
    )
    _shared_runtime_test(
        name = name + "_shared_test",
        size = "small",
        target_under_test = ":" + probe,
    )
    _static_runtime_test(
        name = name + "_static_test",
        size = "small",
        target_under_test = ":" + probe,
    )
    _repository_template_test(
        name = name + "_repository_template_test",
        size = "small",
    )
    _custom_toolchain_test(
        name = name + "_custom_toolchain_test",
        size = "small",
        lean = "private/testdata/lean",
        srcs = ["private/testdata/PortableRuntimeSupport.lean"],
    )
    _missing_static_runtime_test(
        name = name + "_missing_static_test",
        size = "small",
        target_under_test = ":" + missing_probe,
    )
    _archive_tool_test(
        name = name + "_archive_tool_test",
        size = "small",
        target_under_test = ":portable_runtime_support",
    )
    _branched_shared_runtime_test(
        name = name + "_branched_shared_cc_test",
        size = "small",
        target_under_test = ":runtime_link_cc_consumer",
    )
    _branched_static_runtime_test(
        name = name + "_branched_static_cc_test",
        size = "small",
        target_under_test = ":runtime_link_cc_consumer",
    )
    for suffix, root, environment, inherited in [
        ("default", "/opt/lean-runtime-test", {"CUSTOM_VALUE": "kept"}, []),
        ("override", "/custom/lean", {"LEAN_SYSROOT": "/custom/lean", "CUSTOM_VALUE": "kept"}, ["LEAN_SYSROOT"]),
    ]:
        target = name + "_environment_" + suffix + "_fixture"
        lean_test(
            name = target,
            srcs = ["private/testdata/PortableRuntimeSmoke.lean"],
            deps = [":runtime_link_leaf_a"],
            env = environment,
            env_inherit = inherited,
            tags = ["manual"],
        )
        _test_environment_test(
            name = name + "_environment_" + suffix + "_test",
            size = "small",
            target_under_test = ":" + target,
            expected_root = root,
            expected_inherited = inherited,
        )
    native.test_suite(
        name = name,
        tests = [
            name + "_shared_test",
            name + "_static_test",
            name + "_repository_template_test",
            name + "_custom_toolchain_test",
            name + "_missing_static_test",
            name + "_archive_tool_test",
            name + "_branched_shared_cc_test",
            name + "_branched_static_cc_test",
            name + "_environment_default_test",
            name + "_environment_override_test",
        ],
    )
