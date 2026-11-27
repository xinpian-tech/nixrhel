{
  pkgs,
}:

let
  inherit (import ./rhel8-source.nix { inherit pkgs; }) fetchSrpm;
in
{
  pname,
  version,
  repository,
  srpm,
  hash,
  files,
}:

# This helper can expose audited source or patch files, never an installed RPM
# payload.  fetchSrpm enforces the source-only rule at evaluation time.
pkgs.runCommand "${pname}-${version}-audited-srpm-files"
  {
    sourceRpm = fetchSrpm { inherit repository srpm hash; };
    nativeBuildInputs = [
      pkgs.buildPackages.rpm
      pkgs.buildPackages.cpio
    ];
  }
  ''
    mkdir extracted
    cd extracted
    rpm2cpio "$sourceRpm" | cpio --extract --make-directories --quiet
    for requestedFile in ${pkgs.lib.escapeShellArgs files}; do
      if [[ ! -f "$requestedFile" ]]; then
        echo "missing audited file $requestedFile in ${srpm}" >&2
        exit 1
      fi
      install -Dm644 "$requestedFile" "$out/$requestedFile"
    done
  ''
