{
  pkgs,
  toolchain,
  i686 ? null,
  extraRuntimePackages ? [ ],
  extraRpmDatabaseEntries ? [ ],
}:

let
  pristineSource = import ./rhel8-source.nix { inherit pkgs; };
  srpmFiles = import ./rhel8-srpm-files.nix { inherit pkgs; };
  reginaSysLoadFuncsFixture = pkgs.writeText "regina-sysloadfuncs.rexx" ''
    /* Verify dynamic loading of the standard Regina utility library. */
    result = rxfuncadd('sysloadfuncs', 'rexxutil', 'sysloadfuncs')
    if result <> 0 then do
      say 'regina-sysloadfuncs=rxfuncadd-failed rc='result
      say 'regina-sysloadfuncs=detail 'rxfuncerrmsg()
      exit 1
    end
    call sysloadfuncs
    say 'regina-sysloadfuncs=pass'
    exit 0
  '';
  oldGccHardeningDisable = [
    "strictflexarrays1"
    "zerocallusedregs"
  ];

  mkAutotoolsRuntime =
    {
      pname,
      version,
      repository ? "BaseOS",
      srpm ? null,
      hash ? null,
      archive ? null,
      upstreamSource ? null,
      configureFlags ? [ ],
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
      patches ? [ ],
      omittedDownstreamPatchCount ? 0,
      postPatch ? "",
      postInstall ? "",
      preConfigureExtra ? "",
      enableParallelBuilding ? true,
    }:
    toolchain.stdenv.mkDerivation {
      inherit
        pname
        version
        buildInputs
        patches
        postPatch
        postInstall
        ;
      # Runtime programs must be compiled for the path at which they execute,
      # not for their transient Nix output.  Stage a conventional /usr tree
      # under $out with DESTDIR, exactly as an RPM build would do.
      configureFlags = configureFlags ++ [
        "--prefix=/usr"
        "--libdir=/usr/lib64"
        "--libexecdir=/usr/libexec"
      ];
      dontAddPrefix = true;
      src =
        if upstreamSource != null then
          upstreamSource
        else
          pristineSource {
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
      dontUpdateAutotoolsGnuConfigScripts = true;
      # Installed RHEL scripts keep their conventional /bin/sh shebangs for
      # projection into the FHS root.  Rewriting them to the current build
      # host bash would reintroduce glibc 2.42 through a textual reference.
      dontPatchShebangs = true;
      hardeningDisable = oldGccHardeningDisable;
      inherit enableParallelBuilding;
      doCheck = false;
      preConfigure = ''
        # A staged RPM-style dependency exposes its target files below
        # $input/usr.  Nix's normal build-input hooks only discover top-level
        # include/lib directories, so make the conventional FHS locations
        # available while compiling another staged runtime package.
        for fhs_input in ${pkgs.lib.escapeShellArgs buildInputs}; do
          if test -d "$fhs_input/usr/include"; then
            CPPFLAGS="''${CPPFLAGS-} -I$fhs_input/usr/include"
          fi
          if test -d "$fhs_input/include"; then
            CPPFLAGS="''${CPPFLAGS-} -I$fhs_input/include"
          fi
          for library_directory in "$fhs_input/usr/lib64" "$fhs_input/usr/lib"; do
            test ! -d "$library_directory" || \
              LDFLAGS="''${LDFLAGS-} -L$library_directory"
            test ! -d "$library_directory/pkgconfig" || \
              PKG_CONFIG_PATH="$library_directory/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
          done
          test ! -d "$fhs_input/usr/share/pkgconfig" || \
            PKG_CONFIG_PATH="$fhs_input/usr/share/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
          for library_directory in "$fhs_input/lib64" "$fhs_input/lib"; do
            test ! -d "$library_directory" || \
              LDFLAGS="''${LDFLAGS-} -L$library_directory"
            test ! -d "$library_directory/pkgconfig" || \
              PKG_CONFIG_PATH="$library_directory/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
          done
          test ! -d "$fhs_input/share/pkgconfig" || \
            PKG_CONFIG_PATH="$fhs_input/share/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
        done
        for fhs_native_input in ${pkgs.lib.escapeShellArgs nativeBuildInputs}; do
          test ! -d "$fhs_native_input/usr/bin" || \
            PATH="$fhs_native_input/usr/bin:$PATH"
        done
        export CPPFLAGS LDFLAGS PKG_CONFIG_PATH PATH
        ${preConfigureExtra}
      '';
      installPhase = ''
        runHook preInstall
        ${toolchain.make}/bin/make install DESTDIR="$out"
        export FHS_PREFIX="$out/usr"
        runHook postInstall
      '';
      postFixup = ''
        # Configure/make may expand @SHELL@ before the normal shebang fixup
        # hook runs.  Restore the conventional FHS interpreter after all
        # Nix fixups instead of retaining the current host bash.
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
      };
    };

  gzipCompatibilityPatch = srpmFiles {
    pname = "gzip-compatibility-patch";
    version = "1.9-13.el8_5";
    repository = "BaseOS";
    srpm = "gzip-1.9-13.el8_5.src.rpm";
    hash = "sha256:6da50403fa527ccadd78096fcd1ab7d992a5d51bbb199344c00e86e21f9cb5d0";
    files = [ "gnulib.patch" ];
  };
  findutilsCompatibilityPatches = srpmFiles {
    pname = "findutils-compatibility-patches";
    version = "4.6.0-20.el8_8.1";
    repository = "BaseOS";
    srpm = "findutils-4.6.0-20.el8_8.1.src.rpm";
    hash = "sha256:0b362c88443f741514028b9e11ab687d15f1f5440dee6f8ab2efdf332b1cc41f";
    files = [
      "findutils-4.6.0-gnulib-fflush.patch"
      "findutils-4.6.0-gnulib-makedev.patch"
    ];
  };

  libXpmPatches = srpmFiles {
    pname = "libXpm-downstream-patches";
    version = "3.5.12-9.el8_7";
    repository = "AppStream";
    srpm = "libXpm-3.5.12-9.el8_7.src.rpm";
    hash = "sha256-dMeC6sVTqr5EClqp8jr6S8Gwsk+JTAu1xb4TqsHtcow=";
    files = [
      "0001-After-fdopen-use-fclose-instead-of-close-in-error-pa.patch"
      "0001-Fix-CVE-2022-46285-Infinite-loop-on-unclosed-comment.patch"
      "0002-Fix-CVE-2022-44617-Runaway-loop-with-width-of-0-and-.patch"
      "0003-Prevent-a-double-free-in-the-error-code-path.patch"
      "0004-configure-add-disable-open-zfile-instead-of-requirin.patch"
      "0005-Fix-CVE-2022-4883-compression-commands-depend-on-PAT.patch"
      "0006-Use-gzip-d-instead-of-gunzip.patch"
    ];
  };
  bashOfficialPatchNames = builtins.genList (
    index: "bash-4.4-patch-${toString (index + 1)}.patch"
  ) 20;
  bashOfficialPatches = srpmFiles {
    pname = "bash-official-patches";
    version = "4.4.20-4.el8_6";
    repository = "BaseOS";
    srpm = "bash-4.4.20-4.el8_6.src.rpm";
    hash = "sha256-nHAXoskdKkxjUME5QvhuZ2XTe1GSdD0bpCWHSLoovdg=";
    files = bashOfficialPatchNames;
  };
  unzipBuildPatch = srpmFiles {
    pname = "unzip-build-patch";
    version = "6.0-46.el8";
    repository = "BaseOS";
    srpm = "unzip-6.0-46.el8.src.rpm";
    hash = "sha256-p1iihAo+PuOoyhF/MuRHIXQMfPuWRe//k2pmBUcQ8MI=";
    files = [ "unzip-6.0-x-option.patch" ];
  };
  kshSourceFiles = srpmFiles {
    pname = "ksh-source";
    version = "20120801-257.el8";
    repository = "AppStream";
    srpm = "ksh-20120801-257.el8.src.rpm";
    hash = "sha256-8UMsZIDYs4CiI26uxMxtttfjWRYBXRY631knsAg9CI8=";
    files = [
      "INIT.2012-08-01.tgz"
      "ast-ksh.2012-08-01.tgz"
      "ksh-20120801-glibc-build-fix.patch"
    ];
  };
  libpng12Patches = srpmFiles {
    pname = "libpng12-patches";
    version = "1.2.57-5.el8";
    repository = "AppStream";
    srpm = "libpng12-1.2.57-5.el8.src.rpm";
    hash = "sha256-dEo02l0k6IvL2fvs55HjIIqq1gaTA8RrxhZDP/dJqH4=";
    files = [
      "libpng12-multilib.patch"
      "libpng12-pngconf.patch"
    ];
  };
  networkManagerConfigServerSource = srpmFiles {
    pname = "networkmanager-config-server-source";
    version = "1.40.16-4.el8_8";
    repository = "BaseOS";
    srpm = "NetworkManager-1.40.16-4.el8_8.src.rpm";
    hash = "sha256-m/DJAYc1vFEnh+iMdCRO9/LkWoUbfHatFKL7Ph6YAsA=";
    files = [ "00-server.conf" ];
  };

  bash = mkAutotoolsRuntime {
    pname = "bash-rhel8-runtime";
    version = "4.4.20-4.el8_6";
    srpm = "bash-4.4.20-4.el8_6.src.rpm";
    hash = "sha256-nHAXoskdKkxjUME5QvhuZ2XTe1GSdD0bpCWHSLoovdg=";
    archive = "bash-4.4.tar.gz";
    # These are GNU Bash's numbered 4.4 patchlevel 1..20 releases and define
    # the upstream 4.4.20 version.  All 38 separate RHEL downstream patches,
    # including the later CVE backports, remain omitted.
    patches = map (name: "${bashOfficialPatches}/${name}") bashOfficialPatchNames;
    configureFlags = [
      "--disable-nls"
      "--disable-readline"
      "--without-bash-malloc"
    ];
    postInstall = ''
      ln -s bash "$FHS_PREFIX/bin/sh"
      # Loadable-builtin examples are development artifacts and their
      # Makefile.inc records current host build utilities.  The installer
      # runtime does not load these examples.
      rm -rf "$FHS_PREFIX/lib64/bash" "$FHS_PREFIX/include/bash"
    '';
  };

  coreutils = mkAutotoolsRuntime {
    pname = "coreutils-rhel8-runtime";
    version = "8.30-15.el8";
    srpm = "coreutils-8.30-15.el8.src.rpm";
    hash = "sha256:044031f8a51abb6adfcbe474b444bb885073ef3e8d05ab6184db868e41823cb2";
    archive = "coreutils-8.30.tar.xz";
    configureFlags = [
      "--disable-nls"
      "--without-gmp"
    ];
    # The upstream coreutils tarball can build uptime, but the RHEL 8 RPM
    # leaves /usr/bin/uptime to procps-ng.  Mirror that package split so the
    # rootfs contains the RHEL implementation.
    postInstall = ''
      rm -f "$FHS_PREFIX/bin/uptime"
    '';
  };

  which = mkAutotoolsRuntime {
    pname = "which-rhel8-runtime";
    version = "2.21-18.el8";
    srpm = "which-2.21-18.el8.src.rpm";
    hash = "sha256-z+dTzqSolGC51cgspeXOihRAQRBW+hu5UR5Xs7dn4SE=";
    archive = "which-2.21.tar.gz";
    configureFlags = [ "--disable-nls" ];
  };

  hostname = toolchain.stdenv.mkDerivation {
    pname = "hostname-rhel8-runtime";
    version = "3.20-6.el8";
    src = pristineSource {
      pname = "hostname";
      version = "3.20-6.el8";
      repository = "BaseOS";
      srpm = "hostname-3.20-6.el8.src.rpm";
      hash = "sha256-To3hN1pMZ34AtLI+CMGDtd562POJSFMsFWZrSAvaJFU=";
      archive = "hostname_3.20.tar.gz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.perl
    ];
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make CC="$CC" hostname
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/usr/bin"
      install -m755 hostname "$out/usr/bin/hostname"
      ln -s hostname "$out/usr/bin/domainname"
      ln -s hostname "$out/usr/bin/dnsdomainname"
      ln -s hostname "$out/usr/bin/nisdomainname"
      ln -s hostname "$out/usr/bin/ypdomainname"
      runHook postInstall
    '';
  };

  xxd = toolchain.stdenv.mkDerivation {
    pname = "xxd-rhel8-runtime";
    version = "8.0.1763-19.el8_6.4";
    src = pristineSource {
      pname = "vim";
      version = "8.0.1763-19.el8_6.4";
      repository = "BaseOS";
      srpm = "vim-8.0.1763-19.el8_6.4.src.rpm";
      hash = "sha256-zXOme4P0eQ805UmatufvCp+KxoNPcCFXEkJKt+c2Fgg=";
      archive = "vim-8.0-1763.tar.bz2";
    };
    nativeBuildInputs = [ toolchain.make ];
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make -C src/xxd CC="$CC"
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/usr/bin"
      install -m755 src/xxd/xxd "$out/usr/bin/xxd"
      runHook postInstall
    '';
  };

  libcap = toolchain.stdenv.mkDerivation {
    pname = "libcap-rhel8-runtime";
    version = "2.48-4.el8";
    src = pristineSource {
      pname = "libcap";
      version = "2.48-4.el8";
      repository = "BaseOS";
      srpm = "libcap-2.48-4.el8.src.rpm";
      hash = "sha256-MJweIlh+o2hDUR1tIANO/9BFpsDkWTb9s4THEhy7r9w=";
      archive = "libcap-2.48.tar.gz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.perl
    ];
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    makeFlags = [
      "prefix=/usr"
      "lib=lib64"
      "PAM_CAP=no"
      "GOLANG=no"
      "PTHREADS=no"
      "RAISE_SETFCAP=no"
    ];
    installFlags = [ "DESTDIR=$(out)" ];
    postInstall = ''
      rm -rf "$out/usr/share"
      rm -f "$out/usr/lib64/libcap.a"
    '';
  };

  libpcap = mkAutotoolsRuntime {
    pname = "libpcap-rhel8-runtime";
    version = "1.9.1-5.el8";
    srpm = "libpcap-1.9.1-5.el8.src.rpm";
    hash = "sha256-28TbldYOoGKtcNsZZpootepmdciU/x3luxYKmhZMQdA=";
    archive = "libpcap-1.9.1.tar.gz";
    nativeBuildInputs = [
      pkgs.bison
      pkgs.flex
    ];
    configureFlags = [
      "--disable-dbus"
      "--disable-rdma"
      "--without-libnl"
    ];
    postInstall = ''
      rm -rf "$FHS_PREFIX/bin" "$FHS_PREFIX/share"
      rm -f "$FHS_PREFIX/lib64/libpcap.a" "$FHS_PREFIX/lib64/libpcap.la"
    '';
  };

  iputils = toolchain.stdenv.mkDerivation {
    pname = "iputils-rhel8-runtime";
    version = "20180629-10.el8";
    src = pristineSource {
      pname = "iputils";
      version = "20180629-10.el8";
      repository = "BaseOS";
      srpm = "iputils-20180629-10.el8.src.rpm";
      hash = "sha256-sner4HA2qN7dOwOocaY7/EWQyhfUtapV/wUp2gMB+jE=";
      archive = "iputils-s20180629.tar.gz";
    };
    nativeBuildInputs = [ toolchain.make ];
    buildInputs = [
      libcap
      openssl
    ];
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make \
        CC="$CC" \
        CFLAGS="-O2 -I${libcap}/usr/include -I${openssl}/usr/include" \
        LDFLAGS="-L${libcap}/usr/lib64 -L${openssl}/usr/lib64" \
        USE_CAP=yes USE_IDN=no USE_NETTLE=no USE_GCRYPT=no \
        USE_CRYPTO=shared ping
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/usr/bin" "$out/usr/sbin"
      install -m755 ping "$out/usr/bin/ping"
      # Match the RHEL 8 iputils RPM command layout.  The unified ping binary
      # selects IPv6 from argv[0], and legacy managers probe the sbin paths.
      ln -s ../bin/ping "$out/usr/sbin/ping"
      ln -s ../bin/ping "$out/usr/sbin/ping6"
      runHook postInstall
    '';
  };

  # Build the RHEL 8 socket diagnostics from source, with procfs support.
  # This package does not enable RPC or SELinux labelling.
  lsof = toolchain.stdenv.mkDerivation {
    pname = "lsof-rhel8-runtime";
    version = "4.93.2-1.el8";
    src = pristineSource {
      pname = "lsof";
      version = "4.93.2-1.el8";
      repository = "BaseOS";
      srpm = "lsof-4.93.2-1.el8.src.rpm";
      hash = "sha256:2af8a9210d986659b57b6892c79ebe137ca853b3243f941de0a9a345cd480f27";
      archive = "lsof-4.93.2-rh.tar.xz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.perl
      pkgs.which
    ];
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    postPatch = ''
      # lsof's generated version header otherwise records the wall clock and
      # sandbox hostname.  Use the RHEL 8.8 release date for reproducibility.
      substituteInPlace dialects/linux/Makefile \
        --replace-fail '`date`' 'Thu May 18 00:00:00 UTC 2023'
    '';
    buildPhase = ''
      runHook preBuild
      LINUX_VERSION_CODE=266752 LINUX_CLIB=-DGLIBCV=228 \
        LINUX_HASSELINUX=N ./Configure -n linux
      ${toolchain.make}/bin/make -j"$NIX_BUILD_CORES" \
        CC="$CC" DEBUG="-O2" CFGL="-L./lib -llsof" \
        LSOF_HOST=none LSOF_LOGNAME=none LSOF_SYSINFO=none LSOF_USER=none
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/usr/bin"
      install -m755 lsof "$out/usr/bin/lsof"
      runHook postInstall
    '';
    enableParallelBuilding = true;
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 1;
      rhelBuild = "4.93.2-1.el8";
    };
  };

  tcpdump = mkAutotoolsRuntime {
    pname = "tcpdump-rhel8-runtime";
    version = "4.9.3-3.el8";
    repository = "AppStream";
    srpm = "tcpdump-4.9.3-3.el8.src.rpm";
    hash = "sha256-XfLxbFLsXusur47nKqh7V2pUTIJiht9o40XmdQ9aKrs=";
    archive = "tcpdump-4.9.3.tar.gz";
    nativeBuildInputs = [
      pkgs.bison
      pkgs.flex
    ];
    buildInputs = [
      libpcap
      openssl
    ];
    configureFlags = [ "--without-smi" ];
    postInstall = ''
      rm -rf "$FHS_PREFIX/share"
    '';
  };

  rdmaCore = toolchain.stdenv.mkDerivation {
    pname = "rdma-core-rhel8-runtime";
    version = "44.0-2.el8.1";
    src = pristineSource {
      pname = "rdma-core";
      version = "44.0-2.el8.1";
      repository = "BaseOS";
      srpm = "rdma-core-44.0-2.el8.1.src.rpm";
      hash = "sha256-jLypeJpgBCt310iNw5AjQiPpf0BF/4GWTg6KGtoEPQU=";
      archive = "rdma-core-44.0.tar.gz";
    };
    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.pkg-config
      pkgs.python3
    ];
    dontUseCmakeConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    configurePhase = ''
      runHook preConfigure
      cmake -S . -B build -G Ninja \
        -DPYTHON_EXECUTABLE=${pkgs.python3}/bin/python3 \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX=/usr \
        -DCMAKE_INSTALL_LIBDIR=lib64 \
        -DCMAKE_INSTALL_SBINDIR=sbin \
        -DENABLE_RESOLVE_NEIGH=OFF \
        -DENABLE_STATIC=OFF \
        -DENABLE_VALGRIND=OFF \
        -DNO_MAN_PAGES=ON \
        -DNO_PYVERBS=ON
      runHook postConfigure
    '';
    buildPhase = ''
      runHook preBuild
      ninja -C build
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      DESTDIR="$out" ninja -C build install
      test -x "$out/usr/sbin/ibhosts"
      test -x "$out/usr/sbin/iblinkinfo"
      rm -rf "$out/etc" "$out/usr/include" "$out/usr/lib/systemd" \
        "$out/usr/lib/udev" "$out/usr/share"
      find "$out/usr/lib64" -type f \( -name '*.a' -o -name '*.la' \) -delete
      runHook postInstall
    '';
  };

  bindHost = mkAutotoolsRuntime {
    pname = "bind-host-rhel8-runtime";
    version = "9.11.36-8.el8_8.2";
    repository = "BaseOS";
    srpm = "bind-9.11.36-8.el8_8.2.src.rpm";
    hash = "sha256-Ehd12FELKsyTHqY7NB/KAUdhzWOblR8qbpTC/90co6E=";
    archive = "bind-9.11.36.tar.gz";
    nativeBuildInputs = [
      pkgs.perl
      pkgs.pkg-config
    ];
    buildInputs = [
      libcap
      openssl
    ];
    configureFlags = [
      "--disable-linux-caps"
      "--disable-static"
      "--without-json-c"
      "--without-libxml2"
      "--without-lmdb"
      "--without-python"
      "--with-openssl=${openssl}/usr"
    ];
    postInstall = ''
      test -x "$FHS_PREFIX/bin/host"
      install -m755 "$FHS_PREFIX/bin/host" "$TMPDIR/host"
      rm -rf "$FHS_PREFIX/bin" "$FHS_PREFIX/sbin" "$FHS_PREFIX/etc" \
        "$FHS_PREFIX/include" "$FHS_PREFIX/lib64" "$FHS_PREFIX/share" \
        "$FHS_PREFIX/var"
      mkdir -p "$FHS_PREFIX/bin"
      install -m755 "$TMPDIR/host" "$FHS_PREFIX/bin/host"
    '';
  };

  netSnmp = mkAutotoolsRuntime {
    pname = "net-snmp-rhel8-runtime";
    version = "5.8-27.el8_8.1";
    repository = "BaseOS";
    srpm = "net-snmp-5.8-27.el8_8.1.src.rpm";
    hash = "sha256-OY7Lmq92tv2suypiOud1OhzxMNHVHInVAUbfwTMVyCk=";
    archive = "net-snmp-5.8.tar.gz";
    nativeBuildInputs = [ pkgs.perl ];
    buildInputs = [ openssl ];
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
      test -x "$FHS_PREFIX/bin/snmpwalk"
      install -m755 "$FHS_PREFIX/bin/snmpwalk" "$TMPDIR/snmpwalk"
      rm -rf "$FHS_PREFIX/bin" "$FHS_PREFIX/sbin" "$FHS_PREFIX/include" \
        "$FHS_PREFIX/share"
      mkdir -p "$FHS_PREFIX/bin"
      install -m755 "$TMPDIR/snmpwalk" "$FHS_PREFIX/bin/snmpwalk"
      find "$FHS_PREFIX/lib64" -mindepth 1 -maxdepth 1 \
        ! -name 'libnetsnmp.so.35*' -exec rm -rf {} +
    '';
  };

  # Provide the legacy libpng 1.2 ABI.  Build the exact Rocky/RHEL 8
  # source package rather than borrowing a library from the NixOS host.
  libpng12 = mkAutotoolsRuntime {
    pname = "libpng12-rhel8-runtime";
    version = "1.2.57-5.el8";
    repository = "AppStream";
    srpm = "libpng12-1.2.57-5.el8.src.rpm";
    hash = "sha256-dEo02l0k6IvL2fvs55HjIIqq1gaTA8RrxhZDP/dJqH4=";
    archive = "libpng-1.2.57.tar.xz";
    patches = [
      "${libpng12Patches}/libpng12-multilib.patch"
      "${libpng12Patches}/libpng12-pngconf.patch"
    ];
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ toolchain.zlib ];
    configureFlags = [
      "--disable-static"
      "--without-libpng-compat"
    ];
    postInstall = ''
      rm -rf "$FHS_PREFIX/bin" "$FHS_PREFIX/include" "$FHS_PREFIX/share"
      rm -rf "$FHS_PREFIX/lib64/pkgconfig"
      rm -f \
        "$FHS_PREFIX/lib64/"*.la \
        "$FHS_PREFIX/lib64/libpng.so" \
        "$FHS_PREFIX/lib64/libpng12.so"
    '';
  };

  # Keep xterm's X11 closure
  # small and ABI-homogeneous: every target library below is compiled from
  # the matching Rocky 8 source RPM with the RHEL 8 toolchain.  Current
  # nixpkgs X.Org protocol descriptions are architecture-independent build
  # inputs only and never enter the target root.
  libXau = mkAutotoolsRuntime {
    pname = "libXau-rhel8-runtime";
    version = "1.0.9-3.el8";
    repository = "AppStream";
    srpm = "libXau-1.0.9-3.el8.src.rpm";
    hash = "sha256-ANbvbwBatg2/0NBD/RhLGydXU2/A4ni1HIKM5U91mQc=";
    archive = "libXau-1.0.9.tar.bz2";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.xorgproto ];
    configureFlags = [ "--disable-static" ];
  };

  libXdmcp = mkAutotoolsRuntime {
    pname = "libXdmcp-rhel8-runtime";
    version = "1.1.3-1.el8";
    repository = "AppStream";
    srpm = "libXdmcp-1.1.3-1.el8.src.rpm";
    hash = "sha256-xKIVcAiA40QCDFRZqA5aaYranlHvfy/jDgsKXMJ1pKM=";
    archive = "libXdmcp-1.1.3.tar.bz2";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.xorgproto ];
    configureFlags = [
      "--disable-static"
      "--without-docs"
      "--without-fop"
      "--without-xmlto"
    ];
  };

  xcbProto = mkAutotoolsRuntime {
    pname = "xcb-proto-rhel8-build";
    version = "1.13-4.el8";
    repository = "PowerTools";
    srpm = "xcb-proto-1.13-4.el8.src.rpm";
    hash = "sha256-OQBgQ5c7tLMGiWQWY0hcVnwcaeEwZmpv6yA/k8izyBY=";
    archive = "xcb-proto-1.13.tar.bz2";
    nativeBuildInputs = [ pkgs.python3 ];
    postPatch = ''
      substituteInPlace py-compile \
        --replace-fail "py_compile, imp" "py_compile, importlib.util" \
        --replace-fail "hasattr(imp, 'get_tag')" "hasattr(importlib.util, 'cache_from_source')" \
        --replace-fail "imp.cache_from_source" "importlib.util.cache_from_source"
      substituteInPlace xcbgen/align.py \
        --replace-fail "from fractions import gcd" "from math import gcd"
    '';
    postInstall = ''
      substituteInPlace "$FHS_PREFIX/lib64/pkgconfig/xcb-proto.pc" \
        --replace-fail "prefix=/usr" "prefix=$FHS_PREFIX"
    '';
  };

  libxcb = mkAutotoolsRuntime {
    pname = "libxcb-rhel8-runtime";
    version = "1.13.1-1.el8";
    repository = "AppStream";
    srpm = "libxcb-1.13.1-1.el8.src.rpm";
    hash = "sha256-49fPWg5I/eXkYQPUB6uCcXk2++xVrBFZcNHHNjIl/Bg=";
    archive = "libxcb-1.13.1.tar.bz2";
    nativeBuildInputs = [
      pkgs.pkg-config
      pkgs.python3
    ];
    buildInputs = [
      libXau
      libXdmcp
      pkgs.libpthreadstubs
      pkgs.util-macros
      pkgs.xorgproto
      xcbProto
    ];
    preConfigureExtra = ''
      xcb_python_directory=$(find ${xcbProto}/usr/lib \
        -type d -name site-packages -print -quit)
      test -n "$xcb_python_directory"
      export PYTHONPATH="$xcb_python_directory"
    '';
    configureFlags = [
      "--disable-static"
      "--disable-build-docs"
      "--disable-selinux"
      "--disable-xprint"
    ];
  };

  libICE = mkAutotoolsRuntime {
    pname = "libICE-rhel8-runtime";
    version = "1.0.9-15.el8";
    repository = "AppStream";
    srpm = "libICE-1.0.9-15.el8.src.rpm";
    hash = "sha256-cATpYyrMe2q/oKW85GYLC0q5iHbVJ3mEsdVYXBzUmnQ=";
    archive = "libICE-1.0.9.tar.bz2";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [
      pkgs.xtrans
      pkgs.xorgproto
    ];
    configureFlags = [
      "--disable-static"
      "--without-fop"
      "--without-xmlto"
    ];
    omittedDownstreamPatchCount = 5;
  };

  libSM = mkAutotoolsRuntime {
    pname = "libSM-rhel8-runtime";
    version = "1.2.3-1.el8";
    repository = "AppStream";
    srpm = "libSM-1.2.3-1.el8.src.rpm";
    hash = "sha256-Fa2zx5qEXI+k/D+YlalbmJ9xMTwklRU2HktVZc+Qt/g=";
    archive = "libSM-1.2.3.tar.bz2";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [
      libICE
      pkgs.xtrans
      pkgs.xorgproto
    ];
    configureFlags = [
      "--disable-static"
      "--without-libuuid"
      "--without-fop"
      "--without-xmlto"
    ];
  };

  libX11 = mkAutotoolsRuntime {
    pname = "libX11-rhel8-runtime";
    version = "1.6.8-5.el8";
    repository = "AppStream";
    srpm = "libX11-1.6.8-5.el8.src.rpm";
    hash = "sha256-I9OCV/AtCzXe3n855p0B8l8787DkjvBI0LsG4O/rn5A=";
    archive = "libX11-1.6.8.tar.bz2";
    nativeBuildInputs = [
      pkgs.perl
      pkgs.pkg-config
    ];
    buildInputs = [
      libXau
      libXdmcp
      libxcb
      pkgs.xtrans
      pkgs.xorgproto
    ];
    configureFlags = [
      "--disable-static"
      "--disable-silent-rules"
    ];
    omittedDownstreamPatchCount = 5;
  };

  libXt = mkAutotoolsRuntime {
    pname = "libXt-rhel8-runtime";
    version = "1.1.5-12.el8";
    repository = "AppStream";
    srpm = "libXt-1.1.5-12.el8.src.rpm";
    hash = "sha256-49ExuGIewU3HBKXEKkD+zMxq/x8su03P6KQ+aZOmjQ8=";
    archive = "libXt-1.1.5.tar.bz2";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [
      libICE
      libSM
      libX11
      pkgs.xorgproto
    ];
    configureFlags = [
      "--disable-static"
      "--disable-xkb"
    ];
  };

  libXext = mkAutotoolsRuntime {
    pname = "libXext-rhel8-runtime";
    version = "1.3.4-1.el8";
    repository = "AppStream";
    srpm = "libXext-1.3.4-1.el8.src.rpm";
    hash = "sha256-Jqzr4udhkvzzPahVYiA9t/lGwsf5JURYEkTNVTm9KcY=";
    archive = "libXext-1.3.4.tar.bz2";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [
      libX11
      libXau
      pkgs.xorgproto
    ];
    configureFlags = [ "--disable-static" ];
  };

  libXmu = mkAutotoolsRuntime {
    pname = "libXmu-rhel8-runtime";
    version = "1.1.3-1.el8";
    repository = "AppStream";
    srpm = "libXmu-1.1.3-1.el8.src.rpm";
    hash = "sha256-iRxImcq12X179luJonfQHKZACodxHVZWqbIC1QfYBOI=";
    archive = "libXmu-1.1.3.tar.bz2";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [
      libICE
      libSM
      libXext
      libXt
      libX11
      pkgs.xorgproto
    ];
    configureFlags = [ "--disable-static" ];
  };

  libXpm = mkAutotoolsRuntime {
    pname = "libXpm-rhel8-runtime";
    version = "3.5.12-9.el8_7";
    repository = "AppStream";
    srpm = "libXpm-3.5.12-9.el8_7.src.rpm";
    hash = "sha256-dMeC6sVTqr5EClqp8jr6S8Gwsk+JTAu1xb4TqsHtcow=";
    archive = "libXpm-3.5.12.tar.bz2";
    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.pkg-config
      pkgs.util-macros
    ];
    buildInputs = [
      libICE
      libSM
      libXau
      libXext
      libXt
      libX11
      pkgs.xorgproto
    ];
    patches = [
      "${libXpmPatches}/0001-After-fdopen-use-fclose-instead-of-close-in-error-pa.patch"
      "${libXpmPatches}/0001-Fix-CVE-2022-46285-Infinite-loop-on-unclosed-comment.patch"
      "${libXpmPatches}/0002-Fix-CVE-2022-44617-Runaway-loop-with-width-of-0-and-.patch"
      "${libXpmPatches}/0003-Prevent-a-double-free-in-the-error-code-path.patch"
      "${libXpmPatches}/0004-configure-add-disable-open-zfile-instead-of-requirin.patch"
      "${libXpmPatches}/0005-Fix-CVE-2022-4883-compression-commands-depend-on-PAT.patch"
      "${libXpmPatches}/0006-Use-gzip-d-instead-of-gunzip.patch"
    ];
    configureFlags = [
      "--disable-open-zfile"
      "--disable-stat-zfile"
      "--disable-static"
    ];
  };

  libXaw = mkAutotoolsRuntime {
    pname = "libXaw-rhel8-runtime";
    version = "1.0.13-10.el8";
    repository = "AppStream";
    srpm = "libXaw-1.0.13-10.el8.src.rpm";
    hash = "sha256-I3gKLRDzHKNF26hiXB0lMqra9OrS06cZgnQrDFAsw4g=";
    archive = "libXaw-1.0.13.tar.bz2";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [
      libICE
      libSM
      libXext
      libXmu
      libXpm
      libXt
      libX11
      pkgs.xorgproto
    ];
    configureFlags = [
      "--disable-static"
    ];
  };

  xterm = mkAutotoolsRuntime {
    pname = "xterm-rhel8-runtime";
    version = "331-1.el8_3.2";
    repository = "AppStream";
    srpm = "xterm-331-1.el8_3.2.src.rpm";
    hash = "sha256-q1G/HKo6R9Jgc6GSYEMmFkYnN/D/bF/gBxqfyvRdCZo=";
    archive = "xterm-331.tgz";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [
      libICE
      libSM
      libXaw
      libXext
      libXmu
      libXpm
      libXt
      libX11
      ncurses
      pkgs.xorgproto
    ];
    preConfigureExtra = ''
      export TERMINFO=${ncurses}/usr/share/terminfo
      export LIBS="-ltinfo ''${LIBS-}"
    '';
    configureFlags = [
      "--disable-desktop"
      "--disable-freetype"
      "--disable-luit"
      "--disable-rpath-hack"
      "--disable-session-mgt"
      "--disable-setgid"
      "--disable-setuid"
      "--disable-tek4014"
      "--disable-toolbar"
      "--enable-256-color"
      "--enable-mini-luit"
      "--enable-wide-chars"
      "--with-app-defaults=/usr/share/X11/app-defaults"
      "--without-utempter"
      "--without-xinerama"
    ];
    postInstall = ''
      find "$FHS_PREFIX/bin" -maxdepth 1 -type f \
        ! -name xterm ! -name resize -delete
      find "$FHS_PREFIX/bin" -maxdepth 1 -type l \
        ! -name xterm ! -name resize -delete
      rm -rf "$FHS_PREFIX/share/applications" "$FHS_PREFIX/share/icons"
    '';
    omittedDownstreamPatchCount = 2;
  };

  # The RHEL config-server subpackage contains only this policy file.  Carry
  # that exact immutable source payload; NetworkManager itself remains a host
  # concern and is not installed into the workload root.
  networkManagerConfigServer =
    pkgs.runCommand "NetworkManager-config-server-1.40.16-4.el8_8"
      {
        passthru.rhelBuild = "1:1.40.16-4.el8_8";
      }
      ''
        install -Dm444 \
          ${networkManagerConfigServerSource}/00-server.conf \
          "$out/usr/lib/NetworkManager/conf.d/00-server.conf"
      '';

  bzip2 = toolchain.stdenv.mkDerivation {
    pname = "bzip2-rhel8-runtime";
    version = "1.0.6-26.el8";
    src = pristineSource {
      pname = "bzip2";
      version = "1.0.6-26.el8";
      repository = "BaseOS";
      srpm = "bzip2-1.0.6-26.el8.src.rpm";
      hash = "sha256-4LVdtwZMIVB7pPLEQKWuTmAZp5u8iQRfKO3CBK8NdPM=";
      archive = "bzip2-1.0.6.tar.gz";
    };
    nativeBuildInputs = [ toolchain.make ];
    patches = [ ];
    postPatch = "";
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    doCheck = false;
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make -f Makefile-libbz2_so \
        CC="$CC" \
        CFLAGS="$CFLAGS -fPIC" \
        -j"$NIX_BUILD_CORES"
      ${toolchain.make}/bin/make \
        CC="$CC" \
        AR="$AR" \
        RANLIB="$RANLIB" \
        CFLAGS="$CFLAGS" \
        bzip2 bzip2recover \
        -j"$NIX_BUILD_CORES"
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin" "$out/include" "$out/lib"
      cp -a bzip2 bzip2recover "$out/bin/"
      ln -s bzip2 "$out/bin/bunzip2"
      ln -s bzip2 "$out/bin/bzcat"
      cp -a bzlib.h "$out/include/"
      cp -a libbz2.a "$out/lib/"
      cp -a libbz2.so.1.0.6 "$out/lib/"
      ln -s libbz2.so.1.0.6 "$out/lib/libbz2.so.1"
      ln -s libbz2.so.1 "$out/lib/libbz2.so"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 5;
      rhelBuild = "1.0.6-26.el8";
    };
  };

  ksh = toolchain.stdenv.mkDerivation {
    pname = "ksh-rhel8-runtime";
    version = "20120801-257.el8";

    nativeBuildInputs = [ pkgs.bison ];
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    doCheck = false;

    unpackPhase = ''
      runHook preUnpack
      mkdir source
      tar -xzf ${kshSourceFiles}/INIT.2012-08-01.tgz -C source
      tar -xzf ${kshSourceFiles}/ast-ksh.2012-08-01.tgz -C source
      cd source
      runHook postUnpack
    '';

    patchPhase = ''
      runHook prePatch
      # The only retained RHEL patch is the glibc 2.28 FILE typedef
      # compatibility fix. The other 72 downstream patches are omitted
      # and recorded in omittedDownstreamPatchCount.
      patch -p1 < ${kshSourceFiles}/ksh-20120801-glibc-build-fix.patch

      # The 2012 AST bootstrap hard-codes /bin/sh for its build-time mamake
      # helper.  Point that helper at the current bootstrap shell; the
      # installed ksh binary and FHS paths remain unmodified.
      substituteInPlace bin/package src/cmd/INIT/mamake.c \
        --replace-fail /bin/sh ${pkgs.runtimeShell}
      runHook postPatch
    '';

    dontConfigure = true;
    buildPhase = ''
      runHook preBuild
      export CC=gcc
      export CCFLAGS="$CFLAGS $LDFLAGS -fno-strict-aliasing -Wno-unknown-pragmas -Wno-missing-braces -Wno-unused-result -Wno-return-type -Wno-int-to-pointer-cast -Wno-parentheses -Wno-unused -Wno-unused-but-set-variable -Wno-cpp -P"
      ./bin/package
      ./bin/package make mamake || true
      ./bin/package make mamake || true
      ./bin/package make -S
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin"
      kshBinary=$(find arch -path '*/bin/ksh' -type f -print -quit)
      shcompBinary=$(find arch -path '*/bin/shcomp' -type f -print -quit)
      test -n "$kshBinary"
      test -n "$shcompBinary"
      install -m755 "$kshBinary" "$out/bin/ksh93"
      install -m755 "$shcompBinary" "$out/bin/shcomp"
      ln -s ksh93 "$out/bin/ksh"
      ln -s ksh93 "$out/bin/rksh"
      runHook postInstall
    '';

    passthru = {
      appliedDownstreamPatches = [ "ksh-20120801-glibc-build-fix.patch" ];
      omittedDownstreamPatchCount = 72;
      rhelBuild = "20120801-257.el8";
    };
  };

  unzip = toolchain.stdenv.mkDerivation {
    pname = "unzip-rhel8-runtime";
    version = "6.0-46.el8";
    src = pristineSource {
      pname = "unzip";
      version = "6.0-46.el8";
      repository = "BaseOS";
      srpm = "unzip-6.0-46.el8.src.rpm";
      hash = "sha256-p1iihAo+PuOoyhF/MuRHIXQMfPuWRe//k2pmBUcQ8MI=";
      archive = "unzip60.tar.gz";
    };
    nativeBuildInputs = [ toolchain.make ];
    # This patch repairs malformed upstream C parentheses/pointer arguments;
    # its option change is functional, not a security backport.  The other 33
    # RHEL patches remain omitted.
    patches = [ "${unzipBuildPatch}/unzip-6.0-x-option.patch" ];
    postPatch = "";
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    doCheck = false;
    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make -f unix/Makefile \
        CC="$CC" \
        CF_NOOPT="-I. -DUNIX $CFLAGS -Wno-error=format-security -DNOMEMCPY -DIZ_HAVE_UXUIDGID -DNO_LCHMOD" \
        generic \
        -j"$NIX_BUILD_CORES"
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin"
      cp -a funzip unzip unzipsfx "$out/bin/"
      ln -s unzip "$out/bin/zipinfo"
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = [ "unzip-6.0-x-option.patch" ];
      omittedDownstreamPatchCount = 33;
      rhelBuild = "6.0-46.el8";
    };
  };

  ncurses = toolchain.stdenv.mkDerivation {
    pname = "ncurses-rhel8-runtime";
    version = "6.1-9.20180224.el8_8.1";
    src = pristineSource {
      pname = "ncurses";
      version = "6.1-9.20180224.el8_8.1";
      repository = "BaseOS";
      srpm = "ncurses-6.1-9.20180224.el8_8.1.src.rpm";
      hash = "sha256-zgIAMpjvnYLVEkN+6Jqib9oHb/3BWHX+zVjGQ3nsuEE=";
      archive = "ncurses-6.1-20180224.tgz";
    };
    nativeBuildInputs = [ toolchain.make ];
    patches = [ ];
    postPatch = "";
    dontConfigure = true;
    dontPatchShebangs = true;
    hardeningDisable = oldGccHardeningDisable;
    enableParallelBuilding = true;
    doCheck = false;
    buildPhase = ''
      runHook preBuild
      common_flags=(
        --prefix=/usr
        --libdir=/usr/lib64
        --enable-colorfgbg
        --enable-hard-tabs
        --enable-overwrite
        --enable-pc-files
        --enable-xmc-glitch
        --disable-stripping
        --disable-wattr-macros
        --disable-nls
        --without-ada
        --without-cxx-binding
        --without-debug
        --without-tests
        --with-ospeed=unsigned
        --with-pkg-config-libdir=/usr/lib64/pkgconfig
        --with-shared
        --with-terminfo-dirs=/etc/terminfo:/usr/share/terminfo
        --with-termlib=tinfo
        --with-ticlib=tic
        --with-xterm-kbs=DEL
      )
      for abi in 5 6; do
        for character_set in narrow wide; do
          build_directory="$character_set$abi"
          mkdir "$build_directory"
          pushd "$build_directory"
          flags=("''${common_flags[@]}" "--with-abi-version=$abi")
          test "$abi" != 5 || flags+=(--with-chtype=long)
          test "$character_set" != wide || flags+=(--enable-widec)
          test "$abi:$character_set" = 6:wide || flags+=(--without-progs)
          ../configure "''${flags[@]}"
          ${toolchain.make}/bin/make -j"$NIX_BUILD_CORES" libs
          if test "$abi:$character_set" = 6:wide; then
            ${toolchain.make}/bin/make -C progs -j"$NIX_BUILD_CORES"
          fi
          popd
        done
      done
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      ${toolchain.make}/bin/make -C narrow5 install.libs DESTDIR="$out"
      ${toolchain.make}/bin/make -C wide5 install.libs DESTDIR="$out"
      ${toolchain.make}/bin/make -C narrow6 install.libs DESTDIR="$out"
      ${toolchain.make}/bin/make -C wide6 \
        install.libs install.progs install.data install.includes \
        DESTDIR="$out"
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
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 9;
      rhelBuild = "6.1-9.20180224.el8_8.1";
    };
  };

  # glibc 2.28 is deliberately built without its obsolete crypt API.  RHEL 8
  # provides that ABI through libxcrypt.  Build the x86_64 library from the
  # pristine archive in its source RPM using the final GCC 8/glibc 2.28
  # stdenv; no binary RPM content is used.
  libxcrypt = toolchain.stdenv.mkDerivation {
    pname = "libxcrypt-rhel8-runtime";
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

  tcsh = mkAutotoolsRuntime {
    pname = "tcsh-rhel8-runtime";
    version = "6.20.00-15.el8";
    upstreamSource = pkgs.fetchurl {
      url = "https://astron.com/pub/tcsh/old/tcsh-6.20.00.tar.gz";
      hash = "sha256-uJ3nBkq1TaxFSiZs/l2L9mlAy17QSNDDBnTqYufs750=";
    };
    configureFlags = [
      "--disable-nls"
      "LIBS=-ltinfo"
    ];
    buildInputs = [
      ncurses
      libxcrypt
    ];
    # Build the pristine source against the selected RHEL 8 ncurses.
    # Record the 20 omitted downstream patches in the package metadata.
    patches = [ ];
    omittedDownstreamPatchCount = 20;
    postInstall = ''
      test -x "$FHS_PREFIX/bin/tcsh"
      ln -sfn tcsh "$FHS_PREFIX/bin/csh"
    '';
  };

  findutils = mkAutotoolsRuntime {
    pname = "findutils-rhel8-runtime";
    version = "4.6.0-20.el8_8.1";
    srpm = "findutils-4.6.0-20.el8_8.1.src.rpm";
    hash = "sha256:0b362c88443f741514028b9e11ab687d15f1f5440dee6f8ab2efdf332b1cc41f";
    archive = "findutils-4.6.0.tar.gz";
    configureFlags = [ "--disable-nls" ];
    # Both retained patches are build-compatibility fixes required by glibc
    # 2.28: private libio removal and the sys/sysmacros.h makedev move.
    patches = [
      "${findutilsCompatibilityPatches}/findutils-4.6.0-gnulib-fflush.patch"
      "${findutilsCompatibilityPatches}/findutils-4.6.0-gnulib-makedev.patch"
    ];
    # The compatibility patches touch imported gnulib m4 files.  Normalize
    # source timestamps so make uses the shipped generated Autotools files
    # instead of demanding RHEL's automake-1.14 during the target rebuild.
    postPatch = ''
      find . -type f -exec touch --date=@1 {} +
    '';
    postInstall = ''
      substituteInPlace "$FHS_PREFIX/bin/updatedb" \
        --replace-fail "${pkgs.coreutils}/bin/sort" sort
    '';
  };

  gawk = mkAutotoolsRuntime {
    pname = "gawk-rhel8-runtime";
    version = "4.2.1-4.el8";
    srpm = "gawk-4.2.1-4.el8.src.rpm";
    hash = "sha256:619d809ce5e24a8ebec91e49ea33294259e8bd6f1396a35a1aca1ed6d7cfe292";
    archive = "gawk-4.2.1.tar.xz";
    configureFlags = [ "--disable-nls" ];
    buildInputs = [
      toolchain.gmp
      toolchain.mpfr
    ];
  };

  gnugrep = mkAutotoolsRuntime {
    pname = "grep-rhel8-runtime";
    version = "3.1-6.el8";
    srpm = "grep-3.1-6.el8.src.rpm";
    hash = "sha256:fee6349b383deea317d0cc6039e44861cc4508fe8fbbdc47055c2f0e552c5bf1";
    archive = "grep-3.1.tar.xz";
    configureFlags = [
      "--disable-nls"
      "--disable-perl-regexp"
    ];
  };

  gzip = mkAutotoolsRuntime {
    pname = "gzip-rhel8-runtime";
    version = "1.9-13.el8_5";
    srpm = "gzip-1.9-13.el8_5.src.rpm";
    hash = "sha256:6da50403fa527ccadd78096fcd1ab7d992a5d51bbb199344c00e86e21f9cb5d0";
    archive = "gzip-1.9.tar.xz";
    # This is the 189-line upstream gnulib compatibility fix for glibc 2.28
    # (_IO_EOF_SEEN/_IO_IN_BACKUP), not a security patch.  The remaining ten
    # RHEL patches, including CVE-2022-1271, are deliberately omitted.
    patches = [ "${gzipCompatibilityPatch}/gnulib.patch" ];
    postInstall = ''
      substituteInPlace "$FHS_PREFIX/bin/zgrep" \
        --replace-fail "${pkgs.gnugrep}/bin/grep" grep
    '';
  };

  gnused = mkAutotoolsRuntime {
    pname = "sed-rhel8-runtime";
    version = "4.5-5.el8";
    srpm = "sed-4.5-5.el8.src.rpm";
    hash = "sha256:5c7458b544d56129c459f70e6a4cb34afe94883f9fe546a10520c60036a6464a";
    archive = "sed-4.5.tar.xz";
    configureFlags = [ "--disable-nls" ];
  };

  gnutar = mkAutotoolsRuntime {
    pname = "tar-rhel8-runtime";
    version = "1.30-9.el8";
    srpm = "tar-1.30-9.el8.src.rpm";
    hash = "sha256:fa06d14fffca206312563e47654a4aa5d0942074c74b3beb5ff8209e82d0682d";
    archive = "tar-1.30.tar.xz";
    configureFlags = [ "--disable-nls" ];
  };

  xz = mkAutotoolsRuntime {
    pname = "xz-rhel8-runtime";
    version = "5.2.4-4.el8_6";
    srpm = "xz-5.2.4-4.el8_6.src.rpm";
    hash = "sha256:8a89e61eaef9ff4b2d20e1ba64da06035533ee6983da4b108180bf2f38734efa";
    archive = "xz-5.2.4.tar.xz";
    configureFlags = [
      "--disable-nls"
      "--disable-doc"
    ];
  };

  # Build the elfutils-libelf interface from the RHEL 8.8 source archive.
  elfutilsLibelf = mkAutotoolsRuntime {
    pname = "elfutils-libelf-rhel8-runtime";
    version = "0.188-3.el8";
    srpm = "elfutils-0.188-3.el8.src.rpm";
    hash = "sha256-w58i4g/1+ZOZa28m2fmwhdoVXUXmYC0cbRk7/hzWuaw=";
    archive = "elfutils-0.188.tar.bz2";
    nativeBuildInputs = [
      pkgs.bison
      pkgs.flex
      pkgs.pkg-config
    ];
    buildInputs = [ toolchain.zlib ];
    configureFlags = [
      "--disable-debuginfod"
      "--disable-libdebuginfod"
      "--disable-nls"
      "--without-bzlib"
      "--without-lzma"
      "--without-zstd"
    ];
    # Match the split RHEL runtime package rather than the full elfutils
    # command suite.  Keep only that package's library and development
    # metadata in this Nix output.
    postInstall = ''
      rm -rf "$FHS_PREFIX/bin" "$FHS_PREFIX/share"
      find "$FHS_PREFIX/lib64" -maxdepth 1 -type f \
        ! -name 'libelf.a' \
        ! -name 'libelf-*.so' \
        ! -name 'libelf.so*' \
        -delete
      find "$FHS_PREFIX/lib64" -maxdepth 1 -type l \
        ! -name 'libelf.so*' \
        -delete
      if test -d "$FHS_PREFIX/lib64/pkgconfig"; then
        find "$FHS_PREFIX/lib64/pkgconfig" -type f ! -name 'libelf.pc' -delete
      fi
    '';
    omittedDownstreamPatchCount = 3;
  };

  # Build process and memory diagnostics with the RHEL 8 toolchain.
  procps = mkAutotoolsRuntime {
    pname = "procps-ng-rhel8-runtime";
    version = "3.3.15-13.el8";
    srpm = "procps-ng-3.3.15-13.el8.src.rpm";
    hash = "sha256-aKArymCl4B/4yJiuav6gdBCjjajT85ogQPjsadLyBK4=";
    archive = "procps-ng-3.3.15.tar.xz";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ ncurses ];
    configureFlags = [
      "--disable-nls"
      "--disable-static"
      "--without-systemd"
      # Match the output layout selected by RHEL 8's procps-ng.spec.
      "--enable-sigwinch"
      "--disable-modern-top"
    ];
    postInstall = ''
      find "$FHS_PREFIX/bin" -maxdepth 1 -type f \
        ! -name free ! -name ps ! -name pgrep ! -name pkill \
        ! -name pmap ! -name top ! -name uptime -delete
      find "$FHS_PREFIX/bin" -maxdepth 1 -type l \
        ! -name free ! -name ps ! -name pgrep ! -name pkill \
        ! -name pmap ! -name top ! -name uptime -delete
      rm -rf \
        "$FHS_PREFIX/sbin" \
        "$FHS_PREFIX/share" \
        "$FHS_PREFIX/include"
      rm -rf "$FHS_PREFIX/lib64/pkgconfig"
      rm -f "$FHS_PREFIX/lib64/libprocps.la" "$FHS_PREFIX/lib64/libprocps.so"
    '';
    omittedDownstreamPatchCount = 12;
  };

  # Build the interpreter and its matching rexxutil library together.
  regina = mkAutotoolsRuntime {
    pname = "regina-rexx-rhel8-runtime";
    version = "3.9.1";
    upstreamSource = pkgs.fetchurl {
      url = "https://downloads.sourceforge.net/project/regina-rexx/regina-rexx/3.9.1/Regina-REXX-3.9.1.tar.gz";
      hash = "sha256-XRPfJph+J/Jed3mi76h6V3UhO+7aRJqe+sWbV6XV8+4=";
    };
    buildInputs = [ ncurses ];
    configureFlags = [
      "--enable-libdir-change"
      "CFLAGS=-I${ncurses}/usr/include"
      "LDFLAGS=-L${ncurses}/usr/lib64"
    ];
    postPatch = ''
      substituteInPlace Makefile.in \
        --replace-fail \
          '$(BOTHLIBS) #$(REGUTIL_TERM_LIB) $(REGUTIL_MATH_LIB)' \
          '$(BOTHLIBS) -lncurses -lm'
    '';
    # Regina 3.9.1's generated Makefile mutates rexx.o in place for the
    # dynamic variant; parallel goals race on rexx.o.save.
    enableParallelBuilding = false;
    postInstall = ''
      test -x "$FHS_PREFIX/bin/regina"
      test -f "$FHS_PREFIX/lib64/libregina.so"
      test -f "$FHS_PREFIX/share/Regina-REXX/addons/libregutil.so"
      ln -s ../share/Regina-REXX/addons/libregutil.so \
        "$FHS_PREFIX/lib64/libregutil.so"
    '';
  };

  # Provide the GLIBCXX_3.4.26 ABI.  RHEL 8's base GCC 8
  # runtime stops at GLIBCXX_3.4.25, while the official RHEL 8 GCC Toolset 9
  # supplies that ABI.  Rebuild the exact Toolset source snapshot against the
  # completed glibc 2.28 toolchain instead of importing a prebuilt DSO.
  gccToolset9PatchNames = [
    "gcc9-i386-libgomp.patch"
    "gcc9-libgomp-omp_h-multilib.patch"
    "gcc9-libtool-no-rpath.patch"
    "gcc9-no-add-needed.patch"
    "gcc9-Wno-format-security.patch"
    "gcc9-fixes.patch"
    "gcc9-libstdc++-compat.patch"
  ];
  gccToolset9Patches = srpmFiles {
    pname = "gcc-toolset-9-downstream-patches";
    version = "9.2.1-2.3.el8";
    repository = "AppStream";
    srpm = "gcc-toolset-9-gcc-9.2.1-2.3.el8.src.rpm";
    hash = "sha256-tUYs03MxAEAAG8ZZbmI5E4blVVpz3pWUave0J2rm9Us=";
    files = gccToolset9PatchNames;
  };
  gccToolset9Sysroot = pkgs.runCommand "gcc-toolset-9-rhel8-sysroot" { } ''
    mkdir -p "$out/usr"
    ln -s ${toolchain.glibc.dev}/include "$out/usr/include"
    ln -s ${toolchain.glibc.out}/lib "$out/lib"
    ln -s ${toolchain.glibc.out}/lib "$out/lib64"
    ln -s ${toolchain.glibc.out}/lib "$out/usr/lib"
    ln -s ${toolchain.glibc.out}/lib "$out/usr/lib64"
  '';
  gccToolset9 = toolchain.stdenv.mkDerivation {
    pname = "gcc-toolset-9-rhel8-runtime-compiler";
    version = "9.2.1-2.3.el8";
    src = pristineSource {
      pname = "gcc-toolset-9-gcc";
      version = "9.2.1-2.3.el8";
      repository = "AppStream";
      srpm = "gcc-toolset-9-gcc-9.2.1-2.3.el8.src.rpm";
      hash = "sha256-tUYs03MxAEAAG8ZZbmI5E4blVVpz3pWUave0J2rm9Us=";
      archive = "gcc-9.2.1-20191120.tar.xz";
    };
    nativeBuildInputs = [
      toolchain.make
      pkgs.bison
      pkgs.flex
      pkgs.perl
      pkgs.which
    ];
    buildInputs = [
      toolchain.zlib
      toolchain.gmp
      toolchain.mpfr
      toolchain.libmpc
    ];
    hardeningDisable = [ "all" ];
    dontUpdateAutotoolsGnuConfigScripts = true;
    dontPatchShebangs = true;
    postPatch = pkgs.lib.concatMapStringsSep "\n" (patchName: ''
      patch -p0 < ${gccToolset9Patches}/${patchName}
    '') gccToolset9PatchNames;
    preConfigure = ''
      mkdir gcc-build
      cd gcc-build
    '';
    configureScript = "../configure";
    configureFlags = [
      "--prefix=/usr"
      "--libdir=/usr/lib64"
      "--libexecdir=/usr/libexec"
      "--enable-shared"
      "--enable-threads=posix"
      "--enable-languages=c,c++"
      "--disable-bootstrap"
      "--disable-multilib"
      "--disable-nls"
      "--disable-libmpx"
      "--disable-libsanitizer"
      "--enable-__cxa_atexit"
      "--enable-gnu-unique-object"
      "--enable-linker-build-id"
      "--with-gcc-major-version-only"
      "--with-linker-hash-style=gnu"
      "--enable-initfini-array"
      "--with-tune=generic"
      "--with-system-zlib"
      "--with-sysroot=${gccToolset9Sysroot}"
      "--with-build-sysroot=${gccToolset9Sysroot}"
      "--with-native-system-header-dir=/usr/include"
      "--with-gmp=${toolchain.gmp}/usr"
      "--with-mpfr=${toolchain.mpfr}/usr"
      "--with-mpc=${toolchain.libmpc}/usr"
      "--without-isl"
    ];
    enableParallelBuilding = true;
    buildFlags = [
      "all-gcc"
      "all-target-libgcc"
      "all-target-libstdc++-v3"
      "all-target-libgomp"
      "all-target-libatomic"
    ];
    installPhase = ''
      runHook preInstall
      for target in libgcc libstdc++-v3 libgomp libatomic; do
        ${toolchain.make}/bin/make "install-target-$target" DESTDIR="$out"
      done
      runHook postInstall
    '';
    passthru = {
      appliedDownstreamPatches = gccToolset9PatchNames;
      # gcc9-rh1574936.patch only asks Red Hat's downstream assembler to add
      # annobin coverage notes.  The source-built RHEL 8 binutils baseline does
      # not include that private option; omitting it has no ABI/runtime effect.
      omittedDownstreamPatchCount = 27;
      rhelBuild = "9.2.1-2.3.el8";
    };
  };
  gccToolset9Runtime =
    pkgs.runCommand "gcc-toolset-9-rhel8-runtime-libraries-9.2.1"
      {
        nativeBuildInputs = [
          pkgs.binutils
          pkgs.nukeReferences
          pkgs.patchelf
        ];
        allowedReferences = [ ];
      }
      ''
        mkdir -p "$out/lib"
        for soname in libstdc++.so.6 libatomic.so.1 libgomp.so.1; do
          library=
          while IFS= read -r candidate; do
            if test "$(patchelf --print-soname "$candidate" 2>/dev/null)" = "$soname"; then
              library=$candidate
              break
            fi
          done < <(find ${gccToolset9} -type f -name "$soname.*" -print)
          test -n "$library"
          filename=$(basename "$library")
          cp -a "$library" "$out/lib/$filename"
          chmod u+w "$out/lib/$filename"
          strip --strip-debug "$out/lib/$filename"
          # The build sysroot is only a link-time search aid.  The exported FHS
          # supplies every DT_NEEDED entry through ld.so.cache.
          patchelf --remove-rpath "$out/lib/$filename"
          test -z "$(patchelf --print-rpath "$out/lib/$filename")"
          nuke-refs "$out/lib/$filename"
          ln -s "$filename" "$out/lib/$soname"
        done
      '';
  gccToolset9Libgcc =
    pkgs.runCommand "libgcc-toolset-9-rhel8-runtime-9.2.1"
      {
        nativeBuildInputs = [
          pkgs.binutils
          pkgs.nukeReferences
          pkgs.patchelf
        ];
        allowedReferences = [ ];
      }
      ''
        mkdir -p "$out/lib"
        library=$(find ${gccToolset9} -type f -name libgcc_s.so.1 -print -quit)
        test -n "$library"
        cp -a "$library" "$out/lib/libgcc_s.so.1"
        chmod u+w "$out/lib/libgcc_s.so.1"
        strip --strip-debug "$out/lib/libgcc_s.so.1"
        patchelf --remove-rpath "$out/lib/libgcc_s.so.1"
        test -z "$(patchelf --print-rpath "$out/lib/libgcc_s.so.1")"
        nuke-refs "$out/lib/libgcc_s.so.1"
        ln -s libgcc_s.so.1 "$out/lib/libgcc_s.so"
      '';

  file = mkAutotoolsRuntime {
    pname = "file-rhel8-runtime";
    version = "5.33-24.el8";
    srpm = "file-5.33-24.el8.src.rpm";
    hash = "sha256:21f0990b2c4574423d198e216080e8d041137c43a53574e56f5f7198f371a5e1";
    archive = "file-5.33.tar.gz";
    buildInputs = [ toolchain.zlib ];
  };
  opensslRestoredSource = srpmFiles {
    pname = "openssl-source12";
    version = "1.1.1k-9.el8_7";
    repository = "BaseOS";
    srpm = "openssl-1.1.1k-9.el8_7.src.rpm";
    hash = "sha256-H5GQN+iIwz1w4jiBQy+KOamJw3XF4o7sx3c8ajLqFmU=";
    files = [ "ec_curve.c" ];
  };

  # OpenSSL is the first non-toolchain runtime dependency needed by the
  # legacy applications.  It is built by the bootstrapped GCC 8/glibc 2.28
  # stdenv, not taken from a historical nixpkgs snapshot.  The RHEL SRPM has
  # 50 downstream patches, including its FIPS policy and later CVE backports.
  # This definition restores Source12 but does not apply those 50 patches;
  # omittedDownstreamPatchCount records that distinction.
  openssl = toolchain.stdenv.mkDerivation {
    pname = "openssl-rhel8-runtime";
    version = "1.1.1k-9.el8_7";

    src = pristineSource {
      pname = "openssl";
      version = "1.1.1k-9.el8_7";
      repository = "BaseOS";
      srpm = "openssl-1.1.1k-9.el8_7.src.rpm";
      hash = "sha256-H5GQN+iIwz1w4jiBQy+KOamJw3XF4o7sx3c8ajLqFmU=";
      archive = "openssl-1.1.1k-hobbled.tar.xz";
    };

    nativeBuildInputs = [
      toolchain.make
      pkgs.perl
    ];
    buildInputs = [ toolchain.zlib ];

    patches = [ ];
    # The shipped "hobbled" archive contains a deliberately empty
    # crypto/ec/ec_curve.c.  RHEL's %prep restores the original file from
    # Source12 in the same SRPM before applying patches.  Reproduce only that
    # source restoration; this is not a downstream patch.
    postPatch = ''
      cp ${opensslRestoredSource}/ec_curve.c crypto/ec/ec_curve.c
    '';
    hardeningDisable = oldGccHardeningDisable;

    configurePhase = ''
      runHook preConfigure
      perl ./Configure \
        linux-x86_64 \
        --prefix=/usr \
        --openssldir=/etc/pki/tls \
        --libdir=lib64 \
        enable-ec_nistp_64_gcc_128 \
        zlib \
        enable-camellia \
        enable-seed \
        enable-rfc3779 \
        enable-cms \
        enable-weak-ssl-ciphers \
        no-mdc2 \
        no-ec2m \
        no-sm2 \
        no-sm4 \
        no-sctp \
        no-tests \
        shared
      runHook postConfigure
    '';

    buildPhase = ''
      runHook preBuild
      ${toolchain.make}/bin/make -j"$NIX_BUILD_CORES" all
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      ${toolchain.make}/bin/make install_sw DESTDIR="$out"
      # c_rehash is a Perl administration helper, not an installer runtime
      # dependency.  Removing it keeps current build-host Perl out of the
      # target closure.
      rm -f "$out/usr/bin/c_rehash"
      runHook postInstall
    '';

    doCheck = false;
    enableParallelBuilding = true;
    passthru = {
      appliedDownstreamPatches = [ ];
      omittedDownstreamPatchCount = 50;
      rhelBuild = "1.1.1k-9.el8_7";
    };
  };

  rpmDatabaseEntries = [
    {
      name = "glibc";
      epoch = "0";
      version = "2.28";
      release = "225.el8_8.6";
      arch = "x86_64";
      source = toolchain.glibc.out;
    }
    {
      name = "elfutils-libelf";
      epoch = "0";
      version = "0.188";
      release = "3.el8";
      arch = "x86_64";
      source = elfutilsLibelf;
    }
    {
      name = "ksh";
      epoch = "0";
      version = "20120801";
      release = "257.el8";
      arch = "x86_64";
      source = ksh;
    }
    {
      name = "libpng12";
      epoch = "0";
      version = "1.2.57";
      release = "5.el8";
      arch = "x86_64";
      source = libpng12;
    }
    {
      name = "NetworkManager-config-server";
      epoch = "1";
      version = "1.40.16";
      release = "4.el8_8";
      arch = "noarch";
      source = networkManagerConfigServer;
    }
    {
      name = "xterm";
      epoch = "0";
      version = "331";
      release = "1.el8_3.2";
      arch = "x86_64";
      source = xterm;
    }
  ]
  ++ pkgs.lib.optionals (i686 != null) [
    {
      name = "glibc";
      epoch = "0";
      version = "2.28";
      release = "225.el8_8.6";
      arch = "i686";
      source = i686.glibc.out;
    }
  ]
  ++ extraRpmDatabaseEntries;
  rpmDatabase = pkgs.writeText "rhel8-source-built-packages.tsv" (
    pkgs.lib.concatMapStringsSep "\n" (
      entry: "${entry.name}\t${entry.epoch}\t${entry.version}\t${entry.release}\t${entry.arch}"
    ) rpmDatabaseEntries
    + "\n"
  );
  basePackages = [
    toolchain.glibc.out
    toolchain.glibc.bin
    toolchain.glibc.getent
    gccToolset9Runtime
    gccToolset9Libgcc
    toolchain.zlib
    bash
    bindHost
    bzip2
    coreutils
    elfutilsLibelf
    file
    findutils
    gawk
    gnugrep
    gnused
    gnutar
    gzip
    hostname
    iputils
    ksh
    libcap
    libICE
    libSM
    libX11
    libXau
    libXaw
    libXdmcp
    libXext
    libXmu
    libXpm
    libXt
    libxcb
    libpng12
    libpcap
    libxcrypt
    lsof
    networkManagerConfigServer
    ncurses
    netSnmp
    openssl
    procps
    regina
    rdmaCore
    tcsh
    tcpdump
    toolchain.gmp
    toolchain.mpfr
    unzip
    which
    xterm
    xxd
    xz
  ]
  ++ extraRuntimePackages;
  base = pkgs.buildEnv {
    name = "rhel8-runtime-base";
    paths = basePackages;
    pathsToLink = [
      "/bin"
      "/include"
      "/lib"
      "/lib64"
      "/libexec"
      "/share"
      "/usr"
    ];
  };
  rootfs =
    pkgs.runCommand "rhel8-runtime-rootfs"
      {
        nativeBuildInputs = [
          pkgs.binutils
          pkgs.nukeReferences
          pkgs.patchelf
          pkgs.perl
        ];
        allowedReferences = [ ];
      }
      ''
        mkdir -p \
          "$out/dev" \
          "$out/etc/pki/tls/certs" \
          "$out/etc/ssl/certs" \
          "$out/home" \
          "$out/nix" \
          "$out/opt" \
          "$out/proc" \
          "$out/run" \
          "$out/sys" \
          "$out/tmp" \
          "$out/usr" \
          "$out/var/tmp" \
          "$out/work"

        # Materialize the runtime union.  The resulting FHS is independently
        # self-contained and does not need its source Nix closures mounted.
        mkdir -p \
          "$out/usr/bin" \
          "$out/usr/lib" \
          "$out/usr/lib64" \
          "$out/usr/libexec" \
          "$out/usr/share"
        test ! -d ${base}/bin || cp -aL ${base}/bin/. "$out/usr/bin/"
        test ! -d ${base}/lib || cp -aL ${base}/lib/. "$out/usr/lib64/"
        test ! -d ${base}/share || cp -aL ${base}/share/. "$out/usr/share/"
        test ! -d ${base}/libexec || cp -aL ${base}/libexec/. "$out/usr/libexec/"
        chmod -R u+w "$out/usr"
        if test -d ${base}/usr; then
          cp -aL ${base}/usr/. "$out/usr/"
          chmod -R u+w "$out/usr"
        fi
        # Packages staged under /usr may also install configuration there.
        if test -d "$out/usr/etc"; then
          cp -a "$out/usr/etc/." "$out/etc/"
        fi
        install -Dm0444 ${pkgs.iana-etc}/etc/protocols "$out/etc/protocols"
        ${pkgs.lib.optionalString (i686 != null) ''
          cp -aL ${i686.libraries}/lib/. "$out/usr/lib/"
        ''}

        # Nix's build-time stdenv records store interpreters and RUNPATHs.  Every
        # target library is now present in the standard FHS directories, so make
        # those ELF contracts conventional before the hierarchy is exported.
        chmod -R u+w "$out/usr"
        while IFS= read -r -d $'\0' object; do
          if ! readelf -h "$object" >/dev/null 2>&1; then
            continue
          fi
          if ! patchelf --print-rpath "$object" >/dev/null 2>&1; then
            continue
          fi
          interpreter=$(patchelf --print-interpreter "$object" 2>/dev/null || true)
          if [[ -n "$interpreter" ]]; then
            case "$(basename "$interpreter")" in
              ld-linux.so.2) target_interpreter=/lib/ld-linux.so.2 ;;
              ld-linux-x86-64.so.2|ld-*.so) target_interpreter=/lib64/ld-linux-x86-64.so.2 ;;
              *)
                echo "unsupported ELF interpreter $interpreter in $object" >&2
                exit 1
                ;;
            esac
            patchelf --set-interpreter "$target_interpreter" "$object"
          fi
          runtime_path=$(patchelf --print-rpath "$object")
          # glibc gconv modules deliberately resolve their small helper DSOs from
          # the same FHS directory.  Preserve that relocatable contract, while
          # removing every absolute or otherwise package-specific build path.
          if [[ -n "$runtime_path" && "$runtime_path" != '$ORIGIN' ]]; then
            patchelf --remove-rpath "$object"
          fi
        done < <(find "$out/usr" -type f -print0)

        # glibc generates these diagnostic scripts with its Nix build prefix.
        # They are not ELF, so patchelf cannot normalize them and blindly
        # replacing their store hashes would leave syntactically valid but dead
        # paths.  Rewrite every active runtime location before references are
        # scrubbed from the exported hierarchy.
        substituteInPlace "$out/usr/bin/ldd" \
          --replace-fail \
            'TEXTDOMAINDIR=${toolchain.glibc.out}/share/locale' \
            'TEXTDOMAINDIR=/usr/share/locale' \
          --replace-fail \
            'RTLDLIST="${toolchain.glibc.out}/lib/ld-linux.so.2 ${toolchain.glibc.out}/lib64/ld-linux-x86-64.so.2 ${toolchain.glibc.out}/libx32/ld-linux-x32.so.2"' \
            'RTLDLIST="/lib/ld-linux.so.2 /lib64/ld-linux-x86-64.so.2"'
        if grep -F -q 'TZDIR=${toolchain.glibc.out}/share/zoneinfo' "$out/usr/bin/tzselect"; then
          substituteInPlace "$out/usr/bin/tzselect" \
            --replace-fail \
              'TZDIR=${toolchain.glibc.out}/share/zoneinfo' \
              'TZDIR=/usr/share/zoneinfo'
        else
          # Newer Nixpkgs splits tzselect into glibc's bin output and rewrites
          # this path before the RHEL rootfs is assembled.
          grep -F -q 'TZDIR=/usr/share/zoneinfo' "$out/usr/bin/tzselect"
        fi
        substituteInPlace "$out/usr/bin/catchsegv" \
          --replace-fail \
            '${toolchain.glibc.out}/\$LIB/libSegFault.so' \
            '/usr/\$LIB/libSegFault.so'
        substituteInPlace "$out/usr/bin/xtrace" \
          --replace-fail \
            '${toolchain.glibc.out}/\$LIB/libpcprofile.so' \
            '/usr/\$LIB/libpcprofile.so' \
          --replace-fail \
            '${toolchain.glibc.bin}/bin/pcprofiledump' \
            '/usr/bin/pcprofiledump'
        substituteInPlace "$out/usr/bin/sotruss" \
          --replace-fail \
            'TEXTDOMAINDIR=${toolchain.glibc.out}/share/locale' \
            'TEXTDOMAINDIR=/usr/share/locale' \
          --replace-fail \
            '${toolchain.glibc.out}/$LIB/audit/sotruss-lib.so' \
            '/usr/$LIB/audit/sotruss-lib.so'

        ln -s usr/bin "$out/bin"
        ln -s usr/sbin "$out/sbin"
        ln -s usr/lib "$out/lib"
        ln -s usr/lib64 "$out/lib64"

        printf '%s\n' \
          'root:x:0:0:root:/root:/bin/bash' \
          'nixbld:x:30000:30000:Nix build user:/build:/bin/bash' \
          > "$out/etc/passwd"
        printf '%s\n' \
          'root:x:0:' \
          'nixbld:x:30000:' \
          > "$out/etc/group"
        printf '%s\n' \
          'passwd: files' \
          'group: files' \
          'hosts: files dns' \
          > "$out/etc/nsswitch.conf"
        printf '%s\n' '/lib64' '/usr/lib64' '/lib' '/usr/lib' > "$out/etc/ld.so.conf"
        # The bootstrapped loader was compiled by Nix, but the exported runtime
        # must resolve only conventional FHS paths.  A target-root cache also
        # covers unmodified executables whose own RUNPATH is empty.
        ${toolchain.glibc.bin}/bin/ldconfig -r "$out"
        ld_cache="$(${toolchain.glibc.bin}/bin/ldconfig -p -C "$out/etc/ld.so.cache")"
        for soname in libstdc++.so.6 libgcc_s.so.1 libgomp.so.1 libatomic.so.1; do
          printf '%s\n' "$ld_cache" \
            | grep -F "$soname (libc6,x86-64) => /lib64/$soname" >/dev/null
          ${pkgs.lib.optionalString (i686 != null) ''
            printf '%s\n' "$ld_cache" \
              | grep -F "$soname (libc6) => /lib/$soname" >/dev/null
          ''}
        done
        # The runtime promises the GLIBCXX_3.4.26 symbol version.  Keep this
        # as a construction-time ABI contract so a future base-GCC fallback or
        # Toolset regression cannot produce a rootfs that only fails at launch.
        grep -a -F 'GLIBCXX_3.4.26' "$out/usr/lib64/libstdc++.so.6" >/dev/null
        ln -s /proc/mounts "$out/etc/mtab"

        # Supply fallback files for configurations absent from the surrounding
        # filesystem. The launcher projects available host configuration.
        touch \
          "$out/etc/hostname" \
          "$out/etc/hosts" \
          "$out/etc/machine-id" \
          "$out/etc/resolv.conf" \
          "$out/etc/pki/tls/cert.pem" \
          "$out/etc/pki/tls/certs/ca-bundle.crt" \
          "$out/etc/ssl/certs/ca-bundle.crt" \
          "$out/etc/ssl/certs/ca-certificates.crt"

        printf '%s\n' \
          'NAME="Red Hat Enterprise Linux"' \
          'ID="rhel"' \
          'ID_LIKE="fedora"' \
          'VERSION_ID="8.8"' \
          'PRETTY_NAME="Red Hat Enterprise Linux 8.8 (Ootpa)"' \
          > "$out/etc/os-release"
        printf '%s\n' 'Red Hat Enterprise Linux release 8.8 (Ootpa)' \
          > "$out/etc/redhat-release"
        ln -s redhat-release "$out/etc/system-release"

        # Development metadata is neither required by installers nor useful in a
        # workload image.  Removing it also eliminates linker scripts and libtool
        # files whose build-time paths intentionally refer to the Nix toolchain.
        rm -rf \
          "$out/usr/include" \
          "$out/usr/lib/pkgconfig" \
          "$out/usr/lib64/pkgconfig" \
          "$out/usr/share/aclocal" \
          "$out/usr/share/doc" \
          "$out/usr/share/info" \
          "$out/usr/share/man"
        find "$out/usr/lib" "$out/usr/lib64" \
          -type f \( -name '*.a' -o -name '*.la' -o -name '*.o' \) -delete
        # Unversioned non-ELF .so files are development linker scripts.  They are
        # never loaded by DT_NEEDED and may retain the build sysroot prefix.
        while IFS= read -r -d $'\0' linker_script; do
          if ! readelf -h "$linker_script" >/dev/null 2>&1; then
            rm -f "$linker_script"
          fi
        done < <(find "$out/usr/lib" "$out/usr/lib64" -type f -name '*.so' -print0)

        # Fail at rootfs construction rather than at workload time when a source-
        # built program forgot one of its shared-library inputs.  Runtime lookup is
        # intentionally limited to conventional FHS directories.
        missing_needed=0
        while IFS= read -r -d $'\0' object; do
          if ! readelf -h "$object" >/dev/null 2>&1; then
            continue
          fi
          elf_class=$(readelf -h "$object" | sed -n 's/^ *Class: *//p')
          case "$elf_class" in
            ELF64) runtime_library_directory="$out/usr/lib64" ;;
            ELF32) runtime_library_directory="$out/usr/lib" ;;
            *)
              echo "unsupported ELF class $elf_class for ''${object#$out}" >&2
              exit 1
              ;;
          esac
          while IFS= read -r needed; do
            test -z "$needed" && continue
            object_runtime_path=$(patchelf --print-rpath "$object" 2>/dev/null || true)
            if [[ ! -e "$runtime_library_directory/$needed" \
              && !( "$object_runtime_path" == '$ORIGIN' \
                && -e "$(dirname "$object")/$needed" ) ]]; then
              echo "missing DT_NEEDED $needed for ''${object#$out}" >&2
              missing_needed=1
            fi
          done < <(patchelf --print-needed "$object" 2>/dev/null || true)
        done < <(find "$out/usr" -type f -print0)
        test "$missing_needed" = 0

        # All paths with runtime semantics have now been normalized to the FHS.
        # Remove build-only DWARF and rewrite any remaining fixed-width ELF
        # build prefixes to their exported FHS directory.  Padding with '/'
        # preserves every section offset while still resolving to the same FHS
        # path.  nuke-refs then clears bare hashes that do not form a path.
        # Neither an ELF nor any other file may retain the /nix/store spelling.
        invalid_non_elf_reference=0
        while IFS= read -r -d $'\0' file; do
          if readelf -h "$file" >/dev/null 2>&1; then
            strip --strip-debug "$file"
            elf_class=$(readelf -h "$file" | sed -n 's/^ *Class: *//p')
            case "$elf_class" in
              ELF64) fhs_libdir=/usr/lib64 ;;
              ELF32) fhs_libdir=/usr/lib ;;
              *)
                echo "unsupported ELF class $elf_class for ''${file#$out}" >&2
                exit 1
                ;;
            esac
            FHS_LIBDIR="$fhs_libdir" perl -0pi -e '
              use strict;
              use warnings;

              sub padded_fhs_path {
                my ($old, $suffix) = @_;
                my $new =
                  $suffix eq "usr/lib64" || $suffix eq "lib64" ? "/usr/lib64" :
                  $suffix eq "usr/lib" ? "/usr/lib" :
                  $suffix eq "lib" ? $ENV{"FHS_LIBDIR"} :
                  $suffix eq "libexec" ? "/usr/libexec" :
                  $suffix eq "share" ? "/usr/share" :
                  $suffix eq "include" ? "/usr/include" :
                  die "unhandled store-path suffix: $suffix";
                die "FHS replacement is longer than build path"
                  if length($new) > length($old);
                return $new . ("/" x (length($old) - length($new)));
              }

              s{(/nix/store/[0-9a-z]{32}-[^/\x00:\n]+)/(usr/lib64|lib64|usr/lib|lib|libexec|share|include)}
               {padded_fhs_path($&, $2)}gex;
            ' "$file"
            nuke-refs "$file"
            if grep -a -F -q /nix/store/ "$file"; then
              echo "ELF build path was not converted to FHS: ''${file#$out}" >&2
              exit 1
            fi
          elif grep -a -F -q /nix/store/ "$file"; then
            echo "non-ELF runtime path was not converted to FHS: ''${file#$out}" >&2
            invalid_non_elf_reference=1
          fi
        done < <(find "$out" -type f -print0)
        test "$invalid_non_elf_reference" = 0

        # Exercise Regina's actual addon loading contract after all FHS path
        # and reference normalization.  This catches missing direct DT_NEEDED
        # entries in libregutil (for example ncurses/tgoto) at build time.
        regina_report="$(${pkgs.coreutils}/bin/env \
          LD_LIBRARY_PATH="$out/usr/lib64" \
          "$out/lib64/ld-linux-x86-64.so.2" \
          "$out/usr/bin/regina" \
          ${reginaSysLoadFuncsFixture})"
        printf '%s\n' "$regina_report"
        grep -Fx 'regina-sysloadfuncs=pass' <<<"$regina_report" >/dev/null

        # Verify the procps batch-mode output layout. Exercise
        # that non-interactive path inside the completed FHS runtime so a
        # missing command or ncurses/libprocps edge cannot reach deployment.
        top_report="$(${pkgs.coreutils}/bin/env \
          LC_ALL=C \
          TERM=dumb \
          TERMINFO="$out/usr/share/terminfo" \
          LD_LIBRARY_PATH="$out/usr/lib64:$out/usr/lib" \
          "$out/lib64/ld-linux-x86-64.so.2" \
          "$out/usr/bin/top" -b -n 1)"
        printf '%s\n' "$top_report" | ${pkgs.gawk}/bin/awk '
          /^ *PID / {
            found = 1
            if ($9 != "%CPU") exit 1
          }
          END { if (!found) exit 1 }
        '
        for procps_command in free pgrep pkill pmap ps top uptime; do
          test -x "$out/usr/bin/$procps_command"
        done
        test -x "$out/usr/bin/lsof"
        test -x "$out/usr/sbin/ping6"
        printf '%s\n' 'procps-top-rhel-layout=pass'
      '';

in
{
  inherit
    base
    basePackages
    bash
    bindHost
    bzip2
    coreutils
    elfutilsLibelf
    file
    findutils
    gawk
    gnugrep
    gnused
    gnutar
    gzip
    hostname
    iputils
    ksh
    libcap
    libICE
    libSM
    libX11
    libXau
    libXaw
    libXdmcp
    libXext
    libXmu
    libXpm
    libXt
    libxcb
    libpcap
    libxcrypt
    ncurses
    netSnmp
    openssl
    procps
    regina
    rdmaCore
    rpmDatabase
    rpmDatabaseEntries
    tcsh
    tcpdump
    rootfs
    unzip
    which
    xterm
    xxd
    xz
    ;
  i686Libraries = if i686 == null then null else i686.libraries;
}
