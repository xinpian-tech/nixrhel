{
  pkgs,
}:

{
  pname,
  version,
  repository,
  srpm,
  hash,
  files,
}:

# This helper can expose audited source or patch files, never an installed RPM
# payload.  Keep the source-only rule evaluable instead of relying on naming
# discipline at each call site.
assert pkgs.lib.assertMsg (pkgs.lib.hasSuffix ".src.rpm" srpm)
  "rhel8-srpm-files.nix accepts source RPMs only: ${srpm}";
pkgs.runCommand "${pname}-${version}-audited-srpm-files"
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
    ];
  }
  ''
    mkdir extracted "$out"
    cd extracted
    rpm2cpio "$sourceRpm" | cpio --extract --make-directories --quiet
    for requestedFile in ${pkgs.lib.escapeShellArgs files}; do
      if [[ ! -f "$requestedFile" ]]; then
        echo "missing audited file $requestedFile in ${srpm}" >&2
        exit 1
      fi
      cp "$requestedFile" "$out/$requestedFile"
    done
  ''
