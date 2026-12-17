# rules_lean/lean/mathlib_repositories.bzl
"""Repository materialization for an exactly pinned Mathlib cache closure.

This rule is intentionally separate from the module extension wiring.  It reads
the consuming workspace's Lake lockfile, checks out the exact Mathlib commit,
validates that Mathlib's own lockfile and toolchain agree with the consumer, and
materializes the official Lake cache into a generated Bazel repository.
"""

_MATHLIB_PACKAGE = "mathlib"
_CHECKOUT = "mathlib"
_BOOTSTRAP_TOOL = ".rules_lean_tools/cache"
_IMPORT_MARKER = ".rules_lean_import_root"
_HEX_DIGITS = "0123456789abcdef"
_IDENT_START = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_"
_IDENT_CONTINUE = _IDENT_START + "0123456789'"
# Inventory the sidecars in one pass. Reading each artifact to check its
# size would load large binary files into the repository evaluator.
MATHLIB_SIDECAR_QUERY = [
    "-type", "f", "-size", "+0c", "(",
    "-name", "*.ilean", "-o",
    "-name", "*.ir", "-o",
    "-name", "*.ir.sig", "-o",
    "-name", "*.olean.private", "-o",
    "-name", "*.olean.server",
    ")", "-print",
]
_PIN_FIELDS = [
    "type",
    "url",
    "rev",
    "subDir",
    "manifestFile",
    "configFile",
]

def _tail(value, limit = 4000):
    if len(value) <= limit:
        return value
    return "...<truncated>\n" + value[-limit:]

def _command_failure(argv, result):
    details = []
    if result.stdout:
        details.append("stdout:\n" + _tail(result.stdout))
    if result.stderr:
        details.append("stderr:\n" + _tail(result.stderr))
    return "command failed (exit %d): %s%s" % (
        result.return_code,
        " ".join([str(arg) for arg in argv]),
        "\n" + "\n".join(details) if details else "",
    )

def _execute(repository_ctx, argv, **kwargs):
    result = repository_ctx.execute(argv, **kwargs)
    if result.return_code != 0:
        fail(_command_failure(argv, result))
    return result

def _read_json(repository_ctx, label, description):
    path = repository_ctx.path(label)
    if not path.exists:
        fail("%s does not exist: %s" % (description, path))
    content = repository_ctx.read(path)
    if not content.strip():
        fail("%s must not be empty: %s" % (description, path))
    value = json.decode(content)
    if type(value) != "dict":
        fail("%s must contain a JSON object: %s" % (description, path))
    return struct(content = content, value = value)

def _require_full_commit(rev, description):
    if type(rev) != "string" or len(rev) != 40:
        fail("%s must be a full 40-character Git commit, got %r" % (description, rev))
    for char in rev.elems():
        if char not in _HEX_DIGITS:
            fail("%s must be a lowercase hexadecimal Git commit, got %r" % (description, rev))

def _manifest_packages(manifest, description):
    version = manifest.get("version")
    if type(version) != "string" or not version:
        fail("%s has no non-empty string 'version'" % description)
    packages = manifest.get("packages")
    if type(packages) != "list":
        fail("%s has no 'packages' array" % description)

    by_name = {}
    for package in packages:
        if type(package) != "dict":
            fail("%s contains a non-object package entry" % description)
        name = package.get("name")
        if type(name) != "string" or not name:
            fail("%s contains a package without a non-empty string name" % description)
        if name in by_name:
            fail("%s contains duplicate package name %r" % (description, name))
        by_name[name] = package
    return struct(version = version, by_name = by_name)

def _mathlib_pin(root_packages):
    if _MATHLIB_PACKAGE not in root_packages:
        fail("the root Lake manifest does not pin a %r package" % _MATHLIB_PACKAGE)
    package = root_packages[_MATHLIB_PACKAGE]
    if package.get("type") != "git":
        fail("the root Lake manifest must pin Mathlib as a git package, got type %r" % package.get("type"))
    url = package.get("url")
    if type(url) != "string" or not url:
        fail("the root Lake manifest's Mathlib package has no non-empty git URL")
    if package.get("subDir") not in [None, ""]:
        fail("Mathlib package subDir must be empty, got %r" % package.get("subDir"))
    rev = package.get("rev")
    _require_full_commit(rev, "the root Lake manifest's Mathlib revision")
    return struct(url = url, rev = rev)

def _validate_closure(root, upstream):
    if root.version != upstream.version:
        fail("Lake manifest schema mismatch: root uses %r but pinned Mathlib uses %r" % (root.version, upstream.version))

    for name in sorted(upstream.by_name.keys()):
        expected = upstream.by_name[name]
        if expected.get("type") != "git":
            fail("pinned Mathlib's manifest package %r is not git-backed (type %r)" % (name, expected.get("type")))
        _require_full_commit(expected.get("rev"), "pinned Mathlib manifest revision for %r" % name)
        if name not in root.by_name:
            fail("root Lake manifest omits package %r required by pinned Mathlib" % name)
        actual = root.by_name[name]
        for field in _PIN_FIELDS:
            if actual.get(field) != expected.get(field):
                fail("root Lake manifest overrides Mathlib dependency %r field %r: expected %r, got %r" % (
                    name,
                    field,
                    expected.get(field),
                    actual.get(field),
                ))

def _toolchain_spec(content, description):
    stripped = content.strip()
    if not stripped:
        fail("%s must not be empty" % description)
    if "\n" in stripped or "\r" in stripped:
        fail("%s must contain exactly one toolchain spec" % description)
    pieces = stripped.rsplit(":", 1)
    if len(pieces) != 2 or not pieces[0] or not pieces[1]:
        fail("%s is not a canonical '<origin>:<version>' toolchain spec: %r" % (description, stripped))
    selected = pieces[1]
    if not selected.startswith("v") or len(selected) == 1:
        fail("Mathlib cache materialization requires an exact versioned Lean toolchain pin, got %r" % stripped)
    return struct(spec = stripped, version = selected[1:])

def _validate_toolchain_executable(repository_ctx, executable, marker, expected_version, description):
    result = _execute(repository_ctx, [executable, "--version"], timeout = 60, quiet = True)
    output = (result.stdout + "\n" + result.stderr).strip()
    start = output.find(marker)
    if start < 0:
        fail("could not read Lean version from configured %s --version output: %r" % (description, output))
    actual = output[start + len(marker):].split(",", 1)[0].split(")", 1)[0].strip()
    if actual != expected_version:
        fail("configured %s uses Lean %s, but pinned Mathlib requires Lean %s" % (
            description,
            actual,
            expected_version,
        ))

def _validate_module_roots(module_roots):
    if not module_roots:
        fail("module_roots must contain at least one Lean module name")
    seen = {}
    for module in module_roots:
        if not module:
            fail("module_roots must not contain an empty module name")
        if module in seen:
            fail("module_roots contains duplicate module %r" % module)
        seen[module] = True
        components = module.split(".")
        for component in components:
            if not component or component[0] not in _IDENT_START:
                fail("module_roots entry %r is not a dotted Lean module name" % module)
            for char in component[1:].elems():
                if char not in _IDENT_CONTINUE:
                    fail("module_roots entry %r is not a dotted Lean module name" % module)

def _checkout_mathlib(repository_ctx, git, url, rev):
    checkout = str(repository_ctx.path(_CHECKOUT))
    _execute(repository_ctx, [git, "init", "--quiet", checkout], timeout = 60, quiet = True)
    _execute(repository_ctx, [git, "-C", checkout, "remote", "add", "origin", url], timeout = 60, quiet = True)
    fetch = [
        git,
        "-C",
        checkout,
        "-c",
        "protocol.version=2",
        "fetch",
        "--quiet",
        "--depth=1",
        "--no-tags",
        "origin",
        rev,
    ]
    _execute(repository_ctx, fetch, timeout = 600, quiet = True)
    _execute(repository_ctx, [git, "-C", checkout, "-c", "advice.detachedHead=false", "checkout", "--quiet", "--detach", "FETCH_HEAD"], timeout = 60, quiet = True)

    actual = _execute(repository_ctx, [git, "-C", checkout, "rev-parse", "HEAD"], timeout = 60, quiet = True).stdout.strip()
    if actual != rev:
        fail("Mathlib checkout resolved to %s, expected exactly %s" % (actual, rev))
    shallow = _execute(repository_ctx, [git, "-C", checkout, "rev-parse", "--is-shallow-repository"], timeout = 60, quiet = True).stdout.strip()
    if shallow != "true":
        fail("Mathlib checkout at %s is not shallow" % rev)

def _path_environment(repository_ctx, lean, lake):
    directories = []
    for executable in [lean, lake]:
        directory = str(executable.dirname)
        if directory not in directories:
            directories.append(directory)
    inherited = repository_ctx.os.environ.get("PATH", "")
    if inherited:
        directories.append(inherited)
    return ":".join(directories)

def _find(repository_ctx, arguments, environment):
    find = repository_ctx.which("find")
    if not find:
        fail("`find` was not found on PATH; it is required to inventory Mathlib cache artifacts")
    result = _execute(
        repository_ctx,
        [find, _CHECKOUT] + arguments,
        timeout = 300,
        quiet = True,
        working_directory = str(repository_ctx.path(".")),
        environment = environment,
    )
    return sorted([line for line in result.stdout.splitlines() if line])

def _import_directories(repository_ctx, environment):
    candidates = _find(repository_ctx, [
        "-type",
        "d",
        "-path",
        "*/.lake/build/lib/lean",
        "-print",
    ], environment)
    oleans = _find(repository_ctx, ["-type", "f", "-name", "*.olean", "-print"], environment)
    result = []
    for candidate in candidates:
        if [path for path in oleans if path.startswith(candidate + "/")]:
            result.append(candidate)
    return result

def _artifact_problem(repository_ctx, module_roots, import_dirs, environment):
    if not import_dirs:
        return "the materialized checkout contains no Lake import directory with .olean files"

    all_oleans = _find(repository_ctx, ["-type", "f", "-name", "*.olean", "-print"], environment)
    all_ileans = _find(repository_ctx, ["-type", "f", "-name", "*.ilean", "-print"], environment)
    sidecars = {path: True for path in _find(repository_ctx, MATHLIB_SIDECAR_QUERY, environment)}
    all_native = _find(repository_ctx, ["-type", "f", "-path", "*/.lake/build/ir/*.c", "-print"], environment)
    olean_set = {path: True for path in all_oleans}
    native_set = {path: True for path in all_native}
    module_owners = {}
    expected_native = {}

    for import_dir in import_dirs:
        prefix = import_dir + "/"
        package_root = import_dir[:-len("/.lake/build/lib/lean")]
        for olean in all_oleans:
            if not olean.startswith(prefix):
                continue
            relative = olean[len(prefix):-len(".olean")]
            module = relative.replace("/", ".")
            if module in module_owners:
                return "duplicate materialized Lean module %s appears in %s and %s" % (
                    module,
                    module_owners[module],
                    import_dir,
                )
            module_owners[module] = import_dir

            required = [
                import_dir + "/" + relative + ".ilean",
                import_dir + "/" + relative + ".ir",
                import_dir + "/" + relative + ".ir.sig",
                import_dir + "/" + relative + ".olean.private",
                import_dir + "/" + relative + ".olean.server",
            ]
            for path in required:
                if path not in sidecars:
                    return "materialized module %s requires a non-empty regular cache file at %s" % (module, path)
            native = package_root + "/.lake/build/ir/" + relative + ".c"
            if native not in native_set:
                return "materialized module %s is missing required generated C artifact %s" % (module, native)
            expected_native[native] = True

    if not module_owners:
        return "the materialized checkout contains no complete Lean module families"
    for ilean in all_ileans:
        olean = ilean[:-len(".ilean")] + ".olean"
        if olean not in olean_set:
            return "materialized .ilean has no matching .olean: %s" % ilean
    for native in all_native:
        if native not in expected_native:
            return "materialized generated C has no matching import module: %s" % native

    for module in module_roots:
        if module not in module_owners:
            return "requested module root %s has no materialized .olean" % module

    # A cache miss can omit a whole family, leaving no orphan files to find.
    # Resolve every import with only this checkout and the selected Lean stdlib.
    command = [
        repository_ctx.path(repository_ctx.attr.lean),
        "--run",
        repository_ctx.path(repository_ctx.attr._check_imports),
    ] + module_roots
    result = repository_ctx.execute(
        command,
        environment = dict(environment, LEAN_PATH = ":".join(import_dirs)),
        timeout = repository_ctx.attr.execution_timeout,
        quiet = True,
    )
    if result.return_code != 0:
        return "incomplete Mathlib import closure: " + _command_failure(command, result)
    return ""

def _bootstrap_cache_client(repository_ctx, lake, environment):
    command = [lake, "build", "cache"]
    repository_ctx.report_progress("Bootstrapping the pinned Mathlib cache client")
    result = repository_ctx.execute(
        command,
        timeout = repository_ctx.attr.execution_timeout,
        quiet = False,
        working_directory = str(repository_ctx.path(_CHECKOUT)),
        environment = environment,
    )
    if result.return_code != 0:
        fail("could not bootstrap the pinned Mathlib cache client:\n%s" % _command_failure(command, result))

    built = repository_ctx.path(_CHECKOUT + "/.lake/build/bin/cache")
    if not built.exists:
        fail("Mathlib cache client build produced no executable at %s" % built)
    copied = repository_ctx.path(_BOOTSTRAP_TOOL)
    repository_ctx.file(_BOOTSTRAP_TOOL, "", executable = True)
    cp = repository_ctx.which("cp")
    if not cp:
        fail("`cp` was not found on PATH; it is required to isolate the Mathlib cache client")
    _execute(repository_ctx, [cp, built, copied], timeout = 60, quiet = True)

    # The helper is necessarily compiled from the pinned sources.  Remove every
    # artifact produced while building it before asking the copied executable
    # for the requested official-cache closure, so helper modules can never
    # leak into @mathlib//:Mathlib.
    build_dirs = _find(repository_ctx, [
        "-type",
        "d",
        "-path",
        "*/.lake/build",
        "-prune",
        "-print",
    ], environment)
    for build_dir in sorted(build_dirs, reverse = True):
        repository_ctx.delete(build_dir)
    remaining = _find(repository_ctx, [
        "-type",
        "d",
        "-path",
        "*/.lake/build",
        "-prune",
        "-print",
    ], environment)
    if remaining:
        fail("could not isolate Mathlib cache bootstrap outputs: %s" % remaining)
    return copied

def _materialize_cache(repository_ctx, lake, cache_client, module_roots, environment):
    command = [lake, "env", cache_client, "get"] + module_roots
    repository_ctx.report_progress("Downloading official Mathlib cache for %s" % ", ".join(module_roots))
    result = repository_ctx.execute(
        command,
        timeout = repository_ctx.attr.execution_timeout,
        quiet = False,
        working_directory = str(repository_ctx.path(_CHECKOUT)),
        environment = environment,
    )
    if result.return_code != 0:
        return struct(ok = False, problem = _command_failure(command, result))

    import_dirs = _import_directories(repository_ctx, environment)
    problem = _artifact_problem(repository_ctx, module_roots, import_dirs, environment)
    return struct(ok = not problem, problem = problem, import_dirs = import_dirs)

def _source_fallback(repository_ctx, lake, module_roots, environment, cache_problem):
    if not repository_ctx.attr.allow_source_fallback:
        fail("Mathlib cache materialization failed and source fallback is disabled:\n%s\n" % cache_problem +
             "Set allow_source_fallback = True only when an explicit, potentially expensive source build is acceptable.")

    repository_ctx.report_progress("Mathlib cache incomplete; building the pinned closure from source")
    command = [lake, "build"] + ["+" + module for module in module_roots]
    result = repository_ctx.execute(
        command,
        timeout = repository_ctx.attr.execution_timeout,
        quiet = False,
        working_directory = str(repository_ctx.path(_CHECKOUT)),
        environment = environment,
    )
    if result.return_code != 0:
        fail("Mathlib source fallback also failed. Cache failure:\n%s\nSource failure:\n%s" % (
            cache_problem,
            _command_failure(command, result),
        ))
    import_dirs = _import_directories(repository_ctx, environment)
    problem = _artifact_problem(repository_ctx, module_roots, import_dirs, environment)
    if problem:
        fail("Mathlib source fallback completed but its artifacts are incomplete: %s" % problem)
    return import_dirs

def _write_build(repository_ctx, import_dirs, expected_lean_version):
    markers = []
    for import_dir in import_dirs:
        marker = import_dir + "/" + _IMPORT_MARKER
        repository_ctx.file(marker, "", executable = False)
        markers.append(marker)

    build = '''# Generated repository for an exactly pinned Mathlib artifact closure.
load("@rules_lean//lean:prebuilt.bzl", "lean_prebuilt_lake_library")

package(default_visibility = ["//visibility:public"])

lean_prebuilt_lake_library(
    name = "Mathlib",
    srcs = glob(
        [
            "mathlib/**/.lake/build/lib/lean/**",
            "mathlib/**/.lake/build/ir/**",
        ],
        exclude = [
            "mathlib/**/.lake/build/ir/*.c",
            "mathlib/**/.lake/build/ir/**/*.c",
            "mathlib/**/{marker}",
        ],
        allow_empty = False,
    ),
    import_roots = {import_roots},
    native_srcs = glob(
        [
            "mathlib/**/.lake/build/ir/*.c",
            "mathlib/**/.lake/build/ir/**/*.c",
        ],
        allow_empty = False,
    ),
    expected_lean_version = {version},
)
'''.format(
        import_roots = json.encode(markers),
        marker = _IMPORT_MARKER,
        version = json.encode(expected_lean_version),
    )
    repository_ctx.file("BUILD.bazel", build, executable = False)

def _sanitize_bazel_package_markers(repository_ctx, environment):
    mv = repository_ctx.which("mv")
    if not mv:
        fail("`mv` was not found on PATH; it is required to sanitize upstream Bazel package markers")
    markers = []
    for name in ["BUILD", "BUILD.bazel"]:
        markers.extend(_find(repository_ctx, ["-type", "f", "-name", name, "-print"], environment))
    for marker in sorted(markers):
        replacement = marker + ".rules_lean_upstream"
        if repository_ctx.path(replacement).exists:
            fail("cannot preserve upstream Bazel package marker %s because %s already exists" % (marker, replacement))
        _execute(repository_ctx, [mv, marker, replacement], timeout = 60, quiet = True)

def _lean_mathlib_repository_impl(repository_ctx):
    _validate_module_roots(repository_ctx.attr.module_roots)
    if repository_ctx.attr.execution_timeout <= 0:
        fail("execution_timeout must be positive")

    root_manifest_json = _read_json(repository_ctx, repository_ctx.attr.manifest, "root Lake manifest")
    root_manifest = _manifest_packages(root_manifest_json.value, "root Lake manifest")
    pin = _mathlib_pin(root_manifest.by_name)

    git = repository_ctx.which("git")
    if not git:
        fail("`git` was not found on PATH; it is required to fetch pinned Mathlib sources")
    repository_ctx.report_progress("Fetching Mathlib at %s" % pin.rev)
    _checkout_mathlib(repository_ctx, git, pin.url, pin.rev)

    upstream_manifest_json = _read_json(repository_ctx, _CHECKOUT + "/lake-manifest.json", "pinned Mathlib Lake manifest")
    upstream_manifest = _manifest_packages(upstream_manifest_json.value, "pinned Mathlib Lake manifest")
    if upstream_manifest_json.value.get("name") != _MATHLIB_PACKAGE:
        fail("pinned checkout's lake-manifest.json is not for package %r" % _MATHLIB_PACKAGE)
    _validate_closure(root_manifest, upstream_manifest)

    requested_toolchain_path = repository_ctx.path(repository_ctx.attr.lean_toolchain)
    requested_toolchain = repository_ctx.read(requested_toolchain_path)
    upstream_toolchain_path = repository_ctx.path(_CHECKOUT + "/lean-toolchain")
    if not upstream_toolchain_path.exists:
        fail("pinned Mathlib checkout has no lean-toolchain file")
    upstream_toolchain = repository_ctx.read(upstream_toolchain_path)
    if requested_toolchain != upstream_toolchain:
        fail("root lean-toolchain must match pinned Mathlib byte-for-byte: root has %r, Mathlib has %r" % (
            requested_toolchain,
            upstream_toolchain,
        ))
    toolchain = _toolchain_spec(upstream_toolchain, "pinned Mathlib lean-toolchain")

    lean = repository_ctx.path(repository_ctx.attr.lean)
    lake = repository_ctx.path(repository_ctx.attr.lake)
    _validate_toolchain_executable(repository_ctx, lean, "Lean (version ", toolchain.version, "Lean executable")
    _validate_toolchain_executable(repository_ctx, lake, "(Lean version ", toolchain.version, "Lake executable")

    environment = {
        "MATHLIB_CACHE_DIR": str(repository_ctx.path(_CHECKOUT + "/.rules_lean_cache")),
        "PATH": _path_environment(repository_ctx, lean, lake),
    }
    cache_client = _bootstrap_cache_client(repository_ctx, lake, environment)
    cache = _materialize_cache(repository_ctx, lake, cache_client, repository_ctx.attr.module_roots, environment)
    if cache.ok:
        import_dirs = cache.import_dirs
    else:
        import_dirs = _source_fallback(
            repository_ctx,
            lake,
            repository_ctx.attr.module_roots,
            environment,
            cache.problem,
        )

    # Compressed transfer files are an implementation detail; retain the pinned
    # shallow Git checkout, source closure, and unpacked module artifacts.
    repository_ctx.delete(_CHECKOUT + "/.rules_lean_cache")
    repository_ctx.delete(".rules_lean_tools")
    _sanitize_bazel_package_markers(repository_ctx, environment)
    _write_build(repository_ctx, import_dirs, toolchain.version)

lean_mathlib_repository = repository_rule(
    implementation = _lean_mathlib_repository_impl,
    doc = "Materializes an exactly pinned Mathlib checkout and official Lake cache as @repo//:Mathlib.",
    attrs = {
        "_check_imports": attr.label(default = Label("//lean:private/CheckImports.lean"), allow_single_file = True),
        "manifest": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "The consuming workspace's committed lake-manifest.json.",
        ),
        "lean_toolchain": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "The consuming workspace's lean-toolchain, which must exactly match Mathlib's pin.",
        ),
        "lean": attr.label(
            mandatory = True,
            allow_single_file = True,
            executable = True,
            cfg = "exec",
            doc = "Lean executable selected by the module extension for the pinned toolchain.",
        ),
        "lake": attr.label(
            mandatory = True,
            allow_single_file = True,
            executable = True,
            cfg = "exec",
            doc = "Lake executable selected by the module extension for the pinned toolchain.",
        ),
        "module_roots": attr.string_list(
            default = ["Mathlib"],
            doc = "Dotted Lean module roots to request from the official Mathlib cache.",
        ),
        "allow_source_fallback": attr.bool(
            default = False,
            doc = "If true, explicitly permit scoped source builds when official cache materialization fails.",
        ),
        "execution_timeout": attr.int(
            default = 3600,
            doc = "Timeout in seconds for cache materialization or an explicitly enabled source fallback.",
        ),
    },
    environ = ["PATH"],
)
