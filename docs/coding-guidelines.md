# Coding guidelines

- Define packages and runtime environments in `overlay.nix`. The default flake
  package selects the overlay's `nixrhel`; do not define it twice.
- Keep the repository independent of application vendors and products. Consumers
  own application installation, patches, checks, paths, and deployment settings.
- Keep generic RHEL package definitions and ABI fixes in `pkgs/rhel8/`. Explain
  compatibility fixes in terms of the library or command behavior they correct.
- Use one compatibility launcher for interactive commands and Nix builds. Inherit
  surrounding files and process context; add only the filesystem overrides needed
  by the selected runtime or explicit consumer configuration.
- Keep Xvfb opt-in. Use a statically linked C `uname` that prints the configured
  RHEL 8.10 identity without probing the host. Install it at both standard command
  paths. Allow consumers to customize its kernel
  release/version or disable the entire replacement with `kernelRelease = null`.
  Report actual memory and swap.
- Keep the README short; put API and maintenance details in `docs/`.
- The runtime owns its build pins. Updating a consumer's Nixpkgs must not silently
  change the runtime ABI or compiler patching tools.
- Preserve source hashes, RPM metadata, 32-bit compatibility, reference checks,
  and records of applied or omitted upstream distribution patches.
- Build target packages from pinned Rocky 8.8 source RPMs with SRI hashes. Use
  the shared `mkAutotoolsRuntime` for Autotools packages: it stages `/usr`, finds
  staged inputs, builds in parallel, and records `appliedDownstreamPatches`.
  Repository-local fixes go in `localPatches`. Custom builds also set
  `enableParallelBuilding` and pass `-j"$NIX_BUILD_CORES"` to explicit `make` calls.
- Normalize build paths with the shared `fhsPathRewrite` and keep the
  `/nix/store/` audits reachable. Do not hide store paths by rewriting their
  hashes.
- Format Nix files with `nixfmt` and keep `statix` and `deadnix` clean. Run `nix flake check` for launcher behavior
  and unmodified upstream RHEL 8 64-bit, 32-bit, and X11/OpenGL binary execution.
  The launcher check uses a small fixture; the runtime check exercises the complete
  environment against unpatched binary RPMs. Evaluation alone does not validate ABI compatibility.
