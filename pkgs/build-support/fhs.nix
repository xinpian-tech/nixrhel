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
  # Interpolate path literals so they are copied to the store and keep their
  # string context; plain toString would leave them unavailable in Nix builds.
  coercePath = x: if builtins.isPath x then "${x}" else toString x;
  readlink = "${pkgs.coreutils}/bin/readlink";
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
  mountTargets = map (mount: mount.target) mounts;
  unameDirectories = lib.optionals (kernelRelease != null) [
    "/usr/bin"
    "/bin"
  ];
  unamePaths = map (directory: "${directory}/uname") unameDirectories;
  parents =
    path:
    let
      parent = builtins.dirOf path;
    in
    if path == "/" then [ ] else parents parent ++ [ parent ];
  depth = path: builtins.length (lib.splitString "/" path);
  # Recreate only the ancestors of overrides. This permits new mount targets
  # without creating directories in the surrounding host or build sandbox.
  # Software directories stay whole runtime mounts unless a consumer mount
  # target is placed below them.
  directories = lib.sort (a: b: depth a < depth b) (
    lib.unique (
      [
        "/"
        "/etc"
      ]
      ++ lib.concatMap parents (runtimeConfig ++ certificatePaths ++ mountTargets)
    )
  );
  replacedPaths =
    directories ++ softwarePaths ++ runtimeConfig ++ certificatePaths ++ unamePaths ++ mountTargets;
  uname = pkgs.pkgsStatic.callPackage ./uname.nix {
    inherit kernelRelease kernelVersion;
  };
  pathPrefix = lib.concatStringsSep ":" (
    map coercePath extraPaths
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
          lib.escapeShellArg (coercePath mount.source)
        else
          ''"''${${mount.sourceEnv}:?Set ${mount.sourceEnv} to the mount source}"'';
      operation = if mount.readOnly or false then "--ro-bind" else "--dev-bind";
    in
    "bwrap_args+=(${operation} ${source} ${lib.escapeShellArg mount.target})";
  renderUname =
    directory:
    if lib.elem directory directories then
      # The recreated directory above omits uname, so bind a new file there.
      "bwrap_args+=(--ro-bind ${uname}/bin/uname ${lib.escapeShellArg "${directory}/uname"})"
    else
      "replace_uname ${lib.escapeShellArg directory}";
  entry = pkgs.writeShellApplication {
    name = "${name}-entry";
    # Consumer sourceEnv variables come from the caller's environment, and
    # consumer arguments are intentionally single-quoted literals.
    excludeShellChecks = [
      "SC2016"
      "SC2154"
    ];
    text = ''
      shopt -s nullglob dotglob

      declare -A replaced=(${
        lib.concatMapStringsSep " " (path: "[${lib.escapeShellArg path}]=1") replacedPaths
      })
      bwrap_args=(--tmpfs /)
      bind_entry() {
        if [[ -L "$1" ]]; then
          bwrap_args+=(--symlink "$(${readlink} "$1")" "$2")
        elif [[ "$1" == "${runtimeRootfs}"/* ]]; then
          bwrap_args+=(--ro-bind "$1" "$2")
        else
          bwrap_args+=(--dev-bind "$1" "$2")
        fi
      }
      for directory in ${lib.escapeShellArgs directories}; do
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
            [[ -z "''${replaced[$target]:-}" ]] || continue
            if [[ "''${#sources[@]}" == 2 && "$source_directory" != "$directory" \
                  && ( -e "$target" || -L "$target" ) ]]; then
              continue
            fi
            bind_entry "$source" "$target"
          done
        done
      done
      # Whole directories keep runtime symlinks such as /bin -> usr/bin.
      for target in ${lib.escapeShellArgs (lib.subtractLists directories softwarePaths)}; do
        [[ -e "${runtimeRootfs}$target" || -L "${runtimeRootfs}$target" ]] || continue
        bind_entry "${runtimeRootfs}$target" "$target"
      done
      for target in ${lib.escapeShellArgs runtimeConfig}; do
        [[ -e "${runtimeRootfs}$target" ]] || continue
        bwrap_args+=(--ro-bind "${runtimeRootfs}$target" "$target")
      done
      ${lib.optionalString (kernelRelease != null) ''
        replace_uname() {
          local directory=$1 source="${runtimeRootfs}$1" entry
          [[ -e "$source" || -L "$source" ]] || return 0
          if [[ -L "$source" ]]; then
            # A merged /bin resolves to /usr/bin, which is replaced separately.
            if [[ "$directory" == /bin ]]; then
              case "$(${readlink} "$source")" in
                usr/bin|/usr/bin) return 0 ;;
              esac
            fi
            printf '%s\n' "${name}: cannot replace uname below symlinked $directory" >&2
            exit 1
          fi
          # Binding over a regular file overrides it without following links.
          if [[ -f "$source/uname" && ! -L "$source/uname" ]]; then
            bwrap_args+=(--ro-bind ${uname}/bin/uname "$directory/uname")
            return 0
          fi
          # A symlinked or missing uname would redirect the bind elsewhere, so
          # list the directory privately and add uname as a new file.
          bwrap_args+=(--tmpfs "$directory")
          for entry in "$source"/*; do
            [[ "''${entry##*/}" != uname ]] || continue
            bind_entry "$entry" "$directory/''${entry##*/}"
          done
          bwrap_args+=(--ro-bind ${uname}/bin/uname "$directory/uname" --remount-ro "$directory")
        }
        ${lib.concatMapStringsSep "\n" renderUname unameDirectories}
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
          "bwrap_args+=(--setenv ${lib.escapeShellArg key} ${lib.escapeShellArg (coercePath value)})"
        ) environment
      )}
      command=(${lib.optionalString (program != null) (lib.escapeShellArg (coercePath program))}
        ${lib.escapeShellArgs argv} "$@")
      [[ "''${#command[@]}" != 0 ]] || command=(/bin/bash)
      exec ${pkgs.bubblewrap}/bin/bwrap "''${bwrap_args[@]}" -- "''${command[@]}"
    '';
  };
  isNormalizedTarget =
    target:
    builtins.isString target
    && lib.hasPrefix "/" target
    && target != "/"
    && !lib.hasInfix "//" target
    && !lib.hasSuffix "/" target
    && builtins.all (segment: segment != "." && segment != "..") (lib.splitString "/" target);
  isValidSourceEnv =
    mount:
    !(mount ? sourceEnv)
    || (
      builtins.isString mount.sourceEnv && builtins.match "[A-Za-z_][A-Za-z0-9_]*" mount.sourceEnv != null
    );
in
assert lib.assertMsg (builtins.all (
  mount: isNormalizedTarget mount.target
) mounts) "nixrhel mount targets must be normalized absolute paths below /";
assert lib.assertMsg (builtins.all (
  mount: (mount ? source) != (mount ? sourceEnv)
) mounts) "nixrhel mounts require either source or sourceEnv";
assert lib.assertMsg (builtins.all isValidSourceEnv mounts)
  "nixrhel mount sourceEnv must be a shell variable name";
pkgs.writeShellApplication {
  inherit name;
  text =
    if xvfb then
      ''
        exec ${pkgs.xvfb-run}/bin/xvfb-run --auto-display \
          --server-args=${lib.escapeShellArg xvfbArgs} \
            ${pkgs.coreutils}/bin/env PATH="$PATH" ${lib.getExe entry} "$@"
      ''
    else
      ''
        exec ${lib.getExe entry} "$@"
      '';
  meta = {
    description = "RHEL-compatible runtime launcher";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = name;
  };
}
