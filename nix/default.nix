# The nixpkgs snapshot and both Lean compiler sources are pinned here by hash.
# `config` is fixed so user-level nixpkgs configuration cannot change the result.
{ system ? builtins.currentSystem }:
let
  source = (builtins.fromJSON (builtins.readFile ./sources.json)).nixpkgs;
  nixpkgs = builtins.fetchTarball {
    url = "https://github.com/${source.owner}/${source.repo}/archive/${source.rev}.tar.gz";
    inherit (source) sha256;
  };
in
import nixpkgs {
  inherit system;
  config = {};
  overlays = [ (import ./lean-overlay.nix) ];
}
