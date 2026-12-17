#!/usr/bin/env bash
# Round trips through bin/qr.sh with real qrencode/zbarimg. Needs no
# compositor: only generate and decode are exercised.
set -u
cd "$(dirname "$0")/.."
fail=0
check() { if [ "$2" = "$3" ]; then :; else echo "✗ $1: expected [$3], got [$2]"; fail=1; fi; }

for payload in 'https://omarchy.org' '<img src="https://example.invalid/t"> & $(id) `id`' $'multi\nline' '--exec rm -rf ~'; do
  img=$(bin/qr.sh generate "$payload" | cut -f2)
  out=$(bin/qr.sh decode "$img" | tail -n +2)
  check "round trip: $payload" "$out" "$payload"
done
check "decode refuses foreign path" "$(bin/qr.sh decode /etc/passwd | cut -f1)" "ERR"
check "copyimg refuses foreign path" "$(bin/qr.sh copyimg /etc/hostname | cut -f1)" "ERR"
check "empty text" "$(bin/qr.sh generate '' | cut -f1)" "ERR"
check "too long" "$(bin/qr.sh generate "$(head -c 8000 /dev/zero | tr '\0' x)" | cut -f1)" "ERR"
check "unknown command" "$(bin/qr.sh nope | cut -f1)" "ERR"
[ $fail -eq 0 ] && echo "scripts: ok"
exit $fail
