"""Exercise real Bazel repository caching with a deterministic fake nix-build.

No Nix build, network dependency, or Lean compilation is needed. Fetching only
the toolchain repository avoids loading its generated BUILD dependencies.
"""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def write(path, contents, executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(contents)
    if executable:
        path.chmod(0o755)


def main():
    bazel = shutil.which("bazel")
    if bazel is None:
        raise RuntimeError("This integration test requires bazel on PATH")
    with tempfile.TemporaryDirectory(dir=os.environ.get("TEST_TMPDIR")) as temporary:
        root = Path(temporary)
        workspace = root / "workspace"
        workspace.mkdir()
        shutil.copyfile(sys.argv[1], workspace / "repositories.bzl")
        write(workspace / "MODULE.bazel", '''module(name = "invalidation_probe")
toolchain = use_repo_rule("//:repositories.bzl", "lean_nix_toolchain_repository")
toolchain(
    name = "probe",
    nix_file = "//:toolchain.nix",
    nix_file_deps = ["//:pin.txt"],
)
''')
        write(workspace / "BUILD.bazel", 'exports_files(["toolchain.nix", "pin.txt"])\n')
        # Keep Bazelisk on the same version as the parent instead of selecting
        # an unrelated default version in the newly created workspace.
        output = subprocess.check_output([bazel, "--version"], text=True)
        # Nix's build reports e.g. "bazel 8.5.0- (@non-git)". Its launcher
        # still selects binaries by the release version, without that stamp.
        version = re.search(r"^bazel (\d+\.\d+\.\d+(?:rc\d+)?)\b", output)
        if version is None:
            raise RuntimeError(f"Unrecognized Bazel version: {output!r}")
        write(workspace / ".bazelversion", version.group(1) + "\n")
        write(workspace / "toolchain.nix", "first\n")
        write(workspace / "pin.txt", "alpha\n")

        for key in ("first-alpha", "second-alpha", "second-beta"):
            installation = workspace / "installations" / key
            for binary in ("lean", "leanc", "lake"):
                write(installation / "bin" / binary,
                      '#!/bin/sh\nprintf "Lean (version 4.31.0, fixture)\\n"\n', True)
            for relative in ("include/lean/lean.h", "lib/lean/libleanshared.so",
                             "lib/lean/libleanshared.dylib"):
                write(installation / relative, "")

        write(root / "bin" / "nix-build", '''#!/usr/bin/env python3
from pathlib import Path
import sys
args = sys.argv[1:]
nix_file = Path(args[args.index("-I") + 1].removeprefix("nixpkgs="))
workspace = nix_file.parent
key = nix_file.read_text().strip() + "-" + (workspace / "pin.txt").read_text().strip()
with (workspace / "calls.txt").open("a") as calls:
    calls.write(key + "\\n")
installation = workspace / "installations" / key
Path(args[args.index("--out-link") + 1]).symlink_to(installation)
print(installation)
''', True)
        environment = dict(os.environ, PATH=str(root / "bin") + os.pathsep + os.environ["PATH"])
        # Discover the launcher's actual JVM in an isolated batch process.
        # Nix may supply it through JAVA_HOME or the system bazelrc, instead of
        # an embedded JDK or javac on PATH. Never query the parent server here:
        # it is waiting for this test and would deadlock.
        output_root = "--output_user_root=" + str(root / "bazel")
        java_home = subprocess.check_output(
            [bazel, "--batch", "--nohome_rc", "--noworkspace_rc", "--bazelrc=/dev/null", output_root,
             "info", "java-home"],
            cwd=workspace, env=environment, text=True, timeout=90,
        ).strip()
        command = [bazel, "--ignore_all_rc_files", "--batch",
                   "--server_javabase=" + java_home, output_root, "fetch",
                   "--repo=@probe", "--lockfile_mode=off", "--enable_bzlmod"]

        def fetch(expected):
            result = subprocess.run(command, cwd=workspace, env=environment,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, timeout=90)
            if result.returncode:
                raise AssertionError(result.stdout)
            actual = (workspace / "calls.txt").read_text().splitlines()
            if actual != expected:
                raise AssertionError(f"nix-build calls: {actual}; expected {expected}\n{result.stdout}")

        fetch(["first-alpha"])
        fetch(["first-alpha"])  # No changes must reuse the repository.
        write(workspace / "toolchain.nix", "second\n")
        fetch(["first-alpha", "second-alpha"])
        write(workspace / "pin.txt", "beta\n")
        fetch(["first-alpha", "second-alpha", "second-beta"])
        fetch(["first-alpha", "second-alpha", "second-beta"])
        print("Nix expression and dependency contents invalidate the cached toolchain; unchanged inputs reuse it.")


if __name__ == "__main__":
    main()
