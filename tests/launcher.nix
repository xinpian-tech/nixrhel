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
pkgs.runCommand "nixrhel-launcher-check" { } ''
  mkdir -p 'work dir' fallback output
  export TEST_OUTPUT="$PWD/output"
  cat > fallback/host-only <<'SH'
  #!/bin/sh
  printf 'host fallback\n'
  SH
  chmod +x fallback/host-only
  export PATH="$PWD/fallback:$PATH"
  export NIXRHEL_SENTINEL='inherited value'
  export EXPECTED_NET=$(readlink /proc/self/ns/net)
  export EXPECTED_PID=$(readlink /proc/self/ns/pid)
  export EXPECTED_KERNEL=$(uname -r)
  export EXPECTED_UNAME=$(uname -a)
  export EXPECTED_RESOLVER=missing
  if test -r /etc/resolv.conf; then
    EXPECTED_RESOLVER=$(cat /etc/resolv.conf)
  fi
  export EXPECTED_WORKDIR="$PWD/work dir"
  cd 'work dir'

  ${plain}/bin/plain /bin/bash -eu -c '
    test "$PWD" = "$EXPECTED_WORKDIR"
    test "$NIXRHEL_SENTINEL" = "inherited value"
    release=4.18.0-553.164.1.el8_10.x86_64
    version="#1 SMP Thu Sep 17 15:32:12 UTC 2026"
    expected_all="Linux nixrhel $release $version x86_64 x86_64 x86_64 GNU/Linux"
    test -L /bin
    test "$(readlink /bin)" = usr/bin
    test "$(command -v uname)" = /usr/bin/uname
    for command in uname /usr/bin/uname /bin/uname; do
      test "$("$command")" = Linux
      for option in -s --kernel-name; do test "$("$command" "$option")" = Linux; done
      for option in -n --nodename; do test "$("$command" "$option")" = nixrhel; done
      for option in -r --kernel-release; do test "$("$command" "$option")" = "$release"; done
      for option in -v --kernel-version; do test "$("$command" "$option")" = "$version"; done
      for option in -m --machine -p --processor -i --hardware-platform; do
        test "$("$command" "$option")" = x86_64
      done
      for option in -o --operating-system; do test "$("$command" "$option")" = GNU/Linux; done
      for option in -a --all -as -snrvmpio; do
        test "$("$command" "$option")" = "$expected_all"
      done
      test "$("$command" -a -r)" = "$expected_all"
      test "$("$command" -srv)" = "Linux $release $version"
      test "$("$command" --kernel-version --kernel-release)" = "$release $version"
    done
    test "$(PATH=/bin:/usr/bin uname -a)" = "$expected_all"
    test "$(host-only)" = "host fallback"
    test "$(cat /etc/os-release)" = ID=nixrhel-test
    test "$(readlink /proc/self/ns/net)" = "$EXPECTED_NET"
    test "$(readlink /proc/self/ns/pid)" = "$EXPECTED_PID"
    test -s /etc/pki/tls/cert.pem
    test -r /etc/hosts
    if test "$EXPECTED_RESOLVER" != missing; then
      test "$(cat /etc/resolv.conf)" = "$EXPECTED_RESOLVER"
    fi
    test "$1" = "argument with spaces"
    test "$2" = ""
    test "$3" = "literal *"
    test "$(command -v free)" = /usr/bin/free
    free -m > free-report
    grep -q "^Mem:" free-report
  ' check 'argument with spaces' "" 'literal *'

  printf 'standard input\n' | ${plain}/bin/plain /bin/bash -c 'read -r line; test "$line" = "standard input"'
  ${fixed}/bin/fixed 'literal argument'
  status=0
  ${plain}/bin/plain /bin/bash -c 'exit 37' || status=$?
  test "$status" = 37

  ${hostKernel}/bin/host-kernel /bin/bash -eu -c '
    test "$(command -v uname)" = /usr/bin/uname
    test "$(uname -r)" = "$EXPECTED_KERNEL"
    test "$(uname --kernel-release)" = "$EXPECTED_KERNEL"
    for command in uname /usr/bin/uname /bin/uname; do
      test "$("$command" -a)" = "$EXPECTED_UNAME"
    done
  '

  ${configured}/bin/configured /bin/bash -eu -c '
    test "$(uname -r)" = 4.18.0-test
    test "$(uname --kernel-release)" = 4.18.0-test
    test "$(uname -v)" = "#1 custom test kernel"
    test "$(uname -a)" = "Linux nixrhel 4.18.0-test #1 custom test kernel x86_64 x86_64 x86_64 GNU/Linux"
    test "$(uname -m)" = x86_64
    test "$(/bin/uname -r)" = 4.18.0-test
    test -L /bin
    test "$(command -v free)" = /usr/bin/free
    test -n "$CONFIGURED_VALUE"
    grep -q nixrhel-launcher-check /usr/local/share/nixrhel/launcher.nix
    test "$(cat /opt/nixrhel-fixture/input)" = "read-only input"
    printf "written through mount\n" > /opt/nixrhel-fixture/new/output/result
    if (printf changed > /opt/nixrhel-fixture/input) 2>/dev/null; then exit 1; fi
  '
  test "$(cat "$TEST_OUTPUT/result")" = 'written through mount'
  test ! -e /opt/nixrhel-fixture

  ${split}/bin/split /bin/bash -eu -c '
    test ! -L /bin
    for command in uname /usr/bin/uname /bin/uname; do
      test "$("$command" -r)" = 4.18.0-split
    done
    test "$(${pkgs.coreutils}/bin/uname -r)" = "$EXPECTED_KERNEL"
    test -L /usr/bin/cat
    test "$(printf "split\n" | cat)" = split
  '

  ${display}/bin/display /bin/bash -eu -c '
    test -n "$DISPLAY"
    test -s "$XAUTHORITY"
    printf "%s\n" "$XAUTHORITY" > authority-path
    ${pkgs.xdpyinfo}/bin/xdpyinfo > display-info
    grep -q "800x600 pixels" display-info
  '
  test ! -e "$(cat authority-path)"
  touch "$out"
''
