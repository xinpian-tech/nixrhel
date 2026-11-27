# Usage

Add `inputs.nixrhel.overlays.default` to your Nixpkgs overlays. The overlay provides
`pkgs.nixrhel` and `pkgs.rhel8`. `packages.x86_64-linux.default` selects that same
launcher; `legacyPackages.x86_64-linux` exposes the overlaid package set.

```sh
nix run . -- /bin/bash
nixrhel /usr/bin/gcc --version
```

With no command, the launcher starts `/bin/bash`.

## Execution environment

The launcher inherits the surrounding filesystem, current directory, environment,
devices, process namespace, and network. It replaces the standard software
paths (`/usr`, `/bin`, `/sbin`, `/lib`, `/lib64`) with the selected runtime.
It is a compatibility environment, not a security boundary or a virtual machine.
The host kernel remains in use. Runtime packages build legacy RHEL 8.8 source
archives with many downstream distribution security patches intentionally
omitted (recorded in `omittedDownstreamPatchCount`), so do not expose this
environment to untrusted inputs or networks.

Host `/etc` entries remain visible. Runtime loader configuration, NSS
configuration, and distribution identity take precedence. Certificate paths are
mapped to the caller's `SSL_CERT_FILE`, an available host CA bundle, or the
Nixpkgs CA bundle. Runtime configuration supplies fallbacks for missing files.
Overrides are assembled in a temporary filesystem without creating mount targets
on the host. Writes through exposed host paths keep their normal effects.

By default, `/bin/uname` and `/usr/bin/uname` use a small statically linked C
program that prints a configured RHEL 8.10 identity. It needs no shell or external
utilities and is unaffected by `LD_LIBRARY_PATH`. Every query, including `-a`, `-v`,
long options, and combined flags, uses that identity without querying the host.
`uname -a` reports:

```text
Linux nixrhel 4.18.0-553.164.1.el8_10.x86_64 #1 SMP Thu Sep 17 15:32:12 UTC 2026 x86_64 x86_64 x86_64 GNU/Linux
```

Set `kernelRelease = null` in `pkgs.rhel8.mkEnv` to disable the entire replacement.
Use `kernelRelease` and `kernelVersion` to customize the reported kernel identity.
The fixed `uname` node name is `nixrhel`; this does not change the actual hostname.
This replaces the command only; kernel syscalls and `/proc` still use the host.

`PATH` starts with `/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin`, followed by the inherited path.
Host tools remain available as fallbacks. Explicit executable
paths and commands that reset `PATH` retain their usual behavior. Runtime-specific
library paths or application variables are supplied by the consumer.

## Configured launchers

```nix
pkgs.rhel8.mkEnv {
  name = "build-environment";
  kernelRelease = "4.18.0-example";
  xvfb = true;
  xvfbArgs = "-screen 0 1280x1024x24";
  environment.LANG = "C";
  mounts = [
    {
      sourceEnv = "INSTALL_ROOT";
      target = "/opt/example";
    }
  ];
}
```

| Argument | Default and behavior |
| --- | --- |
| `name` | `nixrhel`; executable name |
| `runtimeRootfs` | `pkgs.rhel8.rootfs`; selected filesystem |
| `program`, `argv` | No fixed command; otherwise prepend the configured command and arguments to invocation arguments |
| `environment` | Empty; explicit variable overrides inside the environment |
| `extraPaths` | Empty; command directories preceding the RHEL paths |
| `mounts` | Empty; entries have `source` or `sourceEnv`, an absolute `target`, and optional `readOnly = true` |
| `kernelRelease` | `"4.18.0-553.164.1.el8_10.x86_64"`; release reported by the deterministic `uname`; `null` disables the entire replacement |
| `kernelVersion` | `"#1 SMP Thu Sep 17 15:32:12 UTC 2026"`; build version reported by the deterministic `uname` |
| `xvfb` | `false`; run under `xvfb-run` when enabled |
| `xvfbArgs` | `-screen 0 1280x1024x24`; the argument string passed to Xvfb |

PATH order is `extraPaths`, RHEL tools, inherited paths.
An explicit `environment.PATH` overrides that whole value. `free` always reports
actual system resources; memory and swap are never fabricated. The kernel-release
setting changes command output only. Xvfb supplies an actual virtual display.

## Nix builds

The same launcher can run inside a derivation. Nix supplies declared inputs and
build isolation; the launcher changes the filesystem view within that sandbox.
It does not expose the machine outside the Nix sandbox or enable network access.
The builder must support bubblewrap's mount and user namespace operations.

```nix
let
  runtime = pkgs.rhel8.mkEnv {
    name = "build-environment";
    mounts = [ { sourceEnv = "INSTALL_ROOT"; target = "/opt/example"; } ];
  };
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "example";
  version = "1.0";
  src = sourceArchive;
  buildPhase = ''
    runHook preBuild
    mkdir installation
    INSTALL_ROOT="$PWD/installation" \
      ${runtime}/bin/build-environment /bin/bash ./install.sh --prefix /opt/example
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    mv installation "$out"
    runHook postInstall
  '';
}
```

Sources, installation commands, application patches, checks, and deployment belong
to consumers. The runtime neither downloads application media nor installs it.
Outputs retain the ABI and path assumptions of the commands that produced them;
a build inside this environment does not automatically make its output portable.

## Runtime definitions

| Attribute under `pkgs.rhel8` | Purpose |
| --- | --- |
| `rootfs` | Default filesystem, including development tools and headers |
| `runtime` | Runtime package selection and filesystem before development-file assembly |
| `base`, `extra` | Base definitions and additional library/tool definitions |
| `toolchain`, `i686` | RHEL toolchain and selected 32-bit libraries |
| `buildPatchelf` | Vendored patchelf 0.15.2 for compiler interpreter rewrites |
| `mkRuntime` | Assemble a base runtime with optional `extraRuntimePackages` and `extraRpmDatabaseEntries` |
| `mkEnv` | Create a launcher using the arguments above |

Both ABIs provide glibc 2.28, `libstdc++.so.6` with `GLIBCXX_3.4.26` (GCC Toolset 9),
`libnsl.so.1` from glibc, and `libnsl.so.2` from libnsl2. The 64-bit runtime also
provides `libzstd.so.1` from the RHEL zstd source package.

Runtime definitions expose `rpmDatabaseEntries` and a TSV `rpmDatabase` describing
the packages. They do not install an emulated `rpm` command or a package manager.
`base.mkRpmEntry { name; source; }` derives an entry's version and release from the
package's `rhelBuild`; pass `epoch`, `arch`, or an explicit `rhelBuild` when needed.

Additional runtime packages must target the selected runtime ABI. Use
`pkgs.rhel8.toolchain.stdenv` (or `pkgs.rhel8.base.mkAutotoolsRuntime` for
Autotools source packages) to build them and stage conventional `/usr` paths
under their output directory. Adding an arbitrary Nixpkgs binary does not make
its libc requirements compatible with this runtime. Rootfs assembly rewrites
ELF interpreters and build prefixes to FHS paths and fails if any file still
names a `/nix/store/` path.

All runtime packages use this flake's locked Nixpkgs and vendored patchelf definition,
independently of the consuming package set. `mkEnv` launchers use the consuming
package set for their own tools. Consumers using the same runtime configuration
can share the compiled packages through the Nix store or a cache.
