{
  pkgs,
  toolchain,
  bootstrapRuntime,
  buildPatchelf,
}:

let
  pristineSource = import ./core/rhel8-source.nix {
    inherit pkgs;
  };
  srpmFiles = import ./core/rhel8-srpm-files.nix {
    inherit pkgs;
  };
  inherit (bootstrapRuntime)
    fhsInputFlags
    fhsPathRewrite
    glibcRhelBuild
    mkAutotoolsRuntime
    mkRpmEntry
    oldGccHardeningDisable
    ;
  patchPaths = files: map (name: "${files}/${name}");

  # Build libzstd.so.1 from the RHEL 8.8 source package against this
  # runtime's glibc.  The single downstream patch only edits a manual page.
  zstd = toolchain.stdenv.mkDerivation {
    pname = "zstd-rhel8-runtime";
    version = "1.4.4-1.el8";
    src = pristineSource {
      pname = "zstd";
      version = "1.4.4-1.el8";
      repository = "BaseOS";
      srpm = "zstd-1.4.4-1.el8.src.rpm";
      hash = "sha256-IlrJOXuhZjr9N8tloT2H0qdXdsyId5PCvYFAodqZl3c=";
      archive = "zstd-1.4.4.tar.gz";
    };
    nativeBuildInputs = [ toolchain.make ];
    dontConfigure = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    makeFlags = [
      "-C"
      "lib"
    ];
    buildFlags = [ "libzstd" ];
    installPhase = ''
      runHook preInstall
      make -C lib install-shared PREFIX=/usr LIBDIR=/usr/lib64 DESTDIR="$out"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 1;
      rhelBuild = "1.4.4-1.el8";
      sourceRpm = "zstd-1.4.4-1.el8.src.rpm";
    };
  };

  # Build a Python 2 interpreter against the RHEL 8 ABI.
  python2 = toolchain.stdenv.mkDerivation {
    pname = "python2-rhel8";
    version = "2.7.18.12";
    src = pkgs.fetchFromGitHub {
      owner = "ActiveState";
      repo = "cpython";
      rev = "v2.7.18.12";
      hash = "sha256-RuEgfpags9wJm9Xe0daotqUx4knABEUc7DvtgnQXEfE=";
    };
    nativeBuildInputs = [ toolchain.make ];
    dontAddPrefix = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    configureFlags = [
      "--prefix=/usr"
      "--without-ensurepip"
      "--disable-shared"
    ];
    enableParallelBuilding = true;
    installPhase = ''
      runHook preInstall
      make install DESTDIR="$out"
      test -x "$out/usr/bin/python"
      # Autoconf records build-host install/mkdir in Python's configuration.
      # Runtime development metadata must refer to the FHS equivalents.
      substituteInPlace \
        "$out/usr/lib/python2.7/_sysconfigdata.py" \
        "$out/usr/lib/python2.7/config/Makefile" \
        --replace-fail "${pkgs.coreutils}/bin/" "/usr/bin/"
      rm -f "$out/usr/lib/python2.7/_sysconfigdata.pyc" \
        "$out/usr/lib/python2.7/_sysconfigdata.pyo"
      runHook postInstall
    '';
  };

  # The first three patches are relative to the repository root above the
  # expat/ source directory and therefore apply with -p2.
  expatP2PatchNames = [
    "expat-2.2.5-doc2man.patch"
    "expat-2.2.5-CVE-2018-20843.patch"
    "expat-2.2.5-CVE-2019-15903.patch"
  ];
  expatP1PatchNames = [
    "expat-2.2.5-Detect-and-prevent-integer-overflow-in-XML_GetBuffer.patch"
    "expat-2.2.5-Detect-and-prevent-troublesome-left-shifts.patch"
    "expat-2.2.5-Prevent-integer-overflow-on-m_groupSize-in-function.patch"
    "expat-2.2.5-Prevent-more-integer-overflows.patch"
    "expat-2.2.5-Protect-against-malicious-namespace-declarations.patch"
    "expat-2.2.5-Add-missing-validation-of-encoding.patch"
    "expat-2.2.5-Prevent-integer-overflow-in-storeRawNames.patch"
    "expat-2.2.5-Prevent-integer-overflow-in-copyString.patch"
    "expat-2.2.5-Prevent-stack-exhaustion-in-build_model.patch"
    "expat-2.2.5-Ensure-raw-tagnames-are-safe-exiting-internalEntityParser.patch"
    "expat-2.2.5-CVE-2022-43680.patch"
  ];
  expatPatchFiles = srpmFiles {
    pname = "expat-rhel8-patches";
    version = "2.2.5-11.el8";
    repository = "BaseOS";
    srpm = "expat-2.2.5-11.el8.src.rpm";
    hash = "sha256-vMkYihHmi66vCHFEgWR6A4QvghknDyk+f9kBtypV2Ag=";
    files = expatP2PatchNames ++ expatP1PatchNames;
  };
  expat = mkAutotoolsRuntime {
    pname = "expat-rhel8-runtime";
    version = "2.2.5-11.el8";
    srpm = "expat-2.2.5-11.el8.src.rpm";
    hash = "sha256-vMkYihHmi66vCHFEgWR6A4QvghknDyk+f9kBtypV2Ag=";
    archive = "expat-2.2.5.tar.gz";
    postUnpack = ''sourceRoot="$sourceRoot/expat"'';
    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.docbook2x
    ];
    patches = patchPaths expatPatchFiles expatP1PatchNames;
    postPatch = pkgs.lib.concatMapStrings (
      name: "patch -p2 < ${expatPatchFiles}/${name}\n"
    ) expatP2PatchNames;
    appliedDownstreamPatches = expatP2PatchNames ++ expatP1PatchNames;
    configureFlags = [
      "--disable-static"
      "--with-docbook"
    ];
  };

  libpngPatchFiles = srpmFiles {
    pname = "libpng-rhel8-patches";
    version = "1.6.34-5.el8";
    repository = "BaseOS";
    srpm = "libpng-1.6.34-5.el8.src.rpm";
    hash = "sha256-5+VcN0f8YiAJpnSoVyGqv3h62bTQ4T2ANY9xH7Ey0I4=";
    files = [
      "pngusr.dfa"
      "libpng-multilib.patch"
      "libpng-fix-arm-neon.patch"
      "libpng-CVE-2018-13785.patch"
      "libpng-coverity.patch"
    ];
  };
  libpng = mkAutotoolsRuntime {
    pname = "libpng-rhel8-runtime";
    version = "1.6.34-5.el8";
    srpm = "libpng-1.6.34-5.el8.src.rpm";
    hash = "sha256-5+VcN0f8YiAJpnSoVyGqv3h62bTQ4T2ANY9xH7Ey0I4=";
    archive = "libpng-1.6.34.tar.xz";
    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.pkg-config
    ];
    buildInputs = [ toolchain.zlib ];
    patches = patchPaths libpngPatchFiles [
      "libpng-multilib.patch"
      "libpng-fix-arm-neon.patch"
      "libpng-CVE-2018-13785.patch"
      "libpng-coverity.patch"
    ];
    postPatch = "cp ${libpngPatchFiles}/pngusr.dfa pngusr.dfa";
    configureFlags = [ "--disable-static" ];
  };

  libjpegPatchFiles = srpmFiles {
    pname = "libjpeg-turbo-rhel8-patches";
    version = "1.5.3-12.el8";
    repository = "AppStream";
    srpm = "libjpeg-turbo-1.5.3-12.el8.src.rpm";
    hash = "sha256-VrznGeDTokgEYZFFKFUyoI3KwJaHSQj7DuWIUf2Q6jk=";
    files = [
      "libjpeg-turbo14-noinst.patch"
      "libjpeg-turbo-header-files.patch"
      "libjpeg-turbo-CVE-2018-11813.patch"
      "libjpeg-turbo-CVE-2018-1152.patch"
      "libjpeg-turbo-honor-naflags.patch"
      "libjpeg-turbo-coverity.patch"
      "libjpeg-turbo-CET.patch"
      "libjpeg-turbo-CVE-2018-14498.patch"
      "libjpeg-turbo-CVE-2020-17541.patch"
    ];
  };
  libjpegTurbo = mkAutotoolsRuntime {
    pname = "libjpeg-turbo-rhel8-runtime";
    version = "1.5.3-12.el8";
    repository = "AppStream";
    srpm = "libjpeg-turbo-1.5.3-12.el8.src.rpm";
    hash = "sha256-VrznGeDTokgEYZFFKFUyoI3KwJaHSQj7DuWIUf2Q6jk=";
    archive = "libjpeg-turbo-1.5.3.tar.gz";
    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.nasm
    ];
    patches = patchPaths libjpegPatchFiles [
      "libjpeg-turbo14-noinst.patch"
      "libjpeg-turbo-header-files.patch"
      "libjpeg-turbo-CVE-2018-11813.patch"
      "libjpeg-turbo-CVE-2018-1152.patch"
      "libjpeg-turbo-honor-naflags.patch"
      "libjpeg-turbo-coverity.patch"
      "libjpeg-turbo-CET.patch"
      "libjpeg-turbo-CVE-2018-14498.patch"
      "libjpeg-turbo-CVE-2020-17541.patch"
    ];
    configureFlags = [ "--disable-static" ];
  };

  readlinePatchFiles = srpmFiles {
    pname = "readline-rhel8-patches";
    version = "7.0-10.el8";
    repository = "BaseOS";
    srpm = "readline-7.0-10.el8.src.rpm";
    hash = "sha256-44Jttcw16Qy/PYO3zz74N8lME5MqQmjhH7K35BpLv88=";
    files = [
      "Readline-7.0-patch-1.patch"
      "Readline-7.0-patch-2.patch"
      "Readline-7.0-patch-3.patch"
      "readline-7.0-shlib.patch"
    ];
  };
  readline = mkAutotoolsRuntime {
    pname = "readline-rhel8-runtime";
    version = "7.0-10.el8";
    srpm = "readline-7.0-10.el8.src.rpm";
    hash = "sha256-44Jttcw16Qy/PYO3zz74N8lME5MqQmjhH7K35BpLv88=";
    archive = "readline-7.0.tar.gz";
    buildInputs = [ bootstrapRuntime.ncurses ];
    patches = patchPaths readlinePatchFiles [
      "Readline-7.0-patch-1.patch"
      "Readline-7.0-patch-2.patch"
      "Readline-7.0-patch-3.patch"
      "readline-7.0-shlib.patch"
    ];
    configureFlags = [ "--disable-static" ];
  };

  sqlite = mkAutotoolsRuntime {
    pname = "sqlite-rhel8-runtime";
    version = "3.26.0-18.el8_8";
    srpm = "sqlite-3.26.0-18.el8_8.src.rpm";
    hash = "sha256-qTFSsvM64eBTh+oOQIuvB2/LRar6Q6v7ZqLV5mN0ZaQ=";
    archive = "sqlite-autoconf-3260000.tar.gz";
    buildInputs = [ toolchain.zlib ];
    configureFlags = [
      "--disable-static"
      "--disable-readline"
    ];
    omittedDownstreamPatchCount = 35;
  };

  makePatchNames = [
    "make-4.2-getcwd.patch"
    "make-4.0-newlines.patch"
    "make-4.0-noclock_gettime.patch"
    "make-4.2-j8k.patch"
    "make-4.0-weird-shell.patch"
    "make-4.2.1-glob-fix-2.patch"
    "make-4.2.1-glob-fix.patch"
    "make-4.2.1-glob-fix-3.patch"
    "make-4.2.1-test-driver.patch"
    "make-4.2.1-nonblocking-reads.patch"
    "make-4.2.1-jvar.patch"
  ];
  makePatchFiles = srpmFiles {
    pname = "make-rhel8-patches";
    version = "4.2.1-11.el8";
    repository = "BaseOS";
    srpm = "make-4.2.1-11.el8.src.rpm";
    hash = "sha256-8ZGokx6RfpAkK3/2SIQdYxZ8OQJgR0wb7wyWTTkMIE0=";
    files = makePatchNames;
  };
  runtimeMake = mkAutotoolsRuntime {
    pname = "make-rhel8-runtime";
    version = "4.2.1-11.el8";
    srpm = "make-4.2.1-11.el8.src.rpm";
    hash = "sha256-8ZGokx6RfpAkK3/2SIQdYxZ8OQJgR0wb7wyWTTkMIE0=";
    archive = "make-4.2.1.tar.bz2";
    nativeBuildInputs = [ pkgs.texinfo ];
    patches = patchPaths makePatchFiles makePatchNames;
    # The SRPM ships its generated Autotools files.  Keep make from trying to
    # regenerate them merely because patching and the Nix sandbox change mtimes.
    postPatch = ''
      find . \
        \( -name configure -o -name aclocal.m4 -o -name config.h.in \
          -o -name Makefile.in \) \
        -exec touch {} +
    '';
    postConfigure = ''
      find . \
        \( -name config.h.in -o -name Makefile.in \) \
        -exec touch {} +
      touch config.status config.h Makefile
    '';
    configureFlags = [ "--without-guile" ];
    postInstall = ''
      rm -rf "$FHS_PREFIX/share"
    '';
    # Keep the ELF produced by the RHEL source link untouched.
    dontPatchELF = true;
  };

  onigurumaPatchFiles = srpmFiles {
    pname = "oniguruma-rhel8-patches";
    version = "6.8.2-2.el8";
    repository = "AppStream";
    srpm = "oniguruma-6.8.2-2.el8.src.rpm";
    hash = "sha256-kJ5fBRamqzNPMTuunV6ctrriOg/q0miQUrUMnyNGIr4=";
    files = [ "oniguruma-6.8.2-CVE-2019-13225-fix.patch" ];
  };
  oniguruma = mkAutotoolsRuntime {
    pname = "oniguruma-rhel8-runtime";
    version = "6.8.2-2.el8";
    repository = "AppStream";
    srpm = "oniguruma-6.8.2-2.el8.src.rpm";
    hash = "sha256-kJ5fBRamqzNPMTuunV6ctrriOg/q0miQUrUMnyNGIr4=";
    archive = "onig-6.8.2.tar.gz";
    patches = [
      "${onigurumaPatchFiles}/oniguruma-6.8.2-CVE-2019-13225-fix.patch"
    ];
    configureFlags = [
      "--disable-silent-rules"
      "--disable-static"
    ];
    dontPatchELF = true;
  };

  jqPatchNames = [
    "0000-jq-decimal-literal-number.patch"
    "0001-iterration-problem-for-non-decimal-string.patch"
    "0002-add-mantest.patch"
  ];
  jqPatchFiles = srpmFiles {
    pname = "jq-rhel8-patches";
    version = "1.6-6.el8";
    repository = "AppStream";
    srpm = "jq-1.6-6.el8.src.rpm";
    hash = "sha256-7u5qAGae3y6/PliuleORpSTMuaOBz1FBoDbxZMY77Qc=";
    files = jqPatchNames;
  };
  jq = mkAutotoolsRuntime {
    pname = "jq-rhel8-runtime";
    version = "1.6-6.el8";
    repository = "AppStream";
    srpm = "jq-1.6-6.el8.src.rpm";
    hash = "sha256-7u5qAGae3y6/PliuleORpSTMuaOBz1FBoDbxZMY77Qc=";
    archive = "jq-1.6.tar.gz";
    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.bison
      pkgs.flex
    ];
    buildInputs = [ oniguruma ];
    patches = patchPaths jqPatchFiles jqPatchNames;
    configureFlags = [
      "--disable-docs"
      "--disable-maintainer-mode"
      "--disable-static"
      "--with-oniguruma=${oniguruma}/usr"
    ];
    preConfigureExtra = ''
      # libtool links the jq executable against the just-built libjq.  Keep
      # Nix's compiler wrapper from turning that temporary .libs directory
      # into a runtime search path; the installed RHEL layout uses /usr/lib64.
      export NIX_DONT_SET_RPATH=1
    '';
    # RHEL installs both jq and libjq below /usr.  Make libtool emit that FHS
    # runtime path at link time, instead of recording its temporary .libs
    # directory and repairing the binary after the fact.
    postConfigure = ''
      substituteInPlace libtool \
        --replace-fail \
          'hardcode_libdir_flag_spec="\$wl-rpath \$wl\$libdir"' \
          'hardcode_libdir_flag_spec="-Wl,-rpath,/usr/lib64"'
    '';
    dontPatchELF = true;
  };

  # The workload compiler is assembled only from the RHEL 8 GCC, binutils, and
  # make source builds.  Export it as an already-normalized /usr overlay so the
  # library-only runtime stays independent of the development tools.
  rhelBuildTools =
    pkgs.runCommand "rhel8-workload-build-tools-8.5.0"
      {
        allowedReferences = [ ];
        nativeBuildInputs = [
          pkgs.binutils
          pkgs.perl
        ];
        passthru = {
          rhelBuild = "gcc-8.5.0-18.el8; binutils-2.30-119.el8_8.2; make-4.2.1-11.el8";
          sourceRpms = [
            "gcc-8.5.0-18.el8.src.rpm"
            "binutils-2.30-119.el8_8.2.src.rpm"
            "make-4.2.1-11.el8.src.rpm"
          ];
        };
      }
      ''
        mkdir -p \
          "$out/usr/bin" \
          "$out/usr/include" \
          "$out/usr/lib64/gcc" \
          "$out/usr/libexec"
        cp -aL ${toolchain.binutils}/bin/. "$out/usr/bin/"
        chmod u+w "$out/usr/bin"
        cp -aL ${toolchain.gcc}/bin/. "$out/usr/bin/"
        chmod u+w "$out/usr/bin"
        install -m755 ${runtimeMake}/usr/bin/make "$out/usr/bin/make"
        ln -s gcc "$out/usr/bin/cc"
        cp -aL ${toolchain.gcc}/lib/gcc/. "$out/usr/lib64/gcc/"
        cp -aL ${toolchain.gcc}/libexec/. "$out/usr/libexec/"
        cp -aL ${toolchain.binutils}/lib/. "$out/usr/lib64/"
        chmod u+w "$out/usr/lib64"
        cp -a ${toolchain.flex}/lib/libfl.so* "$out/usr/lib64/"
        # gmp, mpfr, and zlib are already provided by the base runtime; add
        # only the compiler-only host libraries (mpc and isl).
        for dependency_library_root in \
          ${toolchain.libmpc}/lib \
          ${toolchain.isl}/lib; do
          cp -a "$dependency_library_root"/*.so* "$out/usr/lib64/"
        done
        if test -d ${toolchain.gcc}/include; then
          cp -aL ${toolchain.gcc}/include/. "$out/usr/include/"
        fi
        chmod -R u+w "$out"
        find "$out/usr/libexec" "$out/usr/lib64" -type f -name '*.la' -delete

        # Convert the source-built RHEL tools into a self-contained FHS payload.
        # Dynamic executables were already stripped before patchelf 0.15.2
        # rewrote their PT_LOAD layout (re-running newer binutils strip after
        # patchelf drops .dynsym from segments); strip only relocatable .o/.a
        # objects.  Shrinking PT_INTERP to /lib64 and dropping RUNPATH never
        # grows an ELF segment.
        while IFS= read -r -d $'\0' file; do
          if ${buildPatchelf}/bin/patchelf --print-rpath "$file" >/dev/null 2>&1; then
            if ${buildPatchelf}/bin/patchelf --print-interpreter "$file" >/dev/null 2>&1; then
              ${buildPatchelf}/bin/patchelf \
                --set-interpreter /lib64/ld-linux-x86-64.so.2 "$file"
            fi
            ${buildPatchelf}/bin/patchelf --remove-rpath "$file"
          elif [[ "$file" == *.o || "$file" == *.a ]] || readelf -h "$file" >/dev/null 2>&1; then
            strip --strip-debug "$file"
          fi
        done < <(find "$out" -type f -print0)

        # GCC and binutils still compile in their configured prefixes (search
        # directories, plugin headers, linker scripts).  Map each one to the FHS
        # directory that holds the same files, then audit the whole payload.
        { grep -r -a -F -l -Z /nix/store/ "$out" || true; } \
          | xargs -0 -r perl -0777 -pi ${fhsPathRewrite}
        if grep -r -a -F -l /nix/store/ "$out" >"$TMPDIR/store-path-audit"; then
          echo "RHEL build tools retain build paths:" >&2
          head -n 20 "$TMPDIR/store-path-audit" >&2
          exit 1
        fi
      '';

  utilLinux = toolchain.stdenv.mkDerivation {
    pname = "util-linux-rhel8-runtime";
    version = "2.32.1-42.el8_8";
    src = pristineSource {
      pname = "util-linux";
      version = "2.32.1-42.el8_8";
      repository = "BaseOS";
      srpm = "util-linux-2.32.1-42.el8_8.src.rpm";
      hash = "sha256-jV6su6tPtkrY1BDpcNI0cNyQYHu/wUMuJpa3XohM8Ts=";
      archive = "util-linux-2.32.1.tar.xz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.pkg-config
    ];
    configureFlags = [
      "--disable-static"
      "--without-python"
      "--prefix=/usr"
      "--libdir=/usr/lib64"
      "--libexecdir=/usr/libexec"
    ];
    dontAddPrefix = true;
    dontUpdateAutotoolsGnuConfigScripts = true;
    dontPatchShebangs = true;
    dontPatchELF = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    doCheck = false;
    # Link directly for the installed RHEL FHS layout.  This prevents libtool
    # from embedding its /build .libs directories and avoids any post-link ELF
    # rewriting.
    postConfigure = ''
      substituteInPlace libtool \
        --replace-fail \
          'hardcode_libdir_flag_spec="\$wl-rpath \$wl\$libdir"' \
          'hardcode_libdir_flag_spec="-Wl,-rpath,/usr/lib64"'
    '';
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make -j"$NIX_BUILD_CORES" \
        dmesg getopt lscpu findmnt setsid flock
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -D -m755 dmesg "$out/usr/bin/dmesg"
      install -D -m755 getopt "$out/usr/bin/getopt"
      install -D -m755 .libs/lscpu "$out/usr/bin/lscpu"
      install -D -m755 .libs/findmnt "$out/usr/bin/findmnt"
      install -D -m755 setsid "$out/usr/bin/setsid"
      install -D -m755 flock "$out/usr/bin/flock"
      mkdir -p "$out/usr/lib64"
      cp -a \
        .libs/libblkid.so* \
        .libs/libmount.so* \
        .libs/libsmartcols.so* \
        .libs/libuuid.so* \
        "$out/usr/lib64/"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 95;
      rhelBuild = "2.32.1-42.el8_8";
      sourceRpm = "util-linux-2.32.1-42.el8_8.src.rpm";
    };
  };

  iproutePatchFiles = srpmFiles {
    pname = "iproute-rhel8-patches";
    version = "5.18.0-1.1.el8_8";
    repository = "BaseOS";
    srpm = "iproute-5.18.0-1.1.el8_8.src.rpm";
    hash = "sha256-d7QB85VXYzgbvu8yPcXUJdqQsLnGtU1gg54NVLUvLc4=";
    files = [
      "0001-Update-kernel-headers.patch"
      "0002-macvlan-Add-bclim-parameter.patch"
    ];
  };
  iproute = toolchain.stdenv.mkDerivation {
    pname = "iproute-rhel8-runtime";
    version = "5.18.0-1.1.el8_8";
    src = pristineSource {
      pname = "iproute";
      version = "5.18.0-1.1.el8_8";
      repository = "BaseOS";
      srpm = "iproute-5.18.0-1.1.el8_8.src.rpm";
      hash = "sha256-d7QB85VXYzgbvu8yPcXUJdqQsLnGtU1gg54NVLUvLc4=";
      archive = "iproute2-5.18.0.tar.xz";
    };
    patches = patchPaths iproutePatchFiles [
      "0001-Update-kernel-headers.patch"
      "0002-macvlan-Add-bclim-parameter.patch"
    ];
    nativeBuildInputs = [
      toolchain.make
      pkgs.pkg-config
    ];
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    doCheck = false;
    configurePhase = ''
      runHook preConfigure
      ./configure
      runHook postConfigure
    '';
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make -j"$NIX_BUILD_CORES" SUBDIRS="lib ip" all
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -D -m755 ip/ip "$out/usr/sbin/ip"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [
        "0001-Update-kernel-headers.patch"
        "0002-macvlan-Add-bclim-parameter.patch"
      ];
      omittedDownstreamPatchCount = 0;
      rhelBuild = "5.18.0-1.1.el8_8";
      sourceRpm = "iproute-5.18.0-1.1.el8_8.src.rpm";
    };
  };

  libtirpc = mkAutotoolsRuntime {
    pname = "libtirpc-rhel8-runtime";
    version = "1.1.4-8.el8";
    srpm = "libtirpc-1.1.4-8.el8.src.rpm";
    hash = "sha256-Mo1t3K2V92nCCiBp6p4MYShoBEfuo/v27UsJnCq0yQk=";
    archive = "libtirpc-1.1.4.tar.bz2";
    configureFlags = [
      "--disable-static"
      "--disable-gssapi"
    ];
    omittedDownstreamPatchCount = 9;
  };

  # RHEL 8 carries the standalone NSS libnsl as libnsl2.  glibc 2.28 supplies
  # the legacy libnsl.so.1 ABI; this adds libnsl.so.2, matching the 32-bit
  # runtime.  Its single downstream patch only adds a stdint.h include that
  # the GCC 8 headers make unnecessary, so the source remains pristine.
  libnsl2 = mkAutotoolsRuntime {
    pname = "libnsl2-rhel8-runtime";
    version = "1.2.0-2.20180605git4a062cf.el8";
    srpm = "libnsl2-1.2.0-2.20180605git4a062cf.el8.src.rpm";
    hash = "sha256-k0mOyOFxYbkOp/GAnQxYilJkQKh2F0/6/XopNvATA90=";
    archive = "libnsl-4a062cf4180d99371198951e4ea5b4550efd58a3.tar.gz";
    nativeBuildInputs = [
      pkgs.autoconf
      pkgs.automake
      pkgs.gettext
      pkgs.libtool
      pkgs.pkg-config
    ];
    buildInputs = [ libtirpc ];
    # This Git snapshot has no generated configure script.  New autotools
    # report its old maintainer macros; neither changes generated code.  The
    # snapshot's historical `-W` warning set flags the canonical SunRPC
    # xdrproc_t adapter casts, so keep its documented -Wall baseline.  The
    # staged libtirpc.pc names /usr, so point configure at the staged files.
    preConfigureExtra = ''
      autoreconf -fiv \
        --warnings=no-obsolete,no-portability,no-unsupported
      substituteInPlace configure \
        --replace-fail \
          'test -n "$GCC" && WARNFLAGS="-W -Wall -Wbad-function-cast -Wcast-align -Winline -Wnested-externs -Wshadow -Wmissing-declarations -Wmissing-prototypes -Wstrict-prototypes -Wundef"' \
          'test -n "$GCC" && WARNFLAGS="-Wall"'
      export TIRPC_CFLAGS="-I${libtirpc}/usr/include/tirpc"
      export TIRPC_LIBS="-L${libtirpc}/usr/lib64 -ltirpc"
    '';
    configureFlags = [ "--disable-static" ];
    omittedDownstreamPatchCount = 1;
  };

  numactlPatches = [
    "0001-Fix-node_list-with-memory-less-nodes.patch"
    "0002-numademo-fix-wrong-node-input.patch"
    "0003-Fix-distance-test-to-include-all-existing-nodes.patch"
    "0004-Fix-regress-test-numastat-function-and-few-test-fixe.patch"
    "0005-Correct-calculation-of-nr_nodes-and-re-enable-move_p.patch"
    "0006-Fix-move_pages-test-for-non-contiguous-nodes.patch"
    "0007-Fix-Add-ShmemHugePages-and-ShmemPmdMapped-to-system_.patch"
    "0008-memhog-add-man-page.patch"
    "0009-numastat.8-clarify-that-information-relates-to-resid.patch"
    "0010-Fix-crashes-when-using-the-touch-option.patch"
    "0011-Added-memhog.8-to-Makefile.am.patch"
    "0012-Update-manpage-description-of-localalloc-option.patch"
    "0013-libnuma-make-numa_police_memory-free-of-race.patch"
  ];
  numactlPatchFiles = srpmFiles {
    pname = "numactl-rhel8-patches";
    version = "2.0.12-13.el8";
    repository = "BaseOS";
    srpm = "numactl-2.0.12-13.el8.src.rpm";
    hash = "sha256-k6/GPdSuZ6UyUUqZiCxeOu1kTVgUZKq4rrk35W+Qb3I=";
    files = numactlPatches;
  };
  numactl = mkAutotoolsRuntime {
    pname = "numactl-rhel8-runtime";
    version = "2.0.12-13.el8";
    srpm = "numactl-2.0.12-13.el8.src.rpm";
    hash = "sha256-k6/GPdSuZ6UyUUqZiCxeOu1kTVgUZKq4rrk35W+Qb3I=";
    archive = "numactl-2.0.12.tar.gz";
    nativeBuildInputs = [ pkgs.autoreconfHook ];
    patches = patchPaths numactlPatchFiles numactlPatches;
    configureFlags = [ "--disable-static" ];
  };

  libXpPatchFiles = srpmFiles {
    pname = "libXp-rhel8-patches";
    version = "1.0.3-3.el8";
    repository = "AppStream";
    srpm = "libXp-1.0.3-3.el8.src.rpm";
    hash = "sha256-X95vNFd4ylTlJDlkahfLgOJ11puXgsXZFq7XJs1+Rh0=";
    files = [
      "add-proto-files.patch"
      "0001-Fix-a-memory-leak-on-the-error-path-in-XpGetLocaleNe.patch"
    ];
  };
  libXp = mkAutotoolsRuntime {
    pname = "libXp-rhel8-runtime";
    version = "1.0.3-3.el8";
    repository = "AppStream";
    srpm = "libXp-1.0.3-3.el8.src.rpm";
    hash = "sha256-X95vNFd4ylTlJDlkahfLgOJ11puXgsXZFq7XJs1+Rh0=";
    archive = "libXp-1.0.3.tar.bz2";
    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.gettext
      pkgs.pkg-config
      pkgs.util-macros
    ];
    buildInputs = [
      bootstrapRuntime.libX11
      bootstrapRuntime.libXau
      bootstrapRuntime.libXext
      pkgs.xorgproto
    ];
    patches = patchPaths libXpPatchFiles [
      "add-proto-files.patch"
      "0001-Fix-a-memory-leak-on-the-error-path-in-XpGetLocaleNe.patch"
    ];
    configureFlags = [ "--disable-static" ];
  };

  mesaBuildInputs = [
    expat
    toolchain.zlib
    bootstrapRuntime.libX11
    bootstrapRuntime.libXau
    bootstrapRuntime.libXdmcp
    bootstrapRuntime.libXext
    bootstrapRuntime.libxcb
    pkgs.xorgproto
  ];
  mesa = toolchain.stdenv.mkDerivation {
    pname = "mesa-libGL-rhel8-runtime";
    version = "22.3.0-2.el8";
    src = pristineSource {
      pname = "mesa";
      version = "22.3.0-2.el8";
      repository = "AppStream";
      srpm = "mesa-22.3.0-2.el8.src.rpm";
      hash = "sha256-JjVAozK/0b0KhjODayFr3C+ABsS4vX4pAf8ANcod9XQ=";
      archive = "mesa-22.3.0.tar.xz";
    };
    nativeBuildInputs = [
      pkgs.bison
      pkgs.flex
      pkgs.meson
      pkgs.ninja
      pkgs.pkg-config
      (pkgs.python3.withPackages (ps: [
        ps.mako
        ps.setuptools
      ]))
    ];
    buildInputs = mesaBuildInputs;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    doCheck = false;
    preConfigure = fhsInputFlags mesaBuildInputs;
    configurePhase = ''
      runHook preConfigure
      meson setup build \
        --wrap-mode=nodownload \
        --prefix=/usr \
        --libdir=lib64 \
        --buildtype=release \
        -Dplatforms=x11 \
        -Ddri-drivers= \
        -Dgallium-drivers=swrast \
        -Dvulkan-drivers= \
        -Dvulkan-layers= \
        -Dbuild-aco-tests=false \
        -Dtools= \
        -Dxlib-lease=disabled \
        -Dglx=xlib \
        -Degl=disabled \
        -Dgbm=disabled \
        -Dgles1=disabled \
        -Dgles2=disabled \
        -Dllvm=disabled \
        -Dshared-glapi=enabled \
        -Dosmesa=false \
        -Dvalgrind=disabled \
        -Dlibunwind=disabled \
        -Dlmsensors=disabled \
        -Dshader-cache=disabled \
        -Dglvnd=false \
        -Dbuild-tests=false
      runHook postConfigure
    '';
    buildPhase = ''
      runHook preBuild
      meson compile -C build -j "$NIX_BUILD_CORES"
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      DESTDIR="$out" meson install -C build
      test -e "$out/usr/lib64/libGL.so.1"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 4;
      rhelBuild = "22.3.0-2.el8";
      sourceRpm = "mesa-22.3.0-2.el8.src.rpm";
    };
  };

  gluPatchFiles = srpmFiles {
    pname = "mesa-libGLU-rhel8-patches";
    version = "9.0.0-15.el8";
    repository = "AppStream";
    srpm = "mesa-libGLU-9.0.0-15.el8.src.rpm";
    hash = "sha256-tmc5pelv01dCCK52T+vlRS2VbPwpnpvnp29U9tKgAOY=";
    files = [
      "0001-glu-initialize-PriorityQ-order-field-to-NULL-in-pqNe.patch"
      "0002-Add-D-N-DEBUG-to-CFLAGS-dependent-on-enable-debug.patch"
      "0003-Fix-build-error.patch"
    ];
  };
  mesaLibGLU = mkAutotoolsRuntime {
    pname = "mesa-libGLU-rhel8-runtime";
    version = "9.0.0-15.el8";
    repository = "AppStream";
    srpm = "mesa-libGLU-9.0.0-15.el8.src.rpm";
    hash = "sha256-tmc5pelv01dCCK52T+vlRS2VbPwpnpvnp29U9tKgAOY=";
    archive = "glu-9.0.0.tar.bz2";
    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.pkg-config
    ];
    buildInputs = [ mesa ];
    patches = patchPaths gluPatchFiles [
      "0001-glu-initialize-PriorityQ-order-field-to-NULL-in-pqNe.patch"
      "0002-Add-D-N-DEBUG-to-CFLAGS-dependent-on-enable-debug.patch"
      "0003-Fix-build-error.patch"
    ];
    configureFlags = [ "--disable-static" ];
  };

  xbitmaps = mkAutotoolsRuntime {
    pname = "xorg-x11-xbitmaps-rhel8-runtime";
    version = "1.1.1-13.el8";
    repository = "AppStream";
    srpm = "xorg-x11-xbitmaps-1.1.1-13.el8.src.rpm";
    hash = "sha256-6+G20Wnsah1yQ9+0VOGGJpc1clxPynsLfas/ZCt/gkM=";
    archive = "xbitmaps-1.1.1.tar.bz2";
  };

  motifPatchFiles = srpmFiles {
    pname = "motif-rhel8-patches";
    version = "2.3.4-19.el8";
    repository = "AppStream";
    srpm = "motif-2.3.4-19.el8.src.rpm";
    hash = "sha256-VgfnOcJm3bYrwfDKnQa0tKewUCNrnkXYKUeXeKEZKug=";
    files = [
      "motif-2.3.4-no_demos.patch"
      "openMotif-2.2.3-uil_lib.patch"
      "openMotif-2.3.0-rgbtxt.patch"
      "motif-2.3.4-mwmrc_dir.patch"
      "motif-2.3.4-bindings.patch"
      "openMotif-2.3.0-no_X11R6.patch"
      "motif-2.3.4-Fix-issues-with-Werror-format-security.patch"
      "openmotif-2.3.1-rhbz_997241.patch"
      "motif-2.3.5-motifzone_1654.patch"
      "motif-2.3.4-motifzone_1564-88bdce1.patch"
      "revert-of-motifzone_1565.patch"
      "motifzone_1660.patch"
      "motifzone_1612.patch"
      "0001-EditresCom-Fix-build-with-modern-systems.patch"
    ];
  };
  motif = mkAutotoolsRuntime {
    pname = "motif-rhel8-runtime";
    version = "2.3.4-19.el8";
    repository = "AppStream";
    srpm = "motif-2.3.4-19.el8.src.rpm";
    hash = "sha256-VgfnOcJm3bYrwfDKnQa0tKewUCNrnkXYKUeXeKEZKug=";
    archive = "motif-2.3.4-src.tgz";
    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.byacc
      pkgs.flex
      pkgs.pkg-config
    ];
    buildInputs = [
      libXp
      libjpegTurbo
      libpng
      xbitmaps
      bootstrapRuntime.libICE
      bootstrapRuntime.libSM
      bootstrapRuntime.libX11
      bootstrapRuntime.libXext
      bootstrapRuntime.libXmu
      bootstrapRuntime.libXpm
      bootstrapRuntime.libXt
      pkgs.xorgproto
    ];
    patches = patchPaths motifPatchFiles [
      "motif-2.3.4-no_demos.patch"
      "openMotif-2.2.3-uil_lib.patch"
      "openMotif-2.3.0-rgbtxt.patch"
      "motif-2.3.4-mwmrc_dir.patch"
      "motif-2.3.4-bindings.patch"
      "openMotif-2.3.0-no_X11R6.patch"
      "motif-2.3.4-Fix-issues-with-Werror-format-security.patch"
      "openmotif-2.3.1-rhbz_997241.patch"
      "motif-2.3.5-motifzone_1654.patch"
      "motif-2.3.4-motifzone_1564-88bdce1.patch"
      "revert-of-motifzone_1565.patch"
      "motifzone_1660.patch"
      "motifzone_1612.patch"
      "0001-EditresCom-Fix-build-with-modern-systems.patch"
    ];
    # Repository-local fix: give the flex-generated wmluiltok lexer the main
    # entry point its build expects.
    localPatches = [ ./motif-flex-main.patch ];
    postPatch = ''
      touch AUTHORS NEWS
    '';
    configureFlags = [
      "--disable-static"
      "--disable-xft"
      "--enable-jpeg"
      "--enable-png"
    ];
  };

  compatOpenSslSourceFiles = srpmFiles {
    pname = "compat-openssl10-rhel8-sources";
    version = "1.0.2o-4.el8_6";
    repository = "AppStream";
    srpm = "compat-openssl10-1.0.2o-4.el8_6.src.rpm";
    hash = "sha256-7gJO3LwkGJdIhKYXzg8UpLpQSYoxOwRxO5Pxqnsa0Us=";
    files = [
      "ec_curve.c"
      "openssl-1.0.2e-rpmbuild.patch"
      "openssl-1.0.2a-no-rpath.patch"
    ];
  };
  compatOpenSsl10 = toolchain.stdenv.mkDerivation {
    pname = "compat-openssl10-rhel8-runtime";
    version = "1.0.2o-4.el8_6";
    src = pristineSource {
      pname = "compat-openssl10";
      version = "1.0.2o-4.el8_6";
      repository = "AppStream";
      srpm = "compat-openssl10-1.0.2o-4.el8_6.src.rpm";
      hash = "sha256-7gJO3LwkGJdIhKYXzg8UpLpQSYoxOwRxO5Pxqnsa0Us=";
      archive = "openssl-1.0.2o-hobbled.tar.xz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.perl
    ];
    buildInputs = [ toolchain.zlib ];
    patches = [
      "${compatOpenSslSourceFiles}/openssl-1.0.2e-rpmbuild.patch"
      "${compatOpenSslSourceFiles}/openssl-1.0.2a-no-rpath.patch"
    ];
    postPatch = "cp ${compatOpenSslSourceFiles}/ec_curve.c crypto/ec/ec_curve.c";
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    doCheck = false;
    configurePhase = ''
      runHook preConfigure
      export RPM_OPT_FLAGS="$CFLAGS"
      export RPM_LD_FLAGS="$LDFLAGS"
      perl ./Configure \
        linux-x86_64 \
        --prefix=/usr \
        --openssldir=/etc/pki/tls \
        --libdir=lib64 \
        zlib \
        shared \
        no-ssl2 \
        no-ssl3 \
        no-mdc2 \
        no-ec2m \
        no-gost \
        no-srp \
        no-krb5
      runHook postConfigure
    '';
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make depend
      ${toolchain.make}/bin/make -j "$NIX_BUILD_CORES" build_libs
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -D -m755 libcrypto.so.10 "$out/usr/lib64/libcrypto.so.10"
      install -D -m755 libssl.so.10 "$out/usr/lib64/libssl.so.10"
      test -e "$out/usr/lib64/libcrypto.so.10"
      test -e "$out/usr/lib64/libssl.so.10"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [
        "openssl-1.0.2e-rpmbuild.patch"
        "openssl-1.0.2a-no-rpath.patch"
      ];
      omittedDownstreamPatchCount = 48;
      rhelBuild = "1.0.2o-4.el8_6";
      sourceRpm = "compat-openssl10-1.0.2o-4.el8_6.src.rpm";
    };
  };

  redhatLsbPatchFiles = srpmFiles {
    pname = "redhat-lsb-rhel8-patches";
    version = "4.1-47.el8";
    repository = "AppStream";
    srpm = "redhat-lsb-4.1-47.el8.src.rpm";
    hash = "sha256-RTmLT70C0TzuIkaDyOONS2Qpbgn6nk/Ah0A/UlAZHjc=";
    files = [
      "lsb-release-3.1-update-init-functions.patch"
      "redhat-lsb-lsb_start_daemon-fix.patch"
    ];
  };
  redhatLsbCore = toolchain.stdenv.mkDerivation {
    pname = "redhat-lsb-core-rhel8-runtime";
    version = "4.1-47.el8";
    src = pristineSource {
      pname = "redhat-lsb";
      version = "4.1-47.el8";
      repository = "AppStream";
      srpm = "redhat-lsb-4.1-47.el8.src.rpm";
      hash = "sha256-RTmLT70C0TzuIkaDyOONS2Qpbgn6nk/Ah0A/UlAZHjc=";
      archive = "redhat-lsb-4.1-1.tar.bz2";
    };
    nativeBuildInputs = [ toolchain.make ];
    patches = [
      "${redhatLsbPatchFiles}/lsb-release-3.1-update-init-functions.patch"
      "${redhatLsbPatchFiles}/redhat-lsb-lsb_start_daemon-fix.patch"
    ];
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    doCheck = false;
    dontBuild = true;
    installPhase = ''
      runHook preInstall
      ${toolchain.make}/bin/make install DESTDIR="$out" INSTALL="install -p"
      install -D -m755 lsb-release-2.0/lsb_release "$out/usr/bin/lsb_release"
      test -x "$out/usr/bin/lsb_release"
      test -x "$out/etc/redhat-lsb/lsb_start_daemon"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [
        "lsb-release-3.1-update-init-functions.patch"
        "redhat-lsb-lsb_start_daemon-fix.patch"
      ];
      omittedDownstreamPatchCount = 3;
      rhelBuild = "4.1-47.el8";
      sourceRpm = "redhat-lsb-4.1-47.el8.src.rpm";
    };
  };

  rpmDatabaseEntries = map mkRpmEntry [
    {
      name = "make";
      epoch = "1";
      source = runtimeMake;
    }
    {
      name = "gcc";
      source = rhelBuildTools;
      rhelBuild = "8.5.0-18.el8";
    }
    {
      name = "binutils";
      source = rhelBuildTools;
      rhelBuild = "2.30-119.el8_8.2";
    }
    {
      name = "oniguruma";
      source = oniguruma;
    }
    {
      name = "jq";
      source = jq;
    }
    {
      name = "libtirpc";
      source = libtirpc;
    }
    {
      name = "libnsl2";
      source = libnsl2;
    }
    {
      name = "libzstd";
      source = zstd;
    }
    {
      name = "numactl-libs";
      source = numactl;
    }
    {
      name = "sqlite-libs";
      source = sqlite;
    }
    {
      name = "util-linux";
      source = utilLinux;
    }
    {
      name = "iproute";
      source = iproute;
    }
    {
      name = "redhat-lsb-core";
      source = redhatLsbCore;
    }
    {
      name = "mesa-libGL";
      source = mesa;
    }
    {
      name = "mesa-libGLU";
      source = mesaLibGLU;
    }
    {
      name = "motif";
      source = motif;
    }
    {
      name = "xorg-x11-xbitmaps";
      source = xbitmaps;
      arch = "noarch";
    }
    {
      name = "libXp";
      source = libXp;
    }
    {
      name = "libpng";
      epoch = "2";
      source = libpng;
    }
    {
      name = "libjpeg-turbo";
      source = libjpegTurbo;
    }
    {
      name = "expat";
      source = expat;
    }
    {
      name = "glibc-devel";
      source = toolchain.glibc.dev;
      rhelBuild = glibcRhelBuild;
    }
    {
      name = "libnsl";
      source = toolchain.glibc.out;
      rhelBuild = glibcRhelBuild;
    }
    {
      name = "readline";
      source = readline;
    }
    {
      name = "ncurses-compat-libs";
      source = bootstrapRuntime.ncurses;
    }
    {
      name = "compat-openssl10";
      epoch = "1";
      source = compatOpenSsl10;
    }
  ];
  # Additional libraries and tools for the default environment.
  packages = [
    toolchain.glibc.dev
    python2
    zstd
    oniguruma
    jq
    expat
    libpng
    libjpegTurbo
    readline
    libtirpc
    libnsl2
    numactl
    sqlite
    utilLinux
    iproute
    libXp
    mesa
    mesaLibGLU
    xbitmaps
    motif
    compatOpenSsl10
    redhatLsbCore
  ];
in
{
  inherit
    packages
    rhelBuildTools
    rpmDatabaseEntries
    ;
}
