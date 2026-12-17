"""Preserve Lean Name structure separately from Lake filesystem paths."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//lean:lake_repositories.bzl", "lake_library_overrides")
load("//lean:private/lake_names.bzl", "lake_manifest_name", "lake_output_name", "lake_package_name")

def _archive_names_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "foo-bar", lake_package_name("«foo-bar»"))
    asserts.equals(env, "«foo-bar»", lake_manifest_name("foo-bar"))
    asserts.equals(env, "foo%2Ea", lake_output_name("foo.a"))
    asserts.equals(env, "foo%252Ea", lake_output_name("foo%2Ea"))
    asserts.equals(env, "%C2%ABa%2Fb%5Cc%C2%BB", lake_output_name("«a/b\\c»"))
    asserts.equals(env, "A.2.B", lake_manifest_name("A.02.B"))
    asserts.equals(env, "A.2.B", lake_package_name("A.02.B"))
    for name, path in [
        ("«foo.bar»", "foo.bar"),
        ("foo.bar", "foo.bar"),
        ("A.«02».B", "A.02.B"),
        ("«12»._0", "12._0"),
        ("«A.B».xAb", "A.B.xAb"),
        ("«éβ😄»", "éβ😄"),
    ]:
        asserts.equals(env, name, lake_manifest_name(name))
        asserts.equals(env, path, lake_package_name(name))

    # The public key for «02» must select its own library even alongside numeric 2.
    packages = {lake_package_name(raw): raw for raw in ["A.«02».B", "A.2.B"]}
    libraries = {"A.02.B": "MyLib"}
    asserts.equals(env, libraries, lake_library_overrides(packages, libraries))
    asserts.equals(
        env,
        {"A.02.B": "MyLib", "A.2.B": "OtherLib"},
        lake_library_overrides(packages, {"A.«02».B": "MyLib", "A.002.B": "OtherLib"}),
    )
    return unittest.end(env)

archive_names_test = unittest.make(_archive_names_test_impl)
