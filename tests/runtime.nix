{ pkgs }:

let
  source = pkgs.writeText "runtime-probe.cc" ''
    #include <dlfcn.h>
    #include <gnu/libc-version.h>
    #include <iostream>
    #include <stdexcept>
    #include <string>
    int main() {
      if (std::string(gnu_get_libc_version()) != "2.28") return 1;
      void *library = dlopen("libz.so.1", RTLD_NOW);
      if (!library) return 2;
      auto version = reinterpret_cast<const char *(*)()>(dlsym(library, "zlibVersion"));
      if (!version || std::string(version()) != "1.2.11") return 3;
      dlclose(library);
      try { throw std::runtime_error("exception ABI"); }
      catch (const std::exception &error) {
        if (std::string(error.what()) != "exception ABI") return 4;
      }
      void *nsl = dlopen("libnsl.so.2", RTLD_NOW);
      if (!nsl) return 5;
      dlclose(nsl);
    #if defined(__x86_64__)
      void *zstd = dlopen("libzstd.so.1", RTLD_NOW);
      if (!zstd) return 6;
      auto zstdVersion = reinterpret_cast<unsigned (*)()>(dlsym(zstd, "ZSTD_versionNumber"));
      if (!zstdVersion || zstdVersion() != 10404) return 7;
      dlclose(zstd);
    #endif
      std::cout << sizeof(void *) * 8 << "-bit runtime passed\n";
    }
  '';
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
      cp ${source} probe.cc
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
  cp ${source} probe.cc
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
