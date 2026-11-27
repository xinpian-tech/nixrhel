# RHEL 8 compiler patching

The imported toolchain builds a RHEL 8 userspace from Rocky 8.8 source RPMs.
Its host-executed GCC programs must have their ELF interpreter and RPATH rewritten
to use the bootstrap libraries in the Nix store.

The existing runtime was verified with patchelf 0.15.2. Its documented failure
with patchelf 0.19.x was overlapping ELF load segments after rewriting a non-PIE
executable's interpreter to a long store path, causing GCC to segfault. The
`buildPatchelf` argument preserves the working tool separately from build tooling.

The flake initially retains the host runtime's Nixpkgs revision
`5adc50831c259f87faeb09ddf930d43597197473` in `flake.lock`.
`vendor/patchelf/` contains the 0.15.2 package definition and setup hook copied
from Nixpkgs revision `8eaee110344796db060382e15d3af0a9fc396e0e`, with its license
notice. The definition fetches the upstream release archive by its fixed hash
and builds it using the main Nixpkgs input; a second Nixpkgs input is unnecessary.
It is exposed as `pkgs.rhel8.buildPatchelf`.

Before changing the patching tool, build the RHEL compiler and verify that its
driver runs, then build the full environment and compile a small C program:

```sh
nix build .#legacyPackages.x86_64-linux.rhel8.buildPatchelf
nix build .#legacyPackages.x86_64-linux.rhel8.toolchain.gcc
nix build .
./result/bin/nixrhel /usr/bin/gcc --version
```

## Packaging the compiler for the rootfs

`extra.rhelBuildTools` copies the RHEL GCC, binutils, and make into a `/usr`
overlay. Dynamic executables are already stripped before `patchelf` 0.15.2
rewrites their segments, so only relocatable `.o`/`.a` inputs have debug
sections removed with `strip --strip-debug`; `buildPatchelf` then sets each
executable's interpreter to `/lib64/ld-linux-x86-64.so.2` and removes its
RUNPATH. Shortening the interpreter never grows an ELF segment. The configured
prefixes still compiled into GCC and
binutils (search directories, plugin headers, linker scripts) are rewritten by
`base.fhsPathRewrite`. This replaces each `/nix/store/<hash>-<name>[/<suffix>]`
prefix with the FHS directory that holds the same files. In binary files the
replacement is padded with `/` to keep its length. The build fails if any
`/nix/store/` string remains.

`rootfs` adds glibc's start files, `libc_nonshared.a`, and `libmvec_nonshared.a`
directly from `toolchain.glibc`, strips their debug sections, and writes the
`libc.so` and `libm.so` linker scripts with FHS paths. It uses the same rewrite
and audit.

The rootfs retains the `tzselect` compatibility fix for Nixpkgs versions that
already rewrite its zoneinfo path. The repository-local Motif lexer entry-point
patch (`motif-flex-main.patch`) is applied through `localPatches`, so it is not
recorded as a downstream RHEL patch.
