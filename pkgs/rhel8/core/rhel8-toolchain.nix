{
  pkgs,
  # patchelf 0.19.x corrupts non-PIE executables when growing their PT_INTERP
  # to a store path (overlapping PT_LOADs put PT_DYNAMIC in a read-only page).
  # Keep the pre-0.19 tool used by the postFixup below.
  # See docs/toolchain.md.
  buildPatchelf ? pkgs.patchelf,
}:

let
  pristineSource = import ./rhel8-source.nix { inherit pkgs; };
  srpmFiles = import ./rhel8-srpm-files.nix { inherit pkgs; };
  linuxHeaders = import ./rhel8-linux-headers.nix { inherit pkgs; };
  unsupportedGcc8Hardening = [
    "strictflexarrays1"
    "zerocallusedregs"
  ];
  oldGccHardeningAttrs =
    stdenv:
    pkgs.lib.optionalAttrs (pkgs.lib.versionOlder stdenv.cc.cc.version "10") {
      hardeningDisable = unsupportedGcc8Hardening;
    };
  quietBison = pkgs.writeShellScriptBin "bison" ''
    # Flex's ylwrap adds -y, which re-enables POSIX-yacc diagnostics when it
    # appears after --warnings=none.  Put the diagnostic policy last.
    exec ${pkgs.bison}/bin/bison "$@" --warnings=none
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

  # A current GCC has its build libc include directory compiled into its
  # specs.  Merely replacing cc-wrapper's `libc` therefore mixes new headers
  # with the old linker target.  Disable only those implicit system include
  # paths and spell out GCC's private headers plus the selected enclave libc.
  mkTargetCC =
    {
      cc,
      bintools,
      libc,
      targetConfig ? pkgs.stdenv.targetPlatform.config,
      disableLinkerPlugin ? false,
    }:
    pkgs.wrapCCWith {
      inherit cc bintools libc;
      nixSupport = {
        "cc-cflags" = [
          "-nostdinc"
          "-isystem ${cc}/lib/gcc/${targetConfig}/${cc.version}/include"
          "-isystem ${cc}/lib/gcc/${targetConfig}/${cc.version}/include-fixed"
        ]
        ++ pkgs.lib.optionals disableLinkerPlugin [
          "-fno-use-linker-plugin"
          "-gz=none"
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

  # glibc records the selected libgcc directory in ld.so's built-in search
  # path.  Pointing it at the complete compiler output makes a later stage
  # retain every host executable in that compiler and therefore the previous
  # bootstrap libc.  Copy only the target runtime library into a reference-
  # free output.  libgcc_s already has an $ORIGIN RUNPATH and a relative
  # linker-name symlink, so no source store path is retained.
  mkLibgccRuntime =
    { gccPackage, stage }:
    pkgs.runCommand "libgcc-rhel8-${stage}-8.5.0"
      {
        allowedReferences = [ ];
      }
      ''
        mkdir -p "$out/lib"
        cp -a ${gccPackage}/lib/libgcc_s.so* "$out/lib/"
      '';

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
          pkgs.binutils
          pkgs.patchelf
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
            ${pkgs.lib.optionalString (targetPath != null) "-path '*${targetPath}*'"} \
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
          ${pkgs.binutils}/bin/strip --strip-debug "$out/lib/$filename"
          ln -s "$filename" "$out/lib/$soname"
        done
      '';

  mkMake =
    stdenv:
    stdenv.mkDerivation (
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

  bootstrapBuildMake = mkMake pkgs.stdenv;

  mkM4 =
    stdenv: buildMake:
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
        nativeBuildInputs = [ buildMake ];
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

  m4For =
    stdenv: buildMake:
    if pkgs.lib.versionOlder stdenv.cc.cc.version "10" then mkM4 stdenv buildMake else pkgs.m4;

  # `flex` is not just a generator in this bootstrap.  Binutils detects and
  # links libfl when it is available, so taking flex from current nixpkgs
  # leaks the current glibc into an otherwise RHEL8-stage executable.  Rebuild
  # the exact RHEL8 release with the stdenv of each stage instead.
  mkFlex =
    stdenv: buildMake:
    let
      buildM4 = m4For stdenv buildMake;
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
          buildMake
          quietBison
          pkgs.indent
        ];
        # The release archive already includes doc/flex.1.  Its generated
        # configure script has an inverted help2man presence test that emits a
        # false warning when help2man is found, so select the shipped page.
        configureFlags = [ "ac_cv_path_HELP2MAN=" ];
        propagatedBuildInputs = [ buildM4 ];
        M4 = "${buildM4}/bin/m4";
        enableParallelBuilding = true;
        doCheck = false;
        postInstall = ''
          ln -s "$out/bin/flex" "$out/bin/lex"
        '';
        passthru = {
          appliedDownstreamPatches = [ ];
          rhelBuild = "2.6.1-9.el8";
        };
      }
      // oldGccHardeningAttrs stdenv
    );

  bootstrapBuildFlex = mkFlex pkgs.stdenv bootstrapBuildMake;

  glibcBootstrap = import ./rhel8-glibc.nix {
    inherit pkgs linuxHeaders;
    buildMake = bootstrapBuildMake;
    # This first libc is assembled by the current nixpkgs toolchain and is
    # only a sysroot for constructing RHEL binutils/GCC.  Current gas emits
    # newer x86 property-note encodings that binutils 2.30 diagnoses.  The
    # staged and final glibc builds below use RHEL binutils and keep CET.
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

  mkGccDependencies =
    stdenv: buildMake:
    let
      buildM4 = m4For stdenv buildMake;
      zlib = stdenv.mkDerivation (
        {
          pname = "zlib-rhel8-toolchain";
          version = "1.2.11";
          src = pristineSource {
            pname = "zlib";
            version = "1.2.11-21.el8_7";
            repository = "BaseOS";
            srpm = "zlib-1.2.11-21.el8_7.src.rpm";
            hash = "sha256-Tf64wmbvUYWTxScZXJmnHVKkR6kTH9hKATJ8ps5op4Y=";
            archive = "zlib-1.2.11.tar.*";
          };
          patches = [ ];
          postPatch = "";
          dontUpdateAutotoolsGnuConfigScripts = true;
          nativeBuildInputs = [ buildMake ];
          configureFlags = [ "--shared" ];
          enableParallelBuilding = true;
          doCheck = false;
          passthru = {
            appliedDownstreamPatches = [ ];
            rhelBuild = "1.2.11-21.el8_7";
          };
        }
        // oldGccHardeningAttrs stdenv
      );

      gmp = stdenv.mkDerivation (
        {
          pname = "gmp-rhel8-toolchain";
          version = "6.1.2";
          src = pristineSource {
            pname = "gmp";
            version = "6.1.2-10.el8";
            repository = "BaseOS";
            srpm = "gmp-6.1.2-10.el8.src.rpm";
            hash = "sha256-qB9Hjb9JSRZ4ca8eGMyC3l2/EULKTqTAhajNmJ1tj/E=";
            archive = "gmp-6.1.2.tar.*";
          };
          patches = [ ];
          postPatch = "";
          dontUpdateAutotoolsGnuConfigScripts = true;
          nativeBuildInputs = [
            buildMake
            buildM4
          ];
          configureFlags = [
            "--with-pic"
            "--disable-cxx"
            "--enable-fat"
            "--enable-shared"
            "--disable-static"
            "CFLAGS=-std=c99"
          ];
          enableParallelBuilding = true;
          doCheck = false;
          passthru = {
            appliedDownstreamPatches = [ ];
            rhelBuild = "6.1.2-10.el8";
          };
        }
        // oldGccHardeningAttrs stdenv
      );

      mpfr = stdenv.mkDerivation (
        {
          pname = "mpfr-rhel8-toolchain";
          version = "3.1.6";
          src = pristineSource {
            pname = "mpfr";
            version = "3.1.6-1.el8";
            repository = "BaseOS";
            srpm = "mpfr-3.1.6-1.el8.src.rpm";
            hash = "sha256-/9VkMumTl6at4e6vx6AIEEQpmXpu2sFYj1rcEu/wZ9w=";
            archive = "mpfr-3.1.6.tar.*";
          };
          patches = [ ];
          postPatch = "";
          dontUpdateAutotoolsGnuConfigScripts = true;
          nativeBuildInputs = [ buildMake ];
          buildInputs = [ gmp ];
          configureFlags = [
            "--with-gmp=${gmp}"
            "--with-pic"
            "--enable-shared"
            "--disable-static"
          ];
          enableParallelBuilding = true;
          doCheck = false;
          passthru = {
            appliedDownstreamPatches = [ ];
            rhelBuild = "3.1.6-1.el8";
          };
        }
        // oldGccHardeningAttrs stdenv
      );

      libmpc = stdenv.mkDerivation (
        {
          pname = "libmpc-rhel8-toolchain";
          version = "1.1.0";
          src = pristineSource {
            pname = "libmpc";
            version = "1.1.0-9.1.el8";
            repository = "AppStream";
            srpm = "libmpc-1.1.0-9.1.el8.src.rpm";
            hash = "sha256-DqXsPiyJOP1zQjhwqwfag3YsU6ScmlfhgSwPx+ktIZA=";
            archive = "mpc-1.1.0.tar.*";
          };
          patches = [ ];
          postPatch = "";
          dontUpdateAutotoolsGnuConfigScripts = true;
          nativeBuildInputs = [ buildMake ];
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
          enableParallelBuilding = true;
          doCheck = false;
          passthru = {
            appliedDownstreamPatches = [ ];
            rhelBuild = "1.1.0-9.1.el8";
          };
        }
        // oldGccHardeningAttrs stdenv
      );

      isl = stdenv.mkDerivation (
        {
          pname = "isl-rhel8-toolchain";
          version = "0.16.1";
          src = pristineSource {
            pname = "isl";
            version = "0.16.1-6.el8";
            repository = "AppStream";
            srpm = "isl-0.16.1-6.el8.src.rpm";
            hash = "sha256-t0CEi7pLG3/lmcfeVVcZqFSgDOuF0LU0QMJ2jluZOxs=";
            archive = "isl-0.16.1.tar.*";
          };
          patches = [ ];
          postPatch = "";
          dontUpdateAutotoolsGnuConfigScripts = true;
          nativeBuildInputs = [ buildMake ];
          buildInputs = [ gmp ];
          configureFlags = [
            "--with-int=gmp"
            "--with-gmp=system"
            "--with-gmp-prefix=${gmp}"
            "--enable-shared"
            "--disable-static"
          ];
          enableParallelBuilding = true;
          doCheck = false;
          passthru = {
            appliedDownstreamPatches = [ ];
            rhelBuild = "0.16.1-6.el8";
          };
        }
        // oldGccHardeningAttrs stdenv
      );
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

  mkBinutils =
    {
      stdenv,
      dependencies,
      buildMake,
      stage,
      target ? null,
    }:
    let
      buildFlex = mkFlex stdenv buildMake;
    in
    stdenv.mkDerivation {
      pname = "binutils-rhel8-${stage}";
      version = "2.30";
      src = pristineSource {
        pname = "binutils";
        version = "2.30-119.el8_8.2";
        repository = "BaseOS";
        srpm = "binutils-2.30-119.el8_8.2.src.rpm";
        hash = "sha256-/f0mG9avXzP4CjTkJhp1I1KIp4c5yBMmYFeQkyK2wdo=";
        archive = "binutils-2.30.tar.*";
      };
      nativeBuildInputs = [
        buildMake
        pkgs.bison
        buildFlex
        pkgs.perl
        pkgs.texinfo
      ];
      buildInputs = [ dependencies.zlib ];
      patches = [ ];
      postPatch = "";
      dontUpdateAutotoolsGnuConfigScripts = true;
      hardeningDisable = [ "all" ];
      preConfigure = ''
        mkdir build
        cd build
      '';
      configureScript = "../configure";
      configurePlatforms =
        if target == null then
          [
            "build"
            "host"
            "target"
          ]
        else
          [
            "build"
            "host"
          ];
      configureFlags = [
        "--enable-64-bit-bfd"
        "--with-system-zlib"
        "--enable-deterministic-archives"
        "--disable-werror"
        "--enable-new-dtags"
        (if stage == "final" then "--enable-gold" else "--disable-gold")
        "--enable-plugins"
        "--enable-shared"
        "--disable-static"
        "--disable-nls"
        "--with-lib-path=:"
      ]
      ++ pkgs.lib.optional (target != null) "--target=${target}";
      enableParallelBuilding = true;
      enableParallelInstalling = false;
      doCheck = false;
      passthru = {
        isGNU = true;
        targetPrefix = if target == null then "" else "${target}-";
        appliedDownstreamPatches = [ ];
        rhelBuild = "2.30-119.el8_8.2";
      };
    };

  mkGcc =
    {
      stdenv,
      libc,
      dependencies,
      buildMake,
      stage,
      platformConfig ? null,
      toolchain ? null,
    }:
    let
      buildFlex = mkFlex stdenv buildMake;
    in
    stdenv.mkDerivation (
      finalAttrs:
      {
        pname = "gcc-rhel8-${stage}";
        version = "8.5.0";

        src = pristineSource {
          pname = "gcc";
          version = "8.5.0-18.el8";
          repository = "BaseOS";
          srpm = "gcc-8.5.0-18.el8.src.rpm";
          hash = "sha256-NKvy0J2CJkUFB6WLGIRpL01KQGvEvPxTVxlOiegkkOw=";
          archive = "gcc-8.5.0*.tar.*";
        };

        nativeBuildInputs = [
          buildMake
          pkgs.bison
          buildFlex
          pkgs.perl
          pkgs.texinfo
          pkgs.which
          pkgs.patchelf
        ];
        buildInputs = with dependencies; [
          gmp
          mpfr
          libmpc
          isl
          zlib
        ];

        patches = [ ];
        postPatch = "";
        dontUpdateAutotoolsGnuConfigScripts = true;

        hardeningDisable = [ "all" ];
        enableParallelBuilding = true;
        enableParallelInstalling = false;
        doCheck = false;
        dontDisableStatic = true;

        preConfigure = ''
          ${pkgs.lib.optionalString (toolchain != null) ''
            # GCC's recursive makefiles deliberately shorten the configured
            # host tools back to gcc/g++/as/ld.  A plain Nix build PATH would
            # resolve those names to the current bootstrap stdenv and silently
            # produce a glibc 2.42 compiler.  Give both the short names and the
            # canonical target-prefixed names a private, immutable namespace.
            hostTools="$PWD/.rhel8-host-tools"
            mkdir -p "$hostTools"
            ln -s ${toolchain.cc} "$hostTools/gcc"
            ln -s ${toolchain.cc} "$hostTools/cc"
            ln -s ${toolchain.cxx} "$hostTools/g++"
            ln -s ${toolchain.cxx} "$hostTools/c++"
            ln -s ${toolchain.cc} "$hostTools/${platformConfig.host}-gcc"
            ln -s ${toolchain.cc} "$hostTools/${platformConfig.host}-cc"
            ln -s ${toolchain.cxx} "$hostTools/${platformConfig.host}-g++"
            ln -s ${toolchain.cxx} "$hostTools/${platformConfig.host}-c++"
            linkHostTool() {
              toolPath="$1"
              toolName="$2"
              ln -s "$toolPath" "$hostTools/$toolName"
              ln -s "$toolPath" "$hostTools/${platformConfig.host}-$toolName"
            }
            linkHostTool ${toolchain.ar} ar
            linkHostTool ${toolchain.as} as
            linkHostTool ${toolchain.ld} ld
            linkHostTool ${toolchain.nm} nm
            linkHostTool ${toolchain.objcopy} objcopy
            linkHostTool ${toolchain.objdump} objdump
            linkHostTool ${toolchain.ranlib} ranlib
            linkHostTool ${toolchain.readelf} readelf
            linkHostTool ${toolchain.strip} strip
            export PATH="$hostTools:$PATH"
          ''}
          mkdir build
          cd build
        '';
        configureScript = "../configure";
        configurePlatforms =
          if platformConfig == null then
            [
              "build"
              "host"
              "target"
            ]
          else
            [ ];
        configureFlags =
          with dependencies;
          [
            "--libexecdir=${builtins.placeholder "out"}/libexec"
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
            "--with-gmp=${gmp}"
            "--with-mpfr=${mpfr}"
            "--with-mpc=${libmpc}"
            "--with-isl=${isl}"
            "--with-native-system-header-dir=${libc.dev}/include"
            # Canadian-cross configure cannot execute the target compiler to
            # discover libc.  Without this upstream configure input GCC assumes
            # no target SSP support, builds libssp and defaults x86 stack guards
            # to the global symbol that glibc 2.28 intentionally does not export.
            "--with-glibc-version=2.28"
            "--with-gxx-include-dir=${builtins.placeholder "out"}/include/c++/8.5.0"
          ]
          ++ pkgs.lib.optionals (platformConfig != null) [
            "--build=${platformConfig.build}"
            "--host=${platformConfig.host}"
            "--target=${platformConfig.target}"
          ];

        # Runtime libraries must resolve the enclave's active libc rather than
        # retaining the bootstrap glibc store path.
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

          # Canadian-cross output deliberately uses RHEL's canonical
          # /lib64 interpreter.  That is correct once projected into the FHS,
          # but NixOS has no host /lib64.  Keep the compiler usable as the next
          # bootstrap stage by pinning only build-tool executables to the
          # enclave loader and libraries in the store.  Runtime libraries stay
          # relocatable below and are projected separately into the final FHS.
          buildToolRpath="$out/lib:${libc}/lib:${dependencies.gmp}/lib:${dependencies.mpfr}/lib:${dependencies.libmpc}/lib:${dependencies.isl}/lib:${dependencies.zlib}/lib"
          for toolDirectory in "$out/bin" "$out/libexec"; do
            test -d "$toolDirectory" || continue
            while IFS= read -r -d $'\0' buildTool; do
              ${buildPatchelf}/bin/patchelf --print-interpreter "$buildTool" >/dev/null 2>&1 || continue
              ${buildPatchelf}/bin/patchelf --set-interpreter ${libc}/lib/ld-linux-x86-64.so.2 "$buildTool"
              ${buildPatchelf}/bin/patchelf --set-rpath "$buildToolRpath" "$buildTool"
            done < <(find "$toolDirectory" -type f -perm -0100 -print0)
          done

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

        passthru = {
          isGNU = true;
          langC = true;
          langCC = true;
          lib = finalAttrs.finalPackage;
          libgcc = finalAttrs.finalPackage;
          appliedDownstreamPatches = [ ];
          rhelBuild = "8.5.0-18.el8";
        };
      }
      // pkgs.lib.optionalAttrs (toolchain != null) {
        # The Canadian-cross host compiler is intentionally unwrapped, so it
        # does not interpret NIX_CFLAGS_COMPILE/NIX_LDFLAGS.  These are host
        # flags; *_FOR_BUILD below keep current-nixpkgs generator programs on
        # the current build ABI.
        CPPFLAGS = "-I${dependencies.zlib}/include";
        LDFLAGS = "-L${dependencies.zlib}/lib";
        CC = toolchain.cc;
        CXX = toolchain.cxx;
        AR = toolchain.ar;
        AS = toolchain.as;
        LD = toolchain.ld;
        NM = toolchain.nm;
        RANLIB = toolchain.ranlib;
        STRIP = toolchain.strip;
        CC_FOR_BUILD = toolchain.ccForBuild;
        CXX_FOR_BUILD = toolchain.cxxForBuild;
        AR_FOR_BUILD = toolchain.arForBuild;
        AS_FOR_BUILD = toolchain.asForBuild;
        LD_FOR_BUILD = toolchain.ldForBuild;
        NM_FOR_BUILD = toolchain.nmForBuild;
        RANLIB_FOR_BUILD = toolchain.ranlibForBuild;
        STRIP_FOR_BUILD = toolchain.stripForBuild;
      }
    );

  rhelTarget = "x86_64-rhel8-linux-gnu";
  targetSysroot = pkgs.runCommand "rhel8-bootstrap-sysroot" { } ''
    mkdir -p "$out/usr"
    ln -s ${glibcBootstrap.dev}/include "$out/usr/include"
    ln -s ${glibcBootstrap}/lib "$out/lib"
    ln -s ${glibcBootstrap}/lib "$out/lib64"
    ln -s ${glibcBootstrap}/lib "$out/usr/lib"
    ln -s ${glibcBootstrap}/lib "$out/usr/lib64"
  '';

  # Host-side bootstrap tools remain on current nixpkgs.  Their inputs use
  # RHEL versions so that version-related configure behavior stays stable,
  # but these derivations are not part of the target runtime closure.
  crossHostDependencies = mkGccDependencies pkgs.stdenv bootstrapBuildMake;
  crossBinutils = mkBinutils {
    stdenv = pkgs.stdenv;
    dependencies = crossHostDependencies;
    buildMake = bootstrapBuildMake;
    stage = "cross-bootstrap";
    target = rhelTarget;
  };
  crossGcc = pkgs.stdenv.mkDerivation (finalAttrs: {
    pname = "gcc-rhel8-cross-bootstrap";
    version = "8.5.0";
    src = pristineSource {
      pname = "gcc";
      version = "8.5.0-18.el8";
      repository = "BaseOS";
      srpm = "gcc-8.5.0-18.el8.src.rpm";
      hash = "sha256-NKvy0J2CJkUFB6WLGIRpL01KQGvEvPxTVxlOiegkkOw=";
      archive = "gcc-8.5.0*.tar.*";
    };
    nativeBuildInputs = [
      bootstrapBuildMake
      crossBinutils
      pkgs.bison
      bootstrapBuildFlex
      pkgs.perl
      pkgs.texinfo
      pkgs.which
    ];
    buildInputs = with crossHostDependencies; [
      gmp
      mpfr
      libmpc
      isl
      zlib
    ];
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;
    hardeningDisable = [ "all" ];
    enableParallelBuilding = true;
    enableParallelInstalling = false;
    doCheck = false;
    dontDisableStatic = true;
    preConfigure = ''
      mkdir build
      cd build
    '';
    configureScript = "../configure";
    configurePlatforms = [
      "build"
      "host"
    ];
    configureFlags = with crossHostDependencies; [
      "--target=${rhelTarget}"
      "--enable-languages=c,c++"
      "--disable-bootstrap"
      "--disable-multilib"
      "--disable-libsanitizer"
      "--disable-libstdcxx-pch"
      "--disable-nls"
      "--disable-werror"
      "--disable-libcc1"
      "--enable-shared"
      "--enable-threads=posix"
      "--enable-__cxa_atexit"
      "--enable-clocale=gnu"
      "--with-system-zlib"
      "--with-gmp=${gmp}"
      "--with-mpfr=${mpfr}"
      "--with-mpc=${libmpc}"
      "--with-isl=${isl}"
      "--with-sysroot=${targetSysroot}"
      "--with-build-sysroot=${targetSysroot}"
      "--with-native-system-header-dir=/usr/include"
      "--with-glibc-version=2.28"
      "--with-gxx-include-dir=${builtins.placeholder "out"}/${rhelTarget}/include/c++/8.5.0"
    ];
    passthru = {
      isGNU = true;
      langC = true;
      langCC = true;
      targetPrefix = "${rhelTarget}-";
      libgcc = finalAttrs.finalPackage;
      appliedDownstreamPatches = [ ];
      rhelBuild = "8.5.0-18.el8";
      bootstrapOnly = true;
    };
  });

  stage1Make = mkMake bootstrapStdenv;
  stage1Dependencies = mkGccDependencies bootstrapStdenv stage1Make;
  binutilsStage1 = mkBinutils {
    stdenv = bootstrapStdenv;
    dependencies = stage1Dependencies;
    buildMake = stage1Make;
    stage = "stage1";
  };
  gccStage1 = mkGcc {
    stdenv = pkgs.stdenv;
    libc = glibcBootstrap;
    dependencies = stage1Dependencies;
    buildMake = stage1Make;
    stage = "stage1";
    platformConfig = {
      build = pkgs.stdenv.buildPlatform.config;
      host = rhelTarget;
      target = rhelTarget;
    };
    toolchain = {
      cc = "${crossGcc}/bin/${rhelTarget}-gcc";
      cxx = "${crossGcc}/bin/${rhelTarget}-g++";
      ar = "${crossBinutils}/bin/${rhelTarget}-ar";
      as = "${crossBinutils}/bin/${rhelTarget}-as";
      ld = "${crossBinutils}/bin/${rhelTarget}-ld";
      nm = "${crossBinutils}/bin/${rhelTarget}-nm";
      ranlib = "${crossBinutils}/bin/${rhelTarget}-ranlib";
      strip = "${crossBinutils}/bin/${rhelTarget}-strip";
      objcopy = "${crossBinutils}/bin/${rhelTarget}-objcopy";
      objdump = "${crossBinutils}/bin/${rhelTarget}-objdump";
      readelf = "${crossBinutils}/bin/${rhelTarget}-readelf";
      ccForBuild = "${pkgs.stdenv.cc}/bin/gcc";
      cxxForBuild = "${pkgs.stdenv.cc}/bin/g++";
      arForBuild = "${pkgs.binutils}/bin/ar";
      asForBuild = "${pkgs.binutils}/bin/as";
      ldForBuild = "${pkgs.binutils}/bin/ld";
      nmForBuild = "${pkgs.binutils}/bin/nm";
      ranlibForBuild = "${pkgs.binutils}/bin/ranlib";
      stripForBuild = "${pkgs.binutils}/bin/strip";
    };
  };
  libgccStage1 = mkLibgccRuntime {
    gccPackage = gccStage1;
    stage = "stage1";
  };
  stage1Bintools = pkgs.wrapBintoolsWith {
    bintools = binutilsStage1;
    libc = glibcBootstrap;
  };
  stage1CC = mkTargetCC {
    cc = gccStage1;
    bintools = stage1Bintools;
    libc = glibcBootstrap;
    targetConfig = rhelTarget;
  };
  stage1Stdenv = pkgs.overrideCC pkgs.stdenv stage1CC;

  glibcStage1 = import ./rhel8-glibc.nix {
    inherit pkgs linuxHeaders;
    stdenv = stage1Stdenv;
    buildCC = stage1CC;
    libgcc = libgccStage1;
    buildMake = stage1Make;
  };

  stage2Bintools = pkgs.wrapBintoolsWith {
    bintools = binutilsStage1;
    libc = glibcStage1;
  };
  stage2CC = mkTargetCC {
    cc = gccStage1;
    bintools = stage2Bintools;
    libc = glibcStage1;
    targetConfig = rhelTarget;
  };
  stage2Stdenv = pkgs.overrideCC pkgs.stdenv stage2CC;
  finalMake = mkMake stage2Stdenv;
  finalDependencies = mkGccDependencies stage2Stdenv finalMake;
  binutils = mkBinutils {
    stdenv = stage2Stdenv;
    dependencies = finalDependencies;
    buildMake = finalMake;
    stage = "final";
  };
  finalBuildBintools = pkgs.wrapBintoolsWith {
    bintools = binutils;
    libc = glibcStage1;
  };
  finalBuildCC = mkTargetCC {
    cc = gccStage1;
    bintools = finalBuildBintools;
    libc = glibcStage1;
    targetConfig = rhelTarget;
  };
  finalBuildStdenv = pkgs.overrideCC pkgs.stdenv finalBuildCC;
  gcc = mkGcc {
    stdenv = finalBuildStdenv;
    libc = glibcStage1;
    dependencies = finalDependencies;
    buildMake = finalMake;
    stage = "final";
    platformConfig = {
      build = pkgs.stdenv.buildPlatform.config;
      host = rhelTarget;
      target = rhelTarget;
    };
    toolchain = {
      cc = "${finalBuildCC}/bin/gcc";
      cxx = "${finalBuildCC}/bin/g++";
      ar = "${finalBuildBintools}/bin/ar";
      as = "${finalBuildBintools}/bin/as";
      ld = "${finalBuildBintools}/bin/ld";
      nm = "${finalBuildBintools}/bin/nm";
      objcopy = "${finalBuildBintools}/bin/objcopy";
      objdump = "${finalBuildBintools}/bin/objdump";
      ranlib = "${finalBuildBintools}/bin/ranlib";
      readelf = "${finalBuildBintools}/bin/readelf";
      strip = "${finalBuildBintools}/bin/strip";
      ccForBuild = "${pkgs.stdenv.cc}/bin/gcc";
      cxxForBuild = "${pkgs.stdenv.cc}/bin/g++";
      arForBuild = "${pkgs.binutils}/bin/ar";
      asForBuild = "${pkgs.binutils}/bin/as";
      ldForBuild = "${pkgs.binutils}/bin/ld";
      nmForBuild = "${pkgs.binutils}/bin/nm";
      ranlibForBuild = "${pkgs.binutils}/bin/ranlib";
      stripForBuild = "${pkgs.binutils}/bin/strip";
    };
  };
  libgcc = mkLibgccRuntime {
    gccPackage = gcc;
    stage = "final";
  };
  gccRuntime = mkGccRuntimeLibraries {
    gccPackage = gcc;
    name = "gcc-rhel8-runtime-libraries-8.5.0";
  };

  preFinalBintools = pkgs.wrapBintoolsWith {
    bintools = binutils;
    libc = glibcStage1;
  };
  preFinalCC = mkTargetCC {
    cc = gcc;
    bintools = preFinalBintools;
    libc = glibcStage1;
    targetConfig = rhelTarget;
  };
  preFinalStdenv = pkgs.overrideCC pkgs.stdenv preFinalCC;
  glibc = import ./rhel8-glibc.nix {
    inherit pkgs linuxHeaders;
    stdenv = preFinalStdenv;
    buildCC = preFinalCC;
    inherit libgcc;
    buildMake = finalMake;
  };

  bintools = pkgs.wrapBintoolsWith {
    bintools = binutils;
    libc = glibc;
  };
  cc = mkTargetCC {
    inherit bintools;
    cc = gcc;
    libc = glibc;
    targetConfig = rhelTarget;
  };
  stdenv = pkgs.overrideCC pkgs.stdenv cc;

  # The copies above named finalDependencies are the inputs needed to build
  # the final compiler itself, so they necessarily precede the final glibc.
  # Do not expose those bootstrap-stage libraries to the installer runtime.
  # Rebuild the public zlib/GMP/MPFR set once more with the completed RHEL 8
  # stdenv so target closures contain only the final libc and libgcc.
  runtimeMake = mkMake stdenv;
  runtimeFlex = mkFlex stdenv runtimeMake;
  runtimeDependencies = mkGccDependencies stdenv runtimeMake;
in
{
  inherit
    glibcBootstrap
    bootstrapStdenv
    gccStage1
    glibcStage1
    gcc
    gccRuntime
    libgcc
    glibc
    binutils
    linuxHeaders
    bintools
    cc
    stdenv
    ;
  inherit mkGccRuntimeLibraries;
  make = runtimeMake;
  flex = runtimeFlex;
  zlib = runtimeDependencies.zlib;
  gmp = runtimeDependencies.gmp;
  mpfr = runtimeDependencies.mpfr;
  libmpc = runtimeDependencies.libmpc;
  isl = runtimeDependencies.isl;
}
