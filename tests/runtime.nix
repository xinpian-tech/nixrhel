{ pkgs }:

let
  probe32 = pkgs.rhel8.i686.stdenv.mkDerivation {
    pname = "nixrhel-probe32";
    version = "1.0";
    dontUnpack = true;
    dontFixup = true;
    strictDeps = true;
    hardeningDisable = [
      "strictflexarrays1"
      "zerocallusedregs"
    ];
    nativeBuildInputs = [ pkgs.rhel8.buildPatchelf ];
    buildPhase = ''
      runHook preBuild
      cp ${./runtime-probe.cc} probe.cc
      "$CXX" -O2 -g0 probe.cc -ldl -o probe
      patchelf --set-interpreter /lib/ld-linux.so.2 --remove-rpath probe
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -Dm755 probe "$out/bin/probe32"
      runHook postInstall
    '';
  };
in
pkgs.runCommand "nixrhel-runtime-check" { nativeBuildInputs = [ pkgs.nixrhel ]; } ''
  cp ${./runtime-probe.cc} probe.cc
  cat > probe.c <<'C'
  #include <stdio.h>
  int main(void) { puts("C compiler passed"); return 0; }
  C
  nixrhel /bin/bash -eu -c '
    for command in uname /usr/bin/uname /bin/uname; do
      test "$("$command" -a)" = "Linux nixrhel 4.18.0-553.164.1.el8_10.x86_64 #1 SMP Thu Sep 17 15:32:12 UTC 2026 x86_64 x86_64 x86_64 GNU/Linux"
    done
    test "$(command -v gcc)" = /usr/bin/gcc
    test "$(command -v g++)" = /usr/bin/g++
    gcc probe.c -o probe-c
    ./probe-c
    g++ -O2 -g0 probe.cc -ldl -o probe-cxx
    ./probe-cxx
    ${probe32}/bin/probe32
    test "$(command -v free)" = /usr/bin/free
    free -m > resources
    grep -q "^Mem:" resources
  ' > report
  grep -Fx 'C compiler passed' report
  grep -Fx '64-bit runtime passed' report
  grep -Fx '32-bit runtime passed' report
  cp report "$out"
''
