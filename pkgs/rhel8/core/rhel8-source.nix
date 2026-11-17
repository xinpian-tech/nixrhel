{
  pkgs,
}:

{
  pname,
  version,
  repository,
  srpm,
  hash,
  archive,
}:

# Source RPMs are permitted only as immutable source containers.  Rejecting
# every other RPM name here makes it impossible for a binary RPM to enter a
# target package through this helper.  The extracted release archive is then
# compiled by the selected Nix stdenv; no RPM payload is installed.
assert pkgs.lib.assertMsg (pkgs.lib.hasSuffix ".src.rpm" srpm)
  "rhel8-source.nix accepts source RPMs only: ${srpm}";
pkgs.runCommand "${pname}-${version}-pristine-source"
  {
    sourceRpm = pkgs.fetchurl {
      url = "https://dl.rockylinux.org/vault/rocky/8.8/${repository}/source/tree/Packages/${
        pkgs.lib.toLower (builtins.substring 0 1 srpm)
      }/${srpm}";
      inherit hash;
    };
    nativeBuildInputs = [
      pkgs.rpm
      pkgs.cpio
      pkgs.gnutar
      pkgs.gzip
      pkgs.bzip2
      pkgs.xz
    ];
  }
  ''
    mkdir extracted
    cd extracted
    rpm2cpio "$sourceRpm" | cpio --extract --make-directories --quiet

    shopt -s nullglob
    candidates=( ${archive} )
    if (( ''${#candidates[@]} != 1 )); then
      echo "expected one pristine archive matching ${archive} in ${srpm}" >&2
      printf 'candidate: %s\n' "''${candidates[@]}" >&2
      exit 1
    fi

    mkdir "$out"
    tar --extract --file "''${candidates[0]}" --strip-components=1 --directory "$out"
  ''
