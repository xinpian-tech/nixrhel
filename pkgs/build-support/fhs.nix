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
  sortedMounts = lib.sort (a: b: depth a.target < depth b.target) mounts;
  mountTargets = map (mount: mount.target) sortedMounts;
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
  envNames = builtins.attrNames environment;
  launcherMeta = {
    description = "RHEL-compatible runtime launcher";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = name;
  };
  # Always single-quote substituted strings so names matching standard commands
  # (e.g. "split" or "env") never trigger shellcheck SC2209.
  quote = s: "'${lib.replaceStrings [ "'" ] [ "'\\''" ] s}'";
  quoteArgs = args: lib.concatMapStringsSep " " quote args;
  entryName = if xvfb then "${name}-entry" else name;
  entry = pkgs.replaceVarsWith {
    name = entryName;
    src = ./fhs-entry.sh;
    dir = "bin";
    isExecutable = true;
    nativeBuildInputs = [ pkgs.shellcheck ];
    replacements = {
      inherit (pkgs) runtimeShell;
      launcherName = quote name;
      runtimeRootfs = quote (coercePath runtimeRootfs);
      readlinkBin = quote "${pkgs.coreutils}/bin/readlink";
      bwrapBin = quote (lib.getExe pkgs.bubblewrap);
      defaultCaBundle = quote "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      unameBin = quote (if kernelRelease != null then lib.getExe uname else "");
      pathPrefix = quote pathPrefix;
      replacedPaths = quoteArgs replacedPaths;
      directories = quoteArgs directories;
      wholeSoftwarePaths = quoteArgs (lib.subtractLists directories softwarePaths);
      runtimeConfig = quoteArgs runtimeConfig;
      certificatePaths = quoteArgs certificatePaths;
      unameDirectories = quoteArgs unameDirectories;
      mountOps = quoteArgs (
        map (mount: if mount.readOnly or false then "--ro-bind" else "--dev-bind") sortedMounts
      );
      mountSources = quoteArgs (
        map (mount: if mount ? source then coercePath mount.source else "") sortedMounts
      );
      mountSourceEnvs = quoteArgs (map (mount: mount.sourceEnv or "") sortedMounts);
      mountTargets = quoteArgs mountTargets;
      envKeys = quoteArgs envNames;
      envValues = quoteArgs (map (key: coercePath environment.${key}) envNames);
      configuredCommand = quoteArgs (lib.optionals (program != null) [ (coercePath program) ] ++ argv);
    };
    postCheck = ''
      ${pkgs.stdenv.shellDryRun} "$target"
      shellcheck "$target"
    '';
    meta = launcherMeta // {
      mainProgram = entryName;
    };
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
if xvfb then
  pkgs.writeShellApplication {
    inherit name;
    meta = launcherMeta;
    text = ''
      exec ${pkgs.xvfb-run}/bin/xvfb-run --auto-display \
        --server-args=${lib.escapeShellArg xvfbArgs} \
          ${pkgs.coreutils}/bin/env PATH="$PATH" ${lib.getExe entry} "$@"
    '';
  }
else
  entry
