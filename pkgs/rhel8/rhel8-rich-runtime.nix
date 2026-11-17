{
  pkgs,
  toolchain,
  bootstrapRuntime,
}:

let
  pristineSource = import ./core/rhel8-source.nix {
    inherit pkgs;
  };
  srpmFiles = import ./core/rhel8-srpm-files.nix {
    inherit pkgs;
  };
  oldGccHardeningDisable = [
    "strictflexarrays1"
    "zerocallusedregs"
  ];

  # Build libzstd.so.1 from the pinned
  # upstream source against this runtime's glibc, not the host NixOS libc.
  zstd = toolchain.stdenv.mkDerivation {
    pname = "zstd-rhel8-runtime";
    inherit (pkgs.zstd) version src;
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
      sed -i -E 's@/nix/store/[a-z0-9]{32}-coreutils-[^/]+/bin/@/usr/bin/@g' \
        "$out/usr/lib/python2.7/_sysconfigdata.py" \
        "$out/usr/lib/python2.7/config/Makefile"
      rm -f "$out/usr/lib/python2.7/_sysconfigdata.pyc" \
        "$out/usr/lib/python2.7/_sysconfigdata.pyo"
      runHook postInstall
    '';
  };

  mkAutotoolsRuntime =
    {
      pname,
      version,
      repository ? "BaseOS",
      srpm,
      hash,
      archive,
      patches ? [ ],
      postUnpack ? "",
      postPatch ? "",
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
      configureFlags ? [ ],
      preConfigureExtra ? "",
      postInstall ? "",
      omittedDownstreamPatchCount ? 0,
    }:
    toolchain.stdenv.mkDerivation {
      inherit
        pname
        version
        patches
        postUnpack
        postPatch
        buildInputs
        postInstall
        ;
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
      nativeBuildInputs = [ toolchain.make ] ++ nativeBuildInputs;
      configureFlags = configureFlags ++ [
        "--prefix=/usr"
        "--libdir=/usr/lib64"
        "--libexecdir=/usr/libexec"
      ];
      dontAddPrefix = true;
      dontUpdateAutotoolsGnuConfigScripts = true;
      dontPatchShebangs = true;
      hardeningDisable = oldGccHardeningDisable;
      doCheck = false;
      preConfigure = ''
        for fhs_input in ${pkgs.lib.escapeShellArgs buildInputs}; do
          test ! -d "$fhs_input/usr/include" || \
            CPPFLAGS="''${CPPFLAGS-} -I$fhs_input/usr/include"
          for library_directory in "$fhs_input/usr/lib64" "$fhs_input/usr/lib"; do
            test ! -d "$library_directory" || \
              LDFLAGS="''${LDFLAGS-} -L$library_directory"
            test ! -d "$library_directory/pkgconfig" || \
              PKG_CONFIG_PATH="$library_directory/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
          done
          test ! -d "$fhs_input/usr/share/pkgconfig" || \
            PKG_CONFIG_PATH="$fhs_input/usr/share/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
        done
        export CPPFLAGS LDFLAGS PKG_CONFIG_PATH
        ${preConfigureExtra}
      '';
      installPhase = ''
        runHook preInstall
        ${toolchain.make}/bin/make install DESTDIR="$out"
        export FHS_PREFIX="$out/usr"
        runHook postInstall
      '';
      postFixup = ''
        if test -d "$out/usr/bin"; then
          while IFS= read -r script; do
            substituteInPlace "$script" \
              --replace-warn "${pkgs.runtimeShell}" /bin/sh
          done < <(grep -I -l -r -F "${pkgs.runtimeShell}" "$out/usr/bin" || true)
        fi
      '';
      passthru = {
        appliedDownstreamPatches = map builtins.baseNameOf patches;
        inherit omittedDownstreamPatchCount;
        rhelBuild = version;
        sourceRpm = srpm;
      };
    };

  expatPatchFiles = srpmFiles {
    pname = "expat-rhel8-patches";
    version = "2.2.5-11.el8";
    repository = "BaseOS";
    srpm = "expat-2.2.5-11.el8.src.rpm";
    hash = "sha256-vMkYihHmi66vCHFEgWR6A4QvghknDyk+f9kBtypV2Ag=";
    files = [
      "expat-2.2.5-doc2man.patch"
      "expat-2.2.5-CVE-2018-20843.patch"
      "expat-2.2.5-CVE-2019-15903.patch"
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
    patches = map (name: "${expatPatchFiles}/${name}") [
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
    postPatch = ''
      patch -p2 < ${expatPatchFiles}/expat-2.2.5-doc2man.patch
      patch -p2 < ${expatPatchFiles}/expat-2.2.5-CVE-2018-20843.patch
      patch -p2 < ${expatPatchFiles}/expat-2.2.5-CVE-2019-15903.patch
    '';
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
    patches = map (name: "${libpngPatchFiles}/${name}") [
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
    patches = map (name: "${libjpegPatchFiles}/${name}") [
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
    patches = map (name: "${readlinePatchFiles}/${name}") [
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
  runtimeMake =
    (mkAutotoolsRuntime {
      pname = "make-rhel8-runtime";
      version = "4.2.1-11.el8";
      srpm = "make-4.2.1-11.el8.src.rpm";
      hash = "sha256-8ZGokx6RfpAkK3/2SIQdYxZ8OQJgR0wb7wyWTTkMIE0=";
      archive = "make-4.2.1.tar.bz2";
      nativeBuildInputs = [ pkgs.texinfo ];
      patches = map (name: "${makePatchFiles}/${name}") makePatchNames;
      postPatch = ''
        find . \
          \( -name configure -o -name aclocal.m4 -o -name config.h.in \
            -o -name Makefile.in \) \
          -exec touch {} +
      '';
      configureFlags = [ "--without-guile" ];
      postInstall = ''
        rm -rf "$FHS_PREFIX/share"
      '';
    }).overrideAttrs
      (_: {
        # Keep the ELF produced by the RHEL source link untouched.
        dontPatchELF = true;
        postConfigure = ''
          # The SRPM ships its generated Autotools files.  Keep make from trying to
          # regenerate them merely because the Nix sandbox normalizes mtimes.
          find . \
            \( -name config.h.in -o -name Makefile.in \) \
            -exec touch {} +
          touch config.status config.h Makefile
        '';
      });

  onigurumaPatchFiles = srpmFiles {
    pname = "oniguruma-rhel8-patches";
    version = "6.8.2-2.el8";
    repository = "AppStream";
    srpm = "oniguruma-6.8.2-2.el8.src.rpm";
    hash = "sha256-kJ5fBRamqzNPMTuunV6ctrriOg/q0miQUrUMnyNGIr4=";
    files = [ "oniguruma-6.8.2-CVE-2019-13225-fix.patch" ];
  };
  oniguruma =
    (mkAutotoolsRuntime {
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
    }).overrideAttrs
      (_: {
        dontPatchELF = true;
      });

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
  jq =
    (mkAutotoolsRuntime {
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
      patches = map (name: "${jqPatchFiles}/${name}") jqPatchNames;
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
    }).overrideAttrs
      (_: {
        dontPatchELF = true;
        postConfigure = ''
          # RHEL installs both jq and libjq below /usr.  Make libtool emit that FHS
          # runtime path at link time, instead of recording its temporary .libs
          # directory and repairing the binary after the fact.
          substituteInPlace libtool \
            --replace-fail \
              'hardcode_libdir_flag_spec="\$wl-rpath \$wl\$libdir"' \
              'hardcode_libdir_flag_spec="-Wl,-rpath,/usr/lib64"'
        '';
      });

  # The workload compiler is assembled only from the RHEL 8 GCC, binutils, and
  # make source builds.  Export it as an already-normalized /usr overlay so the
  # library-only runtime stays independent of the development tools.
  rhelBuildTools =
    pkgs.runCommand "rhel8-workload-build-tools-8.5.0"
      {
        allowedReferences = [ ];
        nativeBuildInputs = [
          pkgs.nukeReferences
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
        chmod -R u+w "$out/usr/libexec"
        find "$out/usr/libexec" -type f -name '*.la' -delete
        cp -aL ${toolchain.binutils}/lib/. "$out/usr/lib64/"
        chmod u+w "$out/usr/lib64"
        cp -aL ${toolchain.flex}/lib/libfl.so* "$out/usr/lib64/"
        for dependency_library_root in \
          ${toolchain.gmp}/lib \
          ${toolchain.mpfr}/lib \
          ${toolchain.libmpc}/lib \
          ${toolchain.isl}/lib \
          ${toolchain.zlib}/lib; do
          cp -aL "$dependency_library_root"/*.so* "$out/usr/lib64/"
        done
        if test -d ${toolchain.gcc}/include; then
          cp -aL ${toolchain.gcc}/include/. "$out/usr/include/"
        fi

        # Convert the source-built RHEL tools into a self-contained FHS payload.
        # Every replacement is fixed-width, so no ELF section or program header is
        # moved.  This is deliberately done without patchelf: these tools are added
        # after the generated installer root is complete, and must retain their
        # original RHEL ELF layout.
        chmod -R u+w "$out"
        export OLD_INTERPRETER=${toolchain.glibc.out}/lib/ld-linux-x86-64.so.2
        reference_manifest="$TMPDIR/rhel-build-tool-reference-files"
        grep -R -a -F -l -Z /nix/store/ "$out" > "$reference_manifest" || true
        xargs -0 -r perl -0pi -e '
              sub padded_path {
                my ($old, $new, $padding) = @_;
                die "FHS replacement is longer" if length($new) > length($old);
                return $new . ($padding x (length($old) - length($new)));
              }

              my $old = $ENV{"OLD_INTERPRETER"};
              my $new = "/lib64/ld-linux-x86-64.so.2";
              my $replacement = padded_path($old, $new, "\0");
              s{\Q$old\E}{$replacement}g;

              s{
                (/nix/store/[0-9a-z]{32}-[^/\x00:\n]+)
                (/(?:usr/lib64|usr/lib|libexec|lib64|lib|include))?
              }{
                my $suffix = defined($2) ? $2 : "";
                my $target =
                  $suffix eq "/lib" || $suffix eq "/lib64" ||
                  $suffix eq "/usr/lib" || $suffix eq "/usr/lib64"
                    ? "/usr/lib64" :
                  $suffix eq "/libexec" ? "/usr/libexec" :
                  $suffix eq "/include" ? "/usr/include" :
                  "/usr";
                padded_path($&, $target, "/");
              }gex;
            ' < "$reference_manifest"
        while IFS= read -r -d $'\0' file; do
          nuke-refs "$file"
        done < "$reference_manifest"
        if grep -R -a -F -l /nix/store/ "$out" > "$TMPDIR/rhel-reference-audit"; then
          echo "RHEL build tools retain Nix paths:" >&2
          head -n 20 "$TMPDIR/rhel-reference-audit" >&2
          exit 1
        fi
      '';

  utilLinuxTools = toolchain.stdenv.mkDerivation {
    pname = "util-linux-tools-rhel8-runtime";
    version = "2.32.1-42.el8_8";
    src = pristineSource {
      pname = "util-linux-getopt";
      version = "2.32.1-42.el8_8";
      repository = "BaseOS";
      srpm = "util-linux-2.32.1-42.el8_8.src.rpm";
      hash = "sha256-jV6su6tPtkrY1BDpcNI0cNyQYHu/wUMuJpa3XohM8Ts=";
      archive = "util-linux-2.32.1.tar.xz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.patchelf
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
    hardeningDisable = oldGccHardeningDisable;
    doCheck = false;
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make dmesg getopt lscpu
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -D -m755 dmesg "$out/usr/bin/dmesg"
      install -D -m755 getopt "$out/usr/bin/getopt"
      install -D -m755 .libs/lscpu "$out/usr/bin/lscpu"
      patchelf --remove-rpath "$out/usr/bin/lscpu"
      mkdir -p "$out/usr/lib64"
      cp -a .libs/libsmartcols.so* "$out/usr/lib64/"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 95;
      rhelBuild = "2.32.1-42.el8_8";
      sourceRpm = "util-linux-2.32.1-42.el8_8.src.rpm";
    };
  };

  workloadUtilLinuxTools = utilLinuxTools.overrideAttrs (old: {
    dontPatchELF = true;
    nativeBuildInputs = builtins.filter (input: input != pkgs.patchelf) old.nativeBuildInputs;
    postConfigure = (old.postConfigure or "") + ''
      # Link directly for the installed RHEL FHS layout.  This prevents
      # libtool from embedding its /build .libs directories and avoids any
      # post-link ELF rewriting.
      substituteInPlace libtool \
        --replace-fail \
          'hardcode_libdir_flag_spec="\$wl-rpath \$wl\$libdir"' \
          'hardcode_libdir_flag_spec="-Wl,-rpath,/usr/lib64"'
    '';
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make dmesg getopt lscpu findmnt setsid flock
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
  });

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
    patches = map (name: "${iproutePatchFiles}/${name}") [
      "0001-Update-kernel-headers.patch"
      "0002-macvlan-Add-bclim-parameter.patch"
    ];
    nativeBuildInputs = [
      toolchain.make
      pkgs.pkg-config
    ];
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    doCheck = false;
    configurePhase = ''
      runHook preConfigure
      ./configure
      runHook postConfigure
    '';
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make SUBDIRS="lib ip" all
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
    patches = map (name: "${numactlPatchFiles}/${name}") numactlPatches;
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
    patches = map (name: "${libXpPatchFiles}/${name}") [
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
    doCheck = false;
    preConfigure = ''
      for fhs_input in ${pkgs.lib.escapeShellArgs mesaBuildInputs}; do
        test ! -d "$fhs_input/usr/include" || \
          CPPFLAGS="''${CPPFLAGS-} -I$fhs_input/usr/include"
        for library_directory in "$fhs_input/usr/lib64" "$fhs_input/usr/lib"; do
          test ! -d "$library_directory" || \
            LDFLAGS="''${LDFLAGS-} -L$library_directory"
          test ! -d "$library_directory/pkgconfig" || \
            PKG_CONFIG_PATH="$library_directory/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
        done
      done
      export CPPFLAGS LDFLAGS PKG_CONFIG_PATH
    '';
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
    patches = map (name: "${gluPatchFiles}/${name}") [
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
    patches =
      (map (name: "${motifPatchFiles}/${name}") [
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
      ])
      ++ [ ./motif-flex-main.patch ];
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

  netSnmpGet = mkAutotoolsRuntime {
    pname = "net-snmp-get-rhel8-runtime";
    version = "5.8-27.el8_8.1";
    repository = "BaseOS";
    srpm = "net-snmp-5.8-27.el8_8.1.src.rpm";
    hash = "sha256-OY7Lmq92tv2suypiOud1OhzxMNHVHInVAUbfwTMVyCk=";
    archive = "net-snmp-5.8.tar.gz";
    nativeBuildInputs = [ pkgs.perl ];
    buildInputs = [ bootstrapRuntime.openssl ];
    configureFlags = [
      "--disable-embedded-perl"
      "--disable-manuals"
      "--with-default-snmp-version=3"
      "--with-logfile=/var/log/snmpd.log"
      "--with-persistent-directory=/var/lib/net-snmp"
      "--with-sys-contact=root@localhost"
      "--with-sys-location=Unknown"
      "--without-elf"
      "--without-libwrap"
      "--without-perl-modules"
      "--without-python-modules"
      "--without-rpm"
      "--without-selinux"
    ];
    postInstall = ''
      test -x "$FHS_PREFIX/bin/snmpget"
      install -m755 "$FHS_PREFIX/bin/snmpget" "$TMPDIR/snmpget"
      rm -rf "$FHS_PREFIX"
      mkdir -p "$FHS_PREFIX/bin"
      install -m755 "$TMPDIR/snmpget" "$FHS_PREFIX/bin/snmpget"
    '';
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

  rdmaProviderConfig =
    pkgs.runCommand "rdma-core-provider-config-rhel8-44.0-2.el8.1"
      {
        passthru = {
          appliedDownstreamPatches = [ ];
          omittedDownstreamPatchCount = 8;
          rhelBuild = "44.0-2.el8.1";
          sourceRpm = "rdma-core-44.0-2.el8.1.src.rpm";
        };
      }
      ''
        mkdir -p "$out/usr/etc/libibverbs.d"
        for provider in \
          bnxt_re cxgb4 efa erdma hfi1verbs hns ipathverbs irdma mana mlx4 \
          mlx5 mthca ocrdma qedr rxe siw vmw_pvrdma; do
          test -r ${bootstrapRuntime.rdmaCore}/usr/lib64/libibverbs/lib$provider-rdmav34.so
          printf 'driver %s\n' "$provider" \
            > "$out/usr/etc/libibverbs.d/$provider.driver"
        done
      '';

  glibcDevelopmentFiles =
    pkgs.runCommand "glibc-development-files-rhel8-2.28-225.el8_8.6"
      { nativeBuildInputs = [ pkgs.xz ]; }
      ''
        mkdir -p "$out/usr/share/rhel8-glibc-devel"
        for start_file in crt1.o crti.o crtn.o Scrt1.o; do
          install -m444 ${toolchain.glibc.out}/lib/$start_file \
            "$out/usr/share/rhel8-glibc-devel/$start_file"
        done
        for linker_file in libc_nonshared.a libmvec_nonshared.a; do
          xz --compress --stdout ${toolchain.glibc.out}/lib/$linker_file \
            > "$out/usr/share/rhel8-glibc-devel/$linker_file.xz"
        done
        cat > "$out/usr/share/rhel8-glibc-devel/libc.so" <<'EOF'
        /* GNU ld script */
        OUTPUT_FORMAT(elf64-x86-64)
        GROUP ( /usr/lib64/libc.so.6 /usr/lib64/libc_nonshared.a AS_NEEDED ( /usr/lib64/ld-linux-x86-64.so.2 ) )
        EOF
        cat > "$out/usr/share/rhel8-glibc-devel/libm.so" <<'EOF'
        /* GNU ld script */
        OUTPUT_FORMAT(elf64-x86-64)
        GROUP ( /usr/lib64/libm.so.6 AS_NEEDED ( /usr/lib64/libmvec_nonshared.a /usr/lib64/libmvec.so.1 ) )
        EOF
        chmod 0444 \
          "$out/usr/share/rhel8-glibc-devel/libc.so" \
          "$out/usr/share/rhel8-glibc-devel/libm.so"
      '';

  baseRpmDatabaseEntries = [
    {
      name = "redhat-lsb-core";
      epoch = "0";
      version = "4.1";
      release = "47.el8";
      arch = "x86_64";
      source = redhatLsbCore;
    }
    {
      name = "mesa-libGL";
      epoch = "0";
      version = "22.3.0";
      release = "2.el8";
      arch = "x86_64";
      source = mesa;
    }
    {
      name = "mesa-libGLU";
      epoch = "0";
      version = "9.0.0";
      release = "15.el8";
      arch = "x86_64";
      source = mesaLibGLU;
    }
    {
      name = "motif";
      epoch = "0";
      version = "2.3.4";
      release = "19.el8";
      arch = "x86_64";
      source = motif;
    }
    {
      name = "xorg-x11-xbitmaps";
      epoch = "0";
      version = "1.1.1";
      release = "13.el8";
      arch = "noarch";
      source = xbitmaps;
    }
    {
      name = "libXp";
      epoch = "0";
      version = "1.0.3";
      release = "3.el8";
      arch = "x86_64";
      source = libXp;
    }
    {
      name = "libpng";
      epoch = "2";
      version = "1.6.34";
      release = "5.el8";
      arch = "x86_64";
      source = libpng;
    }
    {
      name = "libjpeg-turbo";
      epoch = "0";
      version = "1.5.3";
      release = "12.el8";
      arch = "x86_64";
      source = libjpegTurbo;
    }
    {
      name = "expat";
      epoch = "0";
      version = "2.2.5";
      release = "11.el8";
      arch = "x86_64";
      source = expat;
    }
    {
      name = "glibc-devel";
      epoch = "0";
      version = "2.28";
      release = "225.el8_8.6";
      arch = "x86_64";
      source = toolchain.glibc.dev;
    }
    {
      name = "libnsl";
      epoch = "0";
      version = "2.28";
      release = "225.el8_8.6";
      arch = "x86_64";
      source = toolchain.glibc.out;
    }
    {
      name = "readline";
      epoch = "0";
      version = "7.0";
      release = "10.el8";
      arch = "x86_64";
      source = readline;
    }
    {
      name = "ncurses-compat-libs";
      epoch = "0";
      version = "6.1";
      release = "9.20180224.el8_8.1";
      arch = "x86_64";
      source = bootstrapRuntime.ncurses;
    }
    {
      name = "compat-openssl10";
      epoch = "1";
      version = "1.0.2o";
      release = "4.el8_6";
      arch = "x86_64";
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
    numactl
    sqlite
    workloadUtilLinuxTools
    iproute
    libXp
    mesa
    mesaLibGLU
    xbitmaps
    motif
    compatOpenSsl10
    netSnmpGet
    redhatLsbCore
    rdmaProviderConfig
    glibcDevelopmentFiles
  ];
  rpmDatabaseEntries = [
    {
      name = "make";
      epoch = "1";
      version = "4.2.1";
      release = "11.el8";
      arch = "x86_64";
      source = runtimeMake;
    }
    {
      name = "gcc";
      epoch = "0";
      version = "8.5.0";
      release = "18.el8";
      arch = "x86_64";
      source = rhelBuildTools;
    }
    {
      name = "binutils";
      epoch = "0";
      version = "2.30";
      release = "119.el8_8.2";
      arch = "x86_64";
      source = rhelBuildTools;
    }
    {
      name = "oniguruma";
      epoch = "0";
      version = "6.8.2";
      release = "2.el8";
      arch = "x86_64";
      source = oniguruma;
    }
    {
      name = "jq";
      epoch = "0";
      version = "1.6";
      release = "6.el8";
      arch = "x86_64";
      source = jq;
    }
    {
      name = "libtirpc";
      epoch = "0";
      version = "1.1.4";
      release = "8.el8";
      arch = "x86_64";
      source = libtirpc;
    }
    {
      name = "numactl-libs";
      epoch = "0";
      version = "2.0.12";
      release = "13.el8";
      arch = "x86_64";
      source = numactl;
    }
    {
      name = "sqlite-libs";
      epoch = "0";
      version = "3.26.0";
      release = "18.el8_8";
      arch = "x86_64";
      source = sqlite;
    }
    {
      name = "util-linux";
      epoch = "0";
      version = "2.32.1";
      release = "42.el8_8";
      arch = "x86_64";
      source = workloadUtilLinuxTools;
    }
    {
      name = "iproute";
      epoch = "0";
      version = "5.18.0";
      release = "1.1.el8_8";
      arch = "x86_64";
      source = iproute;
    }
  ]
  ++ baseRpmDatabaseEntries;
in
{
  inherit
    glibcDevelopmentFiles
    packages
    rhelBuildTools
    rpmDatabaseEntries
    ;
}
