"""Analysis failures must be exercised before a Lean audit can be generated."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//lean:defs.bzl", "LeanInfo", "lean_assurance_test")

def _forward_impl(ctx):
    # Both edges use attributes outside the source-collecting aspect.
    return [
        ctx.attr.modules[LeanInfo],
        cc_common.merge_cc_infos(cc_infos = [ctx.attr.modules[CcInfo], ctx.attr.lib[CcInfo]]),
    ]

_forward = rule(
    implementation = _forward_impl,
    attrs = {
        "modules": attr.label(providers = [LeanInfo, CcInfo]),
        "lib": attr.label(providers = [CcInfo]),
    },
)

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected)
    return analysistest.end(env)

_failure_test = analysistest.make(
    _failure_test_impl,
    expect_failure = True,
    attrs = {"expected": attr.string(mandatory = True)},
)

def _policy(name, dep = ":demo", audited = ["Demo"], unaudited = [], native = [], error = None, theorems = [], types = {}):
    lean_assurance_test(
        name = name,
        size = "small",
        deps = [dep],
        policy_mode = "exact",
        principal_theorems = theorems,
        principal_theorem_types = types,
        allowed_axioms = ["propext", "Classical.choice", "Quot.sound"],
        module_prefixes = audited,
        unaudited_module_prefixes = unaudited,
        expected_unsafe_constants = [],
        expected_partial_definitions = ["churn"],
        expected_opaque_constants = [],
        expected_implemented_by = {},
        expected_extern_declarations = {},
        expected_native_targets = native,
        tags = ["manual"] if error else [],
    )
    if error:
        _failure_test(
            name = name + "_test",
            size = "small",
            target_under_test = ":" + name + "_assurance_main",
            expected = error,
        )

def assurance_analysis_tests():
    double_add = "∀ (m n : Nat), double (m + n) = double m + double n"
    _forward(name = "forwarded", modules = ":demo", lib = ":hidden")
    _policy(
        "hidden_native",
        dep = ":forwarded",
        error = 'native target inventory mismatch; missing=[] unexpected=["//lean/assurance/testdata:hidden"]',
    )
    _policy(
        "declared_native_test",
        dep = ":forwarded",
        native = ["//lean/assurance/testdata:hidden"],
        unaudited = ["«Demo.Other»", "Ω₂"],
        theorems = ["double_add"],
        types = {"«double_add»": double_add},
    )
    _policy("bad_prefix", unaudited = ["Vendor.*"], error = "invalid module prefix 'Vendor.*'")
    _policy("bad_unicode_prefix", audited = ["Vendor.＊"], error = "invalid module prefix 'Vendor.＊'")
    _policy("empty_prefix", audited = [""], error = "invalid module prefix ''")
    _policy("quoted_overlap", unaudited = ["«Demo».Extra"], error = "unaudited_module_prefixes overlap")
    _policy("inferred_overlap", audited = [], unaudited = ["Demo"], error = "unaudited_module_prefixes overlap")
    _policy("invalid_theorem", theorems = ["Demo..broken"], error = "invalid theorem name 'Demo..broken'")
    _policy(
        "duplicate_theorem",
        theorems = ["double_add", "«double_add»"],
        types = {"double_add": double_add, "«double_add»": "_"},
        error = "duplicate theorem name '«double_add»' in principal_theorems",
    )
    _policy(
        "duplicate_theorem_type",
        theorems = ["double_add"],
        types = {"double_add": double_add, "«double_add»": "_"},
        error = "duplicate theorem name '«double_add»' in principal_theorem_types",
    )
