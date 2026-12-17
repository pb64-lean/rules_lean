# rules_lean/lean/lake.bzl
"""Rules for building external Lean packages via Lake.

Lean packages are *source* that must be compiled, and Lean's compile order is
dynamic (discovered from `import`s) while lakefiles are Turing-complete. Rather
than re-model each package's internal build graph in Bazel, we delegate the build
to Lake: `lean_lake_workspace` assembles the Bazel-fetched dependency sources into
a Lake workspace and builds the selected libraries together, and per-package
`lean_lake_library` targets expose the results (oleans on LEAN_PATH + static libs)
so first-party `lean_library` / `lean_binary` can depend on them.

See `lean/lake_repositories.bzl` (fetch + BUILD generation) and the `lean.deps`
module extension tag in `lean/extensions.bzl`.
"""

load("@bazel_skylib//lib:shell.bzl", "shell")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(":providers.bzl", "LeanInfo")
load(":private/compile.bzl", "lean_runtime_cc_info", "lean_runtime_runfiles", "leanc_inputs", "use_lean_static_runtime")
load(":private/lake_names.bzl", "lake_manifest_name", "lake_output_name", "lake_package_name")

_TOOLCHAIN_TYPE = "@rules_lean//lean:toolchain_type"

LakeWorkspaceInfo = provider(
    doc = "Outputs of a single whole-closure Lake build.",
    fields = {
        "lib_dirs": "dict mapping package name -> TreeArtifact of its oleans (the LEAN_PATH dir)",
        "static_libs": "dict mapping package name -> its static archive File",
        "all_lib_dirs": "list of every package's olean dir (the import closure)",
        "all_static_libs": "list of every package's static archive (the link closure)",
        "archive_order": "compiler response file listing archives in dependent-first order",
    },
)

def _toolchain(ctx):
    return ctx.toolchains[_TOOLCHAIN_TYPE].lean_toolchain

def _lean_lake_workspace_impl(ctx):
    toolchain = _toolchain(ctx)
    if not toolchain.lake:
        fail("lean_lake_workspace requires a Lean toolchain that provides `lake`; " +
             "configure the active toolchain with a lake executable.")
    if ctx.attr.expected_lean_version:
        actual_version = toolchain.version[1:] if toolchain.version.startswith("v") else toolchain.version
        if actual_version != ctx.attr.expected_lean_version:
            fail("lean_lake_workspace toolchain mismatch: lockfile workspace requires Lean %s, registered toolchain is %s" %
                 (ctx.attr.expected_lean_version, toolchain.version))

    # Per package: the oleans dir (for LEAN_PATH) and the static archive (for linking).
    lib_dirs = {}
    static_libs = {}
    archive_order = ctx.actions.declare_file(ctx.label.name + ".lake.rsp")
    outputs = [archive_order]

    # Lake requires a structured Name, while its paths and :deps output use
    # the unescaped spelling. A single component «foo.bar» differs from foo.bar.
    lake_names = {lake_package_name(n): lake_manifest_name(n) for n in ctx.attr.packages}
    if len(lake_names) != len(ctx.attr.packages):
        fail("Lake packages must have distinct on-disk names: %s" % ctx.attr.packages)
    package_names = sorted(lake_names)
    output_root = "lake/" + ctx.label.name
    stems = {pkg: lake_output_name(pkg) for pkg in package_names}
    for pkg in package_names:
        if pkg in ["", ".", ".."] or "/" in pkg:
            fail("Invalid Lake package directory %r" % pkg)
        d = ctx.actions.declare_directory(output_root + "/imports/" + stems[pkg])
        a = ctx.actions.declare_file(output_root + "/archives/" + stems[pkg] + ".a")
        lib_dirs[pkg] = d
        static_libs[pkg] = a
        outputs.extend([d, a])

    # Without a root manifest Lake implicitly updates and can fetch omitted
    # transitive dependencies. Lock every synthetic require to its staged path.
    packages = []
    paths = {}
    requires = ['name = "rules_lean_deps"\n']
    for pkg in package_names:
        subdir = ctx.attr.package_subdirs[pkg]
        path = ".lake/packages/" + pkg + ("/" + subdir if subdir else "")
        paths[pkg] = path
        packages.append({"name": lake_names[pkg], "type": "path", "dir": path, "inherited": False})
        requires.append("[[require]]\nname = %s\npath = %s\n" % (json.encode(lake_names[pkg]), json.encode(path)))
    lakefile_gen = ctx.actions.declare_file(ctx.label.name + ".lakefile.toml")
    ctx.actions.write(lakefile_gen, "\n".join(requires))
    manifest_gen = ctx.actions.declare_file(ctx.label.name + ".lake-manifest.json")
    ctx.actions.write(manifest_gen, json.encode({
        "version": "1.3.0",
        "name": "rules_lean_deps",
        "packagesDir": ".lake/packages",
        "packages": packages,
    }))

    setup_files = [lakefile_gen, manifest_gen, ctx.file.manifest, ctx.file._archive_order]
    copy_tc = ""
    if ctx.file.lean_toolchain_file:
        setup_files.append(ctx.file.lean_toolchain_file)
        copy_tc = 'cp "{f}" "$W/lean-toolchain"'.format(f = ctx.file.lean_toolchain_file.path)

    # The hub repo lays out fetched sources under "<repo>/packages/<name>/...".
    # The vendored manifest sits at the repo root, so its dirname is that root.
    pkg_src_root = ctx.file.manifest.dirname + "/packages"

    # One query builds all libraries and returns the exact archive paths in
    # target order. Lake uses the declared pkg.origName (which may differ from
    # the manifest alias) and the structured library Name for its mangling.
    build_targets = ["@%s/%s:static" % (lake_names[p], ctx.attr.library_names[p]) for p in package_names]
    # Older generated BUILD files explicitly listed the same static targets.
    selected = [lib + ":static" for lib in ctx.attr.library_names.values()]
    extra_targets = [t for t in ctx.attr.build_targets if t not in selected and t not in build_targets]
    capture = "\n".join([
        "\n".join([
            'LIBDIR="$W/"' + shell.quote(paths[pkg] + "/.lake/build/lib"),
            'if [ -d "$LIBDIR/lean" ]; then SRC="$LIBDIR/lean"; else SRC="$LIBDIR"; fi',
            'mkdir -p "$EXECROOT/{out}"'.format(out = lib_dirs[pkg].path),
            'cp -RL "$SRC/." "$EXECROOT/{out}/"'.format(out = lib_dirs[pkg].path),
            'if ! IFS= read -r A || [ ! -f "$A" ]; then echo "missing selected Lake archive for {pkg}" >&2; exit 1; fi'.format(pkg = pkg),
            'cp "$A" "$EXECROOT/{a}"'.format(a = static_libs[pkg].path),
        ])
        for pkg in package_names
    ])

    # Use the absolute toolchain root so lake and the lean/leanc executables it
    # invokes remain available outside sandbox symlink staging.
    lake_exe = (toolchain.toolchain_root + "/bin/lake") if toolchain.toolchain_root else toolchain.lake.path

    command = '''set -eu
EXECROOT="$PWD"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/.lake/packages"
cp "{lakefile_gen}" "$W/lakefile.toml"
cp "{manifest_gen}" "$W/lake-manifest.json"
{copy_tc}
cp -RL "{pkg_src_root}/." "$W/.lake/packages/"
chmod -R u+w "$W"
cd "$W"
bash "$EXECROOT/{order_script}" "{lake}" "{archive_dir}" {packages} > "$EXECROOT/{archive_order}"
{extra_build}
"{lake}" --no-cache query {build_targets} > "$W/archives"
{{
{capture}
if IFS= read -r extra; then echo "unexpected Lake query result: $extra" >&2; exit 1; fi
}} < "$W/archives"
'''.format(
        lakefile_gen = lakefile_gen.path,
        manifest_gen = manifest_gen.path,
        copy_tc = copy_tc,
        pkg_src_root = pkg_src_root,
        lake = lake_exe,
        order_script = ctx.file._archive_order.path,
        archive_dir = archive_order.dirname + "/" + output_root + "/archives",
        archive_order = archive_order.path,
        packages = " ".join([shell.quote(p + "/" + stems[p] + "/" + lake_names[p]) for p in package_names]),
        extra_build = '"%s" --no-cache build %s' % (lake_exe, " ".join([shell.quote(t) for t in extra_targets])) if extra_targets else "",
        build_targets = " ".join([shell.quote(t) for t in build_targets]),
        capture = capture,
    )

    ctx.actions.run_shell(
        command = command,
        inputs = depset(
            direct = ctx.files.package_srcs + setup_files,
            transitive = [toolchain.stdlib_files, leanc_inputs(toolchain)],
        ),
        outputs = outputs,
        tools = depset(direct = [toolchain.lake, toolchain.lean], transitive = [toolchain.lake_helpers]),
        # Lake and leanc invoke host tools such as git and cc.
        use_default_shell_env = True,
        mnemonic = "LakeBuild",
        progress_message = "Building Lake packages (%s) for %s" % (", ".join(build_targets), ctx.label),
        # Run outside the sandbox so lake can reach the configured Lean installation
        # and a writable scratch tree. The synthesized lakefile path-requires only
        # the fetched local sources.
        execution_requirements = {"no-sandbox": "1"},
    )

    return [
        DefaultInfo(files = depset(outputs)),
        LakeWorkspaceInfo(
            lib_dirs = lib_dirs,
            static_libs = static_libs,
            all_lib_dirs = lib_dirs.values(),
            all_static_libs = static_libs.values(),
            archive_order = archive_order,
        ),
    ]

lean_lake_workspace = rule(
    implementation = _lean_lake_workspace_impl,
    doc = "Runs one whole-closure Lake build over fetched dependency sources. Internal; created by the lean.deps extension.",
    attrs = {
        "manifest": attr.label(mandatory = True, allow_single_file = True, doc = "The committed lake-manifest.json (lockfile); its directory roots the fetched sources."),
        "lean_toolchain_file": attr.label(allow_single_file = True, doc = "Optional lean-toolchain file copied into the workspace."),
        "expected_lean_version": attr.string(doc = "Lean version parsed from the workspace lean-toolchain pin."),
        "package_srcs": attr.label_list(allow_files = True, doc = "All fetched package sources (glob of packages/**)."),
        "packages": attr.string_list(mandatory = True, doc = "Package names as spelled in the manifest, including guillemets."),
        "package_subdirs": attr.string_dict(mandatory = True, doc = "Unescaped package name to source subdirectory."),
        "library_names": attr.string_dict(mandatory = True, doc = "Unescaped package name to selected lean_lib name."),
        "build_targets": attr.string_list(doc = "Additional Lake targets to build. Selected lean_lib archives are always built."),
        "_archive_order": attr.label(default = "//lean:private/lake_archive_order.sh", allow_single_file = True),
    },
    toolchains = [_TOOLCHAIN_TYPE],
)

def _lean_lake_library_impl(ctx):
    toolchain = _toolchain(ctx)
    static_runtime = use_lean_static_runtime(ctx)
    ws = ctx.attr.workspace[LakeWorkspaceInfo]
    pkg = ctx.attr.package
    if pkg not in ws.lib_dirs:
        fail("package '%s' is not in the Lake workspace; available: %s" % (pkg, sorted(ws.lib_dirs.keys())))
    own_dir = ws.lib_dirs[pkg]
    own_lib = ws.static_libs[pkg]

    # Imports: expose the whole built closure on LEAN_PATH (Lean only loads what is
    # actually imported, so over-inclusion is harmless and avoids modeling edges).
    lean_info = LeanInfo(
        olean_files = depset(),
        ilean_files = depset(),
        source_files = depset(),
        c_files = depset(),
        o_files = depset(),
        transitive_oleans = depset(),
        transitive_ileans = depset(),
        transitive_sources = depset(),
        transitive_source_origins = depset(),
        transitive_module_data = depset(),
        transitive_c_files = depset(),
        transitive_o_files = depset(),
        module_names = [],
        lean_path_entries = depset(),
        transitive_import_dirs = depset(ws.all_lib_dirs),
    )

    # Lake resolves the graph at execution time, including lakefile.lean code.
    # Both platforms consume the same order. Also allow GNU linkers to rescan.
    link_flags = ["@" + ws.archive_order.path]
    if len(ws.all_static_libs) > 1 and ctx.target_platform_has_constraint(ctx.attr._linux[platform_common.ConstraintValueInfo]):
        link_flags = ["-Wl,--start-group"] + link_flags + ["-Wl,--end-group"]
    linker_input = cc_common.create_linker_input(
        owner = ctx.label,
        user_link_flags = depset(link_flags),
        additional_inputs = depset(ws.all_static_libs + [ws.archive_order]),
    )
    own_cc_info = CcInfo(
        linking_context = cc_common.create_linking_context(
            linker_inputs = depset([linker_input]),
        ),
    )
    cc_info = cc_common.merge_cc_infos(
        direct_cc_infos = [own_cc_info],
        cc_infos = [lean_runtime_cc_info(toolchain, static_runtime)],
    )

    runfiles = ctx.runfiles(files = ws.all_lib_dirs + ws.all_static_libs + lean_runtime_runfiles(toolchain, static_runtime))
    return [
        DefaultInfo(files = depset([own_dir, own_lib]), runfiles = runfiles),
        lean_info,
        cc_info,
    ]

lean_lake_library = rule(
    implementation = _lean_lake_library_impl,
    doc = """Exposes one Lake-built package so first-party lean_library / lean_binary can depend on it.

    Provides LeanInfo (the built package oleans on LEAN_PATH) and CcInfo (the
    package static libraries, for linking into a lean_binary). Created per package
    by the lean.deps extension; depend on it as `@<hub>//<package>`.
    """,
    attrs = {
        "workspace": attr.label(mandatory = True, providers = [LakeWorkspaceInfo], doc = "The lean_lake_workspace that built the closure."),
        "package": attr.string(mandatory = True, doc = "The manifest package name this target exposes."),
        "_linux": attr.label(default = "@platforms//os:linux"),
    },
    toolchains = [_TOOLCHAIN_TYPE],
    provides = [DefaultInfo, LeanInfo, CcInfo],
)
