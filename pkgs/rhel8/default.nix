{
  pkgs,
  buildPatchelf,
  hostPkgs ? pkgs,
}:

let
  toolchain = import ./core/rhel8-toolchain.nix { inherit pkgs buildPatchelf; };
  i686 = import ./core/rhel8-i686.nix { inherit pkgs toolchain; };
  mkRuntime = args: import ./core/rhel8-runtime.nix ({ inherit pkgs toolchain i686; } // args);
  # Package definitions shared by the default runtime.  Its rootfs is never
  # built unless requested; only the package attributes are reused.
  base = mkRuntime { };
  extra = import ./rhel8-rich-runtime.nix {
    inherit pkgs toolchain buildPatchelf;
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
  # Launchers run on the consumer's package set; the runtime keeps its pins.
  mkFhsEnv = import ../build-support/fhs.nix { pkgs = hostPkgs; };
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
