{
  pkgs,
  stdenv ? pkgs.stdenv,
  libgcc ? (pkgs.stdenv.cc.cc.libgcc or null),
  # GNU make 4.4 loops forever in glibc 2.28's stdio-common subdirectory.
  # glibc only needs make as a build tool, so use the nixpkgs 4.2 release.
  buildMake ? pkgs.buildPackages.gnumake42,
  linuxHeaders ? import ./rhel8-linux-headers.nix { inherit pkgs; },
  buildCC ? null,
  enableCet ? true,
  disableX86UsedNote ? false,
}:

let
  inherit (import ./rhel8-source.nix { inherit pkgs; }) fetchSrpm;
  quietBison = pkgs.buildPackages.writeShellScriptBin "bison" ''
    # glibc invokes Bison in yacc mode, which re-enables -Wyacc when -y is
    # later on the command line.  Put the diagnostic selection last.
    exec ${pkgs.buildPackages.bison}/bin/bison "$@" --warnings=none
  '';
  # Use the current nixpkgs glibc derivation as the Nix integration
  # skeleton (outputs, out-of-tree build, compiler wrapper interaction and
  # locale installation), but build the unmodified RHEL 8 upstream source.
  # The stdenv is injectable so the same expression is used twice: first
  # with the current nixos-unstable toolchain, then with the bootstrapped
  # RHEL 8 GCC.  No historical nixpkgs revision is involved.
  nixGlibc = pkgs.glibc.override {
    inherit stdenv libgcc linuxHeaders;
    withLinuxHeaders = true;
  };
  architectureCflags =
    if stdenv.hostPlatform.isx86_64 then
      "-march=x86-64 -mtune=generic"
    else if stdenv.hostPlatform.isx86_32 then
      "-march=i686 -mtune=generic -mfpmath=sse -msse2 -mstackrealign"
    else
      throw "the RHEL 8 runtime only supports x86_64 and i686";
in
nixGlibc.overrideAttrs (
  previousAttrs:
  let
    upstreamPostInstall = previousAttrs.postInstall or "";
    upstreamLocaleInstall = ''
      echo SUPPORTED-LOCALES=C.UTF-8/UTF-8 > ../localedata/SUPPORTED
      # Don't install C.utf-8 into the archive, but into $out/lib/locale: on non-NixOS
      # systems with an empty /usr/lib/locale/locale-archive, glibc would fall back to
      # $libdir/locale/C.utf-8 instead of the locale archive of pkgs.glibc. See also #347965.
      make -j''${NIX_BUILD_CORES:-1} localedata/install-locale-files
    '';
  in
  # Fail evaluation when nixpkgs changes its C.UTF-8 hook instead of silently
  # leaving a locale step that glibc 2.28 cannot satisfy.
  assert pkgs.lib.assertMsg (pkgs.lib.hasInfix "SUPPORTED-LOCALES=C.UTF-8/UTF-8" upstreamPostInstall)
    "rhel8-glibc.nix: nixpkgs glibc postInstall no longer installs C.UTF-8; review the override";
  assert pkgs.lib.assertMsg (pkgs.lib.hasInfix upstreamLocaleInstall upstreamPostInstall)
    "rhel8-glibc.nix: nixpkgs glibc C.UTF-8 install hook changed; update upstreamLocaleInstall";
  {
    pname = "glibc-rhel8";
    version = "2.28-225.el8_8.6";

    # The SRPM is the authoritative RHEL 8.8 source container.  It provides
    # glibc-2.28.tar.xz, the original spec and 837 downstream patches.  The
    # patches are retained in the fixed input for auditability, but none are
    # applied below.
    src = fetchSrpm {
      repository = "BaseOS";
      srpm = "glibc-2.28-225.el8_8.6.src.rpm";
      hash = "sha256-aZ6bl8Rdrz2rtqOgwyeVl2freXsS+vvUqA7hUMWM3N4=";
    };

    # quietBison must precede the inherited inputs: nixpkgs' glibc already
    # brings an unwrapped bison, and the first PATH entry wins.
    nativeBuildInputs = [
      quietBison
      buildMake
    ]
    ++ (previousAttrs.nativeBuildInputs or [ ])
    ++ [
      pkgs.buildPackages.rpm
      pkgs.buildPackages.cpio
      pkgs.buildPackages.xz
      pkgs.buildPackages.texinfo
    ];

    BISON = "${quietBison}/bin/bison";

    # nixpkgs' glibc is itself part of the normal stdenv bootstrap and thus
    # injects buildPackages.stdenv.cc here.  Once we have crossed into the
    # RHEL8 enclave that would put current GCC ahead of the selected stage
    # compiler in PATH.  Preserve the original compiler for the initial
    # current-nixpkgs bootstrap, then explicitly bind later stages to their
    # enclave wrapper so glibcStage1 is genuinely compiled by GCC 8.5 rather
    # than merely linked against its runtime.
    depsBuildBuild = if buildCC == null then (previousAttrs.depsBuildBuild or [ ]) else [ buildCC ];

    # The current cc-wrapper enables hardening switches introduced after GCC
    # 8.5.  Keep the RHEL-supported stack-clash/stack-protector/CET options,
    # but do not pass newer compiler-only spellings into enclave stages.
    hardeningDisable =
      (previousAttrs.hardeningDisable or [ ])
      ++ pkgs.lib.optionals (buildCC != null) [
        "strictflexarrays1"
        "zerocallusedregs"
      ];

    unpackPhase = ''
      runHook preUnpack
      rpm2cpio "$src" | cpio --extract --make-directories
      tar --extract --file glibc-2.28.tar.xz
      sourceRoot=glibc-2.28
      runHook postUnpack
    '';

    # Do not inherit the current nixpkgs stable-branch, security, NixOS
    # behaviour or DT_HASH patches.  Do not apply the SRPM downstream patch
    # series either.  Build failures must be demonstrated before adding a
    # narrowly scoped compiler-compatibility patch here.
    patches = [ ];
    postPatch = "";
    dontUpdateAutotoolsGnuConfigScripts = true;

    # Derived from the RHEL 8 spec, omitting RPM/systemtap integration and
    # distribution-only features.  Kernel 3.2 and the hardening/ABI switches
    # are part of the supported RHEL 8 userspace contract.
    configureFlags = [
      "-C"
      "--enable-add-ons"
      "--sysconfdir=/etc"
      "--with-headers=${linuxHeaders}/include"
      "--enable-kernel=3.2"
      "--enable-bind-now"
      "--enable-stack-protector=strong"
      "--enable-tunables"
    ]
    ++ pkgs.lib.optionals enableCet [ "--enable-cet" ]
    ++ [
      "--disable-werror"
      "--disable-profile"
      "--disable-crypt"
    ];

    env = (previousAttrs.env or { }) // {
      CFLAGS = "-O2 -g -fasynchronous-unwind-tables -fstack-clash-protection ${architectureCflags}${pkgs.lib.optionalString disableX86UsedNote " -Wa,-mx86-used-note=no"}";
      NIX_CFLAGS_COMPILE =
        (previousAttrs.env.NIX_CFLAGS_COMPILE or "")
        + pkgs.lib.optionalString disableX86UsedNote " -Wa,-mx86-used-note=no";
    };

    # Current gas automatically emits ISA-used notes even when glibc's CET
    # feature is disabled.  RHEL binutils 2.30 cannot decode those newer note
    # encodings.  This switch is used only for the temporary current-toolchain
    # libc; staged/final RHEL builds retain their native property notes.
    # glibc 2.28 has the built-in C locale but not the later C.UTF-8 source.
    # Do not take RHEL's C.UTF-8 source patch merely to satisfy the current
    # nixpkgs post-install hook; retain the remaining Nix output cleanup.
    postInstall = pkgs.lib.replaceStrings [ upstreamLocaleInstall ] [ "" ] upstreamPostInstall;

    passthru = (previousAttrs.passthru or { }) // {
      version = "2.28";
      minorRelease = "2.28";
      rhelRelease = "8.8";
      rhelBuild = "2.28-225.el8_8.6";
      appliedDownstreamPatches = [ ];
      downstreamPatchCount = 837;
      inherit linuxHeaders;
    };
  }
)
