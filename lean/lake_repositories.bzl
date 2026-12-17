# rules_lean/lean/lake_repositories.bzl
"""Repository rule backing the `lean.deps` module extension.

Reads a committed lake-manifest.json, fetches each package at its pinned revision
into `packages/<name>/`, and generates a BUILD with one lean_lake_workspace and
one lean_lake_library target per package.
"""

load(":private/lake_names.bzl", "lake_package_name")

def _scan_toml_libs(content):
    """Best-effort: the lean_lib names declared in a lakefile.toml, in order."""
    names = []
    in_lib = False
    for raw in content.split("\n"):
        line = raw.strip()
        if line.startswith("[["):
            in_lib = line.startswith("[[lean_lib]]")
            continue
        if line.startswith("["):
            in_lib = False
            continue
        if in_lib and line.startswith("name"):
            parts = line.split("=", 1)
            if len(parts) == 2:
                val = parts[1].strip().strip(",").strip().strip('"').strip("'")
                if val:
                    names.append(val)
    return names

def _primary_lib(repository_ctx, name, subdir, overrides):
    """Determine one unambiguous Lean library name to build for a package."""
    if name in overrides:
        value = overrides[name].strip()
        if not value:
            fail("lean.deps libraries[%r] must not be empty" % name)
        return value
    base = "packages/" + name + ("/" + subdir if subdir else "")
    toml = repository_ctx.path(base + "/lakefile.toml")
    if toml.exists:
        libs = _scan_toml_libs(repository_ctx.read(toml))
        if len(libs) == 1:
            return libs[0]
        if len(libs) > 1:
            fail("Lake package %r declares multiple lean_lib targets %s; select one with libraries = {%r: \"...\"}" % (name, libs, name))
        fail("Lake package %r declares no statically discoverable lean_lib; select one with libraries = {%r: \"...\"}" % (name, name))
    if repository_ctx.path(base + "/lakefile.lean").exists:
        fail("Lake package %r uses Turing-complete lakefile.lean; select its lean_lib with libraries = {%r: \"...\"}" % (name, name))
    fail("Lake package %r has no lakefile.toml or lakefile.lean under %s" % (name, base))

def _git_fetch(repository_ctx, url, rev, dest):
    git = repository_ctx.which("git")
    if not git:
        fail("`git` not found on PATH; it is required to fetch Lake dependencies.")
    repository_ctx.execute(["mkdir", "-p", dest])
    repository_ctx.execute([git, "-C", dest, "init", "-q"])
    repository_ctx.execute([git, "-C", dest, "remote", "add", "origin", url])
    fetch = repository_ctx.execute([git, "-C", dest, "fetch", "-q", "--depth", "1", "origin", rev])
    if fetch.return_code != 0:
        # Some servers/revs don't allow shallow fetch-by-sha; fall back to a full fetch.
        full = repository_ctx.execute([git, "-C", dest, "fetch", "-q", "origin"])
        if full.return_code != 0:
            fail("git fetch failed for %s@%s:\n%s" % (url, rev, fetch.stderr + full.stderr))
    co = repository_ctx.execute([git, "-C", dest, "checkout", "-q", "--detach", rev])
    if co.return_code != 0:
        fail("git checkout %s failed for %s:\n%s" % (rev, url, co.stderr))
    head = repository_ctx.execute([git, "-C", dest, "rev-parse", "HEAD"])
    if head.return_code != 0 or head.stdout.strip() != rev:
        fail("git checkout for %s did not resolve to the locked commit %s" % (url, rev))
    repository_ctx.delete(dest + "/.git")

def lake_library_overrides(manifest_names, libraries):
    """Resolve lean.deps overrides using the repository's public-to-manifest name map."""
    overrides = {}
    for key, library in libraries.items():
        # Re-parsing the public spelling of A.«02».B would turn A.02.B into A.2.B.
        matches = [name for name, raw in manifest_names.items() if key == name or key == raw]
        if len(matches) > 1:
            fail("lean.deps libraries key %r is ambiguous between packages %s" % (key, sorted(matches)))
        name = matches[0] if matches else lake_package_name(key)
        if name in overrides:
            fail("lean.deps libraries selects package %r more than once" % name)
        overrides[name] = library
    unknown_overrides = sorted([name for name in overrides if name not in manifest_names])
    if unknown_overrides:
        fail("lean.deps libraries contains package(s) absent from the manifest: %s" % unknown_overrides)
    return overrides

def _lean_lake_hub_repository_impl(repository_ctx):
    manifest_path = repository_ctx.path(repository_ctx.attr.manifest)
    manifest = json.decode(repository_ctx.read(manifest_path))
    packages = manifest.get("packages", [])

    manifest_names = {}
    library_names = {}
    package_subdirs = {}

    # Validate the whole lockfile before fetching anything. inputRev can record
    # a branch or tag, but rev must identify the commit itself.
    for pkg in packages:
        if pkg.get("type") != "git":
            fail("lean.deps supports only git packages; '%s' is type '%s'." % (pkg.get("name"), pkg.get("type")))
        # Lake writes e.g. «foo-bar» in JSON but uses foo-bar on disk.
        name = lake_package_name(pkg["name"])
        if name in ["", ".", ".."] or "/" in name or name in package_subdirs:
            fail("lean.deps invalid or duplicate package name %r" % name)
        rev = pkg.get("rev")
        if type(rev) != "string" or len(rev) != 40 or not all([c in "0123456789abcdef" for c in rev.lower().elems()]):
            fail("lean.deps package %r requires a full 40-hex Git commit in rev, got %r" % (name, rev))
        subdir = pkg.get("subDir") or ""
        if subdir.startswith("/") or ".." in subdir.split("/"):
            fail("lean.deps package %r has a subDir outside its checkout: %r" % (name, subdir))
        package_subdirs[name] = subdir
        manifest_names[name] = pkg["name"]

    overrides = lake_library_overrides(manifest_names, repository_ctx.attr.libraries)

    # The root manifest is flat. Give Lake deterministic inputs and obtain
    # the actual link order from each package's resolved direct dependencies.
    all_names = sorted(package_subdirs)
    for pkg in packages:
        name = lake_package_name(pkg["name"])
        rev = pkg["rev"].lower()
        repository_ctx.report_progress("Fetching Lake package %s@%s" % (name, rev))
        _git_fetch(repository_ctx, pkg["url"], rev, "packages/" + name)

        # Build every package's primary library :static (direct AND transitive), so
        # each package's static archive is available for downstream linking. Lake
        # orders the build (a package's dependencies are built first).
        library_names[name] = _primary_lib(repository_ctx, name, package_subdirs[name], overrides)

    # Copy the manifest and optional Lean version pin into the generated workspace.
    # The build action synthesizes a path-only lakefile and matching manifest.
    repository_ctx.file("lake-manifest.json", repository_ctx.read(manifest_path), executable = False)

    tc_attr = ""
    expected_version_attr = ""
    if repository_ctx.attr.lean_toolchain:
        tc_path = repository_ctx.path(repository_ctx.attr.lean_toolchain)
        toolchain_spec = repository_ctx.read(tc_path).strip()
        if not toolchain_spec:
            fail("lean_toolchain file must not be empty")
        repository_ctx.file("lean-toolchain", toolchain_spec + "\n", executable = False)
        tc_attr = '    lean_toolchain_file = "lean-toolchain",\n'
        expected_version = toolchain_spec.rsplit(":", 1)[-1]
        if expected_version.startswith("v"):
            expected_version = expected_version[1:]
        expected_version_attr = '    expected_lean_version = "%s",\n' % expected_version

    build = '''# Auto-generated by lean.deps (rules_lean). Do not edit.
load("@rules_lean//lean:lake.bzl", "lean_lake_workspace")

package(default_visibility = ["//visibility:public"])

# Lake builds all selected libraries in one query.
lean_lake_workspace(
    name = "_workspace",
    manifest = "lake-manifest.json",
{tc_attr}{expected_version_attr}    package_srcs = glob(["packages/**"], exclude = ["**/.git/**"], allow_empty = True),
    packages = {packages},
    package_subdirs = {package_subdirs},
    library_names = {library_names},
)
'''.format(
        tc_attr = tc_attr,
        expected_version_attr = expected_version_attr,
        packages = repr([manifest_names[n] for n in all_names]),
        package_subdirs = repr(package_subdirs),
        library_names = repr(library_names),
    )
    repository_ctx.file("BUILD.bazel", build, executable = False)

    # One Bazel package per dependency so it can be depended on as @<hub>//<package>.
    for n in all_names:
        repository_ctx.file(
            n + "/BUILD.bazel",
            '''# Auto-generated by lean.deps (rules_lean). Do not edit.
load("@rules_lean//lean:lake.bzl", "lean_lake_library")

package(default_visibility = ["//visibility:public"])

lean_lake_library(
    name = {n},
    workspace = "//:_workspace",
    package = {n},
)
'''.format(n = repr(n)),
            executable = False,
        )

lean_lake_hub_repository = repository_rule(
    implementation = _lean_lake_hub_repository_impl,
    doc = "Fetches Lake dependencies from a lake-manifest.json and generates lean_lake_library targets.",
    attrs = {
        "manifest": attr.label(mandatory = True, allow_single_file = True, doc = "The committed lake-manifest.json (lockfile)."),
        "lakefile": attr.label(mandatory = True, allow_single_file = True, doc = "The workspace lakefile (lakefile.toml / lakefile.lean)."),
        "lean_toolchain": attr.label(allow_single_file = True, doc = "Optional lean-toolchain file to vendor into the workspace."),
        "libraries": attr.string_dict(doc = "Explicit package-name to lean_lib-name overrides."),
    },
)
