# rules_lean/lean/private/compile.bzl
"""Private compilation utilities for Lean 4 rules.

This module contains the core compilation logic shared between lean_library,
lean_binary, and other rules.
"""

load("@rules_cc//cc:action_names.bzl", "CPP_LINK_STATIC_LIBRARY_ACTION_NAME")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//lean:providers.bzl", "LeanGeneratedSourceInfo", "LeanInfo", "merge_lean_info")

def _get_lean_toolchain(ctx):
    """Get the Lean toolchain from the context."""
    return ctx.toolchains["@rules_lean//lean:toolchain_type"].lean_toolchain

def _module_name_from_path(path):
    """Convert a file path to a Lean module name.

    Args:
        path: The path to the .lean file (e.g., "Foo/Bar/Baz.lean")

    Returns:
        The module name (e.g., "Foo.Bar.Baz")
    """
    if path.endswith(".lean"):
        path = path[:-5]
    # Always escape physical components: this handles keywords, punctuation,
    # Unicode and literal dots without duplicating Lean's evolving token table.
    return ".".join(["«" + part + "»" for part in path.split("/")])

# Match Lean.isLetterLike and Lean.isSubScriptAlnum (Init/Meta/Defs).
# Each range has a fixed UTF-8 width, so byte slices in Bazel preserve
# code point order. Quoted components do not need a character table.
_LETTERS = [
    ("À", "ſ"), ("Α", "Ω"), ("α", "ω"), ("ϊ", "ϻ"),
    ("ἀ", "῾"), ("℀", "⅏"), ("𝒜", "𝖟"),
]
_SUBSCRIPTS = [("₀", "₉"), ("ₐ", "ₜ"), ("ᵢ", "ᵪ"), ("ⱼ", "ⱼ")]

def _identifier_char(name, index, first, invalid):
    c = name[index]
    if c.isalpha() or c == "_" or (not first and (c.isdigit() or c in "'!?")):
        return c
    for lo, hi in (_LETTERS if first else _LETTERS + _SUBSCRIPTS):
        c = name[index:index + len(lo)]
        if lo <= c and c <= hi and c not in ["×", "÷", "Π", "Σ", "λ"]:
            return c
    fail(invalid)

def module_name_components(name, kind = "module prefix"):
    """Parse a Lean name as a sequence of nonempty string components."""
    # Split at namespace dots only. A quoted name component can contain literal
    # dots and spaces; the closing guillemet cannot occur inside a Lean escape.
    invalid = "invalid %s '%s'" % (kind, name)
    parts = []
    current = ""
    quoted = False
    closed = False
    skip_until = 0
    for index in range(len(name)):
        if index < skip_until:
            continue
        if not quoted and name[index:index + len("«")] == "«":
            if current or closed:
                fail(invalid)
            quoted = True
            skip_until = index + len("«")
        elif quoted and name[index:index + len("»")] == "»":
            quoted = False
            closed = True
            skip_until = index + len("»")
        elif not quoted and name[index] == ".":
            if not current:
                fail(invalid)
            parts.append(current)
            current = ""
            closed = False
        else:
            if closed:
                fail(invalid)
            c = name[index] if quoted else _identifier_char(name, index, not current, invalid)
            current += c
            skip_until = index + len(c)
    if quoted or not current:
        fail(invalid)
    parts.append(current)
    return parts

def module_name_to_path(name):
    """Convert a displayed Lean module name to its literal module-relative path."""
    return "/".join(module_name_components(name))

module_name_from_path = _module_name_from_path

def _strip_path_prefix(path, prefix):
    """Strip a slash-separated prefix from a path."""
    if not prefix:
        return path

    normalized_prefix = prefix.strip("/")
    if path == normalized_prefix:
        return ""
    if path.startswith(normalized_prefix + "/"):
        return path[len(normalized_prefix) + 1:]

    fail("strip_module_prefix '%s' is not a prefix of package '%s'" % (prefix, path))

def _package_relative_path(file, package_prefix):
    """Return a source file's path relative to its Bazel package.

    File.short_path is repository-relative for the main repo (e.g.
    "Binary/Deriving.lean") but is prefixed with "../<repo>/" for files that
    live in an external repository (e.g.
    "../+local_repository+foo/Binary/Deriving.lean"). Strip the external-repo
    prefix first so module names are derived identically whether a target is
    built in its own workspace or consumed as an external dependency, then strip
    the package prefix to get the path within the package.
    """
    short_path = file.short_path
    if short_path.startswith("../"):
        # "../<repo>/<repo-relative-path>" -> "<repo-relative-path>"
        short_path = short_path[len("../"):].split("/", 1)[1]
    if package_prefix and short_path.startswith(package_prefix):
        short_path = short_path[len(package_prefix):]
    return short_path

def _repo_relative_path(file):
    """Return a file path relative to its owning repository root.

    For external repositories, File.short_path is "../<repo>/<path>". Stripping
    the external repository segment lets compile-time data be staged at the same
    relative paths source code uses when built as that repository's root.
    """
    short_path = file.short_path
    if short_path.startswith("../"):
        return short_path[len("../"):].split("/", 1)[1]
    return short_path

def _output_root(ctx):
    """Bin directory for the current target, including any external-repo prefix.

    ctx.bin_dir.path is "bazel-out/<config>/bin" regardless of repository, while
    generated files for an external repo live under
    "bazel-out/<config>/bin/external/<repo>/...". ctx.label.workspace_root is
    "external/<repo>" for an external target and "" for the main repo, so it is
    exactly the missing prefix.
    """
    if ctx.label.workspace_root:
        return ctx.bin_dir.path + "/" + ctx.label.workspace_root
    return ctx.bin_dir.path

def _lean_output_relative_path(file):
    """Return the module-relative path for a Lean compiler output."""
    for marker in [".lib/", ".bin/"]:
        if marker in file.path:
            return file.path.split(marker, 1)[1]
    fail("could not determine module-relative path for Lean output '%s'" % file.path)

def _toolchain_root(toolchain):
    """Get the root directory of the toolchain.

    The toolchain files are in an external repo. We derive the root
    from the lean executable's path (e.g., external/repo/bin/lean -> external/repo).
    """
    lean_path = toolchain.lean.path
    # The lean executable is at <toolchain_root>/bin/lean
    if "/bin/lean" in lean_path:
        return lean_path.rsplit("/bin/lean", 1)[0]
    return lean_path.rsplit("/", 1)[0]

def _runtime_toolchain_root(toolchain):
    """Get the runtime-visible root directory of the toolchain."""
    return toolchain.toolchain_root if toolchain.toolchain_root else _toolchain_root(toolchain)

LEAN_STATIC_RUNTIME_FEATURE = "lean_static_runtime"

def use_lean_static_runtime(ctx):
    """Whether this target selected the portable static Lean runtime."""
    return (
        LEAN_STATIC_RUNTIME_FEATURE in ctx.features and
        LEAN_STATIC_RUNTIME_FEATURE not in ctx.disabled_features
    )

def _portable_runtime(toolchain):
    runtime = toolchain.libleanportable
    if not runtime:
        fail(
            "the '%s' feature requires the selected Lean toolchain to provide " %
            LEAN_STATIC_RUNTIME_FEATURE +
            "libleanportable (normally lib/lean/libleanportable.a)",
        )
    return runtime

def lean_runtime_linkopts(toolchain, static_runtime = False):
    """Linker options needed by code generated from Lean."""
    if static_runtime:
        # libm is part of the baseline platform ABI, not the portable Lean
        # archive. Keep it after the archive so unresolved runtime math symbols
        # are resolved deterministically rather than relying on C++ toolchain
        # default link options or substituting a different math implementation.
        # Bazel C++ toolchains commonly append an explicit -lstdc++ after user
        # flags. Keep as-needed active so that late dynamic fallback is dropped
        # after the portable archive has already resolved the C++ runtime.
        return ["-Wl,--as-needed", _portable_runtime(toolchain).path, "-lm"]

    lean_lib_path = _toolchain_root(toolchain) + "/" + toolchain.lean_lib
    runtime_lib_path = _runtime_toolchain_root(toolchain) + "/" + toolchain.lean_lib
    return [
        "-L" + lean_lib_path,
        "-lleanshared",
        "-Wl,-rpath," + runtime_lib_path,
    ]

def lean_runtime_inputs(toolchain, static_runtime = False):
    """Runtime files that must be inputs to the final native link action."""
    if static_runtime:
        return [_portable_runtime(toolchain)]
    return [toolchain.libleanshared]

def lean_runtime_runfiles(toolchain, static_runtime = False):
    """Runtime files needed beside a linked Lean program at execution time."""
    if static_runtime:
        return []
    return [toolchain.libleanshared]

def lean_target_runfiles(ctx, toolchain, static_runtime, outputs):
    """Include direct data files and the runfiles carried by dependent targets."""
    return ctx.runfiles(
        files = outputs + ctx.files.data + lean_runtime_runfiles(toolchain, static_runtime),
    ).merge_all([
        dep[DefaultInfo].default_runfiles
        for dep in ctx.attr.deps + ctx.attr.data
    ])

def lean_compile_tools(ctx):
    """Keep plain tool files and let Bazel stage executable tools' runfiles trees."""
    tools = list(ctx.files.compile_tools)
    for target in ctx.attr.compile_tools:
        provider = target[DefaultInfo].files_to_run
        if provider and provider.executable:
            tools.append(provider)
    return tools

def create_lean_runtime_cc_info(owner, toolchain, static_runtime = False):
    """Create the canonical CcInfo for one toolchain runtime mode.

    This is called once by the lean_toolchain target. Every Lean dependency
    branch then propagates the same LinkerInput object, allowing Bazel's depset
    DAG to deduplicate the runtime when independent branches converge.
    """
    linker_input = cc_common.create_linker_input(
        owner = owner,
        user_link_flags = depset(lean_runtime_linkopts(toolchain, static_runtime)),
        additional_inputs = depset(lean_runtime_inputs(toolchain, static_runtime)),
    )
    return CcInfo(
        linking_context = cc_common.create_linking_context(
            linker_inputs = depset([linker_input]),
        ),
    )

def lean_runtime_cc_info(toolchain, static_runtime = False):
    """Return the selected canonical runtime CcInfo from the Lean toolchain."""
    if static_runtime:
        _portable_runtime(toolchain)
        if not toolchain.static_runtime_cc_info:
            fail("selected Lean toolchain has no portable runtime CcInfo")
        return toolchain.static_runtime_cc_info
    return toolchain.shared_runtime_cc_info

def leanc_inputs(toolchain):
    """Inputs shared by generated C, prebuilt C and Lake package builds."""
    return depset(
        direct = [toolchain.leanc] + toolchain.runtime_headers,
        transitive = [toolchain.compiler_libraries, toolchain.bundled_cc_files],
    )

def _lean_path_string(toolchain, deps_info, output_dir):
    """Construct the LEAN_PATH environment variable value.

    Args:
        toolchain: The LeanToolchainInfo
        deps_info: Merged dependency info
        output_dir: The output directory for this compilation

    Returns:
        Colon-separated path string
    """
    # toolchain.lean_path is relative to the toolchain repo (e.g., "lib/lean")
    # We need to prepend the toolchain root to get the full path
    toolchain_root = _toolchain_root(toolchain)
    stdlib_path = toolchain_root + "/" + toolchain.lean_path

    paths = [stdlib_path, output_dir]
    paths.extend(deps_info.lean_path_entries.to_list())

    # Lake-built package dirs are added to LEAN_PATH directly rather than copied
    # into the compile root. Each entry is already the package's olean root
    # (lean_lake_workspace captures <lib>/lean), so it is added as-is.
    for d in deps_info.transitive_import_dirs.to_list():
        paths.append(d.path)
    return ":".join(paths)

def _compile_modules_action(
        ctx,
        toolchain,
        modules,
        deps_info,
        output_dir,
        root_path,
        emit_c,
        extra_args,
        extra_inputs,
        extra_tools,
        compile_env,
        extra_outputs):
    """Compile all of a target's modules in one action, ordered by their imports.

    Lean requires a module's dependencies to be compiled before it. Within a single
    target the dependency order is determined by the `import` statements, which can
    only be read at action time (Starlark cannot read source contents). So rather
    than rely on the declared/glob order, this action parses imports and topologically
    sorts the modules with `tsort` before compiling them in sequence -- this is the
    ordering analysis a build tool like `lake` performs.

    Each module's source is copied into the output directory (Lean resolves symlinks
    and validates paths against --root, so a real file is required). Dependencies
    share a symlink tree because Lean searches by top-level namespace, rather than
    by complete module name, across LEAN_PATH entries.
    """
    lean_path = _lean_path_string(toolchain, deps_info, root_path)

    # Empty sidecars belong to sources without a `module` declaration. Exclude
    # them so Lean cannot mistake a placeholder for compiled module data.
    # Batch links by directory to avoid a subprocess and data copy for each file.
    dep_sources = deps_info.transitive_sources if getattr(_generated_source_info(ctx), "include_dep_sources", False) else depset()
    dep_files = deps_info.transitive_oleans.to_list() + deps_info.transitive_module_data.to_list() + dep_sources.to_list()
    dep_dirs = {}
    for dep_file in dep_files:
        relative = _lean_output_relative_path(dep_file)
        directory = relative.rsplit("/", 1)[0] if "/" in relative else ""
        dep_dirs.setdefault(directory, []).append(dep_file.path)
    dep_olean_setup = "\n".join([
        '''mkdir -p "{root}/{directory}"
set --
for source in {sources}; do
  if [ -s "$source" ]; then set -- "$@" "$PWD/$source"; fi
done
if [ "$#" -gt 0 ]; then ln -sf "$@" "{root}/{directory}/"; fi'''.format(
            root = root_path,
            directory = directory,
            sources = " ".join(['"%s"' % source for source in sources]),
        )
        for directory, sources in dep_dirs.items()
    ])

    extra_input_setup = "\n".join([
        'if [ "{src}" != "{rel}" ]; then mkdir -p "$(dirname "{rel}")"; cp -f "{src}" "{rel}"; fi'.format(
            src = extra.path,
            rel = _repo_relative_path(extra),
        )
        for extra in extra_inputs
    ])

    # One tab-separated manifest row per module: numeric ID, source, copied source, olean,
    # ilean, c file (empty when C is not emitted).
    manifest = "\n".join([
        "\t".join([
            str(index),
            m.src.path,
            m.src_copy.path,
            m.olean.path,
            m.ilean.path,
            m.c_file.path if m.c_file else "",
        ])
        for index, m in enumerate(modules)
    ])

    extra = " ".join(extra_args) if extra_args else ""
    if emit_c:
        compile_cmd = '"$LEAN" "$srccopy" -o "$olean" -i "$ilean" -c "$cfile" --root "$ROOT" ' + extra
    else:
        compile_cmd = '"$LEAN" "$srccopy" -o "$olean" -i "$ilean" --root "$ROOT" ' + extra

    command = r'''set -eu
ROOT="{root}"
LEAN="{lean}"
export LEAN_PATH="{lean_path}"
mkdir -p "$ROOT"
{dep_olean_setup}
{extra_input_setup}
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
TAB="$(printf '\t')"
cat > "$TMP/manifest" <<'__LEAN_MANIFEST__'
{manifest}
__LEAN_MANIFEST__
# Numeric IDs keep tsort independent of Unicode and quoted identifier spelling.
# Empty placeholders only let Lean resolve top-level module paths during --deps;
# no modules are loaded by --deps, and all placeholders are removed before compilation.
while IFS="$TAB" read -r mod origsrc srccopy olean ilean cfile; do
  [ -n "$mod" ] || continue
  mkdir -p "$(dirname "$srccopy")"
  cp -f "$origsrc" "$srccopy"
  : > "$olean"
  printf '%s\t%s\t%s\t%s\n' "$srccopy" "$olean" "$ilean" "$cfile" > "$TMP/m.$mod"
done < "$TMP/manifest"
# Use the selected compiler's actual header parser, including comments, Unicode,
# quoted identifiers and import modifiers, instead of a second Lean tokenizer.
: > "$TMP/edges"
while IFS="$TAB" read -r mod origsrc srccopy olean ilean cfile; do
  [ -n "$mod" ] || continue
  printf '%s %s\n' "$mod" "$mod" >> "$TMP/edges"
  "$LEAN" --deps "$srccopy" > "$TMP/deps.$mod"
  while IFS= read -r dependency; do
    imported=$(grep -F "$TAB$dependency$TAB" "$TMP/manifest" | cut -f1 || true)
    if [ -n "$imported" ]; then printf '%s %s\n' "$imported" "$mod" >> "$TMP/edges"; fi
  done < "$TMP/deps.$mod"
done < "$TMP/manifest"
while IFS="$TAB" read -r mod origsrc srccopy olean ilean cfile; do
  [ -n "$mod" ] || continue
  rm -f "$olean"
done < "$TMP/manifest"
# Compile in dependency order.
for mod in $(tsort "$TMP/edges"); do
  IFS="$TAB" read -r srccopy olean ilean cfile < "$TMP/m.$mod"
  {compile_cmd}
done
# Sources with a `module` declaration write .ir / .ir.sig / .olean.private / .olean.server
# next to the olean. Create empty placeholders for other sources only after all
# modules have compiled so Lean never imports an invalid same-target sidecar while
# compiling dependent modules.
while IFS="$TAB" read -r mod origsrc srccopy olean ilean cfile; do
  [ -n "$mod" ] || continue
  for sidecar in "$olean.private" "$olean.server" "${{olean%.olean}}.ir" "${{olean%.olean}}.ir.sig"; do
    [ -e "$sidecar" ] || : > "$sidecar"
  done
done < "$TMP/manifest"
'''.format(
        root = root_path,
        lean = toolchain.lean.path,
        lean_path = lean_path,
        dep_olean_setup = dep_olean_setup,
        extra_input_setup = extra_input_setup,
        manifest = manifest,
        compile_cmd = compile_cmd,
    )

    outputs = list(extra_outputs)
    for m in modules:
        outputs.extend([m.src_copy, m.olean, m.ilean, m.olean_private, m.olean_server, m.ir_file, m.ir_signature])
        if m.c_file:
            outputs.append(m.c_file)

    # Bazel spills a sufficiently long run_shell command to an executable
    # helper with a host-specific shebang. Keep the action command short and
    # source a declared, non-executable driver through the configured shell so
    # Nix sandboxes and other non-FHS execution environments remain supported.
    driver = ctx.actions.declare_file(output_dir[:-4] + ".compile-driver.sh")
    ctx.actions.write(
        output = driver,
        content = command,
    )

    ctx.actions.run_shell(
        arguments = [driver.path],
        command = '. "$1"',
        inputs = depset(
            direct = [driver] + [m.src for m in modules] + extra_inputs,
            transitive = [
                toolchain.stdlib_files,
                toolchain.compiler_libraries,
                getattr(toolchain, "cadical_files", depset()),
                dep_sources,
                deps_info.transitive_oleans,
                deps_info.transitive_module_data,
                deps_info.transitive_import_dirs,
            ],
        ),
        outputs = outputs,
        tools = [toolchain.lean] + extra_tools,
        env = compile_env,
        # The driver uses standard shell utilities (cat, cp, cut, dirname,
        # grep, ln, mkdir, mktemp, rm, sed, and tsort). Allow callers to provide a
        # hermetic tool path while retaining target-specific variables.
        use_default_shell_env = True,
        mnemonic = "LeanGenerate" if extra_outputs else "LeanCompile",
        progress_message = "Compiling %d Lean module(s) for %s" % (len(modules), ctx.label),
    )

def _compile_c_to_object(ctx, toolchain, module, output_dir, lean_path):
    """Compile a module's extracted C file to a native object file."""
    o_file = ctx.actions.declare_file(
        output_dir + "/ir/" + module.subpath + ".o"
    )

    cc_args = ctx.actions.args()
    cc_args.add("-c")
    cc_args.add("-o", o_file)
    cc_args.add("-I", _toolchain_root(toolchain) + "/" + toolchain.lean_include)
    cc_args.add("-fPIC")
    cc_args.add("-O3")
    # Match Lean/Lake release C flags while retaining runtime assertions in
    # debug and fastbuild configurations.
    if ctx.var.get("COMPILATION_MODE") == "opt":
        cc_args.add("-DNDEBUG")
    cc_args.add(module.c_file)

    # leanc otherwise defaults macOS objects to a fictional minimum OS 99.0.
    # Honor the explicit action environment without inheriting unrelated host
    # variables into native compilation actions.
    cc_env = {"LEAN_PATH": lean_path}
    if ctx.var.get("TARGET_CPU", "").startswith("darwin"):
        # Nix's compiler wrapper writes response files using shell quoting.
        # A UTF-8 locale keeps Unicode paths out of ANSI-C octal escapes.
        cc_env["LC_ALL"] = "C.UTF-8"
    deployment_target = ctx.configuration.default_shell_env.get("MACOSX_DEPLOYMENT_TARGET")
    if deployment_target != None:
        cc_env["MACOSX_DEPLOYMENT_TARGET"] = deployment_target

    ctx.actions.run(
        executable = toolchain.leanc,
        arguments = [cc_args],
        inputs = depset([module.c_file], transitive = [leanc_inputs(toolchain)]),
        outputs = [o_file],
        env = cc_env,
        mnemonic = "LeancCompile",
        progress_message = "Compiling C for Lean module %s" % module.name,
    )
    return o_file

def _compile_lean_sources(
        ctx,
        toolchain,
        srcs,
        deps_info,
        output_dir,
        emit_c = True,
        extra_inputs = [],
        extra_tools = [],
        compile_env = {},
        extra_outputs = []):
    """Compile multiple Lean source files.

    Args:
        ctx: The rule context
        toolchain: LeanToolchainInfo
        srcs: List of source Files
        deps_info: Merged Lean dependency information
        output_dir: Output directory path
        emit_c: Whether to emit C code
        extra_inputs: Files read by commands during elaboration
        extra_tools: Executables and runfiles available to the driver
        compile_env: Environment for the Lean elaborator
        extra_outputs: Additional files written by commands during elaboration

    Returns:
        struct with lists of outputs and LeanInfo provider
    """
    oleans = []
    ileans = []
    sources = []
    c_files = []
    o_files = []
    module_names = []

    # Module paths are package-qualified by default. strip_module_prefix removes
    # a workspace-relative prefix from the Bazel package before source-relative
    # filenames are appended.
    strip_module_prefix = ctx.attr.strip_module_prefix if hasattr(ctx.attr, "strip_module_prefix") else ""
    module_package = _strip_path_prefix(ctx.label.package, strip_module_prefix)
    package_prefix = ctx.label.package + "/" if ctx.label.package else ""
    output_root = _output_root(ctx)

    # The shared --root / LEAN_PATH entry for every module: the library output dir.
    # output_root carries any external-repo prefix; package_prefix locates the package.
    root_path = output_root + "/" + package_prefix + output_dir

    # Declare every module's outputs. Compilation order within the target is resolved
    # at action time from the import graph, so declared order here is irrelevant.
    modules = []
    for src in srcs:
        # Calculate module name from the source file's path relative to its package.
        src_path = _package_relative_path(src, package_prefix)
        module_path = module_package + "/" + src_path if module_package else src_path
        module_name = _module_name_from_path(module_path)
        module_subpath = module_path[:-5]

        c_file = None
        if emit_c:
            c_file = ctx.actions.declare_file(output_dir + "/ir/" + module_subpath + ".c")

        modules.append(struct(
            name = module_name,
            subpath = module_subpath,
            src = src,
            src_copy = ctx.actions.declare_file(output_dir + "/" + module_subpath + ".lean"),
            olean = ctx.actions.declare_file(output_dir + "/" + module_subpath + ".olean"),
            ilean = ctx.actions.declare_file(output_dir + "/" + module_subpath + ".ilean"),
            # Module-system sidecars written next to the olean (see _compile_modules_action).
            olean_private = ctx.actions.declare_file(output_dir + "/" + module_subpath + ".olean.private"),
            olean_server = ctx.actions.declare_file(output_dir + "/" + module_subpath + ".olean.server"),
            ir_file = ctx.actions.declare_file(output_dir + "/" + module_subpath + ".ir"),
            ir_signature = ctx.actions.declare_file(output_dir + "/" + module_subpath + ".ir.sig"),
            c_file = c_file,
        ))
        module_names.append(module_name)

    if modules:
        _compile_modules_action(
            ctx, toolchain, modules, deps_info, output_dir, root_path, emit_c,
            [], extra_inputs, extra_tools, compile_env, extra_outputs,
        )

    lean_path = _lean_path_string(toolchain, deps_info, root_path)
    module_data = []
    for m in modules:
        sources.append(m.src_copy)
        oleans.append(m.olean)
        ileans.append(m.ilean)
        module_data.extend([m.olean_private, m.olean_server, m.ir_file, m.ir_signature])
        if m.c_file:
            c_files.append(m.c_file)
            o_files.append(_compile_c_to_object(ctx, toolchain, m, output_dir, lean_path))

    # Build LeanInfo provider
    lean_info = LeanInfo(
        olean_files = depset(oleans),
        ilean_files = depset(ileans),
        source_files = depset(sources),
        c_files = depset(c_files),
        o_files = depset(o_files),
        transitive_oleans = depset(
            direct = oleans,
            transitive = [deps_info.transitive_oleans],
        ),
        transitive_ileans = depset(
            direct = ileans,
            transitive = [deps_info.transitive_ileans],
        ),
        transitive_sources = depset(
            direct = sources,
            transitive = [deps_info.transitive_sources],
        ),
        transitive_source_origins = depset(
            direct = [struct(source = m.src_copy, original = m.src) for m in modules],
            transitive = [deps_info.transitive_source_origins],
        ),
        transitive_module_data = depset(
            direct = module_data,
            transitive = [deps_info.transitive_module_data],
        ),
        transitive_c_files = depset(
            direct = c_files,
            transitive = [deps_info.transitive_c_files],
        ),
        transitive_o_files = depset(
            direct = o_files,
            transitive = [deps_info.transitive_o_files],
        ),
        module_names = module_names,
        lean_archives = deps_info.lean_archives,
        lean_path_entries = depset(
            # Root of this target's compiled module tree (carries any external-repo
            # prefix so the entry is valid when consumed from another repository).
            direct = [root_path],
            transitive = [deps_info.lean_path_entries],
        ),
        # Prebuilt package import dirs (e.g. from lean_lake_library) propagate
        # transitively; a source library produces none of its own.
        transitive_import_dirs = deps_info.transitive_import_dirs,
    )

    return struct(
        oleans = oleans,
        ileans = ileans,
        sources = sources,
        c_files = c_files,
        o_files = o_files,
        module_names = module_names,
        lean_info = lean_info,
    )

def _merge_compilations(results):
    outputs = {
        field: [value for result in results for value in getattr(result, field)]
        for field in ["oleans", "ileans", "sources", "c_files", "o_files", "module_names"]
    }
    dependencies = merge_lean_info([], [result.lean_info for result in results])
    info = LeanInfo(
        olean_files = depset(outputs["oleans"]),
        ilean_files = depset(outputs["ileans"]),
        source_files = depset(outputs["sources"]),
        c_files = depset(outputs["c_files"]),
        o_files = depset(outputs["o_files"]),
        module_names = outputs["module_names"],
        lean_archives = dependencies.lean_archives,
        transitive_oleans = dependencies.transitive_oleans,
        transitive_ileans = dependencies.transitive_ileans,
        transitive_sources = dependencies.transitive_sources,
        transitive_source_origins = dependencies.transitive_source_origins,
        transitive_module_data = dependencies.transitive_module_data,
        transitive_c_files = dependencies.transitive_c_files,
        transitive_o_files = dependencies.transitive_o_files,
        lean_path_entries = dependencies.lean_path_entries,
        transitive_import_dirs = dependencies.transitive_import_dirs,
    )
    return struct(lean_info = info, **outputs)

def _generated_source_info(ctx):
    if hasattr(ctx.attr, "srcs") and len(ctx.attr.srcs) == 1 and LeanGeneratedSourceInfo in ctx.attr.srcs[0]:
        return ctx.attr.srcs[0][LeanGeneratedSourceInfo]
    return None

def compile_lean_generator(ctx, toolchain, env):
    """Elaborate one driver, declaring the files its commands emit in that action."""
    _compile_lean_sources(
        ctx,
        toolchain,
        [ctx.file.src],
        merge_lean_info(ctx.attr.deps),
        ctx.label.name + ".lib",
        emit_c = False,
        extra_inputs = ctx.files.data,
        extra_tools = lean_compile_tools(ctx),
        compile_env = env,
        extra_outputs = ctx.outputs.outs,
    )

def declare_lean_archive(ctx):
    """Declare the file before compilation so LeanInfo can identify it at link time."""
    generated = _generated_source_info(ctx)
    sources = generated.lean_srcs if generated else ctx.files.srcs
    return ctx.actions.declare_file("lib" + ctx.label.name + ".a") if sources else None

def compile_lean_sources(
        ctx,
        toolchain,
        srcs,
        deps,
        output_dir,
        emit_c = True,
        extra_inputs = [],
        extra_tools = [],
        compile_env = {},
        archive = None):
    deps_info = merge_lean_info(deps, archive = archive)
    generated = _generated_source_info(ctx)
    if generated:
        srcs = generated.lean_srcs.to_list()
    module_deps = getattr(generated, "module_deps", None) if generated else None
    if module_deps == None:
        return _compile_lean_sources(ctx, toolchain, srcs, deps_info, output_dir, emit_c, extra_inputs, extra_tools, compile_env)

    remaining = {src: True for src in srcs}
    if len(module_deps) != len(remaining) or any([src not in module_deps for src in remaining]):
        fail("generated module_deps must describe every generated Lean source")
    for imported in module_deps.values():
        if any([src not in remaining for src in imported]):
            fail("generated module_deps refers to a source outside lean_srcs")

    compiled = {}
    package_prefix = ctx.label.package + "/" if ctx.label.package else ""
    for _ in range(len(srcs)):
        ready = [src for src in remaining if all([dep in compiled for dep in module_deps[src]])]
        if not ready:
            fail("generated Lean modules contain an import cycle: %s" % [src.short_path for src in remaining])
        for src in ready:
            # Use the physical module path for artifact directories. Lean's
            # identifier quotes can become octal escapes in Nix Clang response files.
            module_path = _package_relative_path(src, package_prefix)[:-5]
            compiled[src] = _compile_lean_sources(
                ctx,
                toolchain,
                [src],
                merge_lean_info([], [deps_info] + [compiled[dep].lean_info for dep in module_deps[src]]),
                ctx.label.name + ".modules/" + module_path + ".lib",
                emit_c,
                extra_inputs,
                extra_tools,
                compile_env,
            )
            remaining.pop(src)
        if not remaining:
            break
    return _merge_compilations([compiled[src] for src in srcs])

def create_static_library(
        ctx,
        cc_toolchain,
        feature_configuration,
        o_files,
        static_lib):
    """Create a static library from object files.

    Args:
        ctx: The rule context
        cc_toolchain: The configured C/C++ toolchain
        feature_configuration: Enabled C/C++ toolchain features
        o_files: List of .o files
        static_lib: Declared archive output.
    """

    archiver = cc_common.get_tool_for_action(
        feature_configuration = feature_configuration,
        action_name = CPP_LINK_STATIC_LIBRARY_ACTION_NAME,
    )
    variables = cc_common.create_link_variables(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        output_file = static_lib.path,
        is_using_linker = False,
    )
    command_line = cc_common.get_memory_inefficient_command_line(
        feature_configuration = feature_configuration,
        action_name = CPP_LINK_STATIC_LIBRARY_ACTION_NAME,
        variables = variables,
    )
    environment = cc_common.get_environment_variables(
        feature_configuration = feature_configuration,
        action_name = CPP_LINK_STATIC_LIBRARY_ACTION_NAME,
        variables = variables,
    )

    args = ctx.actions.args()
    args.add_all(command_line)
    args.add_all(o_files)

    ctx.actions.run(
        executable = archiver,
        arguments = [args],
        inputs = depset(
            direct = o_files,
            transitive = [cc_toolchain.all_files],
        ),
        outputs = [static_lib],
        env = environment,
        mnemonic = "LeanArchive",
        progress_message = "Creating static library %s" % static_lib.short_path,
    )

def create_lean_cc_info(
        ctx,
        toolchain,
        cc_toolchain,
        feature_configuration,
        static_lib = None,
        header = None,
        lean_headers = [],
        deps = [],
        linkopts = [],
        static_runtime = False):
    """Create CcInfo for a Lean library and merge C/C++ deps."""
    all_headers = list(lean_headers)
    if header:
        all_headers.append(header)

    includes = [_toolchain_root(toolchain) + "/" + toolchain.lean_include]
    if header:
        includes.append(header.dirname)

    compilation_context = cc_common.create_compilation_context(
        headers = depset(all_headers),
        includes = depset(includes),
    )

    libraries = []
    if static_lib:
        libraries.append(
            cc_common.create_library_to_link(
                actions = ctx.actions,
                feature_configuration = feature_configuration,
                cc_toolchain = cc_toolchain,
                static_library = static_lib,
            ),
        )

    linker_input = cc_common.create_linker_input(
        owner = ctx.label,
        libraries = depset(libraries),
        user_link_flags = depset(linkopts),
    )

    own_cc_info = CcInfo(
        compilation_context = compilation_context,
        linking_context = cc_common.create_linking_context(
            linker_inputs = depset([linker_input] if libraries or linkopts else []),
        ),
    )

    transitive_cc_infos = [dep[CcInfo] for dep in deps if CcInfo in dep]
    if not any([LeanInfo in dep and CcInfo in dep for dep in deps]):
        transitive_cc_infos.append(lean_runtime_cc_info(toolchain, static_runtime))

    return cc_common.merge_cc_infos(
        direct_cc_infos = [own_cc_info],
        cc_infos = transitive_cc_infos,
    )

def link_lean_binary(
        ctx,
        toolchain,
        cc_toolchain,
        feature_configuration,
        o_files,
        deps,
        output_name,
        extra_libs = [],
        static_runtime = False):
    """Link a Lean binary executable.

    Args:
        ctx: The rule context
        toolchain: LeanToolchainInfo
        o_files: List of object files to link
        deps: List of dependency targets
        output_name: Name of the output binary
        extra_libs: Additional libraries to link

    Returns:
        The executable File
    """
    linking_contexts = [
        dep[CcInfo].linking_context
        for dep in deps
        if CcInfo in dep
    ]
    if not any([LeanInfo in dep and CcInfo in dep for dep in deps]):
        linking_contexts.append(
            lean_runtime_cc_info(toolchain, static_runtime).linking_context,
        )

    linking_outputs = cc_common.link(
        actions = ctx.actions,
        name = output_name,
        feature_configuration = feature_configuration,
        cc_toolchain = cc_toolchain,
        output_type = "executable",
        link_deps_statically = True,
        compilation_outputs = cc_common.create_compilation_outputs(
            # Lean object files are compiled with -fPIC. cc_common.link consumes
            # pic_objects (not objects) when the build is in PIC mode, so register
            # them under both to ensure they are linked regardless of mode.
            objects = depset(o_files),
            pic_objects = depset(o_files),
        ),
        linking_contexts = linking_contexts,
        user_link_flags = list(extra_libs),
    )

    return linking_outputs.executable
