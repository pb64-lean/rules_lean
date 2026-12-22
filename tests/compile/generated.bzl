load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//lean:providers.bzl", "LeanGeneratedSourceInfo")

def _generated_sources_impl(ctx):
    # A leading digit needs quoting in Lean imports, but not in artifact paths.
    leaf = ctx.actions.declare_file("Generated/3flag.lean")
    left = ctx.actions.declare_file("Generated/Left.lean")
    right = ctx.actions.declare_file("Generated/Right.lean")
    root = ctx.actions.declare_file("Generated/Root.lean")
    legacy = ctx.actions.declare_file("Generated/Legacy.lean")
    metadata = ctx.actions.declare_file("generated.txt")
    ctx.actions.write(leaf, "module\npublic def generatedLeaf : Nat := 3\n")
    ctx.actions.write(left, "module\npublic import Generated.«3flag»\npublic def generatedLeft : Nat := generatedLeaf + 4\n")
    ctx.actions.write(right, "module\npublic import Generated.«3flag»\npublic def generatedRight : Nat := generatedLeaf + 5\n")
    ctx.actions.write(root, "module\npublic import Generated.Left\npublic import Generated.Right\npublic def generatedRoot : Nat := generatedLeft + generatedRight\n")
    ctx.actions.write(legacy, "import Generated.Root\ndef generatedValue : Nat := generatedRoot + 1\n")
    ctx.actions.write(metadata, "generated modules\n")
    sources = depset([legacy, root, right, left, leaf])
    return [
        DefaultInfo(files = depset([metadata], transitive = [sources])),
        LeanGeneratedSourceInfo(
            lean_srcs = sources,
            module_deps = {
                leaf: [],
                left: [leaf],
                right: [leaf],
                root: [left, right],
                legacy: [root],
            },
        ),
        OutputGroupInfo(lean_srcs = sources),
    ]

generated_sources = rule(implementation = _generated_sources_impl)

def _has_shared_runtime(action):
    return any([file.basename.startswith("libleanshared.") for file in action.inputs.to_list()])

def _generated_actions_test_impl(ctx):
    env = analysistest.begin(ctx)
    # Native consumers (generated_test) can still link these modules.
    default = analysistest.target_under_test(env)[DefaultInfo]
    for outputs in [default.files, default.default_runfiles.files]:
        asserts.false(env, any([f.basename == "libgenerated.a" for f in outputs.to_list()]))
    actions = [action for action in analysistest.target_actions(env) if action.mnemonic == "LeanCompile"]
    asserts.equals(env, 5, len(actions))
    paths = [file.path for action in actions for file in action.outputs.to_list()]
    asserts.true(env, any([path.endswith("/generated.modules/Generated/3flag.lib/Generated/3flag.olean") for path in paths]))
    asserts.false(env, any(["«" in path or "»" in path for path in paths]), "artifact paths must not contain Lean identifier quoting")
    for action in actions:
        outputs = [file.basename for file in action.outputs.to_list()]

        # The launcher alone does not identify the Lean release.
        asserts.true(env, _has_shared_runtime(action))
        inputs = [file.basename for file in action.inputs.to_list()]
        asserts.true(env, "cadical" in inputs, "bv_decide needs the bundled SAT solver")
        for suffix in ["olean", "olean.private", "olean.server", "ilean", "ir", "ir.sig"]:
            asserts.true(env, "Init." + suffix in inputs)
        if "Left.olean" in outputs or "Right.olean" in outputs:
            asserts.true(env, "3flag.olean" in inputs)
            asserts.false(env, "Left.olean" in inputs)
            asserts.false(env, "Right.olean" in inputs)
    native = [action for action in analysistest.target_actions(env) if action.mnemonic == "LeancCompile"]
    asserts.equals(env, 5, len(native))
    for action in native:
        asserts.true(env, _has_shared_runtime(action))
        asserts.true(env, any([f.path.endswith("/lean/lean.h") for f in action.inputs.to_list()]))
    return analysistest.end(env)

generated_actions_test = analysistest.make(_generated_actions_test_impl)

def _emit_actions_test_impl(ctx):
    env = analysistest.begin(ctx)
    default = analysistest.target_under_test(env)[DefaultInfo]
    outputs = ["answer.txt", "copy.txt"]
    asserts.equals(env, outputs, sorted([f.basename for f in default.files.to_list()]))
    actions = analysistest.target_actions(env)
    generators = [a for a in actions if a.mnemonic == "LeanGenerate"]
    asserts.equals(env, 1, len(generators))
    asserts.false(env, any([a.mnemonic == "LeancCompile" for a in actions]))
    files = [f.basename for f in generators[0].outputs.to_list()]
    asserts.true(env, all([out in files for out in outputs]))
    asserts.false(env, any([name.endswith(".c") for name in files]))
    return analysistest.end(env)

emit_actions_test = analysistest.make(_emit_actions_test_impl)
