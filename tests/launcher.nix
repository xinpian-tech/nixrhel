{ pkgs }:

let
  # Exercise mount and process behavior without rebuilding the RHEL toolchain.
  fixture = pkgs.runCommand "nixrhel-launcher-fixture" { } ''
    mkdir -p "$out/usr/bin" "$out/usr/sbin" "$out/usr/lib" "$out/usr/lib64" "$out/etc"
    for directory in bin sbin lib lib64; do
      ln -s "usr/$directory" "$out/$directory"
    done
    ln -s ${pkgs.bash}/bin/bash "$out/usr/bin/bash"
    ln -s bash "$out/usr/bin/sh"
    for command in cat env mkdir readlink; do
      ln -s ${pkgs.coreutils}/bin/$command "$out/usr/bin/$command"
    done
    # Like the RHEL rootfs, uname is a regular file and /bin links to usr/bin.
    install -m755 ${pkgs.coreutils}/bin/uname "$out/usr/bin/uname"
    ln -s ${pkgs.procps}/bin/free "$out/usr/bin/free"
    printf '%s\n' 'ID=nixrhel-test' > "$out/etc/os-release"
    printf '%s\n' 'passwd: files' 'group: files' 'hosts: files dns' > "$out/etc/nsswitch.conf"
  '';
  # A custom rootfs with a separate /bin and symlinked uname commands.
  splitFixture = pkgs.runCommand "nixrhel-launcher-split-fixture" { } ''
    mkdir -p "$out/usr/bin" "$out/bin" "$out/usr/lib" "$out/usr/lib64" "$out/etc"
    for directory in sbin lib lib64; do
      ln -s "usr/$directory" "$out/$directory"
    done
    ln -s ${pkgs.bash}/bin/bash "$out/bin/bash"
    for command in cat readlink uname; do
      ln -s ${pkgs.coreutils}/bin/$command "$out/usr/bin/$command"
    done
    ln -s ${pkgs.coreutils}/bin/uname "$out/bin/uname"
  '';
  plain = pkgs.rhel8.mkEnv {
    name = "plain";
    runtimeRootfs = fixture;
  };
  hostKernel = pkgs.rhel8.mkEnv {
    name = "host-kernel";
    runtimeRootfs = fixture;
    kernelRelease = null;
  };
  configured = pkgs.rhel8.mkEnv {
    name = "configured";
    runtimeRootfs = fixture;
    kernelRelease = "4.18.0-test";
    kernelVersion = "#1 custom test kernel";
    environment.CONFIGURED_VALUE = "literal ' $value";
    mounts = [
      {
        sourceEnv = "TEST_OUTPUT";
        target = "/opt/nixrhel-fixture/new/output";
      }
      {
        source = pkgs.writeText "input" "read-only input";
        target = "/opt/nixrhel-fixture/input";
        readOnly = true;
      }
      {
        # A path literal must reach the store with its string context.
        source = ./launcher.nix;
        target = "/usr/local/share/nixrhel/launcher.nix";
        readOnly = true;
      }
    ];
  };
  split = pkgs.rhel8.mkEnv {
    name = "split";
    runtimeRootfs = splitFixture;
    kernelRelease = "4.18.0-split";
  };
  display = pkgs.rhel8.mkEnv {
    name = "display";
    runtimeRootfs = fixture;
    xvfb = true;
    xvfbArgs = "-screen 0 800x600x24";
  };
  fixed = pkgs.rhel8.mkEnv {
    name = "fixed";
    runtimeRootfs = fixture;
    program = "/bin/bash";
    argv = [
      "-c"
      ''test "$1" = 'literal argument' ''
      "fixed-command"
    ];
  };
in
pkgs.runCommand "nixrhel-launcher-check"
  {
    nativeBuildInputs = [
      plain
      fixed
      hostKernel
      configured
      split
      display
      pkgs.xdpyinfo
      pkgs.shellcheck
    ];
    env.HOST_UNAME = "${pkgs.coreutils}/bin/uname";
  }
  ''
    shellcheck ${./launcher-check.sh}
    bash ${./launcher-check.sh}
  ''
