# nixrhel

Nix-built RHEL-compatible userspace and launchers for `x86_64-linux`.

```sh
nix run . -- /bin/bash
```

`overlays.default` provides `pkgs.nixrhel` and the `pkgs.rhel8` package set.
The default package is `nixrhel`.

See [Usage](docs/usage.md), [Coding guidelines](docs/coding-guidelines.md), and
[Toolchain notes](docs/toolchain.md).

## License

Licensed under the [MIT License](LICENSE). Vendored `patchelf` packaging retains
its upstream [Nixpkgs MIT notice](vendor/patchelf/COPYING); packages built by
this repository remain covered by their respective upstream licenses.

Not affiliated with, endorsed by, or sponsored by Red Hat, Inc. Red Hat and
Red Hat Enterprise Linux are trademarks of Red Hat, Inc.
