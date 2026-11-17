{
  pkgs,
  toolchain,
}:

let
  pristineSource = import ./rhel8-source.nix { inherit pkgs; };
  linuxHeaders = import ./rhel8-linux-headers.nix { inherit pkgs; };
  crossPkgs = pkgs.pkgsCross.gnu32;
  target = "i686-rhel8-linux-gnu";
  oldGccHardeningDisable = [
    "strictflexarrays1"
    "zerocallusedregs"
  ];

  # The only use of current-nixpkgs i686 libc/GCC is this initial bootstrap
  # compiler.  Replacing the fixed source below immediately moves the target
  # ABI to pristine glibc 2.28; neither current i686 libc nor GCC is retained
  # by the final runtime closure.
  glibcBootstrap = import ./rhel8-glibc.nix {
    pkgs = crossPkgs;
    buildMake = toolchain.make;
    inherit linuxHeaders;
    enableCet = false;
    disableX86UsedNote = true;
  };

  bootstrapSysroot = pkgs.runCommand "rhel8-i686-bootstrap-sysroot" { } ''
    mkdir -p "$out/usr"
    ln -s ${glibcBootstrap.dev}/include "$out/usr/include"
    ln -s ${glibcBootstrap}/lib "$out/lib"
    ln -s ${glibcBootstrap}/lib "$out/usr/lib"
  '';

  # GCC 8's target runtime must initially link against the bootstrap libc.
  # Use the current cross binutils for that one transition: pristine RHEL
  # binutils 2.30 predates some i386 COMDAT/property encodings emitted by the
  # current bootstrap compiler.  The tools below are not copied into, or
  # referenced by, the resulting target runtime libraries.
  currentCrossBinutils = crossPkgs.stdenv.cc.bintools.bintools;
  currentCrossPrefix = crossPkgs.stdenv.cc.bintools.targetPrefix;
  bootstrapTargetTools = pkgs.runCommand "rhel8-i686-bootstrap-target-tools" { } ''
    mkdir -p "$out/bin"
    for tool in ar ld nm objcopy objdump ranlib readelf strip; do
      ln -s ${currentCrossBinutils}/bin/${currentCrossPrefix}$tool \
        "$out/bin/${target}-$tool"
    done
    # Binutils 2.30 cannot consume the optional ISA-used notes emitted by
    # current gas.  They do not affect executable semantics, so disable only
    # their generation in the temporary assembler that builds GCC's target
    # runtime.  Final target objects are assembled by RHEL binutils 2.30.
    cat > "$out/bin/${target}-as" <<'EOF'
    #!${pkgs.runtimeShell}
    exec ${currentCrossBinutils}/bin/${currentCrossPrefix}as \
      -mx86-used-note=no "$@"
    EOF
    chmod +x "$out/bin/${target}-as"
  '';

  binutils = toolchain.stdenv.mkDerivation {
    pname = "binutils-rhel8-i686-cross";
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
      toolchain.make
      toolchain.flex
      pkgs.bison
      pkgs.perl
      pkgs.texinfo
    ];
    buildInputs = [ toolchain.zlib ];
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;
    hardeningDisable = [ "all" ];
    preConfigure = ''
      mkdir build
      cd build
    '';
    configureScript = "../configure";
    configurePlatforms = [
      "build"
      "host"
    ];
    configureFlags = [
      "--target=${target}"
      "--enable-64-bit-bfd"
      "--with-system-zlib"
      "--enable-deterministic-archives"
      "--disable-werror"
      "--enable-new-dtags"
      "--disable-gold"
      "--enable-plugins"
      "--enable-shared"
      "--disable-static"
      "--disable-nls"
      "--with-lib-path=/lib:/usr/lib"
    ];
    enableParallelBuilding = true;
    enableParallelInstalling = false;
    doCheck = false;
    passthru = {
      isGNU = true;
      targetPrefix = "${target}-";
      appliedDownstreamPatches = [ ];
      rhelBuild = "2.30-119.el8_8.2";
    };
  };

  gccCross = toolchain.stdenv.mkDerivation (finalAttrs: {
    pname = "gcc-rhel8-i686-cross";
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
      toolchain.make
      bootstrapTargetTools
      pkgs.bison
      toolchain.flex
      pkgs.perl
      pkgs.texinfo
      pkgs.which
      pkgs.patchelf
    ];
    buildInputs = [
      toolchain.gmp
      toolchain.mpfr
      toolchain.libmpc
      toolchain.isl
      toolchain.zlib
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
    configureFlags = [
      "--target=${target}"
      "--with-sysroot=${bootstrapSysroot}"
      "--with-build-sysroot=${bootstrapSysroot}"
      "--with-native-system-header-dir=/usr/include"
      "--with-glibc-version=2.28"
      "--with-system-zlib"
      "--with-gmp=${toolchain.gmp}"
      "--with-mpfr=${toolchain.mpfr}"
      "--with-mpc=${toolchain.libmpc}"
      "--with-isl=${toolchain.isl}"
      "--with-gxx-include-dir=${builtins.placeholder "out"}/${target}/include/c++/8.5.0"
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
    ];
    AR_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-ar";
    AS_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-as";
    LD_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-ld";
    NM_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-nm";
    OBJCOPY_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-objcopy";
    OBJDUMP_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-objdump";
    RANLIB_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-ranlib";
    READELF_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-readelf";
    STRIP_FOR_TARGET = "${bootstrapTargetTools}/bin/${target}-strip";
    passthru = {
      isGNU = true;
      langC = true;
      langCC = true;
      targetPrefix = "${target}-";
      libgcc = finalAttrs.finalPackage;
      appliedDownstreamPatches = [ ];
      rhelBuild = "8.5.0-18.el8";
    };
  });

  # Nix's generic wrappers expect unprefixed tools and add the cross target
  # policy themselves.  GCC/binutils install only target-prefixed drivers in
  # a conventional cross layout, so present immutable alias views instead of
  # modifying either upstream installation.
  binutilsForWrapper = pkgs.symlinkJoin {
    name = "binutils-rhel8-i686-cross-unprefixed-2.30";
    paths = [ binutils ];
    postBuild = ''
      for tool in ar as ld nm objcopy objdump ranlib readelf strip; do
        ln -s "${binutils}/bin/${target}-$tool" "$out/bin/$tool"
      done
    '';
    passthru = {
      isGNU = true;
      targetPrefix = "";
    };
  };
  gccForWrapper = pkgs.symlinkJoin {
    name = "gcc-rhel8-i686-cross-unprefixed-8.5.0";
    paths = [ gccCross ];
    postBuild = ''
      ln -s "${gccCross}/bin/${target}-gcc" "$out/bin/gcc"
      ln -s "${gccCross}/bin/${target}-g++" "$out/bin/g++"
      ln -s "${gccCross}/bin/${target}-cpp" "$out/bin/cpp"
    '';
    passthru = {
      isGNU = true;
      langC = true;
      langCC = true;
      version = "8.5.0";
      targetPrefix = "";
    };
  };

  # Keep only the target libgcc runtime.  GCC's cross-driver and its
  # bootstrap sysroot are build tools, not part of the enclave runtime.
  libgcc =
    pkgs.runCommand "libgcc-rhel8-i686-final-8.5.0"
      {
        allowedReferences = [ ];
        nativeBuildInputs = [
          pkgs.binutils
        ];
      }
      ''
        mkdir -p "$out/lib"
        runtime=$(find ${gccCross} -type f -name libgcc_s.so.1 -path '*${target}*' -print -quit)
        test -n "$runtime"
        cp -a "$runtime" "$out/lib/libgcc_s.so.1"
        chmod u+w "$out/lib/libgcc_s.so.1"
        strip --strip-debug "$out/lib/libgcc_s.so.1"
        ln -s libgcc_s.so.1 "$out/lib/libgcc_s.so"
      '';

  gccRuntime = toolchain.mkGccRuntimeLibraries {
    gccPackage = gccCross;
    name = "gcc-rhel8-i686-runtime-libraries-8.5.0";
    targetPath = target;
  };

  mkCrossCC =
    libc:
    let
      # The wrapper must inherit the i686 target platform.  Host wrappers
      # otherwise record the x86_64 loader even though the compiler emits
      # 32-bit objects.
      bintools = crossPkgs.wrapBintoolsWith {
        inherit libc;
        bintools = binutilsForWrapper;
      };
    in
    crossPkgs.wrapCCWith {
      cc = gccForWrapper;
      inherit bintools libc;
      nixSupport = {
        "cc-cflags" = [
          "-nostdinc"
          "-isystem ${gccCross}/lib/gcc/${target}/8.5.0/include"
          "-isystem ${gccCross}/lib/gcc/${target}/8.5.0/include-fixed"
        ];
        "libcxx-cxxflags" = [
          "-isystem ${gccCross}/${target}/include/c++/8.5.0"
          "-isystem ${gccCross}/${target}/include/c++/8.5.0/${target}"
          "-isystem ${gccCross}/${target}/include/c++/8.5.0/backward"
        ];
      };
    };

  bootstrapCC = mkCrossCC glibcBootstrap;
  bootstrapStdenv = crossPkgs.overrideCC crossPkgs.stdenv bootstrapCC;
  glibc = import ./rhel8-glibc.nix {
    pkgs = crossPkgs;
    stdenv = bootstrapStdenv;
    buildCC = bootstrapCC;
    inherit libgcc linuxHeaders;
    buildMake = toolchain.make;
    enableCet = false;
  };

  cc = mkCrossCC glibc;
  stdenv = crossPkgs.overrideCC crossPkgs.stdenv cc;

  # Rebuild public target libraries with the completed GCC 8/glibc 2.28
  # cross stdenv; bootstrap glibc and current i686 nixpkgs stay unreachable.
  zlib = stdenv.mkDerivation {
    pname = "zlib-rhel8-i686-runtime";
    version = "1.2.11-21.el8_7";
    src = pristineSource {
      pname = "zlib";
      version = "1.2.11-21.el8_7";
      repository = "BaseOS";
      srpm = "zlib-1.2.11-21.el8_7.src.rpm";
      hash = "sha256-Tf64wmbvUYWTxScZXJmnHVKkR6kTH9hKATJ8ps5op4Y=";
      archive = "zlib-1.2.11.tar.*";
    };
    nativeBuildInputs = [ toolchain.make ];
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;
    hardeningDisable = oldGccHardeningDisable;
    configurePhase = ''
      runHook preConfigure
      CC="$CC" AR="$AR" RANLIB="$RANLIB" \
        ./configure --prefix="$out" --shared
      runHook postConfigure
    '';
    enableParallelBuilding = true;
    doCheck = false;
    passthru = {
      appliedDownstreamPatches = [ ];
      rhelBuild = "1.2.11-21.el8_7";
    };
  };

  libtirpc = stdenv.mkDerivation {
    pname = "libtirpc-rhel8-i686-runtime";
    version = "1.1.4-8.el8";
    src = pristineSource {
      pname = "libtirpc";
      version = "1.1.4-8.el8";
      repository = "BaseOS";
      srpm = "libtirpc-1.1.4-8.el8.src.rpm";
      hash = "sha256-Mo1t3K2V92nCCiBp6p4MYShoBEfuo/v27UsJnCq0yQk=";
      archive = "libtirpc-1.1.4.tar.bz2";
    };
    nativeBuildInputs = [ toolchain.make ];
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;
    hardeningDisable = oldGccHardeningDisable;
    configureFlags = [
      "--disable-static"
      "--disable-gssapi"
    ];
    enableParallelBuilding = true;
    doCheck = false;
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 9;
      rhelBuild = "1.1.4-8.el8";
    };
  };

  # RHEL 8 carries the modern standalone NSS libnsl as libnsl2.  glibc 2.28
  # already supplies the legacy libnsl.so.1 ABI; this adds the
  # corresponding libnsl.so.2 compatibility ABI. Its single
  # downstream patch only adds a missing stdint.h include and is unnecessary
  # with the completed GCC 8 headers, so the source remains pristine.
  libnsl = stdenv.mkDerivation {
    pname = "libnsl-rhel8-i686-runtime";
    version = "1.2.0-2.20180605git4a062cf.el8";
    src = pristineSource {
      pname = "libnsl2";
      version = "1.2.0-2.20180605git4a062cf.el8";
      repository = "BaseOS";
      srpm = "libnsl2-1.2.0-2.20180605git4a062cf.el8.src.rpm";
      hash = "sha256-k0mOyOFxYbkOp/GAnQxYilJkQKh2F0/6/XopNvATA90=";
      archive = "libnsl-4a062cf4180d99371198951e4ea5b4550efd58a3.tar.gz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.autoconf
      pkgs.automake
      pkgs.gettext
      pkgs.libtool
      pkgs.pkg-config
    ];
    buildInputs = [ libtirpc ];
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;
    hardeningDisable = oldGccHardeningDisable;
    # This Git snapshot has no generated configure script.  New autotools
    # report its intentionally old maintainer macros and non-recursive source
    # layout; neither changes generated code.  Keep those migration-only
    # categories quiet while retaining syntax and semantic diagnostics.
    preConfigure = ''
      autoreconf -fiv \
        --warnings=no-obsolete,no-portability,no-unsupported
      substituteInPlace configure \
        --replace-fail \
          'test -n "$GCC" && WARNFLAGS="-W -Wall -Wbad-function-cast -Wcast-align -Winline -Wnested-externs -Wshadow -Wmissing-declarations -Wmissing-prototypes -Wstrict-prototypes -Wundef"' \
          'test -n "$GCC" && WARNFLAGS="-Wall"'
    '';
    configureFlags = [ "--disable-static" ];
    # configure.ac itself documents -Wall as the intended warning baseline,
    # but the snapshot enables the historical `-W` spelling too.  GCC 8 maps
    # that to newer extra diagnostics which flag the canonical xdrproc_t
    # variadic adapter casts used by SunRPC.  Preserve -Wall without changing
    # those ABI-mandated casts.
    enableParallelBuilding = true;
    doCheck = false;
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 1;
      rhelBuild = "1.2.0-2.20180605git4a062cf.el8";
    };
  };

  # glibc is intentionally configured without its obsolete crypt API.  RHEL
  # 8 supplies that ABI from libxcrypt, including libcrypt.so.1 for legacy
  # binaries.  All three downstream patches are omitted (two behaviour fixes
  # and one later maintenance backport); the original 4.1.1 source builds
  # directly under the final i686 stdenv.
  libxcrypt = stdenv.mkDerivation {
    pname = "libxcrypt-rhel8-i686-runtime";
    version = "4.1.1-6.el8";
    src = pristineSource {
      pname = "libxcrypt";
      version = "4.1.1-6.el8";
      repository = "BaseOS";
      srpm = "libxcrypt-4.1.1-6.el8.src.rpm";
      hash = "sha256-SeIu7QY9b6ekrsnz8kEaqMiGXggtuj4Odd9ZNauuPHg=";
      archive = "libxcrypt-4.1.1.tar.gz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.autoconf
      pkgs.automake
      pkgs.libtool
      pkgs.pkg-config
    ];
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;
    hardeningDisable = oldGccHardeningDisable;
    preConfigure = "autoreconf -fiv";
    configureFlags = [
      "--disable-static"
      "--enable-hashes=all"
      "--enable-obsolete-api=glibc"
      "--with-pkgconfigdir=${builtins.placeholder "out"}/lib/pkgconfig"
    ];
    enableParallelBuilding = true;
    doCheck = false;
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 3;
      rhelBuild = "4.1.1-6.el8";
    };
  };

  libraries = pkgs.buildEnv {
    name = "rhel8-i686-runtime-libraries";
    paths = [
      glibc.out
      gccRuntime
      libgcc
      libnsl
      libtirpc
      libxcrypt
      zlib
    ];
    pathsToLink = [ "/lib" ];
  };
in
{
  inherit
    target
    linuxHeaders
    glibcBootstrap
    gccCross
    gccRuntime
    binutils
    libgcc
    glibc
    cc
    stdenv
    zlib
    libnsl
    libtirpc
    libxcrypt
    libraries
    ;
  make = toolchain.make;
}
