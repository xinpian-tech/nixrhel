{ pkgs, buildPatchelf }:

let
  toolchain = import ./core/rhel8-toolchain.nix { inherit pkgs buildPatchelf; };
  i686 = import ./core/rhel8-i686.nix { inherit pkgs toolchain; };
  mkRuntime = args: import ./core/rhel8-runtime.nix ({ inherit pkgs toolchain i686; } // args);
  base = mkRuntime { };
  extra = import ./rhel8-rich-runtime.nix {
    inherit pkgs toolchain;
    bootstrapRuntime = base;
  };
  runtime = mkRuntime {
    extraRuntimePackages = extra.packages;
    extraRpmDatabaseEntries = extra.rpmDatabaseEntries;
  };
  rootfs = import ./development-rootfs.nix {
    inherit pkgs runtime;
    rhel8Toolchain = toolchain;
    richRuntime = extra;
  };
  mkFhsEnv = import ../build-support/fhs.nix { inherit pkgs; };
in
{
  inherit
    buildPatchelf
    toolchain
    i686
    base
    extra
    runtime
    rootfs
    mkRuntime
    ;
  mkEnv = args: mkFhsEnv ({ runtimeRootfs = rootfs; } // args);
}
