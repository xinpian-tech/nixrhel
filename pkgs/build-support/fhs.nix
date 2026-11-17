{ pkgs }:

{
  name ? "nixrhel",
  runtimeRootfs,
  program ? null,
  argv ? [ ],
  environment ? { },
  extraPaths ? [ ],
  mounts ? [ ],
  # RHEL 8.10 kernel identity; null disables the entire uname replacement.
  kernelRelease ? "4.18.0-553.164.1.el8_10.x86_64",
  kernelVersion ? "#1 SMP Thu Sep 17 15:32:12 UTC 2026",
  xvfb ? false,
  xvfbArgs ? "-screen 0 1280x1024x24",
}:

let
  inherit (pkgs) lib;
  softwarePaths = [
    "/usr"
    "/bin"
    "/sbin"
    "/lib"
    "/lib64"
  ];
  runtimeConfig = map (file: "/etc/${file}") [
    "ld.so.cache"
    "ld.so.conf"
    "nsswitch.conf"
    "os-release"
    "redhat-release"
    "system-release"
  ];
  certificatePaths = [
    "/etc/pki/tls/cert.pem"
    "/etc/pki/tls/certs/ca-bundle.crt"
    "/etc/ssl/certs/ca-bundle.crt"
    "/etc/ssl/certs/ca-certificates.crt"
  ];
  unamePaths = lib.optionals (kernelRelease != null) [
    "/usr/bin/uname"
    "/bin/uname"
  ];
  parents =
    path:
    let
      parent = builtins.dirOf path;
    in
    if path == "/" then [ ] else parents parent ++ [ parent ];
  depth = path: builtins.length (lib.splitString "/" path);
  # Recreate only the ancestors of overrides. This permits new mount targets
  # without creating directories in the surrounding host or build sandbox.
  directories = lib.sort (a: b: depth a < depth b) (
    lib.unique (
      [
        "/"
        "/etc"
      ]
      ++ lib.concatMap parents (
        runtimeConfig ++ certificatePaths ++ unamePaths ++ map (mount: mount.target) mounts
      )
    )
  );
  replacedPaths =
    directories
    ++ softwarePaths
    ++ runtimeConfig
    ++ certificatePaths
    ++ unamePaths
    ++ map (mount: mount.target) mounts;
  uname =
    (pkgs.deterministic-uname.override {
      # Nixpkgs substitutes this directly into a shell assignment.
      modDirVersion = lib.escapeShellArg kernelRelease;
    }).overrideAttrs
      (old: {
        postBuild = (old.postBuild or "") + ''
          # Nixpkgs exposes the release and machine, but hardcodes these fields.
          # Make -a select the individual fields so it includes processor/platform
          # and does not duplicate fields when combined with other options.
          substituteInPlace "$out/bin/uname" \
            --replace-fail 'NODENAME_VAL=nixpkgs' 'NODENAME_VAL=nixrhel' \
            --replace-fail 'KERNEL_VERSION_VAL="#1-NixOS Tue Jan 1 00:00:00 UTC 1980"' \
              ${lib.escapeShellArg ("KERNEL_VERSION_VAL=" + lib.escapeShellArg kernelVersion)} \
            --replace-fail 'PROCESSOR_VAL=unknown' 'PROCESSOR_VAL=x86_64' \
            --replace-fail 'HARDWARE_PLATFORM_VAL=unknown' 'HARDWARE_PLATFORM_VAL=x86_64' \
            --replace-fail 'all=1' \
              'kernel_name=1 nodename=1 kernel_release=1 kernel_version=1 machine=1 processor=1 hardware_platform=1 operating_system=1'
        '';
      });
  pathPrefix = lib.concatStringsSep ":" (
    map toString extraPaths
    ++ [
      "/usr/local/bin"
      "/usr/bin"
      "/usr/sbin"
      "/bin"
      "/sbin"
    ]
  );
  renderMount =
    mount:
    let
      source =
        if mount ? source then
          lib.escapeShellArg (toString mount.source)
        else
          ''"''${${mount.sourceEnv}:?Set ${mount.sourceEnv} to the mount source}"'';
      operation = if mount.readOnly or false then "--ro-bind" else "--dev-bind";
    in
    "bwrap_args+=(${operation} ${source} ${lib.escapeShellArg mount.target})";
  entry = pkgs.writeShellScript "${name}-entry" ''
    set -euo pipefail
    shopt -s nullglob dotglob

    replaced_paths=(${lib.escapeShellArgs replacedPaths})
    directories=(${lib.escapeShellArgs directories})
    contains() {
      local needle=$1 item
      shift
      for item in "$@"; do
        [[ "$item" != "$needle" ]] || return 0
      done
      return 1
    }
    bwrap_args=(--tmpfs /)
    for directory in "''${directories[@]}"; do
      [[ "$directory" == / ]] || bwrap_args+=(--dir "$directory")
      # In /etc, host configuration wins unless explicitly replaced below.
      # Software directories always come from the selected runtime.
      sources=("$directory" "${runtimeRootfs}$directory")
      case "$directory" in
        /usr|/usr/*|/bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*|/lib64|/lib64/*)
          sources=("${runtimeRootfs}$directory") ;;
      esac
      for source_directory in "''${sources[@]}"; do
        for source in "$source_directory"/*; do
          target="''${directory%/}/''${source##*/}"
          contains "$target" "''${replaced_paths[@]}" && continue
          if [[ "''${#sources[@]}" == 2 && "$source_directory" != "$directory" \
                && ( -e "$target" || -L "$target" ) ]]; then
            continue
          fi
          if [[ -L "$source" ]]; then
            bwrap_args+=(--symlink "$(${pkgs.coreutils}/bin/readlink "$source")" "$target")
          elif [[ "$source" == ${runtimeRootfs}/* ]]; then
            bwrap_args+=(--ro-bind "$source" "$target")
          else
            bwrap_args+=(--dev-bind "$source" "$target")
          fi
        done
      done
    done
    for target in ${lib.escapeShellArgs softwarePaths}; do
      contains "$target" "''${directories[@]}" && continue
      bwrap_args+=(--ro-bind "${runtimeRootfs}$target" "$target")
    done
    for target in ${lib.escapeShellArgs runtimeConfig}; do
      [[ -e "${runtimeRootfs}$target" ]] || continue
      bwrap_args+=(--ro-bind "${runtimeRootfs}$target" "$target")
    done
    ${lib.optionalString (kernelRelease != null) ''
      for target in ${lib.escapeShellArgs unamePaths}; do
        bwrap_args+=(--ro-bind ${uname}/bin/uname "$target")
      done
    ''}

    ca_bundle=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
    for candidate in "''${SSL_CERT_FILE:-}" ${lib.escapeShellArgs certificatePaths}; do
      [[ -n "$candidate" && -s "$candidate" ]] || continue
      ca_bundle=$candidate
      break
    done
    for target in ${lib.escapeShellArgs certificatePaths}; do
      bwrap_args+=(--ro-bind "$ca_bundle" "$target")
    done
    ${lib.concatMapStringsSep "\n" renderMount (
      lib.sort (a: b: depth a.target < depth b.target) mounts
    )}

    bwrap_args+=(--setenv PATH "${pathPrefix}''${PATH:+:$PATH}")
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        key: value:
        "bwrap_args+=(--setenv ${lib.escapeShellArg key} ${lib.escapeShellArg (toString value)})"
      ) environment
    )}
    command=(${lib.optionalString (program != null) (lib.escapeShellArg (toString program))}
      ${lib.escapeShellArgs argv} "$@")
    [[ "''${#command[@]}" != 0 ]] || command=(/bin/bash)
    exec ${pkgs.bubblewrap}/bin/bwrap "''${bwrap_args[@]}" -- "''${command[@]}"
  '';
in
assert lib.assertMsg (builtins.all (
  mount: lib.hasPrefix "/" mount.target && mount.target != "/"
) mounts) "nixrhel mount targets must be absolute paths below /";
assert lib.assertMsg (builtins.all (
  mount: (mount ? source) != (mount ? sourceEnv)
) mounts) "nixrhel mounts require either source or sourceEnv";
pkgs.writeShellScriptBin name (
  if xvfb then
    ''
      exec ${pkgs.xvfb-run}/bin/xvfb-run --auto-display \
        --server-args=${lib.escapeShellArg xvfbArgs} \
          ${pkgs.coreutils}/bin/env PATH="$PATH" ${entry} "$@"
    ''
  else
    ''
      exec ${entry} "$@"
    ''
)
