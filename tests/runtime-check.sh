#!/usr/bin/env bash
set -euo pipefail

assert_unpatched_elf() {
  local binary=$1
  local expected_interp=$2

  if test -n "$expected_interp"; then
    readelf -l "$binary" | grep -Fq "[Requesting program interpreter: $expected_interp]"
  fi
  if readelf -d "$binary" | grep -Fq '/nix/store/'; then
    printf 'unexpected /nix/store reference in %s\n' "$binary" >&2
    exit 1
  fi
}

# 1. Provenance check: every RHEL 8 fixture binary must keep its upstream FHS
#    dynamic linker and contain zero /nix/store RPATH/RUNPATH rewrites.
for bin64 in \
  "$RHEL_X64_FIXTURE/usr/bin/sqlite3" \
  "$RHEL_X64_FIXTURE/usr/bin/pzstd" \
  "$RHEL_X64_FIXTURE/usr/bin/xz" \
  "$RHEL_X64_FIXTURE/usr/bin/socat" \
  "$RHEL_X64_FIXTURE/opt/rh/gcc-toolset-9/root/usr/bin/dwz" \
  "$RHEL_X64_FIXTURE/usr/bin/glxinfo" \
  "$RHEL_X64_FIXTURE/usr/bin/xprop" \
  "$RHEL_OPT_JQ/usr/bin/jq"
do
  assert_unpatched_elf "$bin64" /lib64/ld-linux-x86-64.so.2
done

for bin32 in \
  "$RHEL_I686_FIXTURE/usr/bin/DllPlugInTester" \
  "$RHEL_I686_FIXTURE/usr/sbin/iconvconfig"
do
  assert_unpatched_elf "$bin32" /lib/ld-linux.so.2
done

assert_unpatched_elf "$RHEL_OPT_JQ/usr/lib64/libjq.so.1.0.4" ""
assert_unpatched_elf "$RHEL_I686_FIXTURE/usr/lib/libcppunit-1.14.so.0.0.0" ""

# 2. Negative control: unmodified 64-bit and 32-bit RHEL binaries must fail to
#    start on the bare NixOS build sandbox without nixrhel's FHS loader.
if "$RHEL_X64_FIXTURE/usr/bin/sqlite3" -version >/dev/null 2>&1; then
  printf 'expected bare host execution of 64-bit RHEL binary to fail\n' >&2
  exit 1
fi
if "$RHEL_I686_FIXTURE/usr/sbin/iconvconfig" --version >/dev/null 2>&1; then
  printf 'expected bare host execution of 32-bit RHEL binary to fail\n' >&2
  exit 1
fi

# 3. Default nixrhel runtime: execute unmodified 64-bit and 32-bit RHEL 8
#    binaries across C, C++, threads, compression, TLS, ELF/DWARF, and multilib.
nixrhel /bin/bash -euo pipefail <<'EOF' > report
  expected_uname='Linux nixrhel 4.18.0-553.164.1.el8_10.x86_64 #1 SMP Thu Sep 17 15:32:12 UTC 2026 x86_64 x86_64 x86_64 GNU/Linux'
  for command in uname /usr/bin/uname /bin/uname; do
    test "$("$command" -a)" = "$expected_uname"
  done
  test "$(command -v free)" = /usr/bin/free
  free -m | grep -q '^Mem:'

  # 64-bit C + SQLite + readline/ncurses/tinfo/zlib/pthread/dl/m
  sql_out=$("$RHEL_X64_FIXTURE/usr/bin/sqlite3" test.db \
    'CREATE TABLE items(name TEXT, qty INT);
     INSERT INTO items VALUES ("alpha", 19), ("beta", 23);
     SELECT COUNT(*) || ":" || SUM(qty) FROM items;')
  test "$sql_out" = '2:42'
  printf 'PASS x86_64 sqlite3\n'

  # 64-bit C++14 + multithreading (libstdc++.so.6, libgcc_s.so.1, libpthread)
  printf 'rhel8-cpp-multithread-payload\n' \
    | "$RHEL_X64_FIXTURE/usr/bin/pzstd" -p 2 -q -c \
    | "$RHEL_X64_FIXTURE/usr/bin/pzstd" -d -q -c > pzstd.out
  test "$(cat pzstd.out)" = 'rhel8-cpp-multithread-payload'
  printf 'PASS x86_64 pzstd\n'

  # 64-bit LZMA compression (liblzma.so.5, libpthread)
  printf 'rhel8-lzma-payload\n' \
    | "$RHEL_X64_FIXTURE/usr/bin/xz" -c \
    | "$RHEL_X64_FIXTURE/usr/bin/xz" -d -c > xz.out
  test "$(cat xz.out)" = 'rhel8-lzma-payload'
  printf 'PASS x86_64 xz\n'

  # 64-bit OpenSSL 1.1 TLS loopback (libssl.so.1.1, libcrypto.so.1.1, librt, libutil)
  test -s /etc/pki/tls/cert.pem
  cat > openssl.cnf <<'CNF'
[req]
distinguished_name = dn
prompt = no
[dn]
CN = localhost
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
    -config openssl.cnf -keyout tls.key -out tls.crt -days 1 2>/dev/null

  "$RHEL_X64_FIXTURE/usr/bin/socat" \
    'OPENSSL-LISTEN:18443,bind=127.0.0.1,reuseaddr,cert=tls.crt,key=tls.key,verify=0' \
    EXEC:'/bin/cat' &
  srv_pid=$!
  for _ in $(seq 1 100); do
    if grep -qi ':480B ' /proc/net/tcp; then
      break
    fi
    sleep 0.02
  done
  tls_reply=$(printf 'rhel8-tls-verified\n' \
    | "$RHEL_X64_FIXTURE/usr/bin/socat" - \
      'OPENSSL-CONNECT:127.0.0.1:18443,cafile=tls.crt,commonname=localhost')
  wait "$srv_pid"
  test "$tls_reply" = 'rhel8-tls-verified'
  printf 'PASS x86_64 socat-tls\n'

  # 64-bit ELF/DWARF tool (libelf.so.1) + in-runtime GCC compilation
  cat > sample.c <<'C'
#include <stdio.h>
int main(void) {
  puts("rhel8-gcc-dwz-ok");
  return 0;
}
C
  /usr/bin/gcc -g sample.c -o sample
  "$RHEL_X64_FIXTURE/opt/rh/gcc-toolset-9/root/usr/bin/dwz" sample
  test "$(./sample)" = 'rhel8-gcc-dwz-ok'
  printf 'PASS x86_64 gcc+dwz\n'

  # 32-bit i686 C++ binary + shared library (/lib/ld-linux.so.2, 32-bit libstdc++.so.6)
  LD_LIBRARY_PATH="$RHEL_I686_FIXTURE/usr/lib" \
    "$RHEL_I686_FIXTURE/usr/bin/DllPlugInTester" -x cppunit.xml >/dev/null
  grep -Fq '<FailuresTotal>0</FailuresTotal>' cppunit.xml
  printf 'PASS i686 DllPlugInTester\n'

  # 32-bit i686 glibc utility (/lib/ld-linux.so.2, 32-bit libc.so.6)
  "$RHEL_I686_FIXTURE/usr/sbin/iconvconfig" --nostdlib /usr/lib/gconv -o gconv-modules.cache
  test -s gconv-modules.cache
  printf 'PASS i686 iconvconfig\n'
EOF

# 4. Configured mkEnv launcher: /opt application mount + Xvfb X11/OpenGL clients.
nixrhel-app-env /bin/bash -euo pipefail <<'EOF' >> report
  # /opt-mounted RHEL binary + private libjq.so.1 + runtime libonig.so.5
  jq_out=$(printf '{"distro":"rhel","major":8,"arches":["x86_64","i686"]}\n' \
    | /opt/rhel8-jq/usr/bin/jq -r '.distro + "-" + (.major | tostring) + ":" + (.arches | join(","))')
  test "$jq_out" = 'rhel-8:x86_64,i686'
  printf 'PASS x86_64 opt-jq\n'

  # Headless X11 + Mesa GLX rendering (libGL.so.1, libX11.so.6, libxcb.so.1)
  "$RHEL_X64_FIXTURE/usr/bin/glxinfo" -B > glx.out
  grep -Fq 'OpenGL vendor string:' glx.out
  grep -Fq 'OpenGL renderer string:' glx.out
  "$RHEL_X64_FIXTURE/usr/bin/xprop" -root > xprop.out
  printf 'PASS x86_64 x11+glx\n'
EOF

for check in \
  'PASS x86_64 sqlite3' \
  'PASS x86_64 pzstd' \
  'PASS x86_64 xz' \
  'PASS x86_64 socat-tls' \
  'PASS x86_64 gcc+dwz' \
  'PASS i686 DllPlugInTester' \
  'PASS i686 iconvconfig' \
  'PASS x86_64 opt-jq' \
  'PASS x86_64 x11+glx'
do
  grep -Fxq "$check" report
done

cp report "${out:?}"
