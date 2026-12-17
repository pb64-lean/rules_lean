"""Executable Lean language-server rule.

The launcher deliberately derives its compiler and search paths from the
registered Lean toolchain and LeanInfo dependency closure.  It does not consult
PATH, Elan state, or a hand-maintained project configuration.
"""

load(":providers.bzl", "LeanInfo", "merge_lean_info")

_TOOLCHAIN_TYPE = "@rules_lean//lean:toolchain_type"

def _shell_quote(value):
    return "'" + value.replace("'", "'\"'\"'") + "'"

def _runfile_path(ctx, file):
    """Return the canonical runfiles key for a File."""
    short_path = file.short_path
    if short_path.startswith("../"):
        return short_path[3:]
    return ctx.workspace_name + "/" + short_path

def _source_path(toolchain, relative_path):
    if not relative_path:
        return ""
    if relative_path.startswith("/"):
        return relative_path
    if not toolchain.toolchain_root:
        return ""
    return toolchain.toolchain_root.rstrip("/") + "/" + relative_path

def _module_location(artifact, roots):
    """Return an artifact's owning root and path in the module namespace."""
    relative = None
    matched_root = None
    for root_value in roots:
        root = root_value.rstrip("/")
        prefix = root + "/"
        if artifact.path.startswith(prefix) and (matched_root == None or len(root) > len(matched_root)):
            relative = artifact.path[len(prefix):]
            matched_root = root
    if relative == None:
        fail("Lean LSP artifact is not below any LeanInfo root: %s" % artifact.path)
    return struct(root = matched_root, relative = relative)

def _module_stem(relative):
    for suffix in [".olean.private", ".olean.server", ".olean", ".ilean", ".lean", ".ir.sig", ".ir"]:
        if relative.endswith(suffix):
            return relative[:-len(suffix)]
    fail("Lean LSP artifact has an unsupported module suffix: %s" % relative)

def _validate_manifest_field(value, description):
    if "\t" in value or "\n" in value or "\r" in value:
        fail("%s contains a character unsupported by the LSP staging manifest: %r" % (description, value))

def _stage_project_modules(ctx, roots, regular_artifacts, module_data):
    """Build the same unified module overlay used by Lean compile actions."""
    staged = ctx.actions.declare_directory(ctx.label.name + ".lsp_modules")
    manifest = ctx.actions.declare_file(ctx.label.name + ".lsp_modules_manifest")
    manifest_lines = []
    owners = {}

    for artifact in regular_artifacts:
        if not artifact.path.endswith(".olean"):
            continue
        location = _module_location(artifact, roots)
        module = _module_stem(location.relative)
        if module in owners and owners[module] != location.root:
            fail(
                "Lean language-server closure contains conflicting module '%s' in '%s' and '%s'" %
                (module.replace("/", "."), owners[module], location.root),
            )
        owners[module] = location.root

    for artifact in regular_artifacts:
        location = _module_location(artifact, roots)
        module = _module_stem(location.relative)
        if module not in owners or owners[module] != location.root:
            fail("Lean language-server module family is incomplete or has conflicting owners: %s" % module.replace("/", "."))
        _validate_manifest_field(location.relative, "Lean module path")
        _validate_manifest_field(artifact.path, "Lean module input path")
        manifest_lines.append("a\t%s\t%s" % (location.relative, artifact.path))

    for artifact in module_data:
        location = _module_location(artifact, roots)
        module = _module_stem(location.relative)
        if module not in owners or owners[module] != location.root:
            fail("Lean language-server module family is incomplete or has conflicting owners: %s" % module.replace("/", "."))
        _validate_manifest_field(location.relative, "Lean module sidecar path")
        _validate_manifest_field(artifact.path, "Lean module sidecar input path")
        manifest_lines.append("n\t%s\t%s" % (location.relative, artifact.path))

    ctx.actions.write(
        output = manifest,
        content = "\n".join(manifest_lines) + "\n",
    )
    ctx.actions.run_shell(
        arguments = [staged.path, manifest.path],
        command = r'''set -eu
STAGED=$1
MANIFEST=$2
TAB="$(printf '\t')"
mkdir -p "$STAGED"
while IFS="$TAB" read -r kind relative source; do
  # Lake-only closures have import directories but no staged modules.
  case "$kind$relative$source" in
    *[![:space:]]*) ;;
    *) continue ;;
  esac
  case "$kind" in
    a|n)
      if [ "$kind" = n ] && [ ! -s "$source" ]; then
        continue
      fi
      destination="$STAGED/$relative"
      mkdir -p "${destination%/*}"
      cp -f "$source" "$destination"
      ;;
    *)
      printf '%s\n' "invalid Lean LSP staging manifest entry: $kind" >&2
      exit 1
      ;;
  esac
done < "$MANIFEST"
: > "$STAGED/.rules_lean_lsp_root"
''',
        inputs = depset(direct = [manifest] + regular_artifacts + module_data),
        outputs = [staged],
        mnemonic = "LeanLspStage",
        progress_message = "Staging Lean language-server closure for %s" % ctx.label,
        use_default_shell_env = True,
    )
    return staged

def _stage_project_sources(ctx, roots, sources, origins):
    """Expose original files by module name without moving compiled module families.

    Each link sits at its module path under `<name>.lsp_sources` and targets the
    file named by the matching `transitive_source_origins` entry, so the server
    reports the checked-in file rather than Bazel's normalized copy.  The
    normalized copies stay in the `.lsp_modules` overlay, which mirrors the
    compile-time overlay, but are no longer on LEAN_SRC_PATH.

    Limitations: a source whose provider records no origin (for example a
    LeanInfo built outside these rules) falls back to its normalized copy;
    generated sources and sources from external repositories resolve inside
    Bazel's output tree; and the tree needs a platform with symlinks.
    """
    originals = {origin.source: origin.original for origin in origins}
    marker = ctx.actions.declare_file(ctx.label.name + ".lsp_sources/.rules_lean_lsp_root")
    ctx.actions.write(output = marker, content = "")
    files = [marker]
    for source in sources:
        location = _module_location(source, roots)
        original = originals.get(source, source)
        link = ctx.actions.declare_file(ctx.label.name + ".lsp_sources/" + location.relative)
        ctx.actions.symlink(output = link, target_file = original)
        files.extend([link, original])
    return struct(marker = marker, files = files)

def _append_line(variable, expression):
    return '{variable}="${{{variable}:+${variable}:}}${{{expression}}}"'.format(
        variable = variable,
        expression = expression,
    )

def _lean_lsp_server_impl(ctx):
    toolchain = ctx.toolchains[_TOOLCHAIN_TYPE].lean_toolchain
    deps_info = merge_lean_info(ctx.attr.deps)

    regular_artifacts = depset(transitive = [
        deps_info.transitive_oleans,
        deps_info.transitive_ileans,
        deps_info.transitive_sources,
    ]).to_list()
    module_data = deps_info.transitive_module_data.to_list()
    roots = deps_info.lean_path_entries.to_list()
    import_dirs = deps_info.transitive_import_dirs.to_list()
    staged_modules = _stage_project_modules(ctx, roots, regular_artifacts, module_data)
    staged_sources = _stage_project_sources(
        ctx,
        roots,
        deps_info.transitive_sources.to_list(),
        deps_info.transitive_source_origins.to_list(),
    )

    lean_runfile = _runfile_path(ctx, toolchain.lean)
    staged_modules_runfile = _runfile_path(ctx, staged_modules)

    lines = [
        "#!/bin/sh",
        "set -eu",
        "",
        "die() {",
        "  printf '%s\\n' \"lean_lsp_server: $*\" >&2",
        "  exit 1",
        "}",
        "",
        "case $0 in /*) RULES_LEAN_LAUNCHER=$0 ;; *) RULES_LEAN_LAUNCHER=$PWD/$0 ;; esac",
        "if [ -z \"${RUNFILES_DIR:-}\" ] && [ -d \"$RULES_LEAN_LAUNCHER.runfiles\" ]; then",
        "  RUNFILES_DIR=$RULES_LEAN_LAUNCHER.runfiles",
        "fi",
        "if [ -z \"${RUNFILES_MANIFEST_FILE:-}\" ] && [ -f \"$RULES_LEAN_LAUNCHER.runfiles_manifest\" ]; then",
        "  RUNFILES_MANIFEST_FILE=$RULES_LEAN_LAUNCHER.runfiles_manifest",
        "fi",
        "",
        # Resolve both directory-mode and manifest-mode runfiles.  The latter's
        # prefix lookup matters for TreeArtifacts, whose manifest may enumerate
        # the files below the directory rather than the directory itself.
        "resolve_runfile() {",
        "  logical=$1",
        "  exec_path=$2",
        "  kind=$3",
        "  if [ -n \"$logical\" ] && [ -n \"${RUNFILES_DIR:-}\" ]; then",
        "    candidate=$RUNFILES_DIR/$logical",
        "    if { [ \"$kind\" = d ] && [ -d \"$candidate\" ]; } || { [ \"$kind\" = f ] && [ -e \"$candidate\" ]; }; then",
        "      printf '%s\\n' \"$candidate\"",
        "      return 0",
        "    fi",
        "  fi",
        "  if [ -n \"$logical\" ] && [ -n \"${RUNFILES_MANIFEST_FILE:-}\" ] && [ -f \"$RUNFILES_MANIFEST_FILE\" ]; then",
        "    candidate=",
        "    while IFS=' ' read -r logical_file physical; do",
        "      if [ \"$logical_file\" = \"$logical\" ]; then candidate=$physical; break; fi",
        "    done < \"$RUNFILES_MANIFEST_FILE\"",
        "    if [ -n \"$candidate\" ] && { [ \"$kind\" = d ] && [ -d \"$candidate\" ] || [ \"$kind\" = f ] && [ -e \"$candidate\" ]; }; then",
        "      printf '%s\\n' \"$candidate\"",
        "      return 0",
        "    fi",
        "    if [ \"$kind\" = d ]; then",
        "      while IFS=' ' read -r logical_file physical; do",
        "        case $logical_file in",
        "          \"$logical\"/*)",
        "            candidate=$physical",
        "            suffix=${logical_file#\"$logical\"/}",
        "            while :; do",
        "              candidate=${candidate%/*}",
        "              case $suffix in */*) suffix=${suffix#*/} ;; *) break ;; esac",
        "            done",
        "            break",
        "            ;;",
        "        esac",
        "      done < \"$RUNFILES_MANIFEST_FILE\"",
        "      if [ -n \"$candidate\" ] && [ -d \"$candidate\" ]; then",
        "        printf '%s\\n' \"$candidate\"",
        "        return 0",
        "      fi",
        "    fi",
        "  fi",
        "  case $exec_path in",
        "    /*)",
        "      candidate=$exec_path",
        "      if { [ \"$kind\" = d ] && [ -d \"$candidate\" ]; } || { [ \"$kind\" = f ] && [ -e \"$candidate\" ]; }; then",
        "        printf '%s\\n' \"$candidate\"",
        "        return 0",
        "      fi",
        "      ;;",
        "    *)",
        "      if [ -n \"${BUILD_WORKSPACE_DIRECTORY:-}\" ]; then",
        "        candidate=$BUILD_WORKSPACE_DIRECTORY/$exec_path",
        "        if { [ \"$kind\" = d ] && [ -d \"$candidate\" ]; } || { [ \"$kind\" = f ] && [ -e \"$candidate\" ]; }; then",
        "          printf '%s\\n' \"$candidate\"",
        "          return 0",
        "        fi",
        "      fi",
        "      candidate=$PWD/$exec_path",
        "      if { [ \"$kind\" = d ] && [ -d \"$candidate\" ]; } || { [ \"$kind\" = f ] && [ -e \"$candidate\" ]; }; then",
        "        printf '%s\\n' \"$candidate\"",
        "        return 0",
        "      fi",
        "      ;;",
        "  esac",
        "  return 1",
        "}",
        "",
        "LEAN_EXE=$(resolve_runfile %s %s f) || die 'cannot resolve the selected Lean executable'" % (
            _shell_quote(lean_runfile),
            _shell_quote(toolchain.lean.path),
        ),
        "STAGED_MODULES=$(resolve_runfile %s %s d) || die 'cannot resolve the staged Lean module closure'" % (
            _shell_quote(staged_modules_runfile),
            _shell_quote(staged_modules.path),
        ),
        "SOURCE_MARKER=$(resolve_runfile %s %s f) || die 'cannot resolve the original Lean source tree'" % (
            _shell_quote(_runfile_path(ctx, staged_sources.marker)),
            _shell_quote(staged_sources.marker.path),
        ),
        "STAGED_SOURCES=${SOURCE_MARKER%/*}",
        "",
        "LEAN_HOME=" + _shell_quote(toolchain.toolchain_root),
        "if [ -z \"$LEAN_HOME\" ] || [ ! -d \"$LEAN_HOME\" ]; then",
        "  LEAN_HOME=${LEAN_EXE%/*}",
        "  LEAN_HOME=${LEAN_HOME%/*}",
        "fi",
        "LEAN_PATH_REL=" + _shell_quote(toolchain.lean_path),
        "LEAN_STDLIB=" + _shell_quote(_source_path(toolchain, toolchain.lean_path)),
        "if [ -z \"$LEAN_STDLIB\" ] || [ ! -d \"$LEAN_STDLIB\" ]; then",
        "  case $LEAN_PATH_REL in /*) LEAN_STDLIB=$LEAN_PATH_REL ;; *) LEAN_STDLIB=$LEAN_HOME/$LEAN_PATH_REL ;; esac",
        "fi",
        "[ -d \"$LEAN_STDLIB\" ] || die \"selected toolchain stdlib is missing: $LEAN_STDLIB\"",
        "LEAN_SRC_PATH_REL=" + _shell_quote(toolchain.lean_src_path),
        "LEAN_STDLIB_SRC=" + _shell_quote(_source_path(toolchain, toolchain.lean_src_path)),
        "if [ -n \"$LEAN_SRC_PATH_REL\" ] && { [ -z \"$LEAN_STDLIB_SRC\" ] || [ ! -d \"$LEAN_STDLIB_SRC\" ]; }; then",
        "  case $LEAN_SRC_PATH_REL in /*) LEAN_STDLIB_SRC=$LEAN_SRC_PATH_REL ;; *) LEAN_STDLIB_SRC=$LEAN_HOME/$LEAN_SRC_PATH_REL ;; esac",
        "fi",
        "if [ -n \"$LEAN_STDLIB_SRC\" ] && [ ! -d \"$LEAN_STDLIB_SRC\" ]; then",
        "  LEAN_STDLIB_SRC=",
        "fi",
        "",
        # The Lean server otherwise discovers the sibling `lake` executable and
        # runs `lake setup-file` for any buffer below a lakefile.  That would
        # silently replace this Bazel-declared closure and can mutate the source
        # tree.  Point LAKE at a path Bazel never declares so the server takes
        # its normal no-Lake fallback and keeps Bazel authoritative.
        "export LAKE=\"$RULES_LEAN_LAUNCHER.rules_lean_no_lake\"",
        "",
        "LEAN_PATH_VALUE=$LEAN_STDLIB",
        # Lean's own source search puts the nested Lake sources first to avoid
        # case-insensitive collisions between `src/lean/lake` and `src/lean`.
        "if [ -n \"$LEAN_STDLIB_SRC\" ] && [ -d \"$LEAN_STDLIB_SRC/lake\" ]; then",
        "  LEAN_SRC_PATH_VALUE=$LEAN_STDLIB_SRC/lake:$LEAN_STDLIB_SRC",
        "else",
        "  LEAN_SRC_PATH_VALUE=$LEAN_STDLIB_SRC",
        "fi",
    ]

    lines.extend([
        _append_line("LEAN_PATH_VALUE", "STAGED_MODULES"),
        _append_line("LEAN_SRC_PATH_VALUE", "STAGED_SOURCES"),
    ])

    for index, directory in enumerate(import_dirs):
        variable = "LEAN_IMPORT_ROOT_%d" % index
        lines.extend([
            "%s=$(resolve_runfile %s %s d) || die %s" % (
                variable,
                _shell_quote(_runfile_path(ctx, directory)),
                _shell_quote(directory.path),
                _shell_quote("cannot resolve declared Lake import directory " + directory.path),
            ),
            _append_line("LEAN_PATH_VALUE", variable),
        ])

    lines.extend([
        "export LEAN_PATH=\"$LEAN_PATH_VALUE\"",
        "export LEAN_SRC_PATH=\"$LEAN_SRC_PATH_VALUE\"",
        "exec \"$LEAN_EXE\" --server \"$@\"",
        "",
    ])

    executable = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(
        output = executable,
        content = "\n".join(lines),
        is_executable = True,
    )

    runtime_files = [toolchain.lean]
    if toolchain.libleanshared:
        runtime_files.append(toolchain.libleanshared)
    runfiles = ctx.runfiles(
        files = runtime_files + import_dirs + [staged_modules] + staged_sources.files,
    )
    for dep in ctx.attr.deps:
        runfiles = runfiles.merge(dep[DefaultInfo].default_runfiles)

    return [DefaultInfo(
        executable = executable,
        runfiles = runfiles,
    )]

lean_lsp_server = rule(
    implementation = _lean_lsp_server_impl,
    doc = """Runs the selected Lean toolchain's language server for a dependency closure.

    The executable preserves stdin, stdout, stderr, and the caller's working
    directory, making it suitable for `bazel run //:lean_lsp`.  LEAN_PATH and
    LEAN_SRC_PATH are built deterministically from the registered toolchain and
    the transitive LeanInfo outputs of `deps`.  Lake setup-file discovery is
    disabled so it cannot replace that Bazel-owned closure.
    Source navigation follows original source files through a separate symlink
    tree, while compiled modules retain their complete staged module families.
    """,
    attrs = {
        "deps": attr.label_list(
            doc = "Lean libraries and Lake packages visible to the language server.",
            mandatory = True,
            providers = [LeanInfo],
        ),
    },
    executable = True,
    toolchains = [_TOOLCHAIN_TYPE],
)
