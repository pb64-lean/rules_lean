"""Expose a prebuilt Lake library to Bazel-native Lean targets.

The cache artifacts of a Lake library already contain the module layout that
Lean expects on LEAN_PATH.  Bazel cannot use a source directory as an action
input, however, so callers identify every import root with a marker file and
this rule stages the files below each marker's parent into a TreeArtifact.

Generated Lean C is compiled only when a consumer requests the CcInfo link
closure.  The resulting objects and archive are deliberately absent from
DefaultInfo and runfiles, which keeps import-only builds cheap.
"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "CC_TOOLCHAIN_ATTRS", "find_cpp_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(":private/compile.bzl", "create_lean_cc_info", "leanc_inputs", "use_lean_static_runtime")
load(":providers.bzl", "LeanInfo")

_TOOLCHAIN_TYPE = "@rules_lean//lean:toolchain_type"

def _normalized_version(version):
    return version[1:] if version.startswith("v") else version

def _validate_toolchain_version(ctx, toolchain):
    actual = _normalized_version(toolchain.version)
    expected = _normalized_version(ctx.attr.expected_lean_version)
    if actual != expected:
        fail(
            "lean_prebuilt_lake_library toolchain mismatch: prebuilt cache " +
            "requires Lean %s, registered toolchain is %s" %
            (ctx.attr.expected_lean_version, toolchain.version),
        )

def _validate_manifest_value(value, description):
    if "\t" in value or "\n" in value or "\r" in value:
        fail("%s contains a character unsupported by the import manifest: %r" % (description, value))

def _unique_files(files):
    by_path = {}
    for file in files:
        by_path[file.path] = file
    return [by_path[path] for path in sorted(by_path.keys())]

def _ordered_root_paths(markers):
    result = []
    seen = {}
    for marker in markers:
        if marker.is_directory:
            fail("lean_prebuilt_lake_library import_roots markers must be files, got directory %s" % marker.path)
        if marker.dirname not in seen:
            seen[marker.dirname] = True
            result.append(marker.dirname)
    return result

def _stage_import_roots(ctx):
    cache_files = _unique_files(ctx.files.srcs)
    root_paths = _ordered_root_paths(ctx.files.import_roots)
    import_dirs = []
    module_owners = {}

    if not root_paths:
        fail("lean_prebuilt_lake_library requires at least one import_roots marker")
    for file in cache_files:
        if file.is_directory:
            fail("lean_prebuilt_lake_library srcs must enumerate files, got directory %s" % file.path)

    for index, root_path in enumerate(root_paths):
        prefix = root_path + "/" if root_path else ""
        root_files = [file for file in cache_files if file.path.startswith(prefix)]
        if not root_files:
            fail("import root marker parent has no cache artifacts: %s" % root_path)
        members = [
            file
            for file in root_files
            if any([file.path.endswith(suffix) for suffix in [".olean", ".olean.private", ".olean.server", ".ir", ".ir.sig", ".ilean"]])
        ]
        oleans = [file for file in members if file.path.endswith(".olean")]
        if not oleans:
            fail("import root marker parent has no .olean artifacts in srcs: %s" % root_path)
        for olean in oleans:
            module = olean.path[len(prefix):-len(".olean")].replace("/", ".")
            if module in module_owners and module_owners[module] != root_path:
                fail("prebuilt import roots provide duplicate module %s: %s and %s" % (
                    module,
                    module_owners[module],
                    root_path,
                ))
            module_owners[module] = root_path

        staged = ctx.actions.declare_directory(
            "%s.imports/%d" % (ctx.label.name, index),
        )
        manifest = ctx.actions.declare_file(
            "%s.imports.%d.manifest" % (ctx.label.name, index),
        )
        manifest_lines = []
        for file in members:
            relative = file.path[len(prefix):]
            _validate_manifest_value(file.path, "prebuilt cache path")
            _validate_manifest_value(relative, "prebuilt import path")
            manifest_lines.append("%s\t%s" % (file.path, relative))

        ctx.actions.write(
            output = manifest,
            content = "\n".join(manifest_lines) + "\n",
        )
        ctx.actions.run_shell(
            arguments = [staged.path, manifest.path],
            command = r'''set -eu
OUT=$1
MANIFEST=$2
TAB="$(printf '\t')"
mkdir -p "$OUT"
directory=""
set --
while IFS="$TAB" read -r source relative; do
  [ -n "$source" ] || continue
  parent="${relative%/*}"
  [ "$parent" != "$relative" ] || parent="."
  if [ "$parent" != "$directory" ] || [ "$#" -ge 128 ]; then
    if [ "$#" -gt 0 ]; then cp -f "$@" "$OUT/$directory/"; fi
    directory="$parent"
    mkdir -p "$OUT/$directory"
    set --
  fi
  set -- "$@" "$source"
done < "$MANIFEST"
if [ "$#" -gt 0 ]; then cp -f "$@" "$OUT/$directory/"; fi
''',
            inputs = depset(direct = [manifest] + members),
            outputs = [staged],
            mnemonic = "LeanPrebuiltImports",
            progress_message = "Staging prebuilt Lean imports for %s" % ctx.label,
            use_default_shell_env = True,
            # The inputs are already materialized; copying them locally is cheaper
            # than transferring another complete library through the remote cache.
            execution_requirements = {"no-remote-cache": "1"},
        )
        import_dirs.append(staged)

    return import_dirs

def _compile_native_sources(ctx, toolchain):
    objects = []
    compiler_inputs = leanc_inputs(toolchain)
    lean_header = [header for header in toolchain.runtime_headers if header.path.endswith("/lean/lean.h")]
    if lean_header:
        include_dir = lean_header[0].dirname.rsplit("/", 1)[0]
    elif toolchain.toolchain_root:
        include_dir = toolchain.toolchain_root + "/" + toolchain.lean_include
    else:
        include_dir = toolchain.lean_include
    for source in _unique_files(ctx.files.native_srcs):
        if source.is_directory:
            fail("lean_prebuilt_lake_library native_srcs must enumerate .c files, got directory %s" % source.path)
        output = ctx.actions.declare_file(
            "%s.native/%s.o" % (ctx.label.name, source.path[:-2]),
        )
        args = ctx.actions.args()
        args.add("-c")
        args.add("-o", output)
        args.add("-I", include_dir)
        args.add("-fPIC")
        args.add("-O3")
        args.add("-DNDEBUG")
        args.add("-DLEAN_EXPORTING")
        args.add(source)
        ctx.actions.run(
            executable = toolchain.leanc,
            arguments = [args],
            inputs = depset(
                direct = [source],
                transitive = [compiler_inputs],
            ),
            outputs = [output],
            mnemonic = "LeanPrebuiltCCompile",
            progress_message = "Compiling prebuilt Lean C %s" % source.short_path,
        )
        objects.append(output)
    return objects

def _create_static_library(ctx, cc_toolchain, feature_configuration, objects):
    """Archives objects through Bazel's C++ API, including its param-file policy."""
    _, linking_outputs = cc_common.create_linking_context_from_compilation_outputs(
        actions = ctx.actions,
        name = ctx.label.name,
        feature_configuration = feature_configuration,
        cc_toolchain = cc_toolchain,
        compilation_outputs = cc_common.create_compilation_outputs(
            objects = depset(objects),
            # Lean emits PIC-compatible C. Register the same object closure in
            # both modes so the configured C++ feature set cannot select an
            # empty archive when PIC is active.
            pic_objects = depset(objects),
        ),
        disallow_dynamic_library = True,
    )
    library = linking_outputs.library_to_link
    if not library:
        fail("C++ toolchain did not produce a static library for %s" % ctx.label)
    if library.static_library:
        return library.static_library
    if library.pic_static_library:
        return library.pic_static_library
    fail("C++ toolchain produced no usable static archive for %s" % ctx.label)

def _lean_prebuilt_lake_library_impl(ctx):
    toolchain = ctx.toolchains[_TOOLCHAIN_TYPE].lean_toolchain
    _validate_toolchain_version(ctx, toolchain)

    import_dirs = _stage_import_roots(ctx)
    objects = _compile_native_sources(ctx, toolchain)

    cc_toolchain = find_cpp_toolchain(ctx)
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    static_library = None
    if objects:
        static_library = _create_static_library(
            ctx = ctx,
            cc_toolchain = cc_toolchain,
            feature_configuration = feature_configuration,
            objects = objects,
        )

    static_runtime = use_lean_static_runtime(ctx)
    cc_info = create_lean_cc_info(
        ctx = ctx,
        toolchain = toolchain,
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        static_lib = static_library,
        lean_headers = toolchain.runtime_headers,
        linkopts = ctx.attr.linkopts,
        static_runtime = static_runtime,
    )

    native_sources = depset(ctx.files.native_srcs)
    native_objects = depset(objects)
    lean_info = LeanInfo(
        # TreeArtifacts are opaque at analysis time.  Consumers put them on
        # LEAN_PATH directly instead of trying to restage individual oleans.
        olean_files = depset(),
        ilean_files = depset(),
        source_files = depset(),
        c_files = native_sources,
        o_files = native_objects,
        transitive_oleans = depset(),
        transitive_ileans = depset(),
        transitive_sources = depset(),
        transitive_source_origins = depset(),
        transitive_module_data = depset(),
        transitive_c_files = native_sources,
        transitive_o_files = native_objects,
        module_names = [],
        lean_path_entries = depset(),
        transitive_import_dirs = depset(import_dirs),
    )

    default_files = import_dirs
    native_outputs = objects + ([static_library] if static_library else [])
    return [
        DefaultInfo(
            files = depset(default_files),
            runfiles = ctx.runfiles(),
        ),
        lean_info,
        cc_info,
        OutputGroupInfo(
            native = depset(native_outputs),
            prebuilt_cache = depset(ctx.files.srcs),
            prebuilt_sources = depset(ctx.files.sources),
        ),
    ]

lean_prebuilt_lake_library = rule(
    implementation = _lean_prebuilt_lake_library_impl,
    doc = """Exposes an existing Lake cache as a Bazel Lean dependency.

    `srcs` contains the prebuilt cache artifacts.  Each file in `import_roots`
    marks a parent directory that must appear as one LEAN_PATH entry; markers
    are normally selected oleans already present in `srcs`.  `native_srcs`
    selects generated Lean C files to compile into a lazily requested archive.
    `sources` carries optional source assets in the `prebuilt_sources` output
    group without adding them to dependent executables' runfiles.
    """,
    attrs = {
        "srcs": attr.label_list(
            mandatory = True,
            allow_files = True,
            doc = "All prebuilt Lake cache artifacts.",
        ),
        "import_roots": attr.label_list(
            mandatory = True,
            allow_files = True,
            doc = "Marker files whose parent directories are LEAN_PATH roots.",
        ),
        "native_srcs": attr.label_list(
            allow_files = [".c"],
            doc = "Generated Lean C files compiled into the optional native archive.",
        ),
        "sources": attr.label_list(
            allow_files = True,
            doc = "Optional source files exposed through the prebuilt_sources output group.",
        ),
        "expected_lean_version": attr.string(
            mandatory = True,
            doc = "Lean version that produced the prebuilt artifacts.",
        ),
        "linkopts": attr.string_list(
            doc = "Additional native link options propagated to consumers.",
        ),
    } | CC_TOOLCHAIN_ATTRS,
    fragments = ["cpp"],
    toolchains = [_TOOLCHAIN_TYPE] + use_cc_toolchain(),
    provides = [DefaultInfo, LeanInfo, CcInfo],
)
