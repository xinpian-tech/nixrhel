{
  pkgs,
  rhel8Toolchain,
  richRuntime,
  runtime,
}:

pkgs.runCommand "rhel8-development-rootfs"
  {
    allowedReferences = [ ];
    nativeBuildInputs = [
      pkgs.nukeReferences
      pkgs.perl
      pkgs.xz
    ];
  }
  ''
    mkdir -p "$out"
    cp -a ${runtime.rootfs}/. "$out/"
    chmod -R u+w "$out"

    # Add compiler tools, headers, and linker inputs to the runtime filesystem.
    mkdir -p "$out/usr/include" "$out/usr/lib64/gcc"
    for include_root in \
      ${rhel8Toolchain.glibc.dev}/include \
      ${rhel8Toolchain.linuxHeaders}/include \
      ${richRuntime.rhelBuildTools}/usr/include; do
      if test -d "$include_root"; then
        cp -aL "$include_root/." "$out/usr/include/"
        chmod -R u+w "$out/usr/include"
      fi
    done
    cp -aL ${richRuntime.rhelBuildTools}/usr/bin/. "$out/usr/bin/"
    cp -aL ${richRuntime.rhelBuildTools}/usr/lib64/. "$out/usr/lib64/"
    cp -aL ${richRuntime.rhelBuildTools}/usr/libexec/. "$out/usr/libexec/"
    chmod u+w "$out/usr/bin" "$out/usr/lib64" "$out/usr/libexec"
    ln -s libstdc++.so.6 "$out/usr/lib64/libstdc++.so"

    development_root=${richRuntime.glibcDevelopmentFiles}/usr/share/rhel8-glibc-devel
    for start_file in crt1.o crti.o crtn.o Scrt1.o; do
      install -m444 "$development_root/$start_file" "$out/usr/lib64/$start_file"
    done
    for linker_file in libc.so libm.so; do
      install -m444 "$development_root/$linker_file" "$out/usr/lib64/$linker_file"
    done
    for archive in libc_nonshared.a libmvec_nonshared.a; do
      xz --decompress --stdout "$development_root/$archive.xz" \
        > "$out/usr/lib64/$archive"
      chmod 0444 "$out/usr/lib64/$archive"
    done

    while IFS= read -r -d $'\0' file; do
      chmod u+w "$file"
      nuke-refs "$file"
      perl -0pi -e 's{/nix/store/}{/usr/lib64/}g' "$file"
      if grep -a -F -q /nix/store/ "$file"; then
        echo "workload development file retains a Nix path: ''${file#$out}" >&2
        exit 1
      fi
    done < <(find "$out/usr/include" "$out/usr/lib64" -type f -print0)

    find "$out" -type d -exec chmod 0555 {} +
    find "$out" -type f -exec chmod a-w {} +
  ''
