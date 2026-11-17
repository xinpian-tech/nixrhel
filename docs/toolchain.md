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

The imported rootfs also retains the `tzselect` compatibility fix for Nixpkgs
versions that already rewrite its zoneinfo path. The Motif lexer entry-point
patch remains next to its RHEL package definition.
