{ nixpkgs }:

final: _prev:
let
  system = final.stdenv.hostPlatform.system;
  # Runtime build inputs belong to this flake, independently of each consumer.
  runtimePkgs = import nixpkgs { inherit system; };
  buildPatchelf = runtimePkgs.callPackage ./vendor/patchelf { };
in
{
  rhel8 = import ./pkgs/rhel8 {
    pkgs = runtimePkgs;
    inherit buildPatchelf;
  };
  nixrhel = final.callPackage ./pkgs/nixrhel { };
}
