# rules_lean/lean/lake.bzl
"""Rules for building external Lean packages via Lake.

Lean packages are *source* that must be compiled, and Lean's compile order is
dynamic (discovered from `import`s) while lakefiles are Turing-complete. Rather
than re-model each package's internal build graph in Bazel, we delegate the build
to Lake: `lean_lake_workspace` assembles the Bazel-fetched dependency sources into
a Lake workspace and runs `lake build` once (Lake owns ordering), and per-package
`lean_lake_library` targets expose the results (oleans on LEAN_PATH + static libs)
so first-party `lean_library` / `lean_binary` can depend on them.

See `lean/lake_repositories.bzl` (fetch + BUILD generation) and the `lean.deps`
module extension tag in `lean/extensions.bzl`.
"""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(":providers.bzl", "LeanInfo")
load(":private/compile.bzl", "lean_runtime_cc_info", "lean_runtime_runfiles", "leanc_inputs", "use_lean_static_runtime")

_TOOLCHAIN_TYPE = "@rules_lean//lean:toolchain_type"

LakeWorkspaceInfo = provider(
    doc = "Outputs of a single whole-closure `lake build`.",
    fields = {
        "lib_dirs": "dict mapping package name -> TreeArtifact of its oleans (the LEAN_PATH dir)",
        "static_libs": "dict mapping package name -> its static archive File",
        "all_lib_dirs": "list of every package's olean dir (the import closure)",
        "all_static_libs": "list of every package's static archive (the link closure)",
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
    outputs = []
    for pkg in ctx.attr.packages:
        d = ctx.actions.declare_directory("lake/" + ctx.label.name + "/" + pkg)
        a = ctx.actions.declare_file("lake/" + ctx.label.name + "/" + pkg + ".a")
        lib_dirs[pkg] = d
        static_libs[pkg] = a
        outputs.extend([d, a])

    # Without a root manifest Lake implicitly updates and can fetch omitted
    # transitive dependencies. Lock every synthetic require to its staged path.
    packages = []
    requires = ['name = "rules_lean_deps"\n']
    for pkg in ctx.attr.packages:
        subdir = ctx.attr.package_subdirs[pkg]
        path = ".lake/packages/" + pkg + ("/" + subdir if subdir else "")
        packages.append({"name": pkg, "type": "path", "dir": path, "inherited": False})
        requires.append("[[require]]\nname = %s\npath = %s\n" % (json.encode(pkg), json.encode(path)))
    lakefile_gen = ctx.actions.declare_file(ctx.label.name + ".lakefile.toml")
    ctx.actions.write(lakefile_gen, "\n".join(requires))
    manifest_gen = ctx.actions.declare_file(ctx.label.name + ".lake-manifest.json")
    ctx.actions.write(manifest_gen, json.encode({
        "version": "1.3.0",
        "name": "rules_lean_deps",
        "packagesDir": ".lake/packages",
        "packages": packages,
    }))

    setup_files = [lakefile_gen, manifest_gen, ctx.file.manifest]
    copy_tc = ""
    if ctx.file.lean_toolchain_file:
        setup_files.append(ctx.file.lean_toolchain_file)
        copy_tc = 'cp "{f}" "$W/lean-toolchain"'.format(f = ctx.file.lean_toolchain_file.path)

    # The hub repo lays out fetched sources under "<repo>/packages/<name>/...".
    # The vendored manifest sits at the repo root, so its dirname is that root.
    pkg_src_root = ctx.file.manifest.dirname + "/packages"

    # Capture runs after `cd "$W"`, so reference outputs via the saved execroot.
    # Prefer <lib>/lean when present; otherwise capture <lib>.  The selected
    # lean_lib name determines one exact archive; never silently pick another
    # archive or manufacture an empty one.
    capture = "\n".join([
        "\n".join([
            'LIBDIR="$W/.lake/packages/{pkg}{subdir}/.lake/build/lib"'.format(
                pkg = pkg,
                subdir = "/" + ctx.attr.package_subdirs[pkg] if ctx.attr.package_subdirs[pkg] else "",
            ),
            'mkdir -p "$EXECROOT/{out}"'.format(out = lib_dirs[pkg].path),
            'if [ -d "$LIBDIR/lean" ]; then SRC="$LIBDIR/lean"; else SRC="$LIBDIR"; fi',
            'if [ ! -d "$SRC" ]; then echo "missing Lake library directory for {pkg}: $SRC" >&2; exit 1; fi'.format(pkg = pkg),
            'cp -RL "$SRC/." "$EXECROOT/{out}/"'.format(out = lib_dirs[pkg].path),
            'A_PLAIN="$LIBDIR/lib{lib}.a"'.format(lib = ctx.attr.library_names[pkg]),
            'A_SCOPED="$LIBDIR/lib{pkg}_{lib}.a"'.format(pkg = pkg, lib = ctx.attr.library_names[pkg]),
            'if [ -f "$A_PLAIN" ] && [ -f "$A_SCOPED" ] && [ "$A_PLAIN" != "$A_SCOPED" ]; then echo "ambiguous selected Lake archive for {pkg}/{lib}: $A_PLAIN and $A_SCOPED" >&2; exit 1; fi'.format(
                pkg = pkg,
                lib = ctx.attr.library_names[pkg],
            ),
            'if [ -f "$A_PLAIN" ]; then A="$A_PLAIN"; elif [ -f "$A_SCOPED" ]; then A="$A_SCOPED"; else echo "missing selected Lake archive for {pkg}/{lib}; expected $A_PLAIN or $A_SCOPED" >&2; find "$LIBDIR" -maxdepth 1 -name "*.a" -print >&2 || true; exit 1; fi'.format(
                pkg = pkg,
                lib = ctx.attr.library_names[pkg],
            ),
            'cp "$A" "$EXECROOT/{a}"'.format(a = static_libs[pkg].path),
        ])
        for pkg in ctx.attr.packages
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
"{lake}" --no-cache build {build_targets}
{capture}
'''.format(
        lakefile_gen = lakefile_gen.path,
        manifest_gen = manifest_gen.path,
        copy_tc = copy_tc,
        pkg_src_root = pkg_src_root,
        lake = lake_exe,
        build_targets = " ".join(ctx.attr.build_targets),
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
        progress_message = "Building Lake packages (%s) for %s" % (", ".join(ctx.attr.build_targets), ctx.label),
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
            all_lib_dirs = [lib_dirs[p] for p in ctx.attr.packages],
            all_static_libs = [static_libs[p] for p in ctx.attr.packages],
        ),
    ]

lean_lake_workspace = rule(
    implementation = _lean_lake_workspace_impl,
    doc = "Runs one whole-closure `lake build` over fetched dependency sources. Internal; created by the lean.deps extension.",
    attrs = {
        "manifest": attr.label(mandatory = True, allow_single_file = True, doc = "The committed lake-manifest.json (lockfile); its directory roots the fetched sources."),
        "lean_toolchain_file": attr.label(allow_single_file = True, doc = "Optional lean-toolchain file copied into the workspace."),
        "expected_lean_version": attr.string(doc = "Lean version parsed from the workspace lean-toolchain pin."),
        "package_srcs": attr.label_list(allow_files = True, doc = "All fetched package sources (glob of packages/**)."),
        "packages": attr.string_list(mandatory = True, doc = "All package names in the manifest (one olean dir + archive each)."),
        "package_subdirs": attr.string_dict(mandatory = True, doc = "Manifest package name to source subdirectory."),
        "library_names": attr.string_dict(mandatory = True, doc = "Manifest package name to selected lean_lib name."),
        "build_targets": attr.string_list(mandatory = True, doc = "Lake targets to build, e.g. ['Protobuf:static', 'Binary:static']."),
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

    # Linking: pass each archive by path (robust to Lake's lib<pkg>_<Lib>.a naming)
    # in dependency order. Linking the whole closure is safe: the linker drops
    # unreferenced static members. The toolchain-owned runtime CcInfo is separate
    # so independent Lake/Lean branches share and deduplicate one LinkerInput.
    linker_input = cc_common.create_linker_input(
        owner = ctx.label,
        user_link_flags = depset([a.path for a in ws.all_static_libs]),
        additional_inputs = depset(ws.all_static_libs),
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
    },
    toolchains = [_TOOLCHAIN_TYPE],
    provides = [DefaultInfo, LeanInfo, CcInfo],
)
