# rules_lean/lean/assurance.bzl
"""lean_assurance_test macro implementation.

lean_assurance_test audits compiled Lean 4 libraries for proof holes
(`sorry`), axioms, and trust-boundary surface (`unsafe`, `@[extern]`,
`opaque`, `partial`), with policy-driven failure.

The macro generates a Main module that imports the audited libraries plus
the assurance driver (//lean/assurance) and elaborates
`run_assurance% "<json config>"`. The audit runs at *compile* time against
the full Lean Environment: policy violations fail elaboration (the test
target is red at build), while a passing audit embeds the report as a
string constant that the test binary prints (visible with --test_output).
"""

load(":providers.bzl", "LeanInfo")
load(":test.bzl", "lean_test")

# Axioms the Lean 4 standard library itself relies on; the default policy.
DEFAULT_ALLOWED_AXIOMS = [
    "propext",
    "Classical.choice",
    "Quot.sound",
]

def _sanitize_module_name(name):
    """Turn a Bazel target name into a valid Lean module identifier."""
    sanitized = name.replace("-", "_").replace(".", "_")
    if sanitized[0].isdigit():
        sanitized = "M" + sanitized
    return sanitized

def _lean_assurance_main_impl(ctx):
    """Generate the Main module that drives the compile-time audit."""
    modules = []
    for dep in ctx.attr.deps:
        for module in dep[LeanInfo].module_names:
            if module not in modules:
                modules.append(module)
    if not modules:
        fail("lean_assurance_test '%s': deps provide no Lean modules" % ctx.label)

    # By default the audited scope is exactly the direct deps' modules.
    prefixes = ctx.attr.module_prefixes if ctx.attr.module_prefixes else modules

    config = json.encode(struct(
        target = ctx.attr.target_label,
        principal_theorems = ctx.attr.principal_theorems,
        allowed_axioms = ctx.attr.allowed_axioms,
        allowed_extern_modules = ctx.attr.allowed_extern_modules,
        module_prefixes = prefixes,
        fail_on_unsafe = ctx.attr.fail_on_unsafe,
    ))

    # Embed the JSON as a Lean string literal.
    escaped = config.replace("\\", "\\\\").replace('"', '\\"')

    content = "\n".join(
        ["import " + module for module in modules] + [
            "import RulesLean.Assurance",
            "",
            "/-- Assurance report computed at compile time by `run_assurance%`. -/",
            'def assuranceReport : String := run_assurance% "' + escaped + '"',
            "",
            "def main : IO Unit := IO.println assuranceReport",
            "",
        ],
    )

    main = ctx.actions.declare_file(_sanitize_module_name(ctx.label.name) + ".lean")
    ctx.actions.write(output = main, content = content)
    return [DefaultInfo(files = depset([main]))]

_lean_assurance_main = rule(
    implementation = _lean_assurance_main_impl,
    doc = "Generates the audit-driver Main.lean for lean_assurance_test.",
    attrs = {
        "deps": attr.label_list(
            doc = "Lean libraries whose modules are imported and audited.",
            providers = [LeanInfo],
            mandatory = True,
        ),
        "principal_theorems": attr.string_list(
            doc = "Fully qualified theorem names to certify.",
        ),
        "allowed_axioms": attr.string_list(
            doc = "Axioms tolerated in dependency closures.",
        ),
        "allowed_extern_modules": attr.string_list(
            doc = "Module-name prefixes allowed to contain @[extern] constants.",
        ),
        "module_prefixes": attr.string_list(
            doc = "Module-name prefixes to scan; defaults to the deps' modules.",
        ),
        "fail_on_unsafe": attr.bool(
            doc = "Whether unsafe constants are violations rather than report entries.",
            default = False,
        ),
        "target_label": attr.string(
            doc = "Label of the assurance test, used in the report header.",
        ),
    },
)

def lean_assurance_test(
        name,
        deps,
        principal_theorems = [],
        allowed_axioms = DEFAULT_ALLOWED_AXIOMS,
        allowed_extern_modules = [],
        module_prefixes = [],
        fail_on_unsafe = False,
        tags = [],
        visibility = None,
        **kwargs):
    """Audits compiled Lean libraries for proof holes and trust surface.

    The audit runs while the generated test binary is compiled, so policy
    violations fail the build of the test target. A passing run prints a
    human-readable summary plus a JSON block (see --test_output=all).

    Checks:
      * Each principal theorem exists, is a theorem, and its axiom
        dependency closure stays within allowed_axioms.
      * Environment-wide, over every module matching module_prefixes
        (default: the direct deps' modules): constants depending on
        `sorryAx` fail; axioms declared outside allowed_axioms fail;
        dependencies on disallowed axioms fail; `@[extern]` constants fail
        unless their module is covered by allowed_extern_modules; `unsafe`
        constants fail only when fail_on_unsafe is set; `opaque` constants
        and `partial` definitions are reported.

    Example:
        lean_assurance_test(
            name = "mylib_assurance",
            deps = [":mylib"],
            principal_theorems = ["MyLib.main_theorem"],
        )

    Args:
        name: Test target name.
        deps: Lean libraries to audit (their modules are imported).
        principal_theorems: Fully qualified theorem names to certify.
        allowed_axioms: Axioms tolerated in dependency closures. `sorryAx`
            is never allowed, even if listed.
        allowed_extern_modules: Module-name prefixes allowed to contain
            @[extern] constants.
        module_prefixes: Module-name prefixes restricting the scan;
            defaults to the modules of the direct deps.
        fail_on_unsafe: Treat `unsafe` constants as violations.
        tags: Forwarded to the generated targets.
        visibility: Forwarded to the test target.
        **kwargs: Additional lean_test attributes (size, timeout, env, ...).
    """
    main_name = name + "_assurance_main"
    _lean_assurance_main(
        name = main_name,
        deps = deps,
        principal_theorems = principal_theorems,
        allowed_axioms = allowed_axioms,
        allowed_extern_modules = allowed_extern_modules,
        module_prefixes = module_prefixes,
        fail_on_unsafe = fail_on_unsafe,
        target_label = "//%s:%s" % (native.package_name(), name),
        tags = tags,
        visibility = ["//visibility:private"],
    )
    lean_test(
        name = name,
        srcs = [":" + main_name],
        deps = deps + [Label("//lean/assurance")],
        # Module names for the generated source are package-relative, so the
        # driver Main's module name is just the (sanitized) target name.
        strip_module_prefix = native.package_name(),
        tags = tags,
        visibility = visibility,
        **kwargs
    )
