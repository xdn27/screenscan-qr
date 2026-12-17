#!/usr/bin/env bash
# Helper for the ScreenScan QR bar widget. Arguments arrive as argv from QML,
# never through a shell string, and anything that may be secret (text to
# encode, the history) arrives on stdin so it stays out of process listings.
# The answer is one header line (see QrModel.parseReply), optionally followed
# by the payload.
#
#   qr.sh capture area [#rrggbb]  select a region like a screenshot
#   qr.sh capture geom "x,y wxh"  capture the same region again
#   qr.sh capture screen          capture the focused monitor
#   qr.sh capture clipboard       take the clipboard image (or copied image file)
#   qr.sh import <file>           take an image file
#       -> IMG<TAB>path<TAB>geometry, CANCEL, NOIMAGE or ERR
#   qr.sh decode <image>          decode an image this script wrote
#   qr.sh generate  < text        encode text into a PNG -> IMG<TAB>path
#   qr.sh copyimg <png>           put a generated PNG on the clipboard
#   qr.sh save <png>              copy a generated PNG to ~/Pictures (mode 0600)
#   qr.sh state  < json           write the history file (mode 0600)
#   qr.sh state-secure            make an existing history file private (0600)
#                                 before it is read; run once at startup
#
# Untrusted images (clipboard, files) are bounded before anything parses them:
# a byte cap while reading, a header check for size and format, and a
# re-encode to PNG under GraphicsMagick resource limits. Only that PNG is
# shown or decoded. Every decoder runs under a time and memory budget.

set -u
umask 077

dir="${XDG_RUNTIME_DIR:-$HOME/.cache}/screenscan-qr"
mkdir -p -- "$dir"
chmod 700 -- "$dir"

readonly MAX_BYTES=$((25 * 1024 * 1024))   # raw image read from the clipboard or a file
readonly MAX_PIXELS=40000000               # 40 megapixels
readonly MAX_SIDE=16384
readonly MAX_TEXT=4096                     # a QR code holds at most 2953 bytes anyway
readonly MAX_STATE=$((4 * 1024 * 1024))

statedir="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/settings"
statefile="$statedir/screenscan-qr.json"

# Temporary files can hold text to encode or the history: remove them however
# the script ends.
tmpfiles=()
cleanup() { [ ${#tmpfiles[@]} -eq 0 ] || rm -f -- "${tmpfiles[@]}"; }
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

err() { printf 'ERR\t%s\n' "$*"; exit 0; }
need() { command -v "$1" >/dev/null 2>&1 || err "missing $1"; }
stamp() { date +%Y%m%d-%H%M%S-%N; }

# Only `generate` and `state` read stdin. Everything else gets /dev/null:
# slurp in particular reads predefined boxes from a stdin that is not a
# terminal before it shows anything, and the shell hands its children a pipe
# that never closes, so it would wait forever.
case "${1:-}" in generate|state) ;; *) exec </dev/null ;; esac

# Run an image tool under a time, memory and pixel budget.
bounded() {
  local secs=$1; shift
  (
    ulimit -v 2097152 2>/dev/null   # 2 GiB of address space
    export MAGICK_LIMIT_PIXELS=$MAX_PIXELS MAGICK_LIMIT_WIDTH=$MAX_SIDE MAGICK_LIMIT_HEIGHT=$MAX_SIDE \
      MAGICK_LIMIT_MEMORY=268435456 MAGICK_LIMIT_MAP=536870912 MAGICK_LIMIT_DISK=1073741824 \
      MAGICK_LIMIT_READ=$MAX_BYTES MAGICK_LIMIT_FILES=16
    exec timeout --kill-after=2 "$secs" "$@"
  )
}

# Keep only the newest few files of a kind so the runtime dir never grows.
prune() {
  ls -1t -- "$dir"/$1-* 2>/dev/null | tail -n +"$2" | xargs -r rm -f --
}

# Copy at most MAX_BYTES of stdin to $1. It runs at the end of a pipeline, in
# a subshell, so it answers with a status that took() turns into the reply.
take_bytes() {
  head -c $((MAX_BYTES + 1)) > "$1"
  if [ "$(stat -c %s -- "$1")" -gt "$MAX_BYTES" ]; then rm -f -- "$1"; return 2; fi
  if [ ! -s "$1" ]; then rm -f -- "$1"; return 3; fi
  return 0
}

took() {
  case "$1" in
    0) ;;
    2) err "image too large" ;;
    *) echo NOIMAGE; exit 0 ;;
  esac
}

# Check an untrusted image's header, then re-encode its first frame to a PNG
# of our own. Prints the PNG path.
normalize() {
  local src=$1 out info w h fmt
  need gm
  info=$(bounded 10 gm identify -ping -format '%w %h %m\n' "$src[0]" 2>/dev/null | head -n 1)
  read -r w h fmt <<<"$info"
  # A header past the width/height/pixel limits fails here already.
  [[ "${w:-}" =~ ^[0-9]+$ && "${h:-}" =~ ^[0-9]+$ ]] || { rm -f -- "$src"; err "not a readable image, or too large"; }
  if (( w == 0 || h == 0 || w > MAX_SIDE || h > MAX_SIDE || w * h > MAX_PIXELS )); then
    rm -f -- "$src"; err "image too large (${w}x${h})"
  fi
  case "$fmt" in
    PNG|JPEG|GIF|BMP|BMP2|BMP3|WEBP|TIFF|PNM|PPM|PGM|PBM) ;;
    *) rm -f -- "$src"; err "unsupported image format" ;;
  esac
  out="$dir/shot-$(stamp).png"
  # The explicit format prefix stops a file from being re-read as another type.
  bounded 15 gm convert "$fmt:$src[0]" -strip "PNG:$out" >/dev/null 2>&1 \
    || { rm -f -- "$src" "$out"; err "could not read image"; }
  rm -f -- "$src"
  printf '%s' "$out"
}

decode() {
  need zbarimg
  local img=$1 out rc
  out=$(bounded 15 zbarimg -q -1 --nodbus -- "$img" 2>/dev/null)
  rc=$?
  if [ $rc -eq 0 ] && [ -n "$out" ]; then
    # zbarimg prints "<Symbology>:<data>"
    printf 'OK\t%s\t%s\n%s\n' "${out%%:*}" "$img" "${out#*:}"
  elif [ $rc -eq 124 ] || [ $rc -eq 137 ]; then
    err "decoding took too long"
  elif [ $rc -eq 4 ] || [ -z "$out" ]; then
    echo NONE
  else
    err "zbarimg failed ($rc)"
  fi
}

# Only files this script wrote may be handed back in.
inside() {
  local real
  real=$(realpath -e -- "$1" 2>/dev/null) || err "no such image"
  case "$real" in "$dir"/*) printf '%s' "$real" ;; *) err "image outside $dir" ;; esac
}

# Resolve a guarded path into $img, or answer ERR and stop. Runs in the main
# shell (not in a command substitution) so that the exit really stops.
guard() {
  img=$(inside "$1")
  if [ "${img:0:3}" = "ERR" ]; then printf '%s\n' "$img"; exit 0; fi
}

emit_img() {
  prune shot 8
  printf 'IMG\t%s\t%s\n' "$1" "${2:-}"
}

case "${1:-}" in
  capture)
    case "${2:-}" in
      area|geom)
        need slurp; need grim
        if [ "$2" = area ]; then
          # slurp's default background is fully transparent here, which leaves
          # no sign that a selection is waiting: dim the screen and draw the
          # selection in the theme's accent.
          accent=${3:-}
          [[ "$accent" =~ ^#[0-9a-fA-F]{6}$ ]] || accent="#89b4fa"
          geom=$(timeout 60 slurp -d -b '#00000088' -c "${accent}ff" -s "${accent}22" -B '#00000044' -w 2 2>/dev/null) \
            || { echo CANCEL; exit 0; }
        else
          geom=${3:-}
        fi
        [[ "$geom" =~ ^-?[0-9]+,-?[0-9]+\ [0-9]+x[0-9]+$ ]] || { [ "$2" = area ] && { echo CANCEL; exit 0; }; err "bad geometry"; }
        shot="$dir/shot-$(stamp).png"
        timeout 10 grim -g "$geom" "$shot" 2>/dev/null || err "grim failed"
        emit_img "$shot" "$geom"
        ;;
      screen)
        need grim
        shot="$dir/shot-$(stamp).png"
        mon=$(hyprctl activeworkspace -j 2>/dev/null | sed -n 's/.*"monitor": *"\([^"]*\)".*/\1/p' | head -n 1)
        if [ -n "$mon" ]; then timeout 10 grim -o "$mon" "$shot" 2>/dev/null || err "grim failed"
        else timeout 10 grim "$shot" 2>/dev/null || err "grim failed"; fi
        emit_img "$shot"
        ;;
      clipboard)
        need wl-paste
        types=$(timeout 5 wl-paste --list-types 2>/dev/null) || { echo NOIMAGE; exit 0; }
        img_type=$(printf '%s\n' "$types" | grep -m1 -E '^image/[A-Za-z0-9.+-]+$')
        raw="$dir/raw-$(stamp)"
        if [ -n "$img_type" ]; then
          timeout 5 wl-paste --no-newline --type "$img_type" 2>/dev/null | take_bytes "$raw"
          took "${PIPESTATUS[1]}"
        elif printf '%s\n' "$types" | grep -qx 'text/uri-list'; then
          # A file copied in a file manager: take the first file it names.
          uri=$(timeout 5 wl-paste --no-newline --type text/uri-list 2>/dev/null | head -c 8192 | tr -d '\r' | grep -m1 '^file://')
          path=$(printf '%b' "$(printf '%s' "${uri#file://}" | sed 's/%\([0-9A-Fa-f][0-9A-Fa-f]\)/\\x\1/g')")
          [ -f "$path" ] && [ -r "$path" ] || { echo NOIMAGE; exit 0; }
          timeout 10 head -c $((MAX_BYTES + 1)) -- "$path" | take_bytes "$raw"
          took "${PIPESTATUS[1]}"
        else
          echo NOIMAGE; exit 0
        fi
        shot=$(normalize "$raw")
        [ "${shot:0:3}" = "ERR" ] && { printf '%s\n' "$shot"; exit 0; }
        emit_img "$shot"
        ;;
      *) err "usage" ;;
    esac
    ;;
  import)
    [ -f "${2:-}" ] && [ -r "$2" ] || err "no such file"
    raw="$dir/raw-$(stamp)"
    timeout 10 head -c $((MAX_BYTES + 1)) -- "$2" | take_bytes "$raw"
    took "${PIPESTATUS[1]}"
    shot=$(normalize "$raw")
    [ "${shot:0:3}" = "ERR" ] && { printf '%s\n' "$shot"; exit 0; }
    emit_img "$shot"
    ;;
  decode)
    guard "${2:-}"
    decode "$img"
    ;;
  generate)
    need qrencode
    tmp=$(mktemp -- "$dir/text-XXXXXX") || err "no temp file"
    tmpfiles+=("$tmp")
    head -c $((MAX_TEXT + 1)) > "$tmp"
    size=$(stat -c %s -- "$tmp")
    if [ "$size" -eq 0 ]; then rm -f -- "$tmp"; err "empty text"; fi
    if [ "$size" -gt "$MAX_TEXT" ]; then rm -f -- "$tmp"; err "text too long for a QR code"; fi
    out="$dir/gen-$(stamp).png"
    timeout 10 qrencode -t PNG -s 8 -m 2 -l M -o "$out" < "$tmp" 2>/dev/null
    rc=$?
    rm -f -- "$tmp"
    [ $rc -eq 0 ] || err "text too long for a QR code"
    prune gen 6
    printf 'IMG\t%s\n' "$out"
    ;;
  copyimg)
    need wl-copy
    guard "${2:-}"
    wl-copy --type image/png < "$img" || err "wl-copy failed"
    echo DONE
    ;;
  save)
    guard "${2:-}"
    dest="$(xdg-user-dir PICTURES 2>/dev/null || true)"
    [ -n "$dest" ] && [ "$dest" != "$HOME" ] || dest="$HOME/Pictures"
    mkdir -p -- "$dest" || err "save failed"
    # mktemp creates the file exclusively and private (0600), so a same-second
    # save never overwrites another file and the code stays the user's own.
    target=$(mktemp --suffix=.png -- "$dest/qr-$(date +%Y%m%d-%H%M%S)-XXXXXX") || err "save failed"
    cat -- "$img" > "$target" || { rm -f -- "$target"; err "save failed"; }
    printf 'SAVED\t%s\n' "$target"
    ;;
  state)
    mkdir -p -- "$statedir" || err "state dir"
    [ ! -L "$statefile" ] || err "history file is a symlink"
    tmp=$(mktemp -- "$statedir/.screenscan-qr.XXXXXX") || err "no temp file"
    tmpfiles+=("$tmp")
    head -c $((MAX_STATE + 1)) > "$tmp"
    size=$(stat -c %s -- "$tmp")
    if [ "$size" -eq 0 ] || [ "$size" -gt "$MAX_STATE" ] || [ "$(head -c 1 -- "$tmp")" != "{" ]; then
      err "bad state"
    fi
    # mktemp made it 0600; the rename replaces any older, wider file.
    mv -f -- "$tmp" "$statefile" || err "state write failed"
    echo DONE
    ;;
  state-secure)
    # 1.0.0 wrote the history with the default mode (often 0644). Tighten it
    # before the widget reads it, rather than waiting for the next save.
    if [ -L "$statefile" ]; then err "history file is a symlink"; fi
    if [ -e "$statefile" ]; then
      [ -f "$statefile" ] && [ -O "$statefile" ] || err "history file is not a regular file of ours"
      chmod 600 -- "$statefile" || err "cannot secure history"
    fi
    # Temp files a killed write left behind.
    if [ -d "$statedir" ]; then
      find "$statedir" -maxdepth 1 -type f -name '.screenscan-qr.*' -user "$(id -u)" -mmin +1 -delete 2>/dev/null
    fi
    echo DONE
    ;;
  *)
    err "unknown command"
    ;;
esac
