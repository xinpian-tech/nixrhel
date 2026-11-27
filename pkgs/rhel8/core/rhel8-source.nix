{
  pkgs,
}:

let
  inherit (pkgs) lib;

  # Source RPMs are permitted only as immutable source containers.  Rejecting
  # every other RPM name here makes it impossible for a binary RPM to enter a
  # target package through any of the source helpers.  Every SRPM comes from
  # the frozen Rocky 8.8 vault tree.
  fetchSrpm =
    {
      repository,
      srpm,
      hash,
    }:
    assert lib.assertMsg (lib.hasSuffix ".src.rpm" srpm)
      "RHEL 8 source helpers accept source RPMs only: ${srpm}";
    pkgs.fetchurl {
      url = "https://dl.rockylinux.org/vault/rocky/8.8/${repository}/source/tree/Packages/${
        lib.toLower (builtins.substring 0 1 srpm)
      }/${srpm}";
      inherit hash;
    };
in
{
  inherit fetchSrpm;

  # Extract the single pristine release archive from a source RPM.  The
  # archive is then compiled by the selected Nix stdenv; no RPM payload is
  # installed.
  __functor =
    _self:
    {
      pname,
      version,
      repository,
      srpm,
      hash,
      archive,
    }:
    pkgs.runCommand "${pname}-${version}-pristine-source"
      {
        sourceRpm = fetchSrpm { inherit repository srpm hash; };
        nativeBuildInputs = [
          pkgs.buildPackages.rpm
          pkgs.buildPackages.cpio
          pkgs.buildPackages.gnutar
          pkgs.buildPackages.gzip
          pkgs.buildPackages.bzip2
          pkgs.buildPackages.xz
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
      '';
}
