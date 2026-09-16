{ config ? {}, overlays ? [], ... }@args:

let
  spec = builtins.fromJSON (builtins.readFile ./nixpkgs.json);
  nixpkgs = fetchTarball {
    url = "https://github.com/${spec.owner}/${spec.repo}/archive/${spec.rev}.tar.gz";
    sha256 = spec.sha256;
  };

  leanUpstreamStdRev = "293d5d0c0c3f3dded4688b3ccd6a33939ac5102b";
  leanUpstreamStdSrcSha256 = "1avn224978ybv6a9jzmv8l04r6rvwqlqwxqdnw5yfxwhhyf4clbh";

  leanUpstreamStdOverlay = final: prev:
    let
      leantarVersion = "0.1.20";
      leantarPlatform =
        {
          x86_64-linux = {
            target = "x86_64-unknown-linux-musl";
            sha256 = "07wr49pfxmk78g6krqpkflbp5qcw9a4f3d6839jsma1vbl7b6gng";
          };
          aarch64-linux = {
            target = "aarch64-unknown-linux-musl";
            sha256 = "0wf3673nqc5vlch5vzp41aaarbvb6hnww0hjshgyg7gqg3p7bni0";
          };
          x86_64-darwin = {
            target = "x86_64-apple-darwin";
            sha256 = "1vf9jc9n0yiwa30vh4ssvk95qjdf7q5v7x3b3573yvhzxza1j3a5";
          };
          aarch64-darwin = {
            target = "aarch64-apple-darwin";
            sha256 = "07ixm800y2w5xh25qws9bkhbafgyhfi31qwnc3ifvfj8cvaayx7f";
          };
        }.${prev.stdenv.hostPlatform.system}
          or (throw "Unsupported leantar platform: ${prev.stdenv.hostPlatform.system}");
      leantar = prev.runCommand "leantar-${leantarVersion}" {
        src = prev.fetchzip {
          url = "https://github.com/digama0/leangz/releases/download/v${leantarVersion}/leantar-v${leantarVersion}-${leantarPlatform.target}.tar.gz";
          inherit (leantarPlatform) sha256;
        };
      } ''
        install -Dm755 "$src/leantar" "$out/bin/leantar"
      '';
    in {
      lean4_upstream_std = prev.lean4.overrideAttrs (old: rec {
        version = "4.34.0";
        src = prev.fetchFromGitHub {
          owner = "leanprover";
          repo = "lean4";
          rev = leanUpstreamStdRev;
          sha256 = leanUpstreamStdSrcSha256;
        };

        patches = (old.patches or []) ++ [ ./patches/0001-http-duplex.patch ./patches/0002-http-upgrade.patch ./patches/0003-signal-selector.patch ];

        postPatch = "substituteInPlace src/CMakeLists.txt --replace-fail 'set(GIT_SHA1 \"\")' 'set(GIT_SHA1 \"${src.rev}\")'\nrm -rf src/lake/examples/git/\n";

        nativeBuildInputs =
          old.nativeBuildInputs
          ++ [ prev.pkg-config leantar ]
          ++ prev.lib.optionals prev.stdenv.isDarwin [ prev.darwin.cctools ];

        buildInputs = old.buildInputs ++ [ prev.libuv prev.cadical prev.openssl ];

        cmakeFlags = old.cmakeFlags ++ [
          "-DUSE_MIMALLOC=OFF"
          "-DLEANTAR=${leantar}/bin/leantar"
        ];
      });
    };
in
import nixpkgs (args // {
  inherit config;
  overlays = overlays ++ [ leanUpstreamStdOverlay ];
})
