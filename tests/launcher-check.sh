#!/usr/bin/env bash
set -euo pipefail

mkdir -p 'work dir' fallback output
export TEST_OUTPUT="$PWD/output"
cat > fallback/host-only <<'SH'
#!/bin/sh
printf 'host fallback\n'
SH
chmod +x fallback/host-only
export PATH="$PWD/fallback:$PATH"
export NIXRHEL_SENTINEL='inherited value'

EXPECTED_NET=$(readlink /proc/self/ns/net)
EXPECTED_PID=$(readlink /proc/self/ns/pid)
EXPECTED_KERNEL=$(uname -r)
EXPECTED_UNAME=$(uname -a)
EXPECTED_RESOLVER=missing
if test -r /etc/resolv.conf; then
  EXPECTED_RESOLVER=$(cat /etc/resolv.conf)
fi
EXPECTED_WORKDIR="$PWD/work dir"
export EXPECTED_NET EXPECTED_PID EXPECTED_KERNEL EXPECTED_UNAME EXPECTED_RESOLVER EXPECTED_WORKDIR
cd 'work dir'

plain /bin/bash -eu -s 'argument with spaces' "" 'literal *' <<'EOF'
  test "$PWD" = "$EXPECTED_WORKDIR"
  test "$NIXRHEL_SENTINEL" = 'inherited value'
  release=4.18.0-553.164.1.el8_10.x86_64
  version='#1 SMP Thu Sep 17 15:32:12 UTC 2026'
  expected_all="Linux nixrhel $release $version x86_64 x86_64 x86_64 GNU/Linux"
  test -L /bin
  test "$(readlink /bin)" = usr/bin
  test "$(command -v uname)" = /usr/bin/uname
  for command in uname /usr/bin/uname /bin/uname; do
    test "$("$command")" = Linux
    for option in -s --kernel-name; do test "$("$command" "$option")" = Linux; done
    for option in -n --nodename; do test "$("$command" "$option")" = nixrhel; done
    for option in -r --kernel-release; do test "$("$command" "$option")" = "$release"; done
    for option in -v --kernel-version; do test "$("$command" "$option")" = "$version"; done
    for option in -m --machine -p --processor -i --hardware-platform; do
      test "$("$command" "$option")" = x86_64
    done
    for option in -o --operating-system; do test "$("$command" "$option")" = GNU/Linux; done
    for option in -a --all -as -snrvmpio; do
      test "$("$command" "$option")" = "$expected_all"
    done
    test "$("$command" -a -r)" = "$expected_all"
    test "$("$command" -srv)" = "Linux $release $version"
    test "$("$command" --kernel-version --kernel-release)" = "$release $version"
  done
  test "$(PATH=/bin:/usr/bin uname -a)" = "$expected_all"
  test "$(host-only)" = 'host fallback'
  test "$(cat /etc/os-release)" = ID=nixrhel-test
  test "$(readlink /proc/self/ns/net)" = "$EXPECTED_NET"
  test "$(readlink /proc/self/ns/pid)" = "$EXPECTED_PID"
  test -s /etc/pki/tls/cert.pem
  test -r /etc/hosts
  if test "$EXPECTED_RESOLVER" != missing; then
    test "$(cat /etc/resolv.conf)" = "$EXPECTED_RESOLVER"
  fi
  test "$1" = 'argument with spaces'
  test "$2" = ""
  test "$3" = 'literal *'
  test "$(command -v free)" = /usr/bin/free
  free -m > free-report
  grep -q '^Mem:' free-report
EOF

# shellcheck disable=SC2016
printf 'standard input\n' | plain /bin/bash -c 'read -r line; test "$line" = "standard input"'
fixed 'literal argument'
status=0
plain /bin/bash -c 'exit 37' || status=$?
test "$status" = 37

host-kernel /bin/bash -eu <<'EOF'
  test "$(command -v uname)" = /usr/bin/uname
  test "$(uname -r)" = "$EXPECTED_KERNEL"
  test "$(uname --kernel-release)" = "$EXPECTED_KERNEL"
  for command in uname /usr/bin/uname /bin/uname; do
    test "$("$command" -a)" = "$EXPECTED_UNAME"
  done
EOF

configured /bin/bash -eu <<'EOF'
  test "$(uname -r)" = 4.18.0-test
  test "$(uname --kernel-release)" = 4.18.0-test
  test "$(uname -v)" = '#1 custom test kernel'
  test "$(uname -a)" = 'Linux nixrhel 4.18.0-test #1 custom test kernel x86_64 x86_64 x86_64 GNU/Linux'
  test "$(uname -m)" = x86_64
  test "$(/bin/uname -r)" = 4.18.0-test
  test -L /bin
  test "$(command -v free)" = /usr/bin/free
  test "$CONFIGURED_VALUE" = "literal ' \$value"
  grep -q nixrhel-launcher-check /usr/local/share/nixrhel/launcher.nix
  test "$(cat /opt/nixrhel-fixture/input)" = 'read-only input'
  printf 'written through mount\n' > /opt/nixrhel-fixture/new/output/result
  if (printf changed > /opt/nixrhel-fixture/input) 2>/dev/null; then exit 1; fi
EOF
test "$(cat "$TEST_OUTPUT/result")" = 'written through mount'
test ! -e /opt/nixrhel-fixture

split /bin/bash -eu <<'EOF'
  test ! -L /bin
  for command in uname /usr/bin/uname /bin/uname; do
    test "$("$command" -r)" = 4.18.0-split
  done
  test "$("$HOST_UNAME" -r)" = "$EXPECTED_KERNEL"
  test -L /usr/bin/cat
  test "$(printf 'split\n' | cat)" = split
EOF

display /bin/bash -eu <<'EOF'
  test -n "$DISPLAY"
  test -s "$XAUTHORITY"
  printf '%s\n' "$XAUTHORITY" > authority-path
  xdpyinfo > display-info
  grep -q '800x600 pixels' display-info
EOF
test ! -e "$(cat authority-path)"
touch "${out:?}"
