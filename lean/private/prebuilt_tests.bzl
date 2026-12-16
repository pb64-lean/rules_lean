"""Analysis tests for lean_prebuilt_lake_library."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//lean:prebuilt.bzl", "lean_prebuilt_lake_library")
load("//lean:providers.bzl", "LeanInfo")

def _prebuilt_cache_fixture_impl(ctx):
    olean = ctx.actions.declare_file(ctx.label.name + ".cache/lean/Fixture.olean")
    sidecar = ctx.actions.declare_file(ctx.label.name + ".cache/lean/Fixture.olean.private")
    ir_signature = ctx.actions.declare_file(ctx.label.name + ".cache/lean/Fixture.ir.sig")
    trace = ctx.actions.declare_file(ctx.label.name + ".cache/lean/Fixture.trace")
    hash_file = ctx.actions.declare_file(ctx.label.name + ".cache/lean/Fixture.olean.hash")
    ctx.actions.write(olean, "analysis fixture\n")
    ctx.actions.write(sidecar, "analysis fixture\n")
    ctx.actions.write(ir_signature, "IR signature fixture\n")
    ctx.actions.write(trace, "Lake metadata\n")
    ctx.actions.write(hash_file, "Lake metadata\n")
    return [DefaultInfo(files = depset([olean, sidecar, ir_signature, trace, hash_file]))]

_prebuilt_cache_fixture = rule(implementation = _prebuilt_cache_fixture_impl)

def _prebuilt_native_fixture_impl(ctx):
    source = ctx.actions.declare_file(ctx.label.name + ".cache/ir/Fixture.c")
    ctx.actions.write(
        source,
        "#include <lean/lean.h>\nlean_object *lean_fixture(void) { return lean_box(0); }\n",
    )
    return [DefaultInfo(files = depset([source]))]

_prebuilt_native_fixture = rule(implementation = _prebuilt_native_fixture_impl)

def _prebuilt_marker_fixture_impl(ctx):
    marker = ctx.actions.declare_file(ctx.label.name + ".cache/marker")
    ctx.actions.write(marker, "not an olean\n")
    return [DefaultInfo(files = depset([marker]))]

_prebuilt_marker_fixture = rule(implementation = _prebuilt_marker_fixture_impl)

def _prebuilt_duplicate_fixture_impl(ctx):
    first = ctx.actions.declare_file(ctx.label.name + ".first/Fixture.olean")
    second = ctx.actions.declare_file(ctx.label.name + ".second/Fixture.olean")
    ctx.actions.write(first, "analysis fixture\n")
    ctx.actions.write(second, "analysis fixture\n")
    return [DefaultInfo(files = depset([first, second]))]

_prebuilt_duplicate_fixture = rule(implementation = _prebuilt_duplicate_fixture_impl)

def _actions_with_mnemonic(env, mnemonic):
    return [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == mnemonic
    ]

def _as_list(value):
    return value.to_list() if type(value) == "depset" else value

def _static_libraries(target):
    libraries = []
    for linker_input in _as_list(target[CcInfo].linking_context.linker_inputs):
        for library in _as_list(linker_input.libraries):
            if library.static_library:
                libraries.append(library.static_library)
    return libraries

def _link_flags(target):
    flags = []
    for linker_input in _as_list(target[CcInfo].linking_context.linker_inputs):
        flags.extend(_as_list(linker_input.user_link_flags))
    return flags

def _prebuilt_provider_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    lean_info = target[LeanInfo]

    import_dirs = lean_info.transitive_import_dirs.to_list()
    asserts.equals(env, 1, len(import_dirs), "one marker parent should produce one import tree")
    if import_dirs:
        asserts.true(env, import_dirs[0].is_directory, "the LEAN_PATH entry must be a TreeArtifact")
    asserts.equals(env, 0, len(lean_info.transitive_oleans.to_list()))
    asserts.equals(env, ["Fixture.c"], [file.basename for file in lean_info.c_files.to_list()])
    asserts.equals(env, 1, len(_actions_with_mnemonic(env, "LeanPrebuiltImports")))
    for action in _actions_with_mnemonic(env, "LeanPrebuiltImports"):
        basenames = [file.basename for file in action.inputs.to_list()]
        asserts.true(env, "Fixture.olean" in basenames)
        asserts.true(env, "Fixture.olean.private" in basenames)
        asserts.true(env, "Fixture.ir.sig" in basenames)
        asserts.false(env, "Fixture.trace" in basenames)
        asserts.false(env, "Fixture.olean.hash" in basenames)
    native = _actions_with_mnemonic(env, "LeanPrebuiltCCompile")
    asserts.equals(env, 1, len(native))
    for action in native:
        inputs = [file.basename for file in action.inputs.to_list()]
        asserts.true(env, "libleanshared.so" in inputs)
        asserts.true(env, "lean.h" in inputs)
    asserts.equals(env, 1, len(_actions_with_mnemonic(env, "CppArchive")))

    static_libraries = _static_libraries(target)
    asserts.equals(env, 1, len(static_libraries), "CcInfo should carry the native archive")
    default_files = target[DefaultInfo].files.to_list()
    if static_libraries:
        asserts.false(
            env,
            static_libraries[0] in default_files,
            "the native archive must remain lazy by staying out of DefaultInfo",
        )
    asserts.true(env, "-Wl,--prebuilt-probe" in _link_flags(target))

    native_outputs = target[OutputGroupInfo].native.to_list()
    asserts.equals(env, 2, len(native_outputs), "the native output group should contain one object and one archive")
    return analysistest.end(env)

_prebuilt_provider_test = analysistest.make(
    _prebuilt_provider_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
    },
)

def _prebuilt_import_only_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, 0, len(_actions_with_mnemonic(env, "LeanPrebuiltCCompile")))
    asserts.equals(env, 0, len(_actions_with_mnemonic(env, "LeanArchive")))
    asserts.equals(env, 0, len(_static_libraries(target)))
    asserts.equals(env, 1, len(target[LeanInfo].transitive_import_dirs.to_list()))
    return analysistest.end(env)

_prebuilt_import_only_test = analysistest.make(
    _prebuilt_import_only_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
    },
)

def _prebuilt_version_mismatch_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "prebuilt cache requires Lean incompatible-version")
    return analysistest.end(env)

_prebuilt_version_mismatch_test = analysistest.make(
    _prebuilt_version_mismatch_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
    },
)

def _prebuilt_marker_only_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "has no .olean artifacts in srcs")
    return analysistest.end(env)

_prebuilt_marker_only_test = analysistest.make(
    _prebuilt_marker_only_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
    },
)

def _prebuilt_duplicate_module_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "prebuilt import roots provide duplicate module Fixture")
    return analysistest.end(env)

_prebuilt_duplicate_module_test = analysistest.make(
    _prebuilt_duplicate_module_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
    },
)

def prebuilt_test_suite(name):
    cache = name + "_cache"
    native_fixture = name + "_native"
    library = name + "_library"
    import_only = name + "_import_only"
    mismatch = name + "_mismatch"
    marker_fixture = name + "_marker_fixture"
    marker_only = name + "_marker_only"
    duplicate_fixture = name + "_duplicate_fixture"
    duplicate = name + "_duplicate"

    _prebuilt_cache_fixture(
        name = cache,
        testonly = True,
    )
    _prebuilt_native_fixture(
        name = native_fixture,
        testonly = True,
    )
    _prebuilt_marker_fixture(
        name = marker_fixture,
        testonly = True,
    )
    _prebuilt_duplicate_fixture(
        name = duplicate_fixture,
        testonly = True,
    )
    lean_prebuilt_lake_library(
        name = library,
        testonly = True,
        tags = ["manual"],
        srcs = [":" + cache, ":" + native_fixture],
        import_roots = [":" + cache],
        native_srcs = [":" + native_fixture],
        expected_lean_version = "runtime-link-test",
        linkopts = ["-Wl,--prebuilt-probe"],
    )
    lean_prebuilt_lake_library(
        name = import_only,
        testonly = True,
        tags = ["manual"],
        srcs = [":" + cache],
        import_roots = [":" + cache],
        expected_lean_version = "runtime-link-test",
    )
    lean_prebuilt_lake_library(
        name = mismatch,
        testonly = True,
        tags = ["manual"],
        srcs = [":" + cache],
        import_roots = [":" + cache],
        expected_lean_version = "incompatible-version",
    )
    lean_prebuilt_lake_library(
        name = marker_only,
        testonly = True,
        tags = ["manual"],
        srcs = [":" + marker_fixture],
        import_roots = [":" + marker_fixture],
        expected_lean_version = "runtime-link-test",
    )
    lean_prebuilt_lake_library(
        name = duplicate,
        testonly = True,
        tags = ["manual"],
        srcs = [":" + duplicate_fixture],
        import_roots = [":" + duplicate_fixture],
        expected_lean_version = "runtime-link-test",
    )

    provider_test = name + "_provider_test"
    import_only_test = name + "_import_only_test"
    mismatch_test = name + "_version_mismatch_test"
    marker_only_test = name + "_marker_only_test"
    duplicate_test = name + "_duplicate_module_test"
    _prebuilt_provider_test(
        name = provider_test,
        size = "small",
        target_under_test = ":" + library,
    )
    _prebuilt_import_only_test(
        name = import_only_test,
        size = "small",
        target_under_test = ":" + import_only,
    )
    _prebuilt_version_mismatch_test(
        name = mismatch_test,
        size = "small",
        target_under_test = ":" + mismatch,
    )
    _prebuilt_marker_only_test(
        name = marker_only_test,
        size = "small",
        target_under_test = ":" + marker_only,
    )
    _prebuilt_duplicate_module_test(
        name = duplicate_test,
        size = "small",
        target_under_test = ":" + duplicate,
    )
    native.test_suite(
        name = name,
        tests = [
            provider_test,
            import_only_test,
            mismatch_test,
            marker_only_test,
            duplicate_test,
        ],
    )
