# rules_lean/lean/defs.bzl
"""Public API for rules_lean.

Load this file to access all Lean 4 build rules:

    load("@rules_lean//lean:defs.bzl", "lean_library", "lean_binary")
"""

load(
    ":assurance.bzl",
    _DEFAULT_ALLOWED_AXIOMS = "DEFAULT_ALLOWED_AXIOMS",
    _lean_assurance_test = "lean_assurance_test",
)
load(
    ":binary.bzl",
    _lean_binary = "lean_binary",
)
load(
    ":c_export.bzl",
    _lean_c_library = "lean_c_library",
)
load(
    ":generate.bzl",
    _lean_generate = "lean_generate",
)
load(
    ":generated_c_file.bzl",
    _lean_generated_c_file = "lean_generated_c_file",
)
load(
    ":lake.bzl",
    _lean_lake_library = "lean_lake_library",
)
load(
    ":library.bzl",
    _lean_library = "lean_library",
)
load(
    ":lsp.bzl",
    _lean_lsp_server = "lean_lsp_server",
)
load(
    ":prebuilt.bzl",
    _lean_prebuilt_lake_library = "lean_prebuilt_lake_library",
)
load(
    ":providers.bzl",
    _LeanAssuranceInfo = "LeanAssuranceInfo",
    _LeanCExportInfo = "LeanCExportInfo",
    _LeanGeneratedSourceInfo = "LeanGeneratedSourceInfo",
    _LeanInfo = "LeanInfo",
    _LeanLibraryInfo = "LeanLibraryInfo",
    _LeanNativeClosureInfo = "LeanNativeClosureInfo",
    _LeanToolchainInfo = "LeanToolchainInfo",
)
load(
    ":runtime.bzl",
    _lean_runtime_headers = "lean_runtime_headers",
)
load(
    ":test.bzl",
    _lean_test = "lean_test",
)
load(
    ":toolchain.bzl",
    _LEAN_TOOLCHAIN_TYPE = "LEAN_TOOLCHAIN_TYPE",
    _current_lean_toolchain = "current_lean_toolchain",
    _lean_toolchain = "lean_toolchain",
)

# Rules
lean_library = _lean_library
lean_binary = _lean_binary
lean_test = _lean_test
lean_assurance_test = _lean_assurance_test
lean_runtime_headers = _lean_runtime_headers
lean_lake_library = _lean_lake_library
lean_prebuilt_lake_library = _lean_prebuilt_lake_library
lean_lsp_server = _lean_lsp_server
lean_c_library = _lean_c_library
lean_generate = _lean_generate
lean_generated_c_file = _lean_generated_c_file
lean_toolchain = _lean_toolchain
current_lean_toolchain = _current_lean_toolchain

# Providers
LeanInfo = _LeanInfo
LeanGeneratedSourceInfo = _LeanGeneratedSourceInfo
LeanLibraryInfo = _LeanLibraryInfo
LeanToolchainInfo = _LeanToolchainInfo
LeanCExportInfo = _LeanCExportInfo
LeanAssuranceInfo = _LeanAssuranceInfo
LeanNativeClosureInfo = _LeanNativeClosureInfo

# Constants
LEAN_TOOLCHAIN_TYPE = _LEAN_TOOLCHAIN_TYPE
DEFAULT_ALLOWED_AXIOMS = _DEFAULT_ALLOWED_AXIOMS
