"""Compile-time assurance auditing for Lean libraries.

The legacy policy is deprecated: it must be requested explicitly and warns at
load time. Exact policy is an explicit imported-environment partition: theorem
statements and every reported trust-boundary inventory must match the BUILD
declaration in both directions, and the imported environment must be
partitioned between audited, declared-unaudited, and toolchain modules.
"""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(":private/compile.bzl", "module_name_components")
load(":providers.bzl", "LeanAssuranceInfo", "LeanInfo", "LeanNativeClosureInfo")
load(":test.bzl", "lean_test")

DEFAULT_ALLOWED_AXIOMS = [
    "propext",
    "Classical.choice",
    "Quot.sound",
]

def _sanitize_module_name(name):
    sanitized = name.replace("-", "_").replace(".", "_")
    if sanitized[0].isdigit():
        sanitized = "M" + sanitized
    return sanitized

def _normalize_label(label):
    value = str(label)
    # Bazel renders canonical external labels with two at-signs.  The policy
    # format uses one stable leading at-sign for both WORKSPACE and Bzlmod.
    if value.startswith("@@//"):
        return value[2:]
    return value[1:] if value.startswith("@@") else value

def _as_list(value):
    return value.to_list() if type(value) == "depset" else value

def _link_artifacts(linker_input):
    artifacts = list(_as_list(linker_input.additional_inputs))
    for library in _as_list(linker_input.libraries):
        for field in ["static_library", "pic_static_library", "dynamic_library", "interface_library"]:
            artifact = getattr(library, field, None)
            if artifact:
                artifacts.append(artifact)
    return artifacts

def _native_closure_aspect_impl(target, ctx):
    transitive_targets = []
    transitive_sources = []
    transitive_links = []
    for attr_name in ["deps", "implementation_deps", "exports"]:
        if not hasattr(ctx.rule.attr, attr_name):
            continue
        values = getattr(ctx.rule.attr, attr_name)
        if type(values) != "list":
            values = [values]
        for dep in values:
            if LeanNativeClosureInfo in dep:
                info = dep[LeanNativeClosureInfo]
                transitive_targets.append(info.targets)
                transitive_sources.append(info.sources)
                transitive_links.append(info.link_artifacts)

    direct_targets = []
    direct_sources = []
    direct_links = []
    # Ordinary lean_library targets synthesize CcInfo for their own object
    # files.  Those are not a foreign boundary.  A Lake package deliberately
    # has no module_names, though, and its archive is a native dependency.
    is_lean_output = LeanInfo in target and target[LeanInfo].module_names
    if CcInfo in target and not is_lean_output:
        direct_targets.append(_normalize_label(target.label))
        for attr_name in ["srcs", "hdrs", "textual_hdrs"]:
            if hasattr(ctx.rule.files, attr_name):
                direct_sources.extend([f.path for f in getattr(ctx.rule.files, attr_name)])
        cc = target[CcInfo]
        direct_sources.extend([f.path for f in _as_list(cc.compilation_context.headers)])
        for linker_input in _as_list(cc.linking_context.linker_inputs):
            if linker_input.owner == target.label:
                direct_links.extend([f.path for f in _link_artifacts(linker_input)])

    return [LeanNativeClosureInfo(
        targets = depset(direct_targets, transitive = transitive_targets),
        sources = depset(direct_sources, transitive = transitive_sources),
        link_artifacts = depset(direct_links, transitive = transitive_links),
    )]

_native_closure_aspect = aspect(
    implementation = _native_closure_aspect_impl,
    attr_aspects = ["deps", "implementation_deps", "exports"],
    provides = [LeanNativeClosureInfo],
)

def _lean_assurance_main_impl(ctx):
    modules = []
    native_targets_transitive = []
    native_sources_transitive = []
    native_links_transitive = []
    for dep in ctx.attr.deps:
        for module in dep[LeanInfo].module_names:
            if module not in modules:
                modules.append(module)
        if LeanNativeClosureInfo in dep:
            native = dep[LeanNativeClosureInfo]
            native_targets_transitive.append(native.targets)
            native_sources_transitive.append(native.sources)
            native_links_transitive.append(native.link_artifacts)
    if not modules:
        fail("lean_assurance_test '%s': deps provide no Lean modules" % ctx.label)

    # The aspect also records header-only targets and sources. A forwarding
    # rule can merge CcInfo through any attribute, so independently inspect
    # the actual link closure, even on targets that provide LeanInfo.
    toolchain = ctx.toolchains["@rules_lean//lean:toolchain_type"].lean_toolchain
    runtime_inputs = [
        linker_input
        for runtime in [toolchain.shared_runtime_cc_info, toolchain.static_runtime_cc_info]
        if runtime
        for linker_input in _as_list(runtime.linking_context.linker_inputs)
    ]
    owners = []
    artifacts = []
    for dep in ctx.attr.deps:
        if CcInfo not in dep:
            continue
        archives = {f: True for f in getattr(dep[LeanInfo], "lean_archives", depset()).to_list()}
        for linker_input in _as_list(dep[CcInfo].linking_context.linker_inputs):
            if linker_input in runtime_inputs:
                continue
            files = _link_artifacts(linker_input)
            if (len(_as_list(linker_input.libraries)) == 1 and
                len(files) == 1 and files[0] in archives and files[0].owner == linker_input.owner and
                not _as_list(linker_input.user_link_flags) and not _as_list(linker_input.additional_inputs)):
                continue
            owners.append(_normalize_label(linker_input.owner))
            artifacts.extend([f.path for f in files])

    native_targets = sorted(depset(owners, transitive = native_targets_transitive).to_list())
    native_sources = sorted(depset(transitive = native_sources_transitive).to_list())
    native_links = sorted(depset(artifacts, transitive = native_links_transitive).to_list())
    if ctx.attr.policy_mode == "exact":
        expected_native = sorted(ctx.attr.expected_native_targets)
        if native_targets != expected_native:
            missing = [x for x in expected_native if x not in native_targets]
            unexpected = [x for x in native_targets if x not in expected_native]
            fail("lean_assurance_test '%s': native target inventory mismatch; missing=%s unexpected=%s" %
                 (ctx.label, missing, unexpected))

    principals = _parse_names(ctx.attr.principal_theorems, "principal_theorems", "theorem name")
    if ctx.attr.policy_mode == "exact":
        types = _parse_names(ctx.attr.principal_theorem_types.keys(), "principal_theorem_types", "theorem name")
        if sorted(principals.keys()) != sorted(types.keys()):
            fail("principal_theorem_types keys must exactly match principal_theorems")

    prefixes = ctx.attr.module_prefixes if ctx.attr.module_prefixes else modules
    audited = _parse_names(prefixes, "module_prefixes")
    unaudited = _parse_names(ctx.attr.unaudited_module_prefixes, "unaudited_module_prefixes")
    _parse_names(ctx.attr.allowed_extern_modules, "allowed_extern_modules")
    for a in audited:
        for b in unaudited:
            if a[:len(b)] == b or b[:len(a)] == a:
                fail("lean_assurance_test '%s': module_prefixes and unaudited_module_prefixes overlap: %s / %s" %
                     (ctx.label, audited[a], unaudited[b]))
    config = json.encode(struct(
        target = ctx.attr.target_label,
        policy_mode = ctx.attr.policy_mode,
        principal_theorems = ctx.attr.principal_theorems,
        principal_theorem_types = ctx.attr.principal_theorem_types,
        allowed_axioms = ctx.attr.allowed_axioms,
        allowed_extern_modules = ctx.attr.allowed_extern_modules,
        module_prefixes = prefixes,
        unaudited_module_prefixes = ctx.attr.unaudited_module_prefixes,
        fail_on_unsafe = ctx.attr.fail_on_unsafe,
        expected_unsafe_constants = ctx.attr.expected_unsafe_constants,
        expected_partial_definitions = ctx.attr.expected_partial_definitions,
        expected_opaque_constants = ctx.attr.expected_opaque_constants,
        expected_implemented_by = ctx.attr.expected_implemented_by,
        expected_extern_declarations = ctx.attr.expected_extern_declarations,
        expected_native_targets = ctx.attr.expected_native_targets,
        actual_native_targets = native_targets,
        native_sources = native_sources,
        native_link_artifacts = native_links,
    ))
    escaped = config.replace("\\", "\\\\").replace('"', '\\"')
    expected_failure = ctx.attr.testonly_expected_failure
    expected_failure_escaped = expected_failure.replace("\\", "\\\\").replace('"', '\\"')
    audit_term = ('run_assurance% "' + escaped + '"' if not expected_failure else
                  'run_assurance_failure% "' + escaped + '" "' + expected_failure_escaped + '"')
    content = "\n".join(
        ["import " + module for module in modules] + [
            "import RulesLean.Assurance",
            "",
            "/-- Assurance report computed at compile time by `run_assurance%`. -/",
            'def assuranceReport : String := ' + audit_term,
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
    toolchains = ["@rules_lean//lean:toolchain_type"],
    attrs = {
        "deps": attr.label_list(
            providers = [LeanInfo],
            mandatory = True,
            aspects = [_native_closure_aspect],
        ),
        "policy_mode": attr.string(values = ["legacy", "exact"], mandatory = True),
        "principal_theorems": attr.string_list(),
        "principal_theorem_types": attr.string_dict(),
        "allowed_axioms": attr.string_list(),
        "allowed_extern_modules": attr.string_list(),
        "module_prefixes": attr.string_list(),
        "unaudited_module_prefixes": attr.string_list(),
        "fail_on_unsafe": attr.bool(),
        "expected_unsafe_constants": attr.string_list(),
        "expected_partial_definitions": attr.string_list(),
        "expected_opaque_constants": attr.string_list(),
        "expected_implemented_by": attr.string_dict(),
        "expected_extern_declarations": attr.string_dict(),
        "expected_native_targets": attr.string_list(),
        "target_label": attr.string(),
        "testonly_expected_failure": attr.string(),
    },
)

def _assurance_manifest_impl(ctx):
    text_out = ctx.actions.declare_file(ctx.attr.basename + ".assurance.txt")
    json_out = ctx.actions.declare_file(ctx.attr.basename + ".assurance.json")
    executable = ctx.executable.audit
    ctx.actions.run_shell(
        inputs = ctx.attr.audit[DefaultInfo].default_runfiles.files,
        tools = [executable],
        outputs = [text_out, json_out],
        command = '''set -eu
"{audit}" > "{text}"
awk 'seen {{ print }} /^--- JSON ---$/ {{ seen=1 }}' "{text}" > "{json}"
test -s "{json}"
'''.format(audit = executable.path, text = text_out.path, json = json_out.path),
        mnemonic = "LeanAssuranceManifest",
        progress_message = "Writing assurance manifest for %s" % ctx.label,
    )
    return [
        DefaultInfo(files = depset([text_out, json_out])),
        LeanAssuranceInfo(text = text_out, json = json_out),
    ]

_assurance_manifest = rule(
    implementation = _assurance_manifest_impl,
    attrs = {
        "audit": attr.label(executable = True, cfg = "exec", mandatory = True),
        "basename": attr.string(mandatory = True),
    },
)

def _duplicates(values):
    seen = {}
    duplicates = []
    for value in values:
        if value in seen and value not in duplicates:
            duplicates.append(value)
        seen[value] = True
    return sorted(duplicates)

def _require_explicit(name, value):
    if value == None:
        fail("lean_assurance_test exact policy requires explicit `%s`" % name)

def _parse_names(values, field, kind = "module prefix"):
    # Quoting affects spelling, not identity. «A».B and A.«B» denote
    # the same name, whereas «A.B» is a single, distinct component.
    names = {}
    for value in values:
        name = tuple(module_name_components(value, kind))
        if name in names:
            fail("duplicate %s '%s' in %s" % (kind, value, field))
        names[name] = value
    return names

def lean_assurance_test(
        name,
        deps,
        policy_mode = None,
        principal_theorems = None,
        principal_theorem_types = None,
        allowed_axioms = None,
        allowed_extern_modules = None,
        module_prefixes = None,
        unaudited_module_prefixes = None,
        fail_on_unsafe = None,
        expected_unsafe_constants = None,
        expected_partial_definitions = None,
        expected_opaque_constants = None,
        expected_implemented_by = None,
        expected_extern_declarations = None,
        expected_native_targets = None,
        testonly_expected_failure = None,
        tags = [],
        visibility = None,
        **kwargs):
    """Audits compiled Lean code under an exact (or deprecated legacy) policy.

    Exact mode requires every policy field explicitly.  It rejects additions
    and removals from all inventories, definitionally checks each principal
    theorem against `principal_theorem_types`, and requires every module in
    the imported environment to be covered by `module_prefixes` (audited
    here), `unaudited_module_prefixes` (explicitly outside this target), or
    the built-in Lean toolchain allowlist.
    """
    target = "//%s:%s" % (native.package_name(), name)
    if policy_mode == None:
        fail(("lean_assurance_test '%s': policy_mode must be set explicitly. " +
              "'exact' is the supported mode; 'legacy' is a deprecated, " +
              "explicitly written opt-out.") % target)
    if policy_mode not in ["legacy", "exact"]:
        fail("lean_assurance_test policy_mode must be 'legacy' or 'exact'")
    if policy_mode == "legacy":
        # buildifier: disable=print
        print(("WARNING: lean_assurance_test '%s' uses policy_mode = \"legacy\", which is " +
               "deprecated; policy_mode = \"exact\" is supported.") % target)
    if testonly_expected_failure != None:
        if policy_mode != "exact" or "assurance-negative-fixture" not in tags:
            fail(("lean_assurance_test '%s': testonly_expected_failure is reserved for exact-policy " +
                  "negative fixtures tagged 'assurance-negative-fixture'") % target)

    exact_values = {
        "principal_theorem_types": principal_theorem_types,
        "expected_unsafe_constants": expected_unsafe_constants,
        "expected_partial_definitions": expected_partial_definitions,
        "expected_opaque_constants": expected_opaque_constants,
        "expected_implemented_by": expected_implemented_by,
        "expected_extern_declarations": expected_extern_declarations,
        "expected_native_targets": expected_native_targets,
    }
    if policy_mode == "exact":
        for field, value in exact_values.items():
            _require_explicit(field, value)
        _require_explicit("principal_theorems", principal_theorems)
        _require_explicit("allowed_axioms", allowed_axioms)
        _require_explicit("module_prefixes", module_prefixes)
        # Inventories are written from the owning module's root. Qualify its
        # own targets and its module-generated repositories when consumed.
        owner = native.repo_name()
        if owner:
            qualified = []
            for label in expected_native_targets:
                if label.startswith("//"):
                    label = "@" + owner + label
                elif label.startswith("@+"):
                    label = "@" + owner + label[1:]
                qualified.append(label)
            expected_native_targets = qualified
        if allowed_extern_modules != None:
            fail("exact policy uses expected_extern_declarations, not allowed_extern_modules")
        if fail_on_unsafe != None:
            fail("exact policy uses expected_unsafe_constants, not fail_on_unsafe")
        unaudited_module_prefixes = unaudited_module_prefixes if unaudited_module_prefixes != None else []
    else:
        supplied = [field for field, value in exact_values.items() if value != None]
        if unaudited_module_prefixes != None:
            supplied.append("unaudited_module_prefixes")
        if supplied:
            fail("legacy policy does not accept exact-policy attributes: %s" % ", ".join(sorted(supplied)))
        unaudited_module_prefixes = []
        principal_theorems = principal_theorems if principal_theorems != None else []
        allowed_axioms = allowed_axioms if allowed_axioms != None else DEFAULT_ALLOWED_AXIOMS
        allowed_extern_modules = allowed_extern_modules if allowed_extern_modules != None else []
        module_prefixes = module_prefixes if module_prefixes != None else []
        fail_on_unsafe = fail_on_unsafe if fail_on_unsafe != None else False
        principal_theorem_types = {}
        expected_unsafe_constants = []
        expected_partial_definitions = []
        expected_opaque_constants = []
        expected_implemented_by = {}
        expected_extern_declarations = {}
        expected_native_targets = []

    for field, values in {
        "allowed_axioms": allowed_axioms,
        "module_prefixes": module_prefixes,
        "unaudited_module_prefixes": unaudited_module_prefixes,
        "expected_unsafe_constants": expected_unsafe_constants,
        "expected_partial_definitions": expected_partial_definitions,
        "expected_opaque_constants": expected_opaque_constants,
        "expected_native_targets": expected_native_targets,
    }.items():
        duplicates = _duplicates(values)
        if duplicates:
            fail("lean_assurance_test `%s` contains duplicates: %s" % (field, duplicates))

    main_name = name + "_assurance_main"
    _lean_assurance_main(
        name = main_name,
        deps = deps,
        policy_mode = policy_mode,
        principal_theorems = principal_theorems,
        principal_theorem_types = principal_theorem_types,
        allowed_axioms = allowed_axioms,
        allowed_extern_modules = allowed_extern_modules if allowed_extern_modules != None else [],
        module_prefixes = module_prefixes,
        unaudited_module_prefixes = unaudited_module_prefixes,
        fail_on_unsafe = fail_on_unsafe if fail_on_unsafe != None else False,
        expected_unsafe_constants = expected_unsafe_constants,
        expected_partial_definitions = expected_partial_definitions,
        expected_opaque_constants = expected_opaque_constants,
        expected_implemented_by = expected_implemented_by,
        expected_extern_declarations = expected_extern_declarations,
        expected_native_targets = expected_native_targets,
        target_label = "//%s:%s" % (native.package_name(), name),
        testonly_expected_failure = testonly_expected_failure if testonly_expected_failure != None else "",
        tags = tags,
        visibility = ["//visibility:private"],
    )
    lean_test(
        name = name,
        srcs = [":" + main_name],
        deps = deps + [Label("//lean/assurance")],
        strip_module_prefix = native.package_name(),
        tags = tags,
        visibility = visibility,
        **kwargs
    )
    _assurance_manifest(
        name = name + "_manifest",
        audit = ":" + name,
        basename = name,
        testonly = True,
        tags = tags,
        visibility = visibility,
    )
