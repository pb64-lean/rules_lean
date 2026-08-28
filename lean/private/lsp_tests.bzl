"""Analysis coverage for lean_lsp_server's declared runtime closure."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//lean:providers.bzl", "LeanInfo")

_EXPECTED_SUFFIXES = [
    "runtime_tool.sh",
    "libleanshared.so",
    "lsp_smoke_dependency.lib/LspDependency.lean",
    "lsp_smoke_dependency.lib/LspDependency.olean",
    "lsp_smoke_dependency.lib/LspDependency.ilean",
    "lsp_smoke_dependency.lib/LspDependency.ir",
    "lsp_smoke_dependency.lib/LspDependency.olean.private",
    "lsp_smoke_dependency.lib/LspDependency.olean.server",
    "lsp_import_fixture.import",
]

def _lsp_import_test_fixture_impl(ctx):
    import_dir = ctx.actions.declare_directory(ctx.label.name + ".import")
    ctx.actions.run_shell(
        arguments = [import_dir.path],
        command = 'mkdir -p "$1"; : > "$1/.fixture"',
        outputs = [import_dir],
        mnemonic = "LeanLspImportFixture",
    )
    return [
        DefaultInfo(
            files = depset([import_dir]),
            runfiles = ctx.runfiles(files = [import_dir]),
        ),
        LeanInfo(
            olean_files = depset(),
            ilean_files = depset(),
            source_files = depset(),
            c_files = depset(),
            o_files = depset(),
            transitive_oleans = depset(),
            transitive_ileans = depset(),
            transitive_sources = depset(),
            transitive_module_data = depset(),
            transitive_c_files = depset(),
            transitive_o_files = depset(),
            module_names = [],
            lean_path_entries = depset(),
            transitive_import_dirs = depset([import_dir]),
        ),
    ]

lsp_import_test_fixture = rule(
    implementation = _lsp_import_test_fixture_impl,
)

def _has_suffix(paths, suffix):
    return any([path.endswith(suffix) for path in paths])

def _lsp_runfiles_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    executable = target[DefaultInfo].files_to_run.executable
    asserts.equals(env, "lsp_smoke_server", executable.basename)

    paths = [
        file.short_path
        for file in target[DefaultInfo].default_runfiles.files.to_list()
    ]
    for suffix in _EXPECTED_SUFFIXES:
        asserts.true(
            env,
            _has_suffix(paths, suffix),
            "language-server runfiles must contain " + suffix,
        )
    return analysistest.end(env)

_lsp_runfiles_test = analysistest.make(
    _lsp_runfiles_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": ["//lean:runtime_link_test_toolchain"],
    },
)

def lsp_test_suite(name):
    analysis_test = name + "_runfiles_test"
    _lsp_runfiles_test(
        name = analysis_test,
        size = "small",
        target_under_test = "//lean:lsp_smoke_server",
    )
    native.test_suite(
        name = name,
        tests = [analysis_test],
    )
