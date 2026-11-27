{ nixpkgs }:

final: _prev:
let
  # The runtime is built on the build machine, also for cross package sets.
  inherit (final.stdenv.buildPlatform) system;
  # Runtime build inputs come from this flake's locked Nixpkgs, independently
  # of each consumer, without evaluating Nixpkgs again per overlay use.
  runtimePkgs = nixpkgs.legacyPackages.${system};
  buildPatchelf = runtimePkgs.callPackage ./vendor/patchelf { };
  rhel8Fn = import ./pkgs/rhel8;
in
{
  rhel8 = rhel8Fn (
    {
      pkgs = runtimePkgs;
      inherit buildPatchelf;
    }
    // final.lib.optionalAttrs (builtins.functionArgs rhel8Fn ? hostPkgs) { hostPkgs = final; }
  );
  nixrhel = final.callPackage ./pkgs/nixrhel { };
}
