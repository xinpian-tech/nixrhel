{ pkgs }:

# Keep the current nixpkgs kernel-header builder and replace only its fixed
# source input.  Linux 4.18 is the RHEL 8 UAPI baseline; using the pristine
# upstream release avoids importing either an old nixpkgs or RHEL's large
# downstream kernel patch stack into the userspace bootstrap.
let
  headers = pkgs.makeLinuxHeaders {
    version = "4.18";
    src = pkgs.fetchurl {
      urls = [
        "https://mirrors.edge.kernel.org/pub/linux/kernel/v4.x/linux-4.18.tar.xz"
        "https://cdn.kernel.org/pub/linux/kernel/v4.x/linux-4.18.tar.xz"
      ];
      hash = "sha256-Gdi89J71MM1ONkpFtKIvpwcUtwNJyBAOcwhIjibx6vE=";
    };
    patches = [ ];
    passthru = {
      rhelMajor = "8";
      uapiBaseline = "4.18";
      appliedDownstreamPatches = [ ];
    };
  };
in
# Modern kernel releases carry generated parser files.  Linux 4.18 still
# generates them while installing headers, so add the two current nixpkgs
# build tools without altering the old source.
headers.overrideAttrs (previousAttrs: {
  nativeBuildInputs = (previousAttrs.nativeBuildInputs or [ ]) ++ [
    pkgs.buildPackages.bison
    pkgs.buildPackages.flex
  ];
  enableParallelBuilding = true;
  # `make headers` is the current-kernel fast path used by nixpkgs 2026,
  # but it did not exist in 4.18.  Use that release's public install target
  # and retain the same header-only output layout as current nixpkgs.
  buildPhase = ''
    runHook preBuild
    local flagsArray=()
    concatTo flagsArray makeFlags
    make -j"$NIX_BUILD_CORES" mrproper "''${flagsArray[@]}"
    make -j"$NIX_BUILD_CORES" headers_install \
      INSTALL_HDR_PATH="$PWD/exported" "''${flagsArray[@]}"
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -r exported/include "$out/include"
    find "$out" -type f ! -name '*.h' -delete
    mkdir -p "$out/include/config"
    echo "4.18-default" > "$out/include/config/kernel.release"
    runHook postInstall
  '';
})
