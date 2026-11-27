{ nixpkgs }:

final: _prev:
let
  # The runtime is built on the build machine, also for cross package sets.
  inherit (final.stdenv.buildPlatform) system;
  # Runtime build inputs come from this flake's locked Nixpkgs, independently
  # of each consumer, without evaluating Nixpkgs again per overlay use.
  runtimePkgs = nixpkgs.legacyPackages.${system};
  buildPatchelf = runtimePkgs.callPackage ./vendor/patchelf { };
in
{
  rhel8 = import ./pkgs/rhel8 {
    pkgs = runtimePkgs;
    hostPkgs = final;
    inherit buildPatchelf;
  };
  nixrhel = final.callPackage ./pkgs/nixrhel { };
}
