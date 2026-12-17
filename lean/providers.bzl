# rules_lean/lean/providers.bzl
"""Providers for Lean 4 build rules.

These providers carry information between Lean targets, enabling
proper dependency tracking and compilation.
"""

LeanInfo = provider(
    doc = "Information about a compiled Lean module or library.",
    fields = {
        "olean_files": "depset of .olean files (compiled Lean modules)",
        "ilean_files": "depset of .ilean files (language server index)",
        "source_files": "depset of normalized .lean source outputs placed beside this target's compiled modules",
        "c_files": "depset of extracted .c files",
        "o_files": "depset of compiled .o files", 
        "transitive_oleans": "depset of all transitive .olean files",
        "transitive_ileans": "depset of all transitive .ilean files",
        "transitive_sources": "depset of all transitive normalized .lean source outputs",
        "transitive_source_origins": "depset of structs pairing normalized source and original File objects for editor navigation",
        "transitive_module_data": "depset of transitive module-system sidecar files (.ir, .ir.sig, .olean.private, .olean.server) that must travel with the oleans",
        "transitive_c_files": "depset of all transitive .c files",
        "transitive_o_files": "depset of all transitive .o files",
        "lean_archives": "depset of archives generated solely from compiled Lean sources",
        "module_names": "list of module names provided by this target",
        "lean_path_entries": "depset of directories to add to LEAN_PATH",
        "transitive_import_dirs": "depset of directory File(s) (e.g. Lake-built package lib dirs) put on LEAN_PATH and added as action inputs, but not copied into the compile root",
    },
)

LeanGeneratedSourceInfo = provider(
    doc = "Marks an action-owning code-generation target that directly emits Lean source files.",
    fields = {
        "lean_srcs": "depset of directly generated .lean File objects; implementing rules also expose these files as OutputGroupInfo.lean_srcs",
        "include_dep_sources": "Optional bool to stage dependency sources alongside imported oleans during elaboration",
        "module_deps": "Optional complete dict of generated source File to its directly imported generated source Files, enabling one compilation action per module",
    },
)

LeanToolchainInfo = provider(
    doc = "Information about the Lean 4 toolchain.",
    fields = {
        "lean": "The lean compiler executable",
        "leanc": "The leanc (C compiler wrapper) executable",
        "leanchecker": "The leanchecker executable (optional)",
        "lake": "The lake build tool / package manager executable (optional)",
        "lean_path": "Path to the Lean standard library oleans",
        "stdlib_files": "depset of compiled standard library modules and sidecars",
        "compiler_libraries": "depset of shared libraries used by the Lean toolchain drivers",
        "cadical_files": "Optional depset of CaDiCaL and its shared libraries for bv_decide",
        "bundled_cc_files": "depset of the bundled C compiler and its runtime files",
        "lake_helpers": "depset of helper executables discovered by Lake in the toolchain's bin directory",
        "lean_src_path": "Path to the Lean standard library sources",
        "lean_include": "Path to Lean runtime headers",
        "lean_lib": "Path to Lean runtime libraries",
        "libleanshared": "The libleanshared.so/.dylib file",
        "libleanportable": "A portable static Lean runtime archive (optional; required by the lean_static_runtime feature)",
        "shared_runtime_cc_info": "Canonical CcInfo for the shared Lean runtime",
        "static_runtime_cc_info": "Canonical CcInfo for the portable static Lean runtime, or None",
        "version": "Lean version string",
        "cc_toolchain": "The C/C++ toolchain to use with leanc",
        "toolchain_root": "Absolute path to the toolchain root directory (for runtime rpath)",
        "runtime_headers": "List of Lean runtime header files (e.g. include/lean/lean.h)",
    },
)

LeanLibraryInfo = provider(
    doc = "Information about a Lean library for linking.",
    fields = {
        "static_lib": "The static library file (.a)",
        "shared_lib": "The shared library file (.so/.dylib), if built",
        "link_flags": "Additional linker flags",
        "runtime_deps": "Runtime library dependencies",
    },
)

LeanCExportInfo = provider(
    doc = "Information about a Lean library exported for C/C++ consumption.",
    fields = {
        "static_lib": "The static library file (.a)",
        "header": "Generated C header file, if any",
        "includes": "Include directories",
        "defines": "Preprocessor definitions",
        "linkopts": "Linker options needed when linking this library",
    },
)

LeanNativeClosureInfo = provider(
    doc = "Native-code inputs reachable from a target through dependency edges.",
    fields = {
        "targets": "depset of normalized Bazel labels that contribute native code",
        "sources": "depset of native source/header paths visible on those targets",
        "link_artifacts": "depset of native link-artifact paths visible on those targets",
    },
)

LeanAssuranceInfo = provider(
    doc = "Machine- and human-readable outputs of a passing assurance audit.",
    fields = {
        "text": "Human-readable assurance report File",
        "json": "Machine-readable assurance report File",
    },
)

def _merge_lean_info(deps, infos = [], archive = None):
    """Merge LeanInfo from multiple dependencies into combined depsets."""
    transitive_oleans = []
    transitive_ileans = []
    transitive_sources = []
    transitive_source_origins = []
    transitive_module_data = []
    transitive_c_files = []
    transitive_o_files = []
    lean_archives = []
    lean_path_entries = []
    transitive_import_dirs = []

    for info in [dep[LeanInfo] for dep in deps if LeanInfo in dep] + infos:
        transitive_oleans.append(info.transitive_oleans)
        if hasattr(info, "transitive_ileans") and info.transitive_ileans != None:
            transitive_ileans.append(info.transitive_ileans)
        else:
            transitive_ileans.append(info.ilean_files)
        if hasattr(info, "transitive_sources") and info.transitive_sources != None:
            transitive_sources.append(info.transitive_sources)
        if hasattr(info, "transitive_source_origins") and info.transitive_source_origins != None:
            transitive_source_origins.append(info.transitive_source_origins)
        transitive_module_data.append(info.transitive_module_data)
        transitive_c_files.append(info.transitive_c_files)
        transitive_o_files.append(info.transitive_o_files)
        if hasattr(info, "lean_archives"):
            lean_archives.append(info.lean_archives)
        lean_path_entries.append(info.lean_path_entries)
        transitive_import_dirs.append(info.transitive_import_dirs)

    return struct(
        transitive_oleans = depset(transitive = transitive_oleans),
        transitive_ileans = depset(transitive = transitive_ileans),
        transitive_sources = depset(transitive = transitive_sources),
        transitive_source_origins = depset(transitive = transitive_source_origins),
        transitive_module_data = depset(transitive = transitive_module_data),
        transitive_c_files = depset(transitive = transitive_c_files),
        transitive_o_files = depset(transitive = transitive_o_files),
        lean_archives = depset([archive] if archive else [], transitive = lean_archives),
        lean_path_entries = depset(transitive = lean_path_entries),
        transitive_import_dirs = depset(transitive = transitive_import_dirs),
    )

merge_lean_info = _merge_lean_info
