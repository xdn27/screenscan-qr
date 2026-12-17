#!/usr/bin/env bash
# Runs bin/qr.sh for real (qrencode, zbarimg, GraphicsMagick) against a
# throwaway runtime, state and pictures directory. Needs no compositor: the
# screen and clipboard captures are left out.
set -u
cd "$(dirname "$0")/.."
here=$PWD
sandbox=$(mktemp -d)
trap 'rm -rf -- "$sandbox"' EXIT
export XDG_RUNTIME_DIR="$sandbox/run" XDG_STATE_HOME="$sandbox/state" HOME="$sandbox/home"
mkdir -p "$XDG_RUNTIME_DIR" "$HOME/Pictures"
qr() { bash "$here/bin/qr.sh" "$@"; }

fail=0
check() { if [ "$2" = "$3" ]; then :; else echo "✗ $1: expected [$3], got [$2]"; fail=1; fi; }

# Text travels over stdin, including text that looks like markup, shell or an option.
for payload in 'https://omarchy.org' '<img src="https://example.invalid/t"> & $(id) `id`' $'multi\nline' '--exec rm -rf ~'; do
  img=$(printf '%s' "$payload" | qr generate | cut -f2)
  out=$(qr decode "$img" | tail -n +2)
  check "round trip: $payload" "$out" "$payload"
done
check "empty text" "$(printf '' | qr generate | cut -f1)" "ERR"
check "too long" "$(head -c 8000 /dev/zero | tr '\0' x | qr generate | cut -f1)" "ERR"

# Guarded paths.
check "decode refuses foreign path" "$(qr decode /etc/passwd | cut -f1)" "ERR"
check "copyimg refuses foreign path" "$(qr copyimg /etc/hostname | cut -f1)" "ERR"
check "unknown command" "$(qr nope | cut -f1)" "ERR"
check "bad geometry" "$(qr capture geom '0,0; rm -rf ~' | cut -f1)" "ERR"

# Untrusted images: imported, re-encoded to our own PNG, then decoded.
src=$(printf 'hello' | qr generate | cut -f2)
cp "$src" "$sandbox/in.png"
gm convert "$sandbox/in.png" "$sandbox/in.jpg"
for f in in.png in.jpg; do
  reply=$(qr import "$sandbox/$f")
  check "import $f" "$(printf '%s' "$reply" | cut -f1)" "IMG"
  img=$(printf '%s' "$reply" | cut -f2)
  check "import $f lands in runtime dir" "${img#$XDG_RUNTIME_DIR/screenscan-qr/}" "$(basename "$img")"
  check "import $f decodes" "$(qr decode "$img" | tail -n +2)" "hello"
done

# A PNG whose header claims 30000x30000 pixels: refused before decoding.
python3 - "$sandbox/huge.png" <<'EOF'
import struct, sys, zlib
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 30000, 30000, 8, 0, 0, 0, 0)) \
    + chunk(b"IDAT", zlib.compress(b"\0" * 64)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
EOF
check "huge dimensions refused" "$(qr import "$sandbox/huge.png" | cut -f1)" "ERR"
check "huge dimensions never decoded" "$(ls "$XDG_RUNTIME_DIR/screenscan-qr" | grep -c '^shot-')" "2"
printf 'not an image' > "$sandbox/fake.png"
check "non-image refused" "$(qr import "$sandbox/fake.png" | cut -f1)" "ERR"
printf 'push graphic-context\nviewbox 0 0 10 10\npop graphic-context\n' > "$sandbox/x.mvg"
check "other formats refused" "$(qr import "$sandbox/x.mvg" | cut -f1)" "ERR"
head -c $((26 * 1024 * 1024)) /dev/zero > "$sandbox/big.bin"
check "oversized file refused" "$(qr import "$sandbox/big.bin" | cut -f2)" "image too large"
check "no raw leftovers" "$(ls "$XDG_RUNTIME_DIR/screenscan-qr" | grep -c '^raw-')" "0"

# Saving: private, and never over an existing file.
a=$(qr save "$src" | cut -f2); b=$(qr save "$src" | cut -f2)
check "save mode" "$(stat -c %a "$a")" "600"
check "same-second saves differ" "$([ "$a" != "$b" ] && [ -s "$b" ] && echo yes)" "yes"

# History: private, and only JSON-looking input.
check "state write" "$(printf '{"history":[]}' | qr state)" "DONE"
check "state mode" "$(stat -c %a "$XDG_STATE_HOME/omarchy/settings/screenscan-qr.json")" "600"
check "state rejects junk" "$(printf 'junk' | qr state | cut -f1)" "ERR"

# The runtime dir is private.
check "runtime dir mode" "$(stat -c %a "$XDG_RUNTIME_DIR/screenscan-qr")" "700"

[ $fail -eq 0 ] && echo "scripts: ok"
exit $fail
