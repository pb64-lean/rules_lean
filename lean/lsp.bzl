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

def _root_specs(path_entries, artifacts):
    """Pair every LEAN_PATH root with a declared artifact below that root."""
    result = []
    for root in path_entries:
        normalized = root.rstrip("/")
        anchor = None
        relative = ""
        prefix = normalized + "/"
        for artifact in artifacts:
            if artifact.path.startswith(prefix):
                anchor = artifact
                relative = artifact.path[len(prefix):]
                break
        result.append(struct(
            root = normalized,
            anchor = anchor,
            depth = len(relative.split("/")) if relative else 0,
        ))
    return result

def _append_line(variable, expression):
    return '{variable}="${{{variable}:+${variable}:}}${{{expression}}}"'.format(
        variable = variable,
        expression = expression,
    )

def _lean_lsp_server_impl(ctx):
    toolchain = ctx.toolchains[_TOOLCHAIN_TYPE].lean_toolchain
    deps_info = merge_lean_info(ctx.attr.deps)

    project_artifacts = depset(transitive = [
        deps_info.transitive_oleans,
        deps_info.transitive_ileans,
        deps_info.transitive_module_data,
        deps_info.transitive_sources,
    ])
    project_files = project_artifacts.to_list()
    roots = _root_specs(deps_info.lean_path_entries.to_list(), project_files)
    import_dirs = deps_info.transitive_import_dirs.to_list()

    lean_runfile = _runfile_path(ctx, toolchain.lean)

    lines = [
        "#!/bin/sh",
        "set -eu",
        "",
        "die() {",
        "  printf '%s\\n' \"lean_lsp_server: $*\" >&2",
        "  exit 1",
        "}",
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
        "    candidate=$(awk -v key=\"$logical\" 'index($0, key \" \") == 1 { print substr($0, length(key) + 2); exit }' \"$RUNFILES_MANIFEST_FILE\")",
        "    if [ -n \"$candidate\" ] && { [ \"$kind\" = d ] && [ -d \"$candidate\" ] || [ \"$kind\" = f ] && [ -e \"$candidate\" ]; }; then",
        "      printf '%s\\n' \"$candidate\"",
        "      return 0",
        "    fi",
        "    if [ \"$kind\" = d ]; then",
        "      candidate=$(awk -v key=\"$logical/\" '",
        "        index($0, key) == 1 {",
        "          split_at = index($0, \" \")",
        "          logical_file = substr($0, 1, split_at - 1)",
        "          physical = substr($0, split_at + 1)",
        "          suffix = substr(logical_file, length(key) + 1)",
        "          count = split(suffix, parts, \"/\")",
        "          for (i = 1; i <= count; i++) sub(\"/[^/]*$\", \"\", physical)",
        "          print physical",
        "          exit",
        "        }' \"$RUNFILES_MANIFEST_FILE\")",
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
        "resolve_root() {",
        "  resolved=$(resolve_runfile \"$1\" \"$2\" f) || return 1",
        "  depth=$3",
        "  while [ \"$depth\" -gt 0 ]; do",
        "    resolved=${resolved%/*}",
        "    depth=$((depth - 1))",
        "  done",
        "  printf '%s\\n' \"$resolved\"",
        "}",
        "",
        "LEAN_EXE=$(resolve_runfile %s %s f) || die 'cannot resolve the selected Lean executable'" % (
            _shell_quote(lean_runfile),
            _shell_quote(toolchain.lean.path),
        ),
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
        "case $0 in /*) RULES_LEAN_LAUNCHER=$0 ;; *) RULES_LEAN_LAUNCHER=$PWD/$0 ;; esac",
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

    for index, root in enumerate(roots):
        variable = "LEAN_PROJECT_ROOT_%d" % index
        if root.anchor:
            lines.append("%s=$(resolve_root %s %s %d) || die %s" % (
                variable,
                _shell_quote(_runfile_path(ctx, root.anchor)),
                _shell_quote(root.anchor.path),
                root.depth,
                _shell_quote("cannot resolve declared Lean module root " + root.root),
            ))
        else:
            lines.append("%s=$(resolve_runfile '' %s d) || die %s" % (
                variable,
                _shell_quote(root.root),
                _shell_quote("LeanInfo path has no declared artifact and is unavailable: " + root.root),
            ))
        lines.extend([
            _append_line("LEAN_PATH_VALUE", variable),
            _append_line("LEAN_SRC_PATH_VALUE", variable),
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

    transitive_runfiles = depset(
        direct = import_dirs,
        transitive = [project_artifacts],
    )
    runtime_files = [toolchain.lean]
    if toolchain.libleanshared:
        runtime_files.append(toolchain.libleanshared)
    runfiles = ctx.runfiles(
        files = runtime_files,
        transitive_files = transitive_runfiles,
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
