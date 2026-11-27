{
  pkgs,
  # patchelf 0.19.x corrupts non-PIE executables when growing their PT_INTERP
  # to a store path (overlapping PT_LOADs put PT_DYNAMIC in a read-only page).
  # Keep the pre-0.19 tool used to pin GCC's host executables below.
  # See docs/toolchain.md.
  buildPatchelf ? pkgs.patchelf,
}:

# Two-stage bootstrap of the RHEL 8 x86_64 toolchain:
#
#   stage 0  current nixpkgs builds glibc 2.28 (glibcBootstrap) and a RHEL
#            binutils/GCC cross toolchain targeting that glibc sysroot.
#   stage 1  the cross toolchain builds the native RHEL GCC 8.5 (Canadian
#            cross), which with native RHEL binutils 2.30 builds the final
#            glibc 2.28.  Every public library and tool is then rebuilt with
#            the completed stdenv, and GCC's host executables are re-pinned to
#            the final glibc.
let
  inherit (pkgs) lib;
  pristineSource = import ./rhel8-source.nix { inherit pkgs; };
  srpmFiles = import ./rhel8-srpm-files.nix { inherit pkgs; };
  linuxHeaders = import ./rhel8-linux-headers.nix { inherit pkgs; };
  rhelTarget = "x86_64-rhel8-linux-gnu";

  oldGccHardeningAttrs =
    stdenv:
    lib.optionalAttrs (lib.versionOlder stdenv.cc.cc.version "10") {
      hardeningDisable = [
        "strictflexarrays1"
        "zerocallusedregs"
      ];
    };
  quietBison = pkgs.buildPackages.writeShellScriptBin "bison" ''
    # Flex's ylwrap adds -y, which re-enables POSIX-yacc diagnostics when it
    # appears after --warnings=none.  Put the diagnostic policy last.
    exec ${pkgs.buildPackages.bison}/bin/bison "$@" --warnings=none
  '';

  makeCompatibilityPatches = srpmFiles {
    pname = "make";
    version = "4.2.1-11.el8";
    repository = "BaseOS";
    srpm = "make-4.2.1-11.el8.src.rpm";
    hash = "sha256-8ZGokx6RfpAkK3/2SIQdYxZ8OQJgR0wb7wyWTTkMIE0=";
    files = [
      "make-4.2.1-glob-fix-2.patch"
      "make-4.2.1-glob-fix-3.patch"
    ];
  };
  m4CompatibilityPatch = srpmFiles {
    pname = "m4";
    version = "1.4.18-7.el8";
    repository = "BaseOS";
    srpm = "m4-1.4.18-7.el8.src.rpm";
    hash = "sha256-YtKogNpp+/tieRTm43B9AiOn7kVOKvfR6/OBTrD5CLY=";
    files = [ "m4-1.4.18-glibc-change-work-around.patch" ];
  };
  binutilsSource = pristineSource {
    pname = "binutils";
    version = "2.30-119.el8_8.2";
    repository = "BaseOS";
    srpm = "binutils-2.30-119.el8_8.2.src.rpm";
    hash = "sha256-/f0mG9avXzP4CjTkJhp1I1KIp4c5yBMmYFeQkyK2wdo=";
    archive = "binutils-2.30.tar.*";
  };
  gccSource = pristineSource {
    pname = "gcc";
    version = "8.5.0-18.el8";
    repository = "BaseOS";
    srpm = "gcc-8.5.0-18.el8.src.rpm";
    hash = "sha256-NKvy0J2CJkUFB6WLGIRpL01KQGvEvPxTVxlOiegkkOw=";
    archive = "gcc-8.5.0*.tar.*";
  };

  # A current GCC has its build libc include directory compiled into its
  # specs.  Merely replacing cc-wrapper's `libc` therefore mixes new headers
  # with the old linker target.  Disable only those implicit system include
  # paths and spell out GCC's private headers plus the selected libc.
  mkTargetCC =
    {
      cc,
      bintools,
      libc,
      targetConfig ? pkgs.stdenv.targetPlatform.config,
    }:
    pkgs.wrapCCWith {
      inherit cc bintools libc;
      nixSupport = {
        "cc-cflags" = [
          "-nostdinc"
          "-isystem ${cc}/lib/gcc/${targetConfig}/${cc.version}/include"
          "-isystem ${cc}/lib/gcc/${targetConfig}/${cc.version}/include-fixed"
        ];
        # `-nostdinc` also removes libstdc++'s implicit search path.  Keep the
        # C headers tied to the selected libc while taking the C++ headers
        # from the compiler that is active in this bootstrap stage.
        "libcxx-cxxflags" = [
          "-isystem ${cc}/include/c++/${cc.version}"
          "-isystem ${cc}/include/c++/${cc.version}/${targetConfig}"
          "-isystem ${cc}/include/c++/${cc.version}/backward"
        ];
      };
    };

  # Keep the C++/OpenMP/atomic ABI next to libgcc without retaining the GCC
  # driver, headers, bootstrap libc or build tools.  The source-built shared
  # libraries have no RPATH; stripping their debug sections removes the only
  # bootstrap paths without rewriting the runtime dynamic table.
  mkGccRuntimeLibraries =
    {
      gccPackage,
      name,
      targetPath ? null,
    }:
    pkgs.runCommand name
      {
        nativeBuildInputs = [
          pkgs.buildPackages.binutils
          pkgs.buildPackages.patchelf
        ];
        allowedReferences = [ ];
      }
      ''
        mkdir -p "$out/lib"
        for soname in libstdc++.so.6 libatomic.so.1 libgomp.so.1; do
          library=
          while IFS= read -r candidate; do
            # GCC installs libstdc++.so.<version>-gdb.py beside the shared
            # object.  Select by ELF identity instead of find order.
            if test "$(patchelf --print-soname "$candidate" 2>/dev/null)" = "$soname"; then
              library=$candidate
              break
            fi
          done < <(find ${gccPackage} -type f -name "$soname.*" \
            ${lib.optionalString (targetPath != null) "-path '*${targetPath}*'"} \
            -print)
          if test -z "$library"; then
            echo "missing $soname in ${gccPackage}" >&2
            exit 1
          fi
          filename=$(basename "$library")
          cp -a "$library" "$out/lib/$filename"
          chmod u+w "$out/lib/$filename"
          # Cross GCC's host fixup cannot strip target ELF files, leaving
          # bootstrap sysroot include paths in DWARF.  They are diagnostic
          # metadata, not a runtime dependency; remove them with a binutils
          # build that understands both x86 ELF classes.
          ${pkgs.buildPackages.binutils}/bin/strip --strip-debug "$out/lib/$filename"
          ln -s "$filename" "$out/lib/$soname"
        done
      '';

  # m4 is a runtime dependency of flex, so the completed stdenv must build
  # the RHEL release.  Current GCC cannot compile m4 1.4.18 without its
  # downstream glibc patch, and nixpkgs m4 is sufficient for the throwaway
  # bootstrap flex.
  mkM4 =
    stdenv:
    stdenv.mkDerivation (
      {
        pname = "gnum4-rhel8-build";
        version = "1.4.18";
        src = pristineSource {
          pname = "m4";
          version = "1.4.18-7.el8";
          repository = "BaseOS";
          srpm = "m4-1.4.18-7.el8.src.rpm";
          hash = "sha256-YtKogNpp+/tieRTm43B9AiOn7kVOKvfR6/OBTrD5CLY=";
          archive = "m4-1.4.18.tar.xz";
        };
        patches = [
          "${m4CompatibilityPatch}/m4-1.4.18-glibc-change-work-around.patch"
        ];
        postPatch = "";
        dontUpdateAutotoolsGnuConfigScripts = true;
        enableParallelBuilding = true;
        doCheck = false;
        postInstall = ''
          rm -rf "$out/share"
        '';
        passthru = {
          appliedDownstreamPatches = [
            "m4-1.4.18-glibc-change-work-around.patch"
          ];
          rhelBuild = "1.4.18-7.el8";
        };
      }
      // oldGccHardeningAttrs stdenv
    );

  # `flex` is not just a generator in this bootstrap.  Binutils detects and
  # links libfl when it is available, so taking flex from current nixpkgs
  # leaks the current glibc into an otherwise RHEL 8 executable.  Rebuild the
  # exact RHEL 8 release with the stdenv of each stage that links it instead.
  mkFlex =
    stdenv:
    let
      buildM4 = if lib.versionOlder stdenv.cc.cc.version "10" then mkM4 stdenv else pkgs.buildPackages.m4;
    in
    stdenv.mkDerivation (
      {
        pname = "flex-rhel8-build";
        version = "2.6.1";
        src = pristineSource {
          pname = "flex";
          version = "2.6.1-9.el8";
          repository = "Devel";
          srpm = "flex-2.6.1-9.el8.src.rpm";
          hash = "sha256-gCROrT6iDcnpt/uHFLiAQpVJXOOEYbFiCQUgjVrNyAw=";
          archive = "flex-2.6.1.tar.*";
        };
        patches = [ ];
        postPatch = "";
        dontUpdateAutotoolsGnuConfigScripts = true;
        nativeBuildInputs = [
          quietBison
          pkgs.buildPackages.indent
        ];
        # The release archive already includes doc/flex.1.  Its generated
        # configure script has an inverted help2man presence test that emits a
        # false warning when help2man is found, so select the shipped page.
        configureFlags = [ "ac_cv_path_HELP2MAN=" ];
        propagatedNativeBuildInputs = [ buildM4 ];
        M4 = "${buildM4}/bin/m4";
        enableParallelBuilding = true;
        doCheck = false;
        postInstall = ''
          ln -s flex "$out/bin/lex"
        '';
        passthru = {
          appliedDownstreamPatches = [ ];
          rhelBuild = "2.6.1-9.el8";
        };
      }
      // oldGccHardeningAttrs stdenv
    );

  # GCC's host libraries.  These are built twice: with bootstrapStdenv for the
  # native compiler itself, and with the final glibc for the public runtime.
  mkGccDependencies =
    stdenv:
    let
      mkDependency =
        {
          pname,
          version,
          srpm,
          hash,
          archive,
          repository ? "BaseOS",
          ...
        }@args:
        stdenv.mkDerivation (
          {
            pname = "${pname}-rhel8-toolchain";
            version = lib.head (lib.splitString "-" version);
            src = pristineSource {
              inherit
                pname
                version
                repository
                srpm
                hash
                archive
                ;
            };
            patches = [ ];
            postPatch = "";
            dontUpdateAutotoolsGnuConfigScripts = true;
            enableParallelBuilding = true;
            doCheck = false;
            passthru = {
              appliedDownstreamPatches = [ ];
              rhelBuild = version;
            };
          }
          // oldGccHardeningAttrs stdenv
          // removeAttrs args [
            "pname"
            "version"
            "srpm"
            "hash"
            "archive"
            "repository"
          ]
        );

      zlib = mkDependency {
        pname = "zlib";
        version = "1.2.11-21.el8_7";
        srpm = "zlib-1.2.11-21.el8_7.src.rpm";
        hash = "sha256-Tf64wmbvUYWTxScZXJmnHVKkR6kTH9hKATJ8ps5op4Y=";
        archive = "zlib-1.2.11.tar.*";
        configureFlags = [ "--shared" ];
      };
      gmp = mkDependency {
        pname = "gmp";
        version = "6.1.2-10.el8";
        srpm = "gmp-6.1.2-10.el8.src.rpm";
        hash = "sha256-qB9Hjb9JSRZ4ca8eGMyC3l2/EULKTqTAhajNmJ1tj/E=";
        archive = "gmp-6.1.2.tar.*";
        # m4 only preprocesses GMP's assembly sources; nothing links it.
        nativeBuildInputs = [ pkgs.buildPackages.m4 ];
        configureFlags = [
          "--with-pic"
          "--disable-cxx"
          "--enable-fat"
          "--enable-shared"
          "--disable-static"
          "CFLAGS=-std=c99"
        ];
      };
      mpfr = mkDependency {
        pname = "mpfr";
        version = "3.1.6-1.el8";
        srpm = "mpfr-3.1.6-1.el8.src.rpm";
        hash = "sha256-/9VkMumTl6at4e6vx6AIEEQpmXpu2sFYj1rcEu/wZ9w=";
        archive = "mpfr-3.1.6.tar.*";
        buildInputs = [ gmp ];
        configureFlags = [
          "--with-gmp=${gmp}"
          "--with-pic"
          "--enable-shared"
          "--disable-static"
        ];
      };
      libmpc = mkDependency {
        pname = "libmpc";
        version = "1.1.0-9.1.el8";
        repository = "AppStream";
        srpm = "libmpc-1.1.0-9.1.el8.src.rpm";
        hash = "sha256-DqXsPiyJOP1zQjhwqwfag3YsU6ScmlfhgSwPx+ktIZA=";
        archive = "mpc-1.1.0.tar.*";
        buildInputs = [
          gmp
          mpfr
        ];
        configureFlags = [
          "--with-gmp=${gmp}"
          "--with-mpfr=${mpfr}"
          "--enable-shared"
          "--disable-static"
        ];
      };
      isl = mkDependency {
        pname = "isl";
        version = "0.16.1-6.el8";
        repository = "AppStream";
        srpm = "isl-0.16.1-6.el8.src.rpm";
        hash = "sha256-t0CEi7pLG3/lmcfeVVcZqFSgDOuF0LU0QMJ2jluZOxs=";
        archive = "isl-0.16.1.tar.*";
        buildInputs = [ gmp ];
        configureFlags = [
          "--with-int=gmp"
          "--with-gmp=system"
          "--with-gmp-prefix=${gmp}"
          "--enable-shared"
          "--disable-static"
        ];
      };
    in
    {
      inherit
        zlib
        gmp
        mpfr
        libmpc
        isl
        ;
    };

  binutilsAttrs = {
    version = "2.30";
    src = binutilsSource;
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;
    hardeningDisable = [ "all" ];
    preConfigure = ''
      mkdir build
      cd build
    '';
    configureScript = "../configure";
    enableParallelBuilding = true;
    enableParallelInstalling = false;
    doCheck = false;
    passthru = {
      isGNU = true;
      appliedDownstreamPatches = [ ];
      rhelBuild = "2.30-119.el8_8.2";
    };
  };
  binutilsConfigureFlags = [
    "--enable-64-bit-bfd"
    "--with-system-zlib"
    "--enable-deterministic-archives"
    "--disable-werror"
    "--enable-new-dtags"
    "--enable-plugins"
    "--enable-shared"
    "--disable-static"
    "--disable-nls"
    "--with-lib-path=:"
  ];

  gccAttrs = {
    version = "8.5.0";
    src = gccSource;
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;
    hardeningDisable = [ "all" ];
    enableParallelBuilding = true;
    enableParallelInstalling = false;
    doCheck = false;
    dontDisableStatic = true;
    configureScript = "../configure";
  };
  gccConfigureFlags = dependencies: [
    "--enable-languages=c,c++"
    "--disable-bootstrap"
    "--disable-multilib"
    "--disable-libsanitizer"
    "--disable-libcc1"
    "--disable-libstdcxx-pch"
    "--disable-nls"
    "--disable-werror"
    "--enable-shared"
    "--enable-threads=posix"
    "--enable-__cxa_atexit"
    "--enable-clocale=gnu"
    "--with-system-zlib"
    "--with-gmp=${dependencies.gmp}"
    "--with-mpfr=${dependencies.mpfr}"
    "--with-mpc=${dependencies.libmpc}"
    "--with-isl=${dependencies.isl}"
    # Canadian-cross configure cannot execute the target compiler to
    # discover libc.  Without this upstream configure input GCC assumes
    # no target SSP support, builds libssp and defaults x86 stack guards
    # to the global symbol that glibc 2.28 intentionally does not export.
    "--with-glibc-version=2.28"
  ];
  gccPassthru = {
    isGNU = true;
    langC = true;
    langCC = true;
    appliedDownstreamPatches = [ ];
    rhelBuild = "8.5.0-18.el8";
  };
  gccBuildTools = [
    pkgs.buildPackages.bison
    pkgs.buildPackages.flex
    pkgs.buildPackages.perl
    pkgs.buildPackages.texinfo
    pkgs.buildPackages.which
  ];

  # Stage 0: current nixpkgs.  This first libc is assembled by the current
  # nixpkgs toolchain and is only a sysroot for constructing RHEL binutils and
  # GCC.  Current gas emits newer x86 property-note encodings that binutils
  # 2.30 diagnoses; the final glibc build uses RHEL binutils and keeps CET.
  glibcBootstrap = import ./rhel8-glibc.nix {
    inherit pkgs linuxHeaders;
    enableCet = false;
    disableX86UsedNote = true;
  };
  bootstrapBintools = pkgs.wrapBintoolsWith {
    bintools = pkgs.binutils-unwrapped;
    libc = glibcBootstrap;
  };
  bootstrapCC = mkTargetCC {
    cc = pkgs.stdenv.cc.cc;
    bintools = bootstrapBintools;
    libc = glibcBootstrap;
  };
  bootstrapStdenv = pkgs.overrideCC pkgs.stdenv bootstrapCC;

  targetSysroot = pkgs.runCommand "rhel8-bootstrap-sysroot" { } ''
    mkdir -p "$out/usr"
    ln -s ${glibcBootstrap.dev}/include "$out/usr/include"
    ln -s ${glibcBootstrap}/lib "$out/lib"
    ln -s ${glibcBootstrap}/lib "$out/lib64"
    ln -s ${glibcBootstrap}/lib "$out/usr/lib"
    ln -s ${glibcBootstrap}/lib "$out/usr/lib64"
  '';

  # The cross tools run only on the build machine, so their host libraries
  # come straight from current nixpkgs and never reach a target closure.
  crossBinutils = pkgs.stdenv.mkDerivation (
    binutilsAttrs
    // {
      pname = "binutils-rhel8-cross-bootstrap";
      nativeBuildInputs = gccBuildTools;
      buildInputs = [ pkgs.zlib ];
      configurePlatforms = [
        "build"
        "host"
      ];
      configureFlags = binutilsConfigureFlags ++ [
        "--disable-gold"
        "--target=${rhelTarget}"
      ];
      passthru = binutilsAttrs.passthru // {
        targetPrefix = "${rhelTarget}-";
      };
    }
  );
  crossGcc = pkgs.stdenv.mkDerivation (
    gccAttrs
    // {
      pname = "gcc-rhel8-cross-bootstrap";
      nativeBuildInputs = [ crossBinutils ] ++ gccBuildTools;
      buildInputs = [
        pkgs.gmp
        pkgs.mpfr
        pkgs.libmpc
        pkgs.isl
        pkgs.zlib
      ];
      preConfigure = ''
        mkdir build
        cd build
      '';
      configurePlatforms = [
        "build"
        "host"
      ];
      configureFlags = gccConfigureFlags pkgs ++ [
        "--target=${rhelTarget}"
        "--with-sysroot=${targetSysroot}"
        "--with-build-sysroot=${targetSysroot}"
        "--with-native-system-header-dir=/usr/include"
        "--with-gxx-include-dir=${placeholder "out"}/${rhelTarget}/include/c++/8.5.0"
      ];
      passthru = gccPassthru // {
        targetPrefix = "${rhelTarget}-";
        bootstrapOnly = true;
      };
    }
  );

  # Stage 1: GCC's host libraries, linked against the bootstrap glibc.
  stageDependencies = mkGccDependencies bootstrapStdenv;
  stageDependencyRpath = lib.makeLibraryPath [
    stageDependencies.gmp
    stageDependencies.mpfr
    stageDependencies.libmpc
    stageDependencies.isl
    stageDependencies.zlib
  ];

  # The native RHEL GCC is a Canadian cross: compiled by crossGcc to run on
  # and target the RHEL triple.  Its host programs and target libraries are
  # therefore both produced by GCC 8.5 and binutils 2.30.
  gccBootstrap = pkgs.stdenv.mkDerivation (
    finalAttrs:
    let
      cross = tool: "${crossBinutils}/bin/${rhelTarget}-${tool}";
      crossCC = "${crossGcc}/bin/${rhelTarget}-gcc";
      crossCXX = "${crossGcc}/bin/${rhelTarget}-g++";
    in
    gccAttrs
    // {
      pname = "gcc-rhel8-native-bootstrap";
      nativeBuildInputs = gccBuildTools ++ [ pkgs.buildPackages.patchelf ];
      buildInputs = [
        stageDependencies.gmp
        stageDependencies.mpfr
        stageDependencies.libmpc
        stageDependencies.isl
        stageDependencies.zlib
      ];
      preConfigure = ''
        # GCC's recursive makefiles deliberately shorten the configured host
        # tools back to gcc/g++/as/ld.  A plain Nix build PATH would resolve
        # those names to the current nixpkgs stdenv and silently produce a
        # compiler for the current glibc.  Give both the short names and the
        # canonical target-prefixed names a private, immutable namespace.
        hostTools="$PWD/.rhel8-host-tools"
        mkdir -p "$hostTools"
        linkHostTool() {
          ln -s "$1" "$hostTools/$2"
          ln -s "$1" "$hostTools/${rhelTarget}-$2"
        }
        linkHostTool ${crossCC} gcc
        linkHostTool ${crossCC} cc
        linkHostTool ${crossCXX} g++
        linkHostTool ${crossCXX} c++
        for tool in ar as ld nm objcopy objdump ranlib readelf strip; do
          linkHostTool "${crossBinutils}/bin/${rhelTarget}-$tool" "$tool"
        done
        export PATH="$hostTools:$PATH"
        mkdir build
        cd build
      '';
      configurePlatforms = [ ];
      configureFlags = gccConfigureFlags stageDependencies ++ [
        "--build=${pkgs.stdenv.buildPlatform.config}"
        "--host=${rhelTarget}"
        "--target=${rhelTarget}"
        "--libexecdir=${placeholder "out"}/libexec"
        "--with-native-system-header-dir=${glibcBootstrap.dev}/include"
        "--with-gxx-include-dir=${placeholder "out"}/include/c++/8.5.0"
      ];

      # The cross host compiler is intentionally unwrapped, so it does not
      # interpret NIX_CFLAGS_COMPILE/NIX_LDFLAGS.  These are host flags;
      # *_FOR_BUILD below keep generator programs on the current build ABI.
      CPPFLAGS = "-I${stageDependencies.zlib}/include";
      LDFLAGS = "-L${stageDependencies.zlib}/lib";
      CC = crossCC;
      CXX = crossCXX;
      AR = cross "ar";
      AS = cross "as";
      LD = cross "ld";
      NM = cross "nm";
      RANLIB = cross "ranlib";
      STRIP = cross "strip";
      CC_FOR_BUILD = "${pkgs.stdenv.cc}/bin/gcc";
      CXX_FOR_BUILD = "${pkgs.stdenv.cc}/bin/g++";
      AR_FOR_BUILD = "${pkgs.binutils}/bin/ar";
      AS_FOR_BUILD = "${pkgs.binutils}/bin/as";
      LD_FOR_BUILD = "${pkgs.binutils}/bin/ld";
      NM_FOR_BUILD = "${pkgs.binutils}/bin/nm";
      RANLIB_FOR_BUILD = "${pkgs.binutils}/bin/ranlib";
      STRIP_FOR_BUILD = "${pkgs.binutils}/bin/strip";

      postFixup = ''
        # A Canadian-cross install looks for target headers below
        # $prefix/$target/sys-include while our target libc is an immutable
        # Nix input.  GCC 8 then installs bare glimits.h as include-fixed/
        # limits.h, losing the include_next chain to glibc (notably its
        # MB_LEN_MAX=16).  Recreate GCC's normal installed header from the
        # pristine release fragments and keep fixed headers only for files
        # that fixincludes actually transformed.
        compilerInclude="$out/lib/gcc/${rhelTarget}/8.5.0/include"
        compilerFixedInclude="$out/lib/gcc/${rhelTarget}/8.5.0/include-fixed"
        mkdir -p "$compilerInclude"
        cat ../gcc/limitx.h ../gcc/glimits.h ../gcc/limity.h \
          > "$compilerInclude/limits.h"
        cp ../gcc/gsyslimits.h "$compilerInclude/syslimits.h"
        rm -f "$compilerFixedInclude/limits.h" \
          "$compilerFixedInclude/syslimits.h"

        # Header-refresh tools are for mutating a conventional system GCC
        # after OS header upgrades.  Nix outputs are immutable, and fixincl is
        # a build-machine executable that embeds current sed/bash paths.  It
        # is neither needed to compile software nor useful in the enclave.
        rm -rf "$out"/libexec/gcc/*/*/install-tools \
          "$out"/lib/gcc/*/*/install-tools

        # Canadian-cross output deliberately uses RHEL's canonical /lib64
        # interpreter.  That is correct once projected into the FHS, but NixOS
        # has no host /lib64.  Pin the build-tool executables to the bootstrap
        # loader so this compiler can build the final glibc; the public `gcc`
        # below re-pins them to the final glibc.
        ${pinHostExecutables {
          libc = glibcBootstrap;
          rpath = stageDependencyRpath;
        }}

        # Runtime libraries must resolve the active libc rather than retaining
        # the bootstrap glibc store path.
        for runtimeLibrary in "$out"/lib/*.so.* "$out"/lib64/*.so.*; do
          test -e "$runtimeLibrary" || continue
          test -L "$runtimeLibrary" && continue
          # libstdc++ installs a Python pretty-printer named
          # libstdc++.so.<version>-gdb.py which deliberately matches this
          # glob but is not an ELF object.
          ${buildPatchelf}/bin/patchelf --print-soname "$runtimeLibrary" >/dev/null 2>&1 || continue
          ${buildPatchelf}/bin/patchelf --set-rpath '$ORIGIN' "$runtimeLibrary"
        done
      '';

      passthru = gccPassthru // {
        lib = finalAttrs.finalPackage;
        libgcc = finalAttrs.finalPackage;
      };
    }
  );

  # Point every host executable of a GCC tree at one loader and library set.
  pinHostExecutables =
    { libc, rpath }:
    ''
      for toolDirectory in "$out/bin" "$out/libexec"; do
        test -d "$toolDirectory" || continue
        while IFS= read -r -d $'\0' buildTool; do
          ${buildPatchelf}/bin/patchelf --print-interpreter "$buildTool" >/dev/null 2>&1 || continue
          ${buildPatchelf}/bin/patchelf --set-interpreter ${libc}/lib/ld-linux-x86-64.so.2 "$buildTool"
          ${buildPatchelf}/bin/patchelf --set-rpath "$out/lib:${libc}/lib:${rpath}" "$buildTool"
        done < <(find "$toolDirectory" -type f -perm -0100 -print0)
      done
    '';

  # glibc records the selected libgcc directory in ld.so's built-in search
  # path.  Pointing it at the complete compiler output would retain every
  # host executable and therefore the bootstrap libc.  Copy only the target
  # runtime library into a reference-free output.  libgcc_s already has an
  # $ORIGIN RUNPATH and a relative linker-name symlink.
  libgcc =
    pkgs.runCommand "libgcc-rhel8-8.5.0"
      {
        allowedReferences = [ ];
      }
      ''
        mkdir -p "$out/lib"
        cp -a ${gccBootstrap}/lib/libgcc_s.so* "$out/lib/"
      '';
  gccRuntime = mkGccRuntimeLibraries {
    gccPackage = gccBootstrap;
    name = "gcc-rhel8-runtime-libraries-8.5.0";
  };

  # Native RHEL binutils, compiled by GCC 8.5 and linked by the cross
  # binutils 2.30.  The cross tools are target-prefixed; present unprefixed
  # aliases for the generic Nix wrapper.
  crossBinutilsForWrapper = pkgs.symlinkJoin {
    name = "binutils-rhel8-cross-bootstrap-unprefixed-2.30";
    paths = [ crossBinutils ];
    postBuild = ''
      for tool in ar as ld nm objcopy objdump ranlib readelf size strings strip; do
        ln -s "${crossBinutils}/bin/${rhelTarget}-$tool" "$out/bin/$tool"
      done
    '';
    passthru = {
      isGNU = true;
      targetPrefix = "";
    };
  };
  mkStageStdenv =
    {
      cc ? gccBootstrap,
      bintools,
      libc,
    }:
    let
      wrappedBintools = pkgs.wrapBintoolsWith { inherit bintools libc; };
      wrappedCC = mkTargetCC {
        inherit cc libc;
        bintools = wrappedBintools;
        targetConfig = rhelTarget;
      };
    in
    {
      bintools = wrappedBintools;
      cc = wrappedCC;
      stdenv = pkgs.overrideCC pkgs.stdenv wrappedCC;
    };
  binutilsStage = mkStageStdenv {
    bintools = crossBinutilsForWrapper;
    libc = glibcBootstrap;
  };
  binutils = binutilsStage.stdenv.mkDerivation (
    binutilsAttrs
    // {
      pname = "binutils-rhel8";
      # Binutils links libfl and zlib when present; both must share the
      # bootstrap glibc ABI of this stage.
      nativeBuildInputs = [
        pkgs.buildPackages.bison
        (mkFlex bootstrapStdenv)
        pkgs.buildPackages.perl
        pkgs.buildPackages.texinfo
      ];
      buildInputs = [ stageDependencies.zlib ];
      configurePlatforms = [
        "build"
        "host"
        "target"
      ];
      configureFlags = binutilsConfigureFlags ++ [ "--enable-gold" ];
      passthru = binutilsAttrs.passthru // {
        targetPrefix = "";
      };
    }
  );

  # Final glibc, compiled by the native GCC 8.5 and RHEL binutils 2.30.
  glibcStage = mkStageStdenv {
    bintools = binutils;
    libc = glibcBootstrap;
  };
  glibc = import ./rhel8-glibc.nix {
    inherit pkgs linuxHeaders libgcc;
    inherit (glibcStage) stdenv;
    buildCC = glibcStage.cc;
  };

  # GCC's public host libraries, rebuilt against the final glibc.
  runtimeStage = mkStageStdenv {
    bintools = binutils;
    libc = glibc;
  };
  runtimeDependencies = mkGccDependencies runtimeStage.stdenv;

  # Public GCC: the same build, with every host executable re-pinned to the
  # final glibc and final host libraries.  The bootstrap glibc and stage
  # libraries leave the executables' loader and RPATH.  The interpreter
  # path has the same length, so non-PIE programs are rewritten in place.
  gcc =
    pkgs.runCommand "gcc-rhel8-8.5.0"
      {
        inherit (gccBootstrap) version;
        passthru = gccPassthru // {
          lib = gcc;
          libgcc = gcc;
        };
      }
      ''
        cp -a ${gccBootstrap} "$out"
        chmod -R u+w "$out"
        ${pinHostExecutables {
          libc = glibc;
          rpath = lib.makeLibraryPath [
            runtimeDependencies.gmp
            runtimeDependencies.mpfr
            runtimeDependencies.libmpc
            runtimeDependencies.isl
            runtimeDependencies.zlib
          ];
        }}
        test "$(${buildPatchelf}/bin/patchelf --print-interpreter "$out/bin/gcc")" \
          = ${glibc}/lib/ld-linux-x86-64.so.2
      '';

  finalStage = mkStageStdenv {
    cc = gcc;
    bintools = binutils;
    libc = glibc;
  };
  inherit (finalStage) bintools cc stdenv;

  # GNU make links nothing into its products, so every bootstrap stage uses
  # the nixpkgs build tool.  The RHEL release is built once, for the runtime.
  make = stdenv.mkDerivation (
    {
      pname = "gnumake-rhel8-build";
      version = "4.2.1";
      src = pristineSource {
        pname = "make";
        version = "4.2.1-11.el8";
        repository = "BaseOS";
        srpm = "make-4.2.1-11.el8.src.rpm";
        hash = "sha256-8ZGokx6RfpAkK3/2SIQdYxZ8OQJgR0wb7wyWTTkMIE0=";
        archive = "make-4.2.1.tar.*";
      };
      patches = [
        "${makeCompatibilityPatches}/make-4.2.1-glob-fix-2.patch"
        "${makeCompatibilityPatches}/make-4.2.1-glob-fix-3.patch"
      ];
      postPatch = "";
      dontUpdateAutotoolsGnuConfigScripts = true;
      configureFlags = [ "--without-guile" ];
      makeFlags = [ "MAKEINFO=true" ];
      enableParallelBuilding = true;
      doCheck = false;
      postInstall = ''
        rm -rf "$out/share"
      '';
      passthru = {
        appliedDownstreamPatches = [
          "make-4.2.1-glob-fix-2.patch"
          "make-4.2.1-glob-fix-3.patch"
        ];
        rhelBuild = "4.2.1-11.el8";
      };
    }
    // oldGccHardeningAttrs stdenv
  );
  flex = mkFlex stdenv;
in
{
  inherit
    glibcBootstrap
    bootstrapStdenv
    gcc
    gccRuntime
    libgcc
    glibc
    binutils
    linuxHeaders
    bintools
    cc
    stdenv
    mkGccRuntimeLibraries
    make
    flex
    ;
  inherit (runtimeDependencies)
    zlib
    gmp
    mpfr
    libmpc
    isl
    ;
  # Compatibility names from the former three-stage bootstrap.
  gccStage1 = gccBootstrap;
  glibcStage1 = glibc;
}
