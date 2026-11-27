# shellcheck shell=bash

: "${out:?}"
: "${TMPDIR:?}"
: "${base:?}"
: "${fhsPathRewrite:?}"
: "${protocols:?}"
: "${i686Libraries?}"
: "${glibcOut:?}"
: "${glibcBin:?}"
: "${reginaFixture:?}"

mkdir -p \
  "$out/dev" \
  "$out/etc/pki/tls/certs" \
  "$out/etc/ssl/certs" \
  "$out/home" \
  "$out/nix" \
  "$out/opt" \
  "$out/proc" \
  "$out/run" \
  "$out/sys" \
  "$out/tmp" \
  "$out/usr" \
  "$out/var/tmp" \
  "$out/work"

# Materialize the runtime union.  The resulting FHS is independently
# self-contained and does not need its source Nix closures mounted.
mkdir -p \
  "$out/usr/bin" \
  "$out/usr/lib" \
  "$out/usr/lib64" \
  "$out/usr/libexec" \
  "$out/usr/share"
test ! -d "$base/bin" || cp -aL "$base/bin/." "$out/usr/bin/"
test ! -d "$base/lib" || cp -aL "$base/lib/." "$out/usr/lib64/"
test ! -d "$base/share" || cp -aL "$base/share/." "$out/usr/share/"
test ! -d "$base/libexec" || cp -aL "$base/libexec/." "$out/usr/libexec/"
chmod -R u+w "$out/usr"
if test -d "$base/usr"; then
  cp -aL "$base/usr/." "$out/usr/"
  chmod -R u+w "$out/usr"
fi
# Packages staged under /usr may also install configuration there.
if test -d "$out/usr/etc"; then
  cp -a "$out/usr/etc/." "$out/etc/"
fi
install -Dm0444 "$protocols" "$out/etc/protocols"
if [[ -n "$i686Libraries" ]]; then
  cp -aL "$i686Libraries/." "$out/usr/lib/"
fi
chmod -R u+w "$out/usr"

# Development metadata is neither required by installers nor useful in a
# workload image.  Removing it also eliminates linker scripts and libtool
# files whose build-time paths intentionally refer to the Nix toolchain.
rm -rf \
  "$out/usr/include" \
  "$out/usr/lib/pkgconfig" \
  "$out/usr/lib64/pkgconfig" \
  "$out/usr/share/aclocal" \
  "$out/usr/share/doc" \
  "$out/usr/share/info" \
  "$out/usr/share/man"
find "$out/usr/lib" "$out/usr/lib64" \
  -type f \( -name '*.a' -o -name '*.la' -o -name '*.o' \) -delete
# Unversioned non-ELF .so files are development linker scripts.  They are
# never loaded by DT_NEEDED and may retain the build sysroot prefix.
while IFS= read -r -d $'\0' linker_script; do
  if ! readelf -h "$linker_script" >/dev/null 2>&1; then
    rm -f "$linker_script"
  fi
done < <(find "$out/usr/lib" "$out/usr/lib64" -type f -name '*.so' -print0)

# Normalize every ELF object in one pass.  Nix's build-time stdenv
# records store interpreters and RUNPATHs; every target library is now
# present in the standard FHS directories, so make those ELF contracts
# conventional.  Fail at rootfs construction rather than at workload
# time when a source-built program lacks one of its shared-library
# inputs.  Then remove build-only DWARF and rewrite any remaining
# fixed-width build prefix to its exported FHS directory.
missing_needed=0
while IFS= read -r -d $'\0' object; do
  elf_class=$(readelf -h "$object" 2>/dev/null | sed -n 's/^ *Class: *//p' || true)
  case "$elf_class" in
    ELF64) fhs_libdir=/usr/lib64 ;;
    ELF32) fhs_libdir=/usr/lib ;;
    "") continue ;;
    *)
      echo "unsupported ELF class $elf_class for ${object#"$out"}" >&2
      exit 1
      ;;
  esac
  if patchelf --print-rpath "$object" >/dev/null 2>&1; then
    interpreter=$(patchelf --print-interpreter "$object" 2>/dev/null || true)
    if [[ -n "$interpreter" ]]; then
      case "$(basename "$interpreter")" in
        ld-linux.so.2) target_interpreter=/lib/ld-linux.so.2 ;;
        ld-linux-x86-64.so.2 | ld-*.so) target_interpreter=/lib64/ld-linux-x86-64.so.2 ;;
        *)
          echo "unsupported ELF interpreter $interpreter in $object" >&2
          exit 1
          ;;
      esac
      patchelf --set-interpreter "$target_interpreter" "$object"
    fi
    # glibc gconv modules deliberately resolve their small helper DSOs
    # from the same FHS directory.  Preserve that relocatable contract,
    # while removing every absolute or package-specific build path.
    runtime_path=$(patchelf --print-rpath "$object")
    if [[ -n "$runtime_path" && "$runtime_path" != "\$ORIGIN" ]]; then
      patchelf --remove-rpath "$object"
      runtime_path=
    fi
    while IFS= read -r needed; do
      test -z "$needed" && continue
      if [[ ! -e "$out$fhs_libdir/$needed" \
        && ! ( "$runtime_path" == "\$ORIGIN" \
          && -e "$(dirname "$object")/$needed" ) ]]; then
        echo "missing DT_NEEDED $needed for ${object#"$out"}" >&2
        missing_needed=1
      fi
    done < <(patchelf --print-needed "$object" 2>/dev/null || true)
  fi
  strip --strip-debug "$object"
  FHS_LIBDIR="$fhs_libdir" perl -0777 -pi "$fhsPathRewrite" "$object"
done < <(find "$out/usr" -type f -print0)
test "$missing_needed" = 0

# glibc generates these diagnostic scripts with its Nix build prefix.
# They are not ELF, so patchelf cannot normalize them and blindly
# replacing their store hashes would leave syntactically valid but dead
# paths.  Rewrite every active runtime location before references are
# scrubbed from the exported hierarchy.
substituteInPlace "$out/usr/bin/ldd" \
  --replace-fail \
    "TEXTDOMAINDIR=$glibcOut/share/locale" \
    "TEXTDOMAINDIR=/usr/share/locale" \
  --replace-fail \
    "RTLDLIST=\"$glibcOut/lib/ld-linux.so.2 $glibcOut/lib64/ld-linux-x86-64.so.2 $glibcOut/libx32/ld-linux-x32.so.2\"" \
    'RTLDLIST="/lib/ld-linux.so.2 /lib64/ld-linux-x86-64.so.2"'
if grep -F -q "TZDIR=$glibcOut/share/zoneinfo" "$out/usr/bin/tzselect"; then
  substituteInPlace "$out/usr/bin/tzselect" \
    --replace-fail \
      "TZDIR=$glibcOut/share/zoneinfo" \
      "TZDIR=/usr/share/zoneinfo"
else
  # Newer Nixpkgs splits tzselect into glibc's bin output and rewrites
  # this path before the RHEL rootfs is assembled.
  grep -F -q 'TZDIR=/usr/share/zoneinfo' "$out/usr/bin/tzselect"
fi
substituteInPlace "$out/usr/bin/catchsegv" \
  --replace-fail \
    "$glibcOut/\\\$LIB/libSegFault.so" \
    "/usr/\\\$LIB/libSegFault.so"
substituteInPlace "$out/usr/bin/xtrace" \
  --replace-fail \
    "$glibcOut/\\\$LIB/libpcprofile.so" \
    "/usr/\\\$LIB/libpcprofile.so" \
  --replace-fail \
    "$glibcBin/bin/pcprofiledump" \
    "/usr/bin/pcprofiledump"
substituteInPlace "$out/usr/bin/sotruss" \
  --replace-fail \
    "TEXTDOMAINDIR=$glibcOut/share/locale" \
    "TEXTDOMAINDIR=/usr/share/locale" \
  --replace-fail \
    "$glibcOut/\$LIB/audit/sotruss-lib.so" \
    "/usr/\$LIB/audit/sotruss-lib.so"

ln -s usr/bin "$out/bin"
ln -s usr/sbin "$out/sbin"
ln -s usr/lib "$out/lib"
ln -s usr/lib64 "$out/lib64"

printf '%s\n' \
  'root:x:0:0:root:/root:/bin/bash' \
  'nixbld:x:30000:30000:Nix build user:/build:/bin/bash' \
  > "$out/etc/passwd"
printf '%s\n' \
  'root:x:0:' \
  'nixbld:x:30000:' \
  > "$out/etc/group"
printf '%s\n' \
  'passwd: files' \
  'group: files' \
  'hosts: files dns' \
  > "$out/etc/nsswitch.conf"
printf '%s\n' '/lib64' '/usr/lib64' '/lib' '/usr/lib' > "$out/etc/ld.so.conf"
# The bootstrapped loader was compiled by Nix, but the exported runtime
# must resolve only conventional FHS paths.  A target-root cache also
# covers unmodified executables whose own RUNPATH is empty.
"$glibcBin/bin/ldconfig" -r "$out"
ld_cache="$("$glibcBin/bin/ldconfig" -p -C "$out/etc/ld.so.cache")"
for soname in libstdc++.so.6 libgcc_s.so.1 libgomp.so.1 libatomic.so.1; do
  printf '%s\n' "$ld_cache" \
    | grep -F "$soname (libc6,x86-64) => /lib64/$soname" >/dev/null
  if [[ -n "$i686Libraries" ]]; then
    printf '%s\n' "$ld_cache" \
      | grep -F "$soname (libc6) => /lib/$soname" >/dev/null
  fi
done
# The runtime promises the GLIBCXX_3.4.26 symbol version for both ABIs.
# Keep this as a construction-time ABI contract so a future base-GCC
# fallback or Toolset regression cannot produce a rootfs that only
# fails at launch.
grep -a -F 'GLIBCXX_3.4.26' "$out/usr/lib64/libstdc++.so.6" >/dev/null
if [[ -n "$i686Libraries" ]]; then
  grep -a -F 'GLIBCXX_3.4.26' "$out/usr/lib/libstdc++.so.6" >/dev/null
fi
ln -s /proc/mounts "$out/etc/mtab"

# Supply fallback files for configurations absent from the surrounding
# filesystem. The launcher projects available host configuration.
touch \
  "$out/etc/hostname" \
  "$out/etc/hosts" \
  "$out/etc/machine-id" \
  "$out/etc/resolv.conf" \
  "$out/etc/pki/tls/cert.pem" \
  "$out/etc/pki/tls/certs/ca-bundle.crt" \
  "$out/etc/ssl/certs/ca-bundle.crt" \
  "$out/etc/ssl/certs/ca-certificates.crt"

printf '%s\n' \
  'NAME="Red Hat Enterprise Linux"' \
  'ID="rhel"' \
  'ID_LIKE="fedora"' \
  'VERSION_ID="8.8"' \
  'PRETTY_NAME="Red Hat Enterprise Linux 8.8 (Ootpa)"' \
  > "$out/etc/os-release"
printf '%s\n' 'Red Hat Enterprise Linux release 8.8 (Ootpa)' \
  > "$out/etc/redhat-release"
ln -s redhat-release "$out/etc/system-release"

# All paths with runtime semantics have now been normalized to the FHS.
# Neither an ELF nor any other file may retain the /nix/store spelling.
if grep -r -a -F -l /nix/store/ "$out" >"$TMPDIR/store-path-audit" \
  || find "$out" -lname '/nix/store/*' | grep -q .; then
  echo "runtime files retain build paths:" >&2
  head -n 20 "$TMPDIR/store-path-audit" >&2
  find "$out" -lname '/nix/store/*' >&2
  exit 1
fi

# Exercise Regina's actual addon loading contract after all FHS path
# and reference normalization.  This catches missing direct DT_NEEDED
# entries in libregutil (for example ncurses/tgoto) at build time.
regina_report="$(env \
  LD_LIBRARY_PATH="$out/usr/lib64" \
  "$out/lib64/ld-linux-x86-64.so.2" \
  "$out/usr/bin/regina" \
  "$reginaFixture")"
printf '%s\n' "$regina_report"
grep -Fx 'regina-sysloadfuncs=pass' <<<"$regina_report" >/dev/null

# Verify the procps batch-mode output layout. Exercise
# that non-interactive path inside the completed FHS runtime so a
# missing command or ncurses/libprocps edge cannot reach deployment.
top_report="$(env \
  LC_ALL=C \
  TERM=dumb \
  TERMINFO="$out/usr/share/terminfo" \
  LD_LIBRARY_PATH="$out/usr/lib64:$out/usr/lib" \
  "$out/lib64/ld-linux-x86-64.so.2" \
  "$out/usr/bin/top" -b -n 1)"
printf '%s\n' "$top_report" | awk '
  /^ *PID / {
    found = 1
    if ($9 != "%CPU") exit 1
  }
  END { if (!found) exit 1 }
'
for procps_command in free pgrep pkill pmap ps top uptime; do
  test -x "$out/usr/bin/$procps_command"
done
test -x "$out/usr/bin/lsof"
test -x "$out/usr/sbin/ping6"
printf '%s\n' 'procps-top-rhel-layout=pass'
