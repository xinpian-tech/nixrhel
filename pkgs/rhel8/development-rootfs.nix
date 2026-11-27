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
      pkgs.binutils
      pkgs.perl
    ];
  }
  ''
    mkdir -p "$out"
    cp -a ${runtime.rootfs}/. "$out/"
    chmod -R u+w "$out"

    # Add compiler tools, headers, and linker inputs to the runtime filesystem.
    for include_root in \
      ${rhel8Toolchain.glibc.dev}/include \
      ${rhel8Toolchain.linuxHeaders}/include \
      ${richRuntime.rhelBuildTools}/usr/include; do
      if test -d "$include_root"; then
        mkdir -p "$out/usr/include"
        cp -aL --remove-destination "$include_root/." "$out/usr/include/"
        chmod -R u+w "$out/usr/include"
      fi
    done
    for directory in bin lib64 libexec; do
      cp -a --remove-destination ${richRuntime.rhelBuildTools}/usr/$directory/. "$out/usr/$directory/"
      chmod -R u+w "$out/usr/$directory"
    done
    ln -s libstdc++.so.6 "$out/usr/lib64/libstdc++.so"

    # glibc's start files and static helper archives come straight from the
    # RHEL toolchain build.  Their DWARF records build paths, so drop it.
    for linker_input in \
      crt1.o crti.o crtn.o Scrt1.o libc_nonshared.a libmvec_nonshared.a; do
      install -m644 ${rhel8Toolchain.glibc.out}/lib/$linker_input \
        "$out/usr/lib64/$linker_input"
      strip --strip-debug "$out/usr/lib64/$linker_input"
    done
    cat > "$out/usr/lib64/libc.so" <<'LDSCRIPT'
    /* GNU ld script */
    OUTPUT_FORMAT(elf64-x86-64)
    GROUP ( /usr/lib64/libc.so.6 /usr/lib64/libc_nonshared.a AS_NEEDED ( /usr/lib64/ld-linux-x86-64.so.2 ) )
    LDSCRIPT
    cat > "$out/usr/lib64/libm.so" <<'LDSCRIPT'
    /* GNU ld script */
    OUTPUT_FORMAT(elf64-x86-64)
    GROUP ( /usr/lib64/libm.so.6 AS_NEEDED ( /usr/lib64/libmvec_nonshared.a /usr/lib64/libmvec.so.1 ) )
    LDSCRIPT

    # Map any build prefix still recorded in the added headers or linker
    # inputs to the FHS directory that now holds the same files, then require
    # that no build path remains anywhere in the filesystem.
    { grep -r -a -F -l -Z /nix/store/ "$out/usr" || true; } \
      | xargs -0 -r perl -0777 -pi ${runtime.fhsPathRewrite}
    if grep -r -a -F -l /nix/store/ "$out" >"$TMPDIR/store-path-audit"; then
      echo "development rootfs retains build paths:" >&2
      head -n 20 "$TMPDIR/store-path-audit" >&2
      exit 1
    fi

    # Refresh the loader cache for the libraries the compiler tools added.
    ${rhel8Toolchain.glibc.bin}/bin/ldconfig -r "$out"

    find "$out" -type d -exec chmod 0555 {} +
    find "$out" -type f -exec chmod a-w {} +
  ''
